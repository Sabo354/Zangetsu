import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../../core/aniyomi/aniyomi_extension_service.dart';
import '../../core/aniyomi/aniyomi_provider.dart';
import '../../core/aniyomi/aniyomi_repo.dart';
import '../../core/di/injector.dart';
import '../../core/hive/safe_box.dart';
import '../../core/hive/source_origin_store.dart';
import '../../core/lnreader/lnreader_manager.dart';
import '../../core/mangayomi/mangayomi_manager.dart';
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mihon/mihon_manager.dart';
import '../../core/profiles/profile_source_filter.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/provider_manager.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/provider/provider_repo_registry.dart';
import 'aniyomi_repo_tab.dart' show kAniyomiReposBoxName;
import 'lnreader_sources_screen.dart' show kLnReaderReposBoxName;
import 'mihon_repo_tab.dart' show kMihonReposBoxName;

/// What is installed or removed as one piece: an extension, a plugin, a script.
/// One extension can bring several sources (one per language), which is why
/// [sourceIds] is a list — they can only go together.
class SourceUnit {
  SourceUnit(this.ns, this.key, {this.repoUrl, this.pluginName = ''});

  /// A [ProfileSources] namespace and the key in it.
  final String ns;
  final String key;

  /// The repo it came from, where the app knows it.
  final String? repoUrl;

  /// CloudStream only: what its uninstall goes by.
  final String pluginName;

  final List<String> sourceIds = [];
}

/// Moves and removes many sources of the active profile at once.
class ProfileSourceBulk {
  ProfileSourceBulk(this._profiles);

  final ProfileSources _profiles;

  static const Map<String, String> _repoNs = {
    ProfileSources.nsJs: ProfileSources.nsRepo,
    ProfileSources.nsCs: ProfileSources.nsCsRepo,
    ProfileSources.nsAni: ProfileSources.nsAniRepo,
    ProfileSources.nsMihon: ProfileSources.nsMihonRepo,
    ProfileSources.nsMg: ProfileSources.nsMgRepo,
    ProfileSources.nsLnr: ProfileSources.nsLnrRepo,
  };

  /// Source id -> the unit it belongs to. Ids with no single unit behind them
  /// (the combined "Stremio" entry) are left out. Sources sharing a unit get
  /// the same object.
  Map<String, SourceUnit> unitsOf(Iterable<String> sourceIds) {
    final units = <String, SourceUnit>{};
    final out = <String, SourceUnit>{};
    final cs = sl.isRegistered<CloudStreamManager>()
        ? sl<CloudStreamManager>().ownership
        : const <String, ({String key, String internalName, String repoUrl})>{};
    final js = {
      if (sl.isRegistered<ProviderRegistry>())
        for (final e in sl<ProviderRegistry>().getAll())
          if (e.enabled) e.name: e.originRepoUrl,
    };
    for (final id in sourceIds) {
      final unit = _unitOf(id, cs, js);
      if (unit == null) continue;
      out[id] = units.putIfAbsent('${unit.ns}|${unit.key}', () => unit)
        ..sourceIds.add(id);
    }
    return out;
  }

  SourceUnit? _unitOf(
    String id,
    Map<String, ({String key, String internalName, String repoUrl})> cs,
    Map<String, String> js,
  ) {
    if (id.startsWith('mihon:')) {
      final pkg = sl.isRegistered<MihonManager>()
          ? sl<MihonManager>().get(id)?.pkg
          : null;
      if (pkg == null) return null;
      return SourceUnit(
        ProfileSources.nsMihon,
        pkg,
        repoUrl: SourceOriginStore.repoFor(pkg),
      );
    }
    if (id.startsWith('ani:')) {
      final p = sl.isRegistered<AniyomiManager>()
          ? sl<AniyomiManager>().get(id)
          : null;
      if (p is! AniyomiProvider) return null;
      return SourceUnit(
        ProfileSources.nsAni,
        p.info.pkg,
        repoUrl: SourceOriginStore.repoFor(p.info.pkg),
      );
    }
    if (id.startsWith('lnr:')) {
      return SourceUnit(ProfileSources.nsLnr, id.substring(4));
    }
    if (id.startsWith('mg:')) {
      final source = sl.isRegistered<MangayomiManager>()
          ? sl<MangayomiManager>().sourceFor(id)
          : null;
      if (source == null) return null;
      return SourceUnit(
        ProfileSources.nsMg,
        id,
        repoUrl: '${source.repository}',
      );
    }
    final plugin = cs[id];
    if (plugin != null) {
      return SourceUnit(
        ProfileSources.nsCs,
        plugin.key,
        repoUrl: plugin.repoUrl,
        pluginName: plugin.internalName,
      );
    }
    final repo = js[id];
    if (repo != null) {
      return SourceUnit(
        ProfileSources.nsJs,
        ProviderRegistry.providerKey(repo, id),
        repoUrl: repo,
      );
    }
    return null;
  }

