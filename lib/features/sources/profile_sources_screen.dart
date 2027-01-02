import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/profiles/profile_source_filter.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/repository/source_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import 'profile_source_bulk.dart';

/// Picks which installed sources the ACTIVE profile sees in browse, search
/// and source pickers. Other profiles keep their own choice. "Auswählen" ticks
/// several to hand them to another profile or uninstall them in one go.
class ProfileSourcesScreen extends StatefulWidget {
  const ProfileSourcesScreen({super.key});

  @override
  State<ProfileSourcesScreen> createState() => _ProfileSourcesScreenState();
}

class _ProfileSourcesScreenState extends State<ProfileSourcesScreen> {
  String _query = '';

  bool _selecting = false;
  bool _busy = false;
  final Set<String> _picked = {};

  ProfileSources? get _profiles =>
      sl.isRegistered<ProfileSources>() ? sl<ProfileSources>() : null;

  void _stopSelecting() => setState(() {
    _selecting = false;
    _picked.clear();
  });

  /// Ticks or unticks [id] with everything from the same extension: those can
  /// only be moved or removed together.
  void _toggle(String id, Map<String, SourceUnit> units) {
    final ids = units[id]?.sourceIds;
    if (ids == null) return;
    setState(() {
      _picked.contains(id) ? _picked.removeAll(ids) : _picked.addAll(ids);
    });
  }

  List<SourceUnit> _pickedUnits(Map<String, SourceUnit> units) =>
      {for (final id in _picked) ?units[id]}.toList();

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  static String _count(int n) => n == 1 ? '1 Quelle' : '$n Quellen';

