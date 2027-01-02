import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/hive/source_origin_store.dart';
import 'package:watch_app/core/mihon/mihon_extension_service.dart';
import 'package:watch_app/core/mihon/mihon_manager.dart';
import 'package:watch_app/core/mihon/mihon_provider.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';
import 'package:watch_app/core/profiles/profile_source_filter.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';
import 'package:watch_app/core/profiles/viewer_profile.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/features/sources/mihon_repo_tab.dart';
import 'package:watch_app/features/sources/profile_source_bulk.dart';
import 'package:watch_app/features/sources/profile_sources_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

MihonProvider _src(int id, String name, String pkg, {String lang = 'en'}) =>
    MihonProvider(
      info: MihonSourceInfo.fromJson({
        'id': id,
        'name': name,
        'lang': lang,
        'pkg': pkg,
        'baseUrl': 'https://x.example',
        'versionCode': 1,
        'version': '1',
        'nsfw': false,
      }),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late ProfileSources sources;
  late MihonManager mihon;
  late ViewerProfile second;

  const ns = ProfileSources.nsMihon;
  const repoNs = ProfileSources.nsMihonRepo;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('profile-bulk');
    Hive.init(dir.path);
    // In memory: file writes never finish inside a widget test's fake clock.
    await Hive.openBox<dynamic>(ProfileSources.boxName, bytes: Uint8List(0));
    await Hive.openBox<List>(ProfileSourceFilter.boxName, bytes: Uint8List(0));
    await Hive.openBox<dynamic>(
      ViewerProfileStore.boxName,
      bytes: Uint8List(0),
    );
    await Hive.openBox<String>(SourceOriginStore.boxName, bytes: Uint8List(0));
    await Hive.openBox<dynamic>(MihonExtensionService.installedBoxName);
    await PlaybackPrefs.init();
    final repos = await Hive.openBox<String>(
      kMihonReposBoxName,
      bytes: Uint8List(0),
    );
    await repos.addAll([
      'https://one.example/index.min.json',
      'https://two.example',
    ]);

    final store = ViewerProfileStore();
    await store.loadForUser(displayName: 'Sabo');
    second = (await store.create('Zweites'))!;
    sl.registerSingleton<ViewerProfileStore>(store);
    sources = ProfileSources(activeProfileId: () => store.dataProfileId);
    sl.registerSingleton<ProfileSources>(sources);
    mihon = MihonManager(profiles: sources)
      ..registerAll([
        _src(1, 'Alpha', 'pkg.alpha'),
        _src(2, 'Beta', 'pkg.beta'),
        _src(3, 'Multi', 'pkg.multi'),
        _src(4, 'Multi', 'pkg.multi', lang: 'de'),
      ]);
    for (final pkg in ['pkg.alpha', 'pkg.beta', 'pkg.multi']) {
      final apk = File('${dir.path}/$pkg.apk')..writeAsStringSync('x');
      await Hive.box<dynamic>(
        MihonExtensionService.installedBoxName,
      ).put(pkg, apk.path);
      SourceOriginStore.record(pkg, 'https://one.example');
    }
    sl.registerSingleton<MihonManager>(mihon);
    sl.registerSingleton<SourceRepository>(
      SourceRepository(
        manager: ProviderManager(dio: Dio()),
        csManager: CloudStreamManager(),
        aniManager: AniyomiManager(),
        mihonManager: mihon,
        activeSource: ActiveSourceCubit(),
        prefs: PlaybackPrefs(),
      ),
    );
  });

  tearDown(() async {
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  ProfileSourceBulk bulk() => ProfileSourceBulk(sources);
  bool apk(String pkg) => File('${dir.path}/$pkg.apk').existsSync();

  test('moving puts sources and their repo on the other list', () async {
    await ProfileSourceFilter.instance.setHidden('mihon:1', true);
    final units = bulk().unitsOf(['mihon:1', 'mihon:3', 'mihon:4']);
    expect(units['mihon:3'], same(units['mihon:4']));
    await bulk().transfer(units.values.toSet(), to: second.id, move: true);

    expect(sources.usesPrimary(second.id), isFalse);
    expect(sources.owners(ns, 'pkg.alpha'), [second.id]);
    expect(sources.owners(ns, 'pkg.multi'), [second.id]);
    expect(sources.isVisible(ns, 'pkg.beta', second.id), isFalse);
    expect(sources.isVisible(ns, 'pkg.beta'), isTrue);
    // Only the repo they came from, and the main profile keeps it.
    expect(
      sources.owners(repoNs, 'https://one.example/index.min.json'),
      unorderedEquals([kDefaultProfileId, second.id]),
    );
    expect(
      sources.isVisible(repoNs, 'https://two.example', second.id),
      isFalse,
    );
    expect(mihon.all.map((p) => p.pkg), ['pkg.beta']);
    expect(apk('pkg.alpha'), isTrue);

    // Hidden here only meant "not in this profile".
    sl<ViewerProfileStore>().active.value = second;
    expect(ProfileSourceFilter.instance.isHidden('mihon:1'), isFalse);
    expect(mihon.all.map((p) => p.pkg).toSet(), {'pkg.alpha', 'pkg.multi'});
  });

  test('copying keeps them here; a hidden language stays hidden', () async {
    await ProfileSourceFilter.instance.setHidden('mihon:4', true);
    final units = bulk().unitsOf(['mihon:3', 'mihon:4']);
    await bulk().transfer(units.values.toSet(), to: second.id, move: false);
    expect(sources.isVisible(ns, 'pkg.multi'), isTrue);
    expect(sources.isVisible(ns, 'pkg.multi', second.id), isTrue);
    sl<ViewerProfileStore>().active.value = second;
    expect(ProfileSourceFilter.instance.isHidden('mihon:3'), isFalse);
    expect(ProfileSourceFilter.instance.isHidden('mihon:4'), isTrue);
  });

  test(
    'a profile on the main list can take sources but not remove any',
    () async {
      sl<ViewerProfileStore>().active.value = second;
      final units = bulk().unitsOf(['mihon:1']).values.toList();
      await expectLater(
        bulk().uninstall(units),
        throwsA(isA<SourcesLockedException>()),
      );
      await bulk().transfer(units, to: second.id, move: true);
      expect(mihon.all.map((p) => p.pkg), ['pkg.alpha']);
      expect(sources.isVisible(ns, 'pkg.alpha', kDefaultProfileId), isTrue);
    },
  );

  test('uninstall deletes only what no other profile has', () async {
    final units = bulk().unitsOf(['mihon:1', 'mihon:2']);
    await bulk().transfer([units['mihon:1']!], to: second.id, move: false);
    final steps = <int>[];
    final failed = await bulk().uninstall(
      units.values.toList(),
      onProgress: steps.add,
    );
    expect(failed, isEmpty);
    expect(steps, [1, 2]);
    expect(apk('pkg.alpha'), isTrue);
    expect(apk('pkg.beta'), isFalse);
    expect(mihon.all.map((p) => p.pkg).toSet(), {'pkg.multi'});
  });

  testWidgets('tick, transfer, done', (tester) async {
    tester.view
      ..physicalSize = const Size(720, 1600)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ProfileSourcesScreen(),
      ),
    );
    await ProfileSourceFilter.instance.setHidden('mihon:2', true);
    await tester.pump();
    await tester.tap(find.text('Auswählen'));
    await tester.pump();
    await tester.tap(find.text('Ausgeschaltete'));
    await tester.pump();
    expect(find.text('1 ausgewählt'), findsOneWidget);
    await tester.tap(find.text('Keine'));
    await tester.pump();
    await tester.tap(find.text('Multi (DE)'));
    await tester.pump();
    expect(find.text('2 ausgewählt'), findsOneWidget);
    await tester.tap(find.text('Multi (EN)'));
    await tester.tap(find.text('Alpha'));
    await tester.pump();
    expect(find.text('1 ausgewählt'), findsOneWidget);
    await tester.tap(find.text('Übertragen'));
    await tester.pumpAndSettle();
    expect(find.text('Hier danach entfernen'), findsOneWidget);
    await tester.tap(find.text('Zweites'));
    final done = find.text('1 Quelle nach Zweites verschoben');
    for (var i = 0; i < 40 && done.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    await tester.pumpAndSettle();
    expect(done, findsOneWidget);
    expect(find.text('Alpha'), findsNothing);
    expect(find.text('Beta'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