  /// Puts [units] and their repos on [to]'s list. [move] also takes the sources
  /// (not the repos) off the active profile's. Nothing is downloaded.
  Future<void> transfer(
    Iterable<SourceUnit> units, {
    required String to,
    required bool move,
  }) async {
    final keys = <String, Set<String>>{};
    for (final u in units) {
      (keys[u.ns] ??= {}).add(u.key);
    }
    final sources = {
      for (final e in keys.entries) e.key: {...e.value},
    };
    for (final ns in sources.keys) {
      keys[_repoNs[ns]!] = await _reposFor(ns, units.where((u) => u.ns == ns));
    }

    final filter = ProfileSourceFilter.instance;
    final show = <String>[];
    final hide = <String>[];
    for (final u in units) {
      // One language hidden and another not is a choice worth keeping. All
      // hidden just means "not in this profile".
      final allHidden = u.sourceIds.every(filter.isHidden);
      for (final id in u.sourceIds) {
        (!allHidden && filter.isHidden(id) ? hide : show).add(id);
      }
    }

    final moved = move && !_profiles.isLocked;
    await _profiles.assign(keys, to: to, release: moved ? sources : const {});
    await filter.applyTo(to, show: show, hide: hide);
    if (moved) await _forgetHidden(units);
  }

  /// The added repos [units] came from. An extension installed before the app
  /// kept track brings along every repo of its kind, or it would never get
  /// updates in the other profile.
  Future<Set<String>> _reposFor(String ns, Iterable<SourceUnit> units) async {
    final repoNs = _repoNs[ns]!;
    final apk = ns == ProfileSources.nsAni || ns == ProfileSources.nsMihon;
    String same(String url) => apk ? AniyomiRepo.normalizeBase(url) : url;

    final added = switch (ns) {
      ProfileSources.nsJs => [
        for (final r in sl<ProviderReposRegistry>().getAllRaw()) r.url,
      ],
      ProfileSources.nsCs => [
        for (final g in sl<CloudStreamManager>().repoGroupsAll)
          if (g.url.isNotEmpty) g.url,
      ],
      ProfileSources.nsMg => [
        for (final u in sl<MangayomiManager>().allRepositories) '$u',
      ],
      ProfileSources.nsAni => await _boxRepos(kAniyomiReposBoxName),
      ProfileSources.nsMihon => await _boxRepos(kMihonReposBoxName),
      _ => await _boxRepos(kLnReaderReposBoxName),
    };
    final out = <String>{};
    for (final u in units) {
      final origin = u.repoUrl;
      final match = origin == null || origin.isEmpty
          ? const <String>[]
          : added.where((url) => same(url) == same(origin));
      if (match.isNotEmpty) {
        out.addAll(match);
      } else if (apk || ns == ProfileSources.nsLnr) {
        out.addAll(_profiles.ownedOf(repoNs, added));
      }
    }
    return out;
  }

  static Future<List<String>> _boxRepos(String name) async {
    if (!Hive.isBoxOpen(name)) await openBoxSafely<String>(name);
    return Hive.box<String>(name).values.toList();
  }

  /// Takes [units] off the active profile; files nobody else uses are deleted.
  /// Returns the units that failed.
  Future<List<SourceUnit>> uninstall(
    List<SourceUnit> units, {
    void Function(int done)? onProgress,
  }) async {
    if (_profiles.isLocked) throw const SourcesLockedException();
    final failed = <SourceUnit>[];
    for (var i = 0; i < units.length; i++) {
      try {
        await _uninstall(units[i]);
      } catch (e) {
        debugPrint('[profile-sources] uninstall ${units[i].key} failed: $e');
        failed.add(units[i]);
      }
      onProgress?.call(i + 1);
    }
    await _forgetHidden(units.where((u) => !failed.contains(u)));
    return failed;
  }

  Future<void> _uninstall(SourceUnit u) async {
    switch (u.ns) {
      case ProfileSources.nsMihon:
        if (!await _profiles.removeOwner(u.ns, u.key)) return;
        final failure = await MihonExtensionService.uninstall(u.key);
        sl<MihonManager>().removeWhere((p) => p.pkg == u.key);
        // No file means it is gone already, which is what was asked for.
        if (failure != null && failure != 'apk not found') {
          throw StateError(failure);
        }
      case ProfileSources.nsAni:
        if (!await _profiles.removeOwner(u.ns, u.key)) return;
        await _deleteAniyomi(u.key);
        sl<AniyomiManager>().removeWhere(
          (p) => p is AniyomiProvider && p.info.pkg == u.key,
        );
      case ProfileSources.nsLnr:
        await sl<LnReaderManager>().uninstall(u.key);
      case ProfileSources.nsMg:
        await sl<MangayomiManager>().uninstall(u.key);
      case ProfileSources.nsCs:
        await sl<CloudStreamManager>().uninstallPlugin(
          CsPluginMeta(
            internalName: u.pluginName,
            name: u.pluginName,
            url: '',
            version: 0,
          ),
          repoUrl: u.repoUrl ?? '',
        );
      case ProfileSources.nsJs:
        await sl<ProviderRegistry>().uninstall(u.key);
    }
  }

  static Future<void> _deleteAniyomi(String pkg) async {
    const name = AniyomiExtensionService.installedBoxName;
    if (!Hive.isBoxOpen(name)) return;
    final box = Hive.box<dynamic>(name);
    final path = box.get(pkg) as String?;
    await box.delete(pkg);
    if (path == null) return;
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  /// A source that left this profile must not come back hidden when it is
  /// installed again some day.
  Future<void> _forgetHidden(Iterable<SourceUnit> units) {
    final filter = ProfileSourceFilter.instance;
    return filter.applyTo(
      filter.profileId,
      show: [for (final u in units) ...u.sourceIds],
    );
  }
}