  Future<void> _transfer(Map<String, SourceUnit> units) async {
    final profiles = _profiles;
    final picked = _pickedUnits(units);
    if (profiles == null || picked.isEmpty || _busy) return;
    final list = profiles.effective();
    final targets = [
      if (sl.isRegistered<ViewerProfileStore>())
        for (final p in sl<ViewerProfileStore>().profiles)
          if (p.id != list) p,
    ];
    if (targets.isEmpty) {
      _snack('Es gibt noch kein anderes Profil. Leg zuerst eins an.');
      return;
    }
    final count = _picked.length;
    final choice = await showModalBottomSheet<({ViewerProfile to, bool move})>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _TransferSheet(
        title: '${_count(count)} übertragen',
        targets: targets,
        profiles: profiles,
        canMove: !profiles.isLocked,
      ),
    );
    if (choice == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await ProfileSourceBulk(
        profiles,
      ).transfer(picked, to: choice.to.id, move: choice.move);
      if (!mounted) return;
      _stopSelecting();
      _snack(
        choice.move
            ? '${_count(count)} nach ${choice.to.name} verschoben'
            : '${_count(count)} nach ${choice.to.name} kopiert',
      );
    } catch (e) {
      if (mounted) _snack('Übertragen hat nicht geklappt: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uninstall(Map<String, SourceUnit> units) async {
    final profiles = _profiles;
    final picked = _pickedUnits(units);
    if (profiles == null || picked.isEmpty || _busy) return;
    if (profiles.isLocked) {
      _snack(
        'Dieses Profil nutzt die Quellen vom Hauptprofil. '
        'Deinstallieren geht nur dort.',
      );
      return;
    }
    final count = _picked.length;
    final ok = await AppDialog.confirm(
      context,
      title: '${_count(count)} deinstallieren?',
      message:
          'Sie verschwinden aus diesem Profil. Hat ein anderes Profil sie auch, '
          'bleiben sie dort. Titel in deiner Bibliothek bleiben stehen, lassen '
          'sich ohne ihre Quelle aber nicht mehr laden.',
      confirmLabel: 'Deinstallieren',
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final done = ValueNotifier<int>(0);
    final navigator = Navigator.of(context, rootNavigator: true);
    final progress = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          backgroundColor: AppColors.surface,
          content: ValueListenableBuilder<int>(
            valueListenable: done,
            builder: (_, n, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Deinstalliere … $n von ${picked.length}'),
                const SizedBox(height: 16),
                LinearProgressIndicator(value: n / picked.length),
              ],
            ),
          ),
        ),
      ),
    );
    navigator.push(progress);
    var failed = const <SourceUnit>[];
    Object? error;
    try {
      failed = await ProfileSourceBulk(
        profiles,
      ).uninstall(picked, onProgress: (n) => done.value = n);
    } catch (e) {
      error = e;
    }
    if (progress.isActive) navigator.removeRoute(progress);
    if (!mounted) return;
    setState(() => _busy = false);
    _stopSelecting();
    _snack(
      error != null
          ? 'Deinstallieren hat nicht geklappt: $error'
          : failed.isEmpty
          ? '${_count(count)} deinstalliert'
          : '${failed.length} von ${picked.length} ließen sich nicht '
                'deinstallieren',
    );
  }

  String _groupOf(String id) {
    if (id.startsWith('mihon:')) return 'Manga (Mihon)';
    if (id.startsWith('lnr') || id.startsWith('lnreader')) return 'Novels';
    if (id.startsWith('aniyomi:') || id.startsWith('ani:')) {
      return 'Anime (Aniyomi)';
    }
    if (id.startsWith('cs:') || id.startsWith('cloudstream')) {
      return 'Streaming (CloudStream)';
    }
    if (id.startsWith('mg:')) return 'Mangayomi';
    return 'Weitere';
  }

  @override
  Widget build(BuildContext context) {
    final filter = ProfileSourceFilter.instance;
    final profileName = sl.isRegistered<ViewerProfileStore>()
        ? sl<ViewerProfileStore>().activeProfile.name
        : '';
    final profiles = _profiles;
    return ListenableBuilder(
      // Both lists: what is hidden here and what this profile has at all.
      listenable: Listenable.merge([filter, ?profiles?.revision]),
      builder: (context, _) {
        final all = sl<SourceRepository>().allInstalledSources;
        final q = _query.trim().toLowerCase();
        final shown = [
          for (final s in all)
            if (q.isEmpty || s.name.toLowerCase().contains(q)) s,
        ];
        final groups = <String, List<({String id, String name})>>{};
        for (final s in shown) {
          (groups[_groupOf(s.id)] ??= []).add(s);
        }
        for (final g in groups.values) {
          g.sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
        }
        final visibleCount = all.where((s) => !filter.isHidden(s.id)).length;
        final units = _selecting && profiles != null
            ? ProfileSourceBulk(profiles).unitsOf(all.map((s) => s.id))
            : const <String, SourceUnit>{};
        _picked.retainWhere((id) => !_selecting || units.containsKey(id));

        void pick(Iterable<SourceUnit> which) => setState(() {
          _picked
            ..clear()
            ..addAll(which.expand((u) => u.sourceIds));
        });
        final shownUnits = {for (final s in shown) ?units[s.id]};

        return PopScope(
          canPop: !_selecting,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _selecting && !_busy) _stopSelecting();
          },
          child: Scaffold(
            backgroundColor: AppColors.bg,
            appBar: AppBar(
              backgroundColor: AppColors.bg,
              surfaceTintColor: Colors.transparent,
              leading: _selecting
                  ? IconButton(
                      tooltip: 'Auswahl beenden',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: _busy ? null : _stopSelecting,
                    )
                  : null,
              title: Text(
                _selecting
                    ? '${_picked.length} ausgewählt'
                    : profileName.isEmpty
                    ? 'Quellen im Profil'
                    : 'Quellen für $profileName',
              ),
              actions: [
                if (!_selecting && profiles != null && all.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() => _selecting = true),
                    child: const Text('Auswählen'),
                  ),
              ],
            ),
            bottomNavigationBar: _selecting
                ? _SelectionBar(
                    enabled: _picked.isNotEmpty && !_busy,
                    onTransfer: () => _transfer(units),
                    onUninstall: () => _uninstall(units),
                  )
                : null,
            body: ListView(
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + 24,
              ),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    _selecting
                        ? 'Hake Quellen an und übertrage sie in ein anderes Profil '
                              'oder deinstalliere sie. Sprachen derselben '
                              'Erweiterung gehören zusammen.'
                        : 'Nur eingeschaltete Quellen erscheinen in diesem Profil beim '
                              'Stöbern, in der Suche und bei der Quellenauswahl. Andere '
                              'Profile haben ihre eigene Auswahl. Titel in deiner Bibliothek '
                              'lassen sich weiter lesen und aktualisieren.',
                    style: AppText.caption.copyWith(
                      color: AppColors.textTertiary,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      hintText: 'Quelle suchen',
                      prefixIcon: const Icon(Icons.search_rounded),
                      filled: true,
                      fillColor: AppColors.surface2,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      isDense: true,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
                  child: _selecting
                      ? Wrap(
                          alignment: WrapAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => pick(shownUnits),
                              child: const Text('Alle'),
                            ),
                            if (filter.hasHidden)
                              TextButton(
                                // Only what is switched off as a whole, so no
                                // language still in use goes along.
                                onPressed: () => pick(
                                  shownUnits.where(
                                    (u) => u.sourceIds.every(filter.isHidden),
                                  ),
                                ),
                                child: const Text('Ausgeschaltete'),
                              ),
                            TextButton(
                              onPressed: () => pick(const []),
                              child: const Text('Keine'),
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(
                              child: Text(
                                '$visibleCount von ${all.length} sichtbar',
                                style: AppText.caption,
                              ),
                            ),

                            TextButton(
                              onPressed: () => filter.setAll(
                                shown.map((s) => s.id),
                                hidden: false,
                              ),
                              child: const Text('Alle an'),
                            ),
                            TextButton(
                              onPressed: () => filter.setAll(
                                shown.map((s) => s.id),
                                hidden: true,
                              ),
                              child: const Text('Alle aus'),
                            ),
                          ],
                        ),
                ),
                for (final entry in groups.entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Text(
                      entry.key.toUpperCase(),
                      style: AppText.caption.copyWith(
                        color: AppColors.accent,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  for (final s in entry.value)
                    if (_selecting)
                      CheckboxListTile(
                        value: _picked.contains(s.id),
                        onChanged: units[s.id] == null || _busy
                            ? null
                            : (_) => _toggle(s.id, units),
                        title: Text(s.name),
                        subtitle: units[s.id] == null
                            ? const Text('Nur über die Quellenseite verwaltbar')
                            : filter.isHidden(s.id)
                            ? const Text('In diesem Profil ausgeschaltet')
                            : null,
                        controlAffinity: ListTileControlAffinity.leading,
                        activeColor: AppColors.accent,
                        dense: true,
                      )
                    else
                      SwitchListTile(
                        value: !filter.isHidden(s.id),
                        onChanged: (on) => filter.setHidden(s.id, !on),
                        title: Text(s.name),
                        activeThumbColor: AppColors.accent,
                        dense: true,
                      ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.enabled,
    required this.onTransfer,
    required this.onUninstall,
  });

  final bool enabled;
  final VoidCallback onTransfer;
  final VoidCallback onUninstall;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: enabled ? onUninstall : null,
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
              label: const FittedBox(child: Text('Deinstallieren')),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.icon(
              onPressed: enabled ? onTransfer : null,
              icon: const Icon(Icons.drive_file_move_outline, size: 18),
              label: const FittedBox(child: Text('Übertragen')),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Asks which profile gets the sources and whether they stay here too.
class _TransferSheet extends StatefulWidget {
  const _TransferSheet({
    required this.title,
    required this.targets,
    required this.profiles,
    required this.canMove,
  });

  final String title;
  final List<ViewerProfile> targets;
  final ProfileSources profiles;

  /// False while this profile is on the main one's sources: it can't take
  /// anything off that list.
  final bool canMove;

  @override
  State<_TransferSheet> createState() => _TransferSheetState();
}

class _TransferSheetState extends State<_TransferSheet> {
  late bool _move = widget.canMove;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(widget.title, style: AppText.headline),
          ),
          if (widget.canMove)
            SwitchListTile(
              value: _move,
              onChanged: (v) => setState(() => _move = v),
              title: const Text('Hier danach entfernen'),
              subtitle: const Text(
                'Aus: Die Quellen bleiben in beiden Profilen',
              ),
              activeThumbColor: AppColors.accent,
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('In welches Profil?'),
          ),
          for (final p in widget.targets)
            ListTile(
              leading: const Icon(Icons.person_rounded),
              title: Text(p.name),
              subtitle: widget.profiles.usesPrimary(p.id)
                  ? const Text(
                      'Nutzt bisher die Quellen vom Hauptprofil. Bekommt damit '
                      'eigene Quellen und hat dann nur noch diese.',
                    )
                  : null,
              onTap: () => Navigator.of(context).pop((to: p, move: _move)),
            ),
        ],
      ),
    ),
  );
}
