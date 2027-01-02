import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/tracker/tracker_item_url.dart';
import '../../core/zmode/metadata_provider_prefs.dart';
import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/mode/content_mode.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../../core/models/episode.dart';
import '../../core/models/media_item.dart';
import '../../core/anilist/anilist_service.dart';
import '../../core/playback/category_store.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/profiles/profile_scope.dart';
import '../../l10n/ui_strings.dart';
import '../../core/ui/global_messenger.dart';
import '../../core/ui/anilist_custom_lists_sheet.dart';
import '../../core/prefs/library_layout_prefs.dart';
import '../../core/cache/cover_prefetch.dart';
import '../../core/cache/detail_disk_cache.dart';
import '../../core/reading/read_store.dart';
import '../../core/reading/reader_overrides.dart';
import '../../core/playback/resume_store.dart';
import '../../core/repository/catalogue_repository.dart';
import '../migrate/migrate_screen.dart';
import 'update_failures_sheet.dart';
import '../reader/manga_reader_screen.dart';
import '../reader/novel_reader_screen.dart';
import '../../core/prefs/list_sort.dart';
import '../../core/reading/unread_counts.dart';
import '../../core/reading/library_updates.dart';
import '../../core/models/watch_status.dart';
import '../../core/playback/my_list.dart';
import '../../core/playback/series_groups.dart';
import '../../core/stremio/stremio_library_badge.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/playback/list_status_store.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_font_prefs.dart';
import '../../core/theme/theme_controller.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import '../../core/tracker/tracker.dart';
import '../../core/tracker/tracker_hub.dart';
import '../../core/tracker/tracker_switch_prefs.dart';
import 'tracker_switch_popup.dart';
import '../../core/ui/buttons.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/glass_prefs.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/dock_visibility.dart';
import '../../core/ui/nav_prefs.dart';
import '../../core/ui/list_status_sheet.dart';
import '../../core/ui/placement_slide.dart';
import '../../core/ui/animation_prefs.dart';
import 'animated_library_grid.dart';
import '../../core/ui/disintegrating_poster.dart';
import '../../core/ui/poster_card.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/ui/series_stacked_cover.dart';
import '../../core/models/provider_info.dart';
import '../../core/ui/states.dart';
import '../../core/ui/tracker_entry_sheet.dart';
import '../../core/ui/tracker_badge.dart';
import '../auth/auth_cubit.dart';
import '../auth/auth_screens.dart';
import '../detail/detail_screen.dart';
import 'cubit/my_list_cubit.dart';
import 'series_screen.dart';
import 'cubit/tracker_list_cubit.dart';
import 'arrange_tabs_screen.dart';
import '../search/multi_pick.dart' show editPickedCategories;
import 'library_filter.dart';
import 'library_tabs.dart';
import 'library_updates_screen.dart';
import 'my_list_screen_tv.dart';
import 'search_screen.dart';

/// How much smaller a grouped-series card renders than a normal poster, so
/// the fanned side peeks have margin to show inside the cell instead of
/// overflowing it and getting clipped by the grid.
const double _stackedCoverScale = 0.85;

/// My List — one library the user browses by source (their own saved list plus
/// each connected tracker) via a segmented control, and by status via tabs.
/// Trackers are connected/managed from the header's accounts button.
class MyListScreen extends StatelessWidget {
  const MyListScreen({
    super.key,
    this.initialTracker,
    this.initialKind,
    this.initialStatus,
    this.activeDockTab,
  });

  /// The shell's selected tab, when this screen is one. Tabs stay alive while
  /// hidden, so select mode needs to know it should end when you leave.
  final ValueListenable<DockTab>? activeDockTab;

  /// Open straight onto one tracker's library instead of your own list, with
  /// the account switcher hidden.
  ///
  /// This is how the Home cards reach a tracker: reusing this screen rather
  /// than writing a thinner one keeps statuses, custom lists, sort and filter
  /// working, which a purpose-built list screen would have quietly lost.
  final Tracker? initialTracker;

  /// Which kind of list to open for [initialTracker]. The hub names the kind
  /// on the row itself ("AniList → Manga"), so the screen must honour that
  /// rather than following whatever mode the app happens to be in — otherwise
  /// tapping Manga while in anime mode would land on the anime list.
  final ContentMode? initialKind;

  /// Land on one status tab instead of All. A home row IS a status bucket, so
  /// its See All has to arrive on the tab it came from — landing on All would
  /// show a different list than the row the user tapped.
  final WatchStatus? initialStatus;

  @override
  Widget build(BuildContext context) {
    final pinned = initialTracker;
    return MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (_) => MyListCubit(
            sl<MyListStore>(),
            sl<ListStatusStore>(),
            sl<SeriesGroupStore>(),
          ),
        ),
        BlocProvider(
          create: (_) {
            // Pinned screens name their own kind: the hub opens a tracker
            // FOR a kind, which is not necessarily the app's current mode.
            final c = TrackerListCubit(pinnedKind: initialKind);
            if (pinned != null) c.selectTracker(pinned);
            return c;
          },
        ),
      ],
      child: _MyListView(
        pinnedTracker: pinned,
        pinnedKind: initialKind,
        initialStatus: initialStatus,
        activeDockTab: activeDockTab,
      ),
    );
  }
}

class _MyListView extends StatefulWidget {
  const _MyListView({
    this.pinnedTracker,
    this.pinnedKind,
    this.initialStatus,
    this.activeDockTab,
  });

  final ValueListenable<DockTab>? activeDockTab;

  /// Non-null when this screen was opened FOR one tracker — the switcher is
  /// hidden and there is nothing to switch to.
  final Tracker? pinnedTracker;

  /// The kind a pinned tracker screen was opened for. Null falls back to the
  /// app's current mode, which is what the old Home cards relied on.
  final ContentMode? pinnedKind;

  /// Status tab to open on, or null for All.
  final WatchStatus? initialStatus;

  @override
  State<_MyListView> createState() => _MyListViewState();
}

class _MyListViewState extends State<_MyListView> with WidgetsBindingObserver {
  late WatchStatus? _statusFilter = widget.initialStatus; // null = All
  // Until a tab is tapped, the first tab (Watching by default) is on screen.
  bool _pickedTab = false;
  final ValueNotifier<double> _scrollOffset = ValueNotifier<double>(0);

  /// Selected AniList custom list, or null. Separate from [_categoryFilter]:
  /// that one is ours and local, this one is AniList's own and lives on their
  /// servers. They can never both be active — categories only exist on My
  /// List, custom lists only on the AniList tab.
  String? _customListFilter;

  /// Selected user category, or null when a status tab is picked. The two are
  /// mutually exclusive: the tab row holds both, and only one tab is active.
  String? _categoryFilter;

  /// "Ohne Kategorie" is picked (manga only, see [usesOwnCategoriesOnly]).
  bool _uncategorizedFilter = false;

  /// Null when the store isn't registered. Widget tests build this screen with
  /// a minimal DI set, and a library view is not worth an exception over an
  /// optional feature — no store simply means no categories.
  CategoryStore? get _cats =>
      sl.isRegistered<CategoryStore>() ? sl<CategoryStore>() : null;

  LibraryCategoryCounts? _categoryCounts;

  void _onCategoriesChanged() {
    if (mounted) setState(() {});
  }

  /// Null until the user picks one — the default then depends on which list is
  /// showing (your own keeps insertion order, a tracker leads with score), and
  /// that can change under us when the source switcher moves.
  ListSort? _sort = ListSortPrefs.sortBy;

  /// Which kind the local list is showing. Replaces the old implicit filter on
  /// the app's ContentMode, so you can see your manga list without switching
  /// the whole app into manga mode. Tracker screens ignore it — a tracker
  /// answers for one kind already.
  ContentMode _kind = sl<ContentModeCubit>().state;
  bool _sortDesc = ListSortPrefs.descending;
  VoidCallback? _shuffleAction;

  /// Keys (plain `sourceId::id`) of own-list posters currently crumbling.
  /// The entry stays in the cubit state while it animates and is only
  /// removed from the store in [_commitExiting] — same shape as Nuvio's
  /// exiting-retention, so the ash plays in place instead of the grid
  /// snapping shut under the closing sheet.
  final _exiting = <String>{};
  final _pendingCommits = <String, Future<void> Function()>{};

  /// Keys committed but not yet confirmed gone by the cubit's reload. The
  /// grid hides these the instant the commit starts, so the slot glides shut
  /// the moment the ash ends — instead of flashing the poster (or a hole)
  /// until the reload lands, which on tracker tabs is a network round-trip
  /// away. Unhidden by the rule in [_grid] the moment the key is back with
  /// no commit in flight (re-added).
  final _gone = <String>{};

  /// Identity for the exiting set. Plain `sourceId::id` — the set only lives
  /// for the 1.5s of the animation inside one profile's grid, so it needs a
  /// stable string, not the store's profile-scoped key (which would also
  /// drag the service locator into every cell build).
  String _entryKey(MyListEntry e) => '${e.item.sourceId}::${e.item.id}';

  // ── Multi-select (own list only) ───────────────────────────────────────────
  // Sabo: long-press starts it (Mihon-style); so does "Auswählen" in the
  // header's ⋮ menu. The edit sheet is in the selection's own ⋮ menu.

  bool _selecting = false;

  /// What's ticked, by [_entryKey]. Holds the entries themselves so a delete
  /// still has them after the user flips to another tab.
  final _picked = <String, MyListEntry>{};

  /// Entries on the tab being shown right now — what "Select all" means.
  /// Rewritten on every build of the grid, like [_shuffleAction].
  List<MyListEntry> _selectable = const [];

  /// Opens the edit sheet of one title, for the selection's ⋮ menu.
  void Function(MyListEntry)? _editEntry;

  void _enterSelect() {
    setState(() => _selecting = true);
    // While selecting, Back belongs to this screen — keeps the shell from also
    // showing its "press back again to exit" toast.
    shellBackIntercepted.value = true;
  }

  void _exitSelect() {
    if (!_selecting && _picked.isEmpty) return;
    setState(() {
      _selecting = false;
      _picked.clear();
    });
    _releaseBack();
  }

  /// One frame late on purpose: the shell's own Back callback runs in the same
  /// event as ours and must still see the flag set.
  void _releaseBack() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_selecting) shellBackIntercepted.value = false;
    });
  }

  void _onDockTab() {
    if (widget.activeDockTab?.value != DockTab.myList) _exitSelect();
  }

  void _togglePick(MyListEntry e) {
    final k = _entryKey(e);
    if (!_selecting) _enterSelect();
    setState(() {
      if (_picked.remove(k) == null) _picked[k] = e;
    });
    // Unticking the last one ends the selection, like Mihon.
    if (_picked.isEmpty) _exitSelect();
  }

  /// Files every ticked title into categories at once.
  Future<void> _categorizePicked() async {
    // A stacked series card stands for all its titles.
    final items = <String, MediaItem>{
      for (final e in _picked.values)
        for (final i in e is SeriesCardEntry ? e.memberItems : [e.item])
          '${i.sourceId}::${i.id}': i,
    };
    final saved = await editPickedCategories(context, items.values.toList());
    if (!saved || !mounted) return;
    _exitSelect();
    showGlobalSnack(
      items.length == 1
          ? 'Kategorien für 1 Titel gespeichert'
          : 'Kategorien für ${items.length} Titel gespeichert',
    );
  }

  Future<void> _deletePicked() async {
    if (_picked.isEmpty) return;
    final entries = _picked.values.toList();
    // A stacked series card stands for all its titles; removing the card
    // removes them all, so the count says titles, not cards.
    final titles = <String, MediaItem>{
      for (final e in entries)
        for (final i in e is SeriesCardEntry ? e.memberItems : [e.item])
          '${i.sourceId}::${i.id}': i,
    };
    final n = titles.length;
    final ok = await AppDialog.confirm(
      context,
      title: n == 1 ? '1 Titel entfernen?' : '$n Titel entfernen?',
      message:
          'Wird aus deiner Liste und aus deinen verbundenen Trackern '
          '(z. B. AniList) entfernt.',
      confirmLabel: context.l10n.remove,
      destructive: true,
    );
    if (ok != true || !mounted) return;
    // Hide the cards now so the grid closes up while the stores and trackers
    // catch up. The placeholder commit keeps them hidden until it's cleared.
    final keys = entries.map(_entryKey).toList();
    setState(() {
      for (final k in keys) {
        _pendingCommits[k] = () async {};
        _gone.add(k);
      }
      _selecting = false;
      _picked.clear();
    });
    _releaseBack();
    try {
      for (final i in titles.values) {
        await removeFromLibrary(i);
      }
    } catch (e) {
      // The ones that didn't go come back on the next reload.
      for (final k in keys) {
        _gone.remove(k);
      }
      if (mounted) showGlobalSnack(context.l10n.removeFailed(e.toString()));
    } finally {
      for (final k in keys) {
        _pendingCommits.remove(k);
      }
      safeRebuild(this);
    }
  }

  /// Long-press → Remove now plays the Thanos dissolve on the poster, then
  /// commits the exact removal the sheet used to do immediately.
  Future<void> _animatedRemove(
    MyListEntry entry,
    Future<void> Function() commit,
  ) async {
    final key = _entryKey(entry);
    if (_exiting.contains(key)) {
      await commit();
      return;
    }
    _exiting.add(key);
    _pendingCommits[key] = commit;
    if (mounted) setState(() {});
  }

  Future<void> _commitExiting(String key) async {
    // Belt-and-braces against double commits (the store write also syncs to
    // the tracker over the network): without a pending commit this key
    // already went through.
    final commit = _pendingCommits[key];
    if (commit == null) return;
    _exiting.remove(key);
    // Hide the slot NOW — the neighbours glide shut while the store (and
    // the tracker's network refresh) catch up.
    _gone.add(key);
    safeRebuild(this);
    try {
      await commit();
    } catch (e) {
      // Remote (tracker) removes can fail offline — the entry never left the
      // store, so it slides back in and the user gets told instead of
      // watching it vanish and reappear.
      _gone.remove(key);
      _pendingCommits.remove(key);
      if (!mounted) return;
      safeRebuild(this);
      showGlobalSnack(context.l10n.removeFailed(e.toString()));
      return;
    }
    _pendingCommits.remove(key);
    // No rebuild needed: the entry is already hidden by _gone, and the
    // cubit's reload drops it for good (pruning _gone in _grid on the way).
  }

  ListSort _sortFor({required bool isMyList}) {
    final chosen = _sort;
    // A saved sort that this list can't do (score on your own list, which has
    // none) falls back rather than showing an empty-looking order.
    if (chosen != null && optionsFor(isMyList: isMyList).contains(chosen)) {
      return chosen;
    }
    return defaultSortFor(isMyList: isMyList);
  }

  // Sabo: every category of the own list keeps its own sort.
  String _sortScope(BuildContext context, String viewId) =>
      '${_selectedKind(context).name}:$viewId';

  ListSort _sortForView(
    BuildContext context,
    String viewId, {
    required bool isMyList,
  }) {
    if (!isMyList) return _sortFor(isMyList: false);
    final chosen =
        ListSortPrefs.forScope(_sortScope(context, viewId)).$1 ?? _sort;
    if (chosen != null && optionsFor(isMyList: true).contains(chosen)) {
      return chosen;
    }
    return defaultSortFor(isMyList: true);
  }

  bool _descForView(
    BuildContext context,
    String viewId, {
    required bool isMyList,
  }) {
    if (!isMyList) return _sortDesc;
    return ListSortPrefs.forScope(_sortScope(context, viewId)).$2 ?? _sortDesc;
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _openItem(
    BuildContext context,
    MediaItem item, {
    PreferredProvider? prefer,
  }) async {
    final cubit = context.read<MyListCubit>();
    await Navigator.push(context, DetailScreen.route(item, prefer: prefer));
    cubit.reload();
  }

  /// The catalogue behind a tracker, when it has one. A tracker that is only a
  /// tracker — no catalogue of its own — returns null and the app-wide choice
  /// stands.
  PreferredProvider? _providerOf(Tracker? t) => switch (t?.displayName) {
    'AniList' => PreferredProvider.anilist,
    'MyAnimeList' => PreferredProvider.mal,
    'Simkl' => PreferredProvider.simkl,
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    LibraryLayoutPrefs.changes.addListener(_onLayoutChanged);
    CoverPrefetch.startOnce();
    widget.activeDockTab?.addListener(_onDockTab);
    final cats = _cats;
    if (cats != null && !sl<AppMode>().isTv) {
      _categoryCounts = LibraryCategoryCounts(cats);
      cats.revision.addListener(_onCategoriesChanged);
    }
    // Cross-device My List freshness is handled by the app-wide foreground
    // poll in main.dart (stale-gated). A 15s force-pull here doubled PostgREST
    // traffic whenever this screen stayed mounted (including the TV branch).
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    LibraryLayoutPrefs.changes.removeListener(_onLayoutChanged);
    widget.activeDockTab?.removeListener(_onDockTab);
    if (_selecting) shellBackIntercepted.value = false;
    _categoryCounts?.store.revision.removeListener(_onCategoriesChanged);
    // Screen popped mid-dissolve: the delete was already confirmed, so commit
    // instead of resurrecting the item on the way back in.
    for (final commit in _pendingCommits.values) {
      unawaited(commit());
    }
    _pendingCommits.clear();
    _exiting.clear();
    _searchController.dispose();
    _scrollOffset.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshLibrary();
  }

  void _refreshLibrary() {
    if (!mounted) return;
    if (sl.isRegistered<MyListStore>()) {
      unawaited(sl<MyListStore>().pullFromCloud());
    }
    unawaited(context.read<TrackerListCubit>().refresh());
  }

  @override
  Widget build(BuildContext context) {
    if (sl<AppMode>().isTv) {
      return MyListScreenTv(initialStatus: widget.initialStatus);
    }
    // Re-open on the last-picked tracker (preference, unless the viewer
    // picks explicitly this session or the screen was opened for one
    // tracker already). Post-frame: selecting emits, which is not allowed
    // mid-build.
    if (widget.pinnedTracker == null &&
        !_userPickedTracker &&
        !_restoreScheduled) {
      _restoreScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (!context.read<TrackerListCubit>().state.isMyList) return;
        _applyRememberedList(context, _kind);
      });
    }
    return PopScope(
      // Back leaves select mode first, instead of leaving the screen.
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !shellTookBack) _exitSelect();
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        // bottom: false — the shell's floating dock overlays the content
        // (extendBody); a full SafeArea would clip the grid at the dock's top
        // edge, leaving a dead band on both sides of the capsule.
        body: SafeArea(
          bottom: false,
          child: BlocBuilder<TrackerListCubit, TrackerListState>(
            builder: (context, tlState) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _selecting && tlState.isMyList
                      ? _selectionBar(context)
                      : _header(context),
                  if (_searching) _searchField(context),
                  if (widget.pinnedTracker == null) _kindTabs(context),
                  Expanded(
                    child: NotificationListener<ScrollNotification>(
                      onNotification: (notification) {
                        if (notification.metrics.axis == Axis.vertical) {
                          final next = notification.metrics.pixels.clamp(
                            0.0,
                            120.0,
                          );
                          if (next != _scrollOffset.value) {
                            _scrollOffset.value = next;
                          }
                        }
                        return false;
                      },
                      child: Stack(
                        children: [
                          tlState.isMyList
                              ? _myListBody(context)
                              : _trackerBody(context, tlState),
                          // 2.3.7 had no fade under the header; only the glass look does.
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: ValueListenableBuilder<int>(
                              valueListenable: GlassPrefs.revision,
                              builder: (context, _, _) => !GlassPrefs.glass
                                  ? const SizedBox.shrink()
                                  : ValueListenableBuilder<double>(
                                      valueListenable: _scrollOffset,
                                      builder: (context, offset, _) {
                                        final progress = (offset / 48.0).clamp(
                                          0.0,
                                          1.0,
                                        );
                                        return FloatingGlassTopScrim(
                                          scrollProgress: progress,
                                          height: 18,
                                          featherOnly: true,
                                          color: AppColors.bg,
                                        );
                                      },
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  double _cellW(BuildContext context) => posterGridCellWidth(context);

  /// Filters the list you are looking at by title — My List and every tracker
  /// list, in every kind. View state: it belongs to the screen, and a query
  /// should not survive leaving it.
  bool _searching = false;
  // Restore-once guards for the saved tracker switch: the preference wins
  // until the viewer picks explicitly this session.
  bool _restoreScheduled = false;
  bool _userPickedTracker = false;
  String _query = '';
  final _searchController = TextEditingController();

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _query = '';
        _searchController.clear();
      }
    });
  }

  /// The search field, shown under the header while searching.
  Widget _searchField(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    child: Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(21),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 18, color: AppColors.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _searchController,
              autofocus: true,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
              cursorColor: AppColors.accent,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: context.l10n.search2,
                hintStyle: AppText.body,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          if (_query.isNotEmpty)
            GestureDetector(
              onTap: () => setState(() {
                _query = '';
                _searchController.clear();
              }),
              child: Icon(
                Icons.clear_rounded,
                size: 18,
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
    ),
  );

  // ── Header: frosted capsule (no avatar) + search/filter + accounts ─────────

  Widget _header(BuildContext context) {
    final hub = sl<TrackerHub>();
    return AnimatedBuilder(
      // Rebuild when a tracker connects/disconnects.
      animation: Listenable.merge(hub.trackers),
      builder: (context, _) {
        final l10n = context.l10n;
        // Pinned screens name their tracker; the open screen follows the
        // switcher instead (cubit tracker or the own list).
        final pinned = widget.pinnedTracker;
        final active = pinned ?? context.read<TrackerListCubit>().state.tracker;
        // Opened for one tracker: name it. Saying "Library / My List + 3
        // trackers" on a screen showing only AniList was just wrong.
        // Whose list this is: the account name earns its place here, where the
        // avatar did not — it says the same thing in less space and reads.
        final who = active?.viewerName;
        final title = active == null
            ? 'Zangetsu List'
            : (who == null || who.isEmpty
                  ? active.displayName
                  : '${active.displayName} · $who');
        // Names the kind on screen rather than "titles": a tracker screen is
        // opened FOR one, so being vague about it helps nobody.
        final subtitle = active == null
            ? l10n.yourSavedTitles
            : switch (_selectedKind(context)) {
                ContentMode.manga => l10n.yourSavedMangaList,
                ContentMode.novel => l10n.yourSavedNovelList,
                ContentMode.anime => l10n.yourSavedAnimeList,
              };
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: ValueListenableBuilder<int>(
            valueListenable: GlassPrefs.revision,
            builder: (context, _, _) => ValueListenableBuilder<double>(
              valueListenable: _scrollOffset,
              builder: (context, offset, _) {
                final progress = (offset / 48.0).clamp(0.0, 1.0);
                final headerRow = Row(
                  children: [
                    // The account this list belongs to, round and leading —
                    // a tracker's own avatar, or yours on My List.
                    _headerAvatar(context, active),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            // 19 overflowed the moment a handle was added
                            // next to the tracker's name.
                            style: AppText.title.copyWith(fontSize: 15.5),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            subtitle,
                            style: AppText.caption.copyWith(
                              color: AppColors.textTertiary,
                              fontSize: 11,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Neuigkeiten: new chapters / episodes found by updates.
                    if (widget.pinnedTracker == null) ...[
                      _updatesButton(context),
                      const SizedBox(width: 8),
                    ],
                    _pillIcon(
                      _searching ? Icons.close_rounded : Icons.search_rounded,
                      l10n.search2,
                      _toggleSearch,
                      active: _query.isNotEmpty,
                    ),
                    const SizedBox(width: 8),
                    _libraryOptionsButton(context),
                    if (widget.pinnedTracker == null &&
                        hub.connected.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      _pillIcon(
                        Icons.swap_horiz_rounded,
                        'Switch tracker',
                        () => _openTrackerSwitch(context),
                        active: active != null,
                      ),
                    ],
                    const SizedBox(width: 8),
                  ],
                );
                // Glass off: the 2.3.7 card (tinted fill, hairline, soft shadows).
                if (!GlassPrefs.glass) {
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(26),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.28),
                          blurRadius: 24,
                          offset: const Offset(0, 4),
                        ),
                        BoxShadow(
                          color: AppColors.accent.withValues(alpha: 0.10),
                          blurRadius: 40,
                          spreadRadius: -8,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.surface.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(26),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.09),
                          width: 0.5,
                        ),
                      ),
                      padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
                      child: headerRow,
                    ),
                  );
                }
                return FloatingGlassMotion(
                  scrollProgress: progress,
                  child: FloatingGlassPill(
                    height: null,
                    borderRadius: 26,
                    padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
                    scrollProgress: progress,
                    child: headerRow,
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// Switch lists without changing their contents.
  /// The pick applies immediately and is remembered for the next visit.
  Future<void> _openTrackerSwitch(BuildContext context) async {
    final connected = sl<TrackerHub>().connected.toList();
    if (connected.isEmpty || !context.mounted) return;
    final cubit = context.read<TrackerListCubit>();
    await showTrackerSwitchPopup(
      context,
      current: cubit.state.tracker,
      ownAvatarUrl: sl.isRegistered<AuthCubit>()
          ? sl<AuthCubit>().state.avatarUrl
          : null,
      ownName: sl.isRegistered<AuthCubit>()
          ? sl<AuthCubit>().state.displayName
          : null,
      trackers: connected,
      onPick: (tracker) {
        if (!context.mounted) return;
        _userPickedTracker = true;
        _exitSelect();
        if (tracker == null) {
          cubit.selectMyList();
        } else {
          cubit.selectTracker(
            tracker,
            kind: libraryKindForTracker(tracker, _kind),
          );
        }
        // Remembered per side: video (anime/movies/series) vs reading
        // (manga/novels).
        unawaited(
          TrackerSwitchPrefs.saveLastTracker(
            tracker?.displayName,
            reading: _selectedKind(context).isReading,
          ),
        );
      },
    );
  }

  Widget _libraryOptionsButton(BuildContext context) {
    final isMyList = context.read<TrackerListCubit>().state.isMyList;
    final active = _sortForView(context, _shownTab, isMyList: isMyList);
    final activeDesc = _descForView(context, _shownTab, isMyList: isMyList);

    return MenuAnchor(
      animated: true,
      alignmentOffset: const Offset(0, 6),
      style: MenuStyle(
        alignment: AlignmentDirectional.topEnd,
        backgroundColor: WidgetStatePropertyAll(AppColors.surface2),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(
          Colors.black.withValues(alpha: 0.4),
        ),
        elevation: const WidgetStatePropertyAll(4),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(vertical: 8),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(220, 0)),
        side: const WidgetStatePropertyAll(
          BorderSide(color: AppColors.hairline),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
      menuChildren: [
        Builder(
          builder: (menuContext) {
            final shuffleAction = _shuffleAction;
            return MenuItemButton(
              onPressed: shuffleAction,
              style: _libraryMenuItemStyle(enabled: shuffleAction != null),
              leadingIcon: Icon(
                Icons.shuffle_rounded,
                size: 18,
                color: shuffleAction == null
                    ? AppColors.textTertiary
                    : AppColors.textSecondary,
              ),
              child: Text(menuContext.l10n.shuffle),
            );
          },
        ),
        // Own list: manual library update (new chapters / episodes).
        if (isMyList)
          MenuItemButton(
            onPressed: () => unawaited(_updateLibraryNow(context)),
            style: _libraryMenuItemStyle(),
            leadingIcon: Icon(
              Icons.refresh_rounded,
              size: 18,
              color: AppColors.textSecondary,
            ),
            child: const Text('Bibliothek aktualisieren'),
          ),
        MenuItemButton(
          onPressed: () => unawaited(
            LibraryLayoutPrefs.setHideAll(!LibraryLayoutPrefs.hideAll),
          ),
          style: _libraryMenuItemStyle(),
          leadingIcon: Icon(
            LibraryLayoutPrefs.hideAll
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded,
            size: 18,
            color: AppColors.textSecondary,
          ),
          child: Text(
            LibraryLayoutPrefs.hideAll
                ? '„Alle“ wieder anzeigen'
                : '„Alle“ ausblenden',
          ),
        ),
        if (isMyList && _shownTab.startsWith('cat:'))
          MenuItemButton(
            onPressed: () {
              final id = _shownTab.substring(4);
              final c = sl<CategoryStore>()
                  .all()
                  .where((c) => c.id == id)
                  .firstOrNull;
              if (c != null) unawaited(_pickCategoryReadMode(c));
            },
            style: _libraryMenuItemStyle(),
            leadingIcon: const Icon(
              Icons.chrome_reader_mode_outlined,
              size: 18,
              color: AppColors.textSecondary,
            ),
            child: const Text('Leserichtung dieser Kategorie'),
          ),
        // Tracker lists only: the own list carries no watched counts,
        // so there is nothing to count down and the toggle hides itself.
        if (!isMyList)
          Builder(
            builder: (menuContext) {
              final showBehind = sl<PlaybackPrefs>().posterBehindBadge;
              return MenuItemButton(
                onPressed: () => unawaited(
                  sl<PlaybackPrefs>().setPosterBehindBadge(!showBehind),
                ),
                leadingIcon: showBehind
                    ? Icon(
                        Icons.check_rounded,
                        color: AppColors.accent,
                        size: 18,
                      )
                    : const SizedBox(width: 18),
                child: Text(menuContext.l10n.newEpisodeBadges),
              );
            },
          ),
        if (isMyList)
          MenuItemButton(
            onPressed: () => unawaited(_arrangeTabs(context)),
            style: _libraryMenuItemStyle(),
            leadingIcon: const Icon(Icons.swap_horiz_rounded, size: 18),
            child: const Text('Ordnen'),
          ),
        // Own list only: a tracker's list is edited on the tracker.
        if (isMyList)
          // Read when the menu opens, not when the header builds: the grid
          // fills _selectable after the header, like _shuffleAction above.
          Builder(
            builder: (_) {
              final canSelect = _selectable.isNotEmpty;
              return MenuItemButton(
                onPressed: canSelect ? _enterSelect : null,
                style: _libraryMenuItemStyle(enabled: canSelect),
                leadingIcon: Icon(
                  Icons.checklist_rounded,
                  size: 18,
                  color: canSelect ? null : AppColors.textTertiary,
                ),
                child: const Text('Auswählen'),
              );
            },
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Divider(color: AppColors.hairline, height: 1),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 4),
          child: Text(
            context.l10n.sortBy,
            style: AppText.caption.copyWith(
              color: AppColors.textTertiary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        for (final option in optionsFor(isMyList: isMyList))
          MenuItemButton(
            onPressed: () => _onLibraryMenuSelected(context, option),
            style: _libraryMenuItemStyle(selected: option == active),
            leadingIcon: option == active
                ? Icon(Icons.check_rounded, color: AppColors.accent, size: 18)
                : const SizedBox(width: 18),
            trailingIcon: option == active
                ? Icon(
                    activeDesc
                        ? Icons.arrow_downward_rounded
                        : Icons.arrow_upward_rounded,
                    color: AppColors.accent,
                    size: 18,
                  )
                : null,
            child: Text(listSortLabel(option)),
          ),
      ],
      builder: (context, controller, _) => IconButton(
        tooltip: context.l10n.more,
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: controller.isOpen
              ? AppColors.accentSoft
              : AppColors.surface2,
          foregroundColor: AppColors.accent,
          shape: const CircleBorder(),
        ),
        onPressed: controller.isOpen ? controller.close : controller.open,
        icon: const Icon(Icons.more_vert_rounded, size: 18),
      ),
    );
  }

  Future<void> _arrangeTabs(BuildContext context) async {
    final mode = _selectedKind(context);
    final entries = context.read<MyListCubit>().state;
    final counts =
        _categoryCounts?.forEntries(entries, mode) ?? const <String, int>{};
    final categories = (_cats?.all() ?? const <ListCategory>[])
        .where(_categoryFitsKind(counts))
        .toList();
    final profileId = _cats?.profileId ?? kDefaultProfileId;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArrangeTabsScreen(
          reading: mode.isReading,
          categories: categories,
          profileId: profileId,
          hideStatuses: _cats != null && usesOwnCategoriesOnly(mode),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  ButtonStyle _libraryMenuItemStyle({
    bool selected = false,
    bool enabled = true,
  }) => ButtonStyle(
    foregroundColor: WidgetStatePropertyAll(
      !enabled
          ? AppColors.textTertiary
          : selected
          ? AppColors.accent
          : AppColors.textPrimary,
    ),
    textStyle: WidgetStatePropertyAll(
      AppText.body.copyWith(fontWeight: selected ? FontWeight.w700 : null),
    ),
  );

  void _onLibraryMenuSelected(BuildContext context, ListSort action) {
    final isMyList = context.read<TrackerListCubit>().state.isMyList;
    if (isMyList) {
      // Own list: saved for the category on screen only.
      final viewId = _shownTab;
      final active = _sortForView(context, viewId, isMyList: true);
      final desc = _descForView(context, viewId, isMyList: true);
      final newDesc = action == active ? !desc : action != ListSort.title;
      unawaited(
        ListSortPrefs.saveScope(
          _sortScope(context, viewId),
          action,
          newDesc,
        ).then((_) {
          if (mounted) setState(() {});
        }),
      );
      return;
    }
    final active = _sortFor(isMyList: isMyList);
    setState(() {
      // Same option again flips direction; a new one starts in the familiar
      // direction (newest/highest first, or A-Z).
      if (action == active) {
        _sortDesc = !_sortDesc;
      } else {
        _sort = action;
        _sortDesc = action != ListSort.title;
      }
    });
    ListSortPrefs.save(_sortFor(isMyList: isMyList), _sortDesc);
  }

  /// Create a list on the user's AniList account from the tab row, then
  /// refresh so the new tab appears.
  Future<void> _createAniListList(
    BuildContext context,
    AniListService service,
  ) async {
    final mode = _selectedKind(context);
    final made = await promptCreateAniListList(
      context,
      service,
      mode.isReading ? MediaKind.manga : MediaKind.anime,
    );
    if (made == null || !mounted) return;
    // The names are cached per tracker; creating one is the only thing that
    // changes them, so drop it before re-reading.
    final cubit = this.context.read<TrackerListCubit>();
    cubit.invalidateCustomListNames();
    await cubit.refresh();
  }

  /// Name a new category. Duplicate names are refused by the store (two tabs
  /// reading the same would be indistinguishable), so say so rather than
  /// failing silently.
  Future<void> _createCategory(BuildContext context) async {
    final l10n = context.l10n;
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(context.l10n.newCategory, style: AppText.title),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: AppText.body.copyWith(color: AppColors.textPrimary),
          decoration: InputDecoration(hintText: context.l10n.personaGym),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            style: FilledButton.styleFrom(backgroundColor: AppColors.accent),
            child: Text(context.l10n.create),
          ),
        ],
      ),
    );
    if (name == null || !mounted) return;
    // Stamped with the mode it was made in, so it stops appearing as an empty
    // tab under the other two.
    final made = await sl<CategoryStore>().create(name, kind: _kind.name);
    if (!mounted) return;
    if (made == null) {
      showGlobalSnack(
        name.trim().isEmpty ? l10n.giveItAName : l10n.youAlreadyHaveThatOne,
      );
      return;
    }
    setState(() => _categoryFilter = made.id); // land on the new tab
  }

  /// Rename or delete a category (long-press its tab). Deleting keeps every
  /// title — it only drops the label.
  static String _readModeLabel(String? mode) => switch (mode) {
    'ltr' => 'Links nach rechts',
    'rtl' => 'Rechts nach links (Manga)',
    'vertical' => 'Von oben nach unten (Webtoon)',
    _ => 'Standard (aus den Einstellungen)',
  };

  /// Reading direction for every title in category [c] (a title's own
  /// setting in the reader still wins).
  Future<void> _pickCategoryReadMode(ListCategory c) async {
    final store = sl<ReaderOverrideStore>();
    final current = store.categoryMode(c.id);
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text('Leserichtung: ${c.name}', style: AppText.title),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Gilt für alle Mangas in dieser Kategorie. Was du im Reader '
                'für einen einzelnen Manga einstellst, hat Vorrang.',
                style: AppText.caption,
              ),
            ),
            for (final m in const ['', 'ltr', 'rtl', 'vertical'])
              ListTile(
                title: Text(_readModeLabel(m.isEmpty ? null : m)),
                trailing: (m.isEmpty ? current == null : current == m)
                    ? Icon(Icons.check, color: AppColors.accent)
                    : null,
                onTap: () => Navigator.pop(ctx, m),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null) return;
    await store.setCategoryMode(c.id, picked.isEmpty ? null : picked);
    showGlobalSnack(
      'Leserichtung für „${c.name}“: ${_readModeLabel(picked.isEmpty ? null : picked)}',
    );
  }

  Future<void> _manageCategory(BuildContext context, ListCategory c) async {
    final l10n = context.l10n;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(c.name, style: AppText.title),
              ),
            ),
            ListTile(
              leading: const Icon(
                Icons.edit_outlined,
                color: AppColors.textSecondary,
              ),
              title: Text(context.l10n.rename),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(
                Icons.chrome_reader_mode_outlined,
                color: AppColors.textSecondary,
              ),
              title: const Text('Leserichtung'),
              subtitle: Text(
                _readModeLabel(sl<ReaderOverrideStore>().categoryMode(c.id)),
                style: AppText.caption,
              ),
              onTap: () => Navigator.pop(ctx, 'readmode'),
            ),
            ListTile(
              leading: Icon(
                Icons.delete_outline_rounded,
                color: AppColors.accent,
              ),
              title: Text(
                context.l10n.deleteCategory,
                style: TextStyle(color: AppColors.accent),
              ),
              subtitle: Text(context.l10n.yourTitlesStayOnlyTheLabelGoes),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;

    if (action == 'readmode') {
      await _pickCategoryReadMode(c);
      return;
    }

    if (action == 'delete') {
      await sl<CategoryStore>().delete(c.id);
      if (!mounted) return;
      setState(() {
        // Don't leave the tab row pointing at a category that's gone.
        if (_categoryFilter == c.id) _categoryFilter = null;
      });
      return;
    }

    final controller = TextEditingController(text: c.name);
    final name = await showDialog<String>(
      context: this.context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(context.l10n.renameCategory, style: AppText.title),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: AppText.body.copyWith(color: AppColors.textPrimary),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            style: FilledButton.styleFrom(backgroundColor: AppColors.accent),
            child: Text(context.l10n.rename),
          ),
        ],
      ),
    );
    if (name == null || !mounted) return;
    final ok = await sl<CategoryStore>().rename(c.id, name);
    if (!mounted) return;
    if (!ok) {
      showGlobalSnack(l10n.thatNameIsTaken);
      return;
    }
    setState(() {});
  }

  /// Header button for the Neuigkeiten screen, with the number of updates
  /// that arrived since it was last opened.
  Widget _updatesButton(BuildContext context) {
    return ListenableBuilder(
      listenable: LibraryUpdates.instance,
      builder: (context, _) {
        final unseen = LibraryUpdates.instance.unseenCount;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            _pillIcon(
              Icons.new_releases_outlined,
              'Neuigkeiten',
              () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => LibraryUpdatesScreen(
                    startOnReading: _kind.isReading,
                    onUpdateAll: () => _updateLibraryNow(context),
                  ),
                ),
              ),
              active: unseen > 0,
            ),
            if (unseen > 0)
              Positioned(
                right: -4,
                top: -4,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  constraints: const BoxConstraints(minWidth: 18),
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: AppColors.bg, width: 1.5),
                  ),
                  child: Text(
                    unseen > 99 ? '99+' : '$unseen',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _pillIcon(
    IconData icon,
    String tooltip,
    VoidCallback onTap, {
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: active ? AppColors.accentSoft : AppColors.surface2,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 18, color: AppColors.accent),
        ),
      ),
    );
  }

  // ── Accounts button (connected avatars + ＋, else "Connect") ───────────────

  /// The header's round avatar: the tracker's own picture on a pinned screen,
  /// and yours on My List. 30px — big enough to read as a face, small enough
  /// that the capsule stays one line.
  Widget _headerAvatar(BuildContext context, Tracker? pinned) {
    final url = pinned != null
        ? pinned.viewerAvatar
        : (sl.isRegistered<AuthCubit>()
              ? sl<AuthCubit>().state.avatarUrl
              : null);
    final letter = pinned?.displayName.isNotEmpty == true
        ? pinned!.displayName[0]
        : 'Z';
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.surface2,
        border: Border.all(
          color: AppColors.accent.withValues(alpha: 0.35),
          width: 1.5,
        ),
      ),
      child: ClipOval(
        child: (url != null && url.isNotEmpty)
            ? CachedNetworkImage(
                imageUrl: url,
                width: 30,
                height: 30,
                fit: BoxFit.cover,
                // 30px avatar: decode small.
                memCacheWidth: 90,
                errorWidget: (_, _, _) => _miniLetter(letter),
              )
            : _miniLetter(letter),
      ),
    );
  }

  Widget _miniLetter(String letter) => Container(
    width: 20,
    height: 20,
    color: AppColors.accent,
    alignment: Alignment.center,
    child: Text(
      letter,
      style: const TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w800,
        fontSize: 10,
      ),
    ),
  );

  /// Switches to the list remembered for [kind]'s side (video or reading):
  /// a connected tracker by name, otherwise the app's own list. Does nothing
  /// on a screen opened for one specific tracker.
  void _applyRememberedList(BuildContext context, ContentMode kind) {
    if (widget.pinnedTracker != null) return;
    final cubit = context.read<TrackerListCubit>();
    final saved = TrackerSwitchPrefs.lastTracker(reading: kind.isReading);
    Tracker? match;
    if (saved != null) {
      for (final t in sl<TrackerHub>().connected) {
        if (t.displayName == saved) {
          match = t;
          break;
        }
      }
    }
    if (match == null) {
      cubit.selectMyList();
    } else if (cubit.state.tracker != match) {
      cubit.selectTracker(match, kind: libraryKindForTracker(match, kind));
    }
  }

  ContentMode _selectedKind(BuildContext context) => libraryKindForTracker(
    context.read<TrackerListCubit>().state.tracker,
    widget.pinnedTracker == null
        ? _kind
        : (widget.pinnedKind ?? sl<ContentModeCubit>().state),
  );

  Widget _kindTabs(BuildContext context) {
    final kinds = libraryKindsForTracker(
      context.read<TrackerListCubit>().state.tracker,
    );
    final selected = _selectedKind(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
      child: LayoutBuilder(
        builder: (context, c) {
          final segW = (c.maxWidth - 8) / kinds.length;
          return Container(
            height: 46,
            padding: const EdgeInsets.all(4),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(23),
            ),
            child: Stack(
              children: [
                AnimatedAlign(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment(
                    kinds.length == 1
                        ? 0
                        : -1 +
                              2 *
                                  (kinds.indexOf(selected) /
                                      (kinds.length - 1)),
                    0,
                  ),
                  child: Container(
                    width: segW,
                    decoration: BoxDecoration(
                      color: AppColors.accent,
                      borderRadius: BorderRadius.circular(19),
                    ),
                  ),
                ),
                Row(
                  children: [
                    for (final k in kinds)
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setState(() {
                            if (selected.isReading != k.isReading) {
                              _customListFilter = null;
                            }
                            _kind = k;
                            _dropCategoryForeignTo(k);
                            context.read<TrackerListCubit>().selectKind(k);
                            // Video and reading each keep their own list
                            // (e.g. anime → AniList, manga → own list).
                            if (selected.isReading != k.isReading) {
                              _applyRememberedList(context, k);
                            }
                          }),
                          child: Center(
                            child: Text(
                              contentModeLabel(context.l10n, k),
                              style: AppText.body.copyWith(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: selected == k
                                    ? Colors.white
                                    : AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ── Filter sheet (type) ────────────────────────────────────────────────────

  // ── My List body ───────────────────────────────────────────────────────────

  Widget _myListBody(BuildContext context) {
    return BlocBuilder<MyListCubit, List<MyListEntry>>(
      builder: (context, entries) {
        if (entries.isEmpty) {
          _shuffleAction = null;
          _selectable = const [];
          final empty = _empty(context);
          return RefreshIndicator(
            color: AppColors.accent,
            backgroundColor: AppColors.surface,
            // The grid sits inside the tab pages, one scroll level down —
            // the default (depth 0 only) never saw the pull.
            notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
            onRefresh: () => _pullToRefreshMyList(context),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(
                  height: MediaQuery.of(context).size.height * 0.6,
                  child: empty,
                ),
              ],
            ),
          );
        }
        final grid = _grid(
          context,
          entries,
          onTap: (item) => _openItem(context, item),
          onMore: (entry) => showListStatusSheet(
            context,
            item: entry.item,
            onRemove: (item, commit) => _animatedRemove(entry, commit),
          ),
        );
        return Stack(
          children: [
            RefreshIndicator(
              color: AppColors.accent,
              backgroundColor: AppColors.surface,
              // The grid sits inside the tab pages, one scroll level down —
              // the default (depth 0 only) never saw the pull.
              notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
              onRefresh: () => _pullToRefreshMyList(context),
              child: grid,
            ),
            // Library update progress (pull-to-refresh / menu button).
            Positioned(
              top: 0,
              left: 16,
              right: 16,
              child: ValueListenableBuilder<double?>(
                valueListenable: UnreadCounts.instance.updateProgress,
                builder: (context, progress, _) => progress == null
                    ? const SizedBox.shrink()
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: progress == 0 ? null : progress,
                          minHeight: 3,
                          color: AppColors.accent,
                          backgroundColor: AppColors.surface2,
                        ),
                      ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Pull-to-refresh on the own list: sync the saved list, then start a
  /// library update (new chapters / episodes) in the background. The spinner
  /// closes right away; the bar on top of the grid shows the update.
  Future<void> _pullToRefreshMyList(BuildContext context) async {
    try {
      await sl<MyListStore>().pullFromCloud();
    } catch (_) {}
    if (!context.mounted) return;
    // Sabo: pulling inside a category checks only that category; on the
    // tile overview / "Alle" it checks everything.
    final tiles =
        LibraryLayoutPrefs.layout == LibraryLayout.tiles &&
        _query.trim().isEmpty;
    final view = _shownView;
    final onlyThis = view != null && view.id != 'all' && (!tiles || _tileOpen);
    unawaited(
      _updateLibraryNow(
        context,
        only: onlyThis ? view.test : null,
        label: onlyThis ? view.label : null,
      ),
    );
  }

  /// Mihon-style "Update library" for the kind on screen (manga, anime, …):
  /// re-reads every title's chapter / episode list and reports what's new.
  Future<void> _updateLibraryNow(
    BuildContext context, {
    bool Function(MyListEntry)? only,
    String? label,
  }) async {
    final counts = UnreadCounts.instance;
    if (counts.isUpdating) {
      showGlobalSnack('Bibliothek wird schon aktualisiert …');
      return;
    }
    final kind = _kind;
    final items = <MediaItem>[];
    for (final e in context.read<MyListCubit>().state) {
      if (!kind.matchesProvider(e.item.type)) continue;
      if (only != null && !only(e)) continue;
      if (e is SeriesCardEntry) {
        items.addAll(e.memberItems);
      } else {
        items.add(e.item);
      }
    }
    final reading = kind.isReading;
    final what = label == null ? 'Bibliothek' : '„$label“';
    showGlobalSnack('$what wird aktualisiert (${items.length} Titel) …');
    final result = await counts.updateNow(items);
    if (result == null) return;
    reportLibraryUpdate(result, what: what, reading: reading);
  }

  // ── Tracker body (refresh + load/empty/error) ─────────────────────────────

  Widget _trackerBody(BuildContext context, TrackerListState tlState) {
    final Widget content;
    switch (tlState.status) {
      case TrackerListStatus.loading:
        _shuffleAction = null;
        content = Center(
          child: CircularProgressIndicator(color: AppColors.accent),
        );
      case TrackerListStatus.error:
        _shuffleAction = null;
        content = EmptyState(
          icon: Icons.cloud_off_rounded,
          message: context.l10n.couldnTLoadPullToRefresh,
        );
      case TrackerListStatus.idle:
      case TrackerListStatus.ready:
        if (tlState.entries.isEmpty) _shuffleAction = null;
        content = tlState.entries.isEmpty
            ? EmptyState(
                icon: Icons.bookmark_outline,
                message: context.l10n.noTitlesInThisList,
              )
            : _grid(
                context,
                tlState.entries,
                onTap: (item) => _openTrackerItem(context, item),
                onMore: (entry) => showTrackerEntrySheet(
                  context,
                  tracker: tlState.tracker!,
                  item: entry.item,
                  status: entry.status,
                  progress: entry.progress,
                  score: entry.score,
                  tmdbIsTv: entry.tmdbIsTv,
                  customLists: entry.customLists,
                  isPrivate: entry.isPrivate,
                  onRemove: (item, commit) => _animatedRemove(entry, commit),
                  onFind: () => _openTrackerItem(context, entry.item),
                  onChanged: () => context.read<TrackerListCubit>().refresh(),
                ),
              );
    }

    return RefreshIndicator(
      color: AppColors.accent,
      backgroundColor: AppColors.surface,
      // The grid sits inside the tab pages, one scroll level down —
      // the default (depth 0 only) never saw the pull.
      notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
      onRefresh: () => context.read<TrackerListCubit>().refresh(),
      child:
          tlState.status == TrackerListStatus.ready &&
              tlState.entries.isNotEmpty
          ? content
          : ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(
                  height: MediaQuery.of(context).size.height * 0.6,
                  child: content,
                ),
              ],
            ),
    );
  }

  // ── Shared grid: status tabs (with counts) + poster grid ──────────────────

  Widget _grid(
    BuildContext context,
    List<MyListEntry> entries, {
    required void Function(MediaItem) onTap,
    void Function(MyListEntry)? onMore,
  }) {
    final cellW = _cellW(context);
    // Optimistic hiding (see _gone): a committed key stays hidden until the
    // reload confirms it; a key back in the list with no commit in flight was
    // re-added — show it again at once. Mutating the set here triggers no
    // rebuild; it only narrows the hidden set toward correctness for this
    // frame, and the next build recomputes from scratch.
    //
    // Fast path: with nothing hidden the cubit's own list passes straight
    // through, so identity-based caches below (category counts) keep hitting
    // instead of recomputing on every rebuild.
    var live = entries;
    if (_gone.isNotEmpty) {
      _gone.removeWhere(
        (k) => libraryKeyVisible(
          commitInFlight: _pendingCommits.containsKey(k),
          presentInStore: entries.any((e) => _entryKey(e) == k),
        ),
      );
      if (_gone.isNotEmpty) {
        live = entries.where((e) => !_gone.contains(_entryKey(e))).toList();
      }
    }
    // Fixed tab order (All is prepended in _statusTabs): Watching first, then
    // Plan to Watch, Completed, Paused, Dropped — regardless of enum order.
    const tabOrder = [
      WatchStatus.watching,
      WatchStatus.planning,
      WatchStatus.completed,
      WatchStatus.paused,
      WatchStatus.dropped,
    ];
    // Reading modes (manga/novel) see only their own items; anime mode's
    // matchesProvider covers BOTH anime + movie types, so this is a no-op
    // there — today's anime My List is unaffected.
    //
    // Narrow by mode FIRST: the status tabs' counts and which tabs even appear
    // are both derived from this, so counting raw `entries` showed anime totals
    // (and anime-only status tabs) while in manga/novel mode.
    // The kind tab decides, not the app's current mode — the point of the
    // tabs is seeing all three without leaving the mode you're browsing in.
    // A tracker screen has no tabs and keeps following the app mode.
    final mode = _selectedKind(context);
    final modeEntries = live
        .where((e) => mode.matchesProvider(e.item.type))
        .toList();

    // Which list is on screen. Gates the category tabs and their filter, and
    // picks the sort defaults below — the tracker lists share this widget.
    final trackerState = context.read<TrackerListCubit>().state;
    final isMyList = trackerState.isMyList;
    final categoryCounts = isMyList
        ? (_categoryCounts?.forEntries(live, mode) ?? const <String, int>{})
        : const <String, int>{};

    // Manga in the own list: only the user's categories, no Reading / Planned /
    // Completed. Stored statuses are left alone, they are just not shown.
    final ownOnly = isMyList && _cats != null && usesOwnCategoriesOnly(mode);
    final presentStatuses = ownOnly
        ? const <WatchStatus>[]
        : tabOrder
              .where((s) => modeEntries.any((e) => e.status == s))
              .toList();
    final categories = isMyList
        ? (_cats?.all() ?? const <ListCategory>[])
              .where(_categoryFitsKind(categoryCounts))
              .toList()
        : const <ListCategory>[];
    // Checked against the categories on screen, so a title that is only in a
    // hidden one (made for anime, say) still turns up somewhere.
    final shownIds = {for (final c in categories) c.id};
    bool uncategorized(MyListEntry e) =>
        !_categoryIds(e).any(shownIds.contains);
    final uncategorizedCount = ownOnly
        ? modeEntries.where(uncategorized).length
        : 0;

    // The account's own list names first — a list created but not yet filled
    // still deserves a tab. Anything an entry claims to be in is unioned on
    // top, so a stale name-fetch can't hide a tab that clearly has titles.
    final customLists = <String>[...trackerState.customListNames];
    for (final e in modeEntries) {
      for (final name in e.customLists) {
        if (!customLists.contains(name)) customLists.add(name);
      }
    }
    customLists.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    // One entry per tab, in the order the row draws them. Each carries its own
    // test rather than a shared filter field, so the pages can live side by
    // side in a TabBarView and be swiped between.
    final hideAll = LibraryLayoutPrefs.hideAll;
    final builtViews = <LibraryTab>[
      if (!hideAll)
        LibraryTab(
          id: 'all',
          label: context.l10n.all,
          count: modeEntries.length,
          test: (_) => true,
        ),
      for (final st in presentStatuses)
        LibraryTab(
          id: 'status:${st.name}',
          label: libraryStatusLabel(
            context.l10n,
            st,
            reading: mode.isReading,
          ),
          count: modeEntries.where((e) => e.status == st).length,
          test: (e) => e.status == st,
          // Only where something is being watched: finished or planned titles
          // would just show every episode never ticked off in the app.
          badge:
              isMyList &&
                  mode == ContentMode.anime &&
                  (st == WatchStatus.watching || st == WatchStatus.paused)
              ? () => modeEntries
                    .where((e) => e.status == st)
                    .fold<int>(
                      0,
                      (n, e) =>
                          n + (UnreadCounts.instance.unreadForEntry(e) ?? 0),
                    )
              : null,
        ),
      // User-made categories follow the statuses by default.
      // Long-press one to rename or delete it.
      //
      // Only the ones that mean something for the kind on screen: a category
      // is not tied to a kind, so one made under Streaming used to appear
      // under Manga and Novel as an empty tab.
      for (final c in categories)
        LibraryTab(
          id: 'cat:${c.id}',
          label: c.name,
          count: categoryCounts[c.id] ?? 0,
          test: (e) => _categoryIds(e).contains(c.id),
          onLongPress: () => _manageCategory(context, c),
        ),
      // Catches manga that only ever had a status, so none goes missing. Not
      // part of the saved order, which keeps it last.
      if (uncategorizedCount > 0)
        LibraryTab(
          id: uncategorizedTabId,
          label: 'Ohne Kategorie',
          count: uncategorizedCount,
          test: uncategorized,
        ),
      // AniList's own custom lists. Only ever non-empty on that tab — MAL and
      // Simkl have no such concept, and My List uses categories instead.
      if (!isMyList)
        for (final name in customLists)
          LibraryTab(
            id: 'list:$name',
            label: name,
            count: modeEntries
                .where((e) => e.customLists.contains(name))
                .length,
            test: (e) => e.customLists.contains(name),
          ),
    ];
    // "Alle" hidden but nothing else to show → keep it after all.
    if (builtViews.isEmpty) {
      builtViews.add(
        LibraryTab(
          id: 'all',
          label: context.l10n.all,
          count: modeEntries.length,
          test: (_) => true,
        ),
      );
    }
    final views = isMyList
        ? orderLibraryTabs(
            builtViews,
            (t) => t.id,
            profileId: _cats?.profileId ?? kDefaultProfileId,
          )
        : builtViews;
    final selectedId = (_pickedTab || widget.initialStatus != null || !isMyList)
        ? _selectedTabId
        : views.first.id;

    // The + creates a list on the AniList account; on My List it makes a local
    // category. Same gesture, different home. Parked beside the row rather
    // than inside it so it can't be swiped to.
    final tracker = trackerState.tracker;
    final onAdd = isMyList
        ? (_cats != null ? () => _createCategory(context) : null)
        : (tracker is AniListService
              ? () => _createAniListList(context, tracker)
              : null);
    final selectedView = views.firstWhere(
      (view) => view.id == selectedId,
      orElse: () => views.first,
    );
    // The tab actually on screen ("Alle" hidden → the first category).
    _shownTabId = selectedView.id;
    _shownView = selectedView;
    _selectable = modeEntries
        .where((e) => selectedView.test(e) && _matchesQuery(e))
        .toList();
    if (isMyList) {
      _editEntry = onMore;
      _openOwn = onTap;
    }
    final shuffleCandidates = modeEntries
        .where(
          (entry) =>
              selectedView.test(entry) &&
              _matchesQuery(entry) &&
              (isMyList || playableTrackerItem(entry.item) != null),
        )
        .toList();
    _shuffleAction = shuffleCandidates.isEmpty
        ? null
        : () {
            final entry = pickRandomLibraryEntry(shuffleCandidates);
            if (entry != null) onTap(entry.item);
          };

    return LibraryTabs(
      tabs: views,
      selectedId: selectedId,
      onSelected: _selectTab,
      onOpenTileChanged: (id) => _tileOpen = id != null,
      onAdd: onAdd,
      // Tiles (Settings → Appearance, per profile). While searching, the
      // tab row stays so results are visible across every list.
      tiled:
          LibraryLayoutPrefs.layout == LibraryLayout.tiles &&
          _query.trim().isEmpty,
      sectioned: isMyList && mode == ContentMode.anime,
      onArrange: () => unawaited(_arrangeTabs(context)),
      badgeChanges: UnreadCounts.instance,
      coversFor: (view) => sortLibrary(
        modeEntries.where(view.test).toList(),
        ListSort.added,
        true,
      ).take(4).map((e) => e.item).toList(),
      // Rebuilds when unread counts arrive or reading progress changes, so the
      // badges and the "Unread" sort stay current.
      bodyFor: (view) => ListenableBuilder(
        listenable: UnreadCounts.instance,
        builder: (context, _) {
          final filtered = modeEntries
              .where((e) => view.test(e) && _matchesQuery(e))
              .toList();
          // Loads missing / stale chapter & episode lists in the background.
          if (isMyList) UnreadCounts.instance.ensureForEntries(filtered);
          final viewSort = _sortForView(context, view.id, isMyList: isMyList);
          final viewDesc = _descForView(context, view.id, isMyList: isMyList);
          final shown = sortLibrary(filtered, viewSort, viewDesc);
          if (shown.isEmpty) {
            return EmptyState(
              icon: Icons.filter_list_off_rounded,
              message: myListFilteredEmptyMessage(context.l10n, mode),
            );
          }
          // Animated membership: the grid flips to its final layout the moment
          // the commit lands, and every moved card glides from its old slot —
          // same-row neighbours slide horizontally, row-boundary ones
          // diagonally. No exit widget, no fade: a collapsing slot can't move
          // a full row by itself, and anything visible there read as the card
          // flashing back. Resorting still snaps — the key below remounts the
          // grid, exactly like today's instant grid.
          final grid = AnimatedLibraryGrid<MyListEntry>(
            key: ValueKey('${view.id}|${viewSort.name}|$viewDesc'),
            items: shown,
            keyOf: _entryKey,
            // Bottom: clear the floating dock, which overlays content
            // (extendBody reserves it no space of its own).
            padding: EdgeInsets.fromLTRB(
              16,
              4,
              16,
              MediaQuery.paddingOf(context).bottom,
            ),
            physics: const AlwaysScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: posterGridColumns(context),
              childAspectRatio: posterGridAspect(context),
              crossAxisSpacing: 12,
              mainAxisSpacing: 16,
            ),
            itemBuilder: (context, i, entry, slide) {
              // Keyed by entry: the whole card (image element included) travels
              // to its new slot instead of a fresh card remounting there with
              // a fade-in. findChildIndexCallback on the grid makes the match.
              // Sabo: no entrance animation in the library — covers are on
              // the phone, they should just be there while scrolling.
              Widget cell(SlideSpec slide, void Function(MediaItem) onTap) =>
                  KeyedSubtree(
                    key: ValueKey('cell:${_entryKey(entry)}'),
                    child: _posterCell(
                      entry,
                      slide: slide,
                      onTap: onTap,
                      onMore: onMore,
                      cellW: cellW,
                      isMyList: isMyList,
                    ),
                  );
              // Moving, crumbling and tracker cards are always built fresh.
              if (!isMyList ||
                  slide.from != Offset.zero ||
                  _exiting.contains(_entryKey(entry))) {
                return cell(slide, onTap);
              }
              return _reusedCell(
                context,
                entry,
                cellW,
                () => cell(
                  SlideSpec(Offset.zero, () {}, duration: slide.duration),
                  (item) => _openOwn?.call(item),
                ),
              );
            },
          );
          if (view.id != uncategorizedTabId) return grid;
          return Column(
            children: [
              const _UncategorizedHint(),
              Expanded(child: grid),
            ],
          );
        },
      ),
    );
  }

  /// Opens a title of the own list. Kept in a field because reused cells
  /// outlive the build that made them.
  void Function(MediaItem)? _openOwn;

  /// Category ids of an own-list row, see [LibraryCategoryCounts.idsOf].
  Set<String> _categoryIds(MyListEntry e) =>
      _categoryCounts?.idsOf(e) ??
      _cats?.categoriesOf(e.item) ??
      const <String>{};

  /// Finished own-list cells with what they were built from.
  final _cells = <String, (Object, Widget)>{};

  /// Hands the grid the very same widget while nothing on the card changed, so
  /// Flutter skips it. The grid keeps hundreds of cards alive, and each tick
  /// or chapter read used to rebuild all of them.
  Widget _reusedCell(
    BuildContext context,
    MyListEntry entry,
    double cellW,
    Widget Function() build,
  ) {
    final counts = UnreadCounts.instance;
    final key = _entryKey(entry);
    final look = (
      entry,
      counts.badgeFor(entry),
      counts.unreadFor(entry.item),
      _selecting,
      _picked.containsKey(key),
      cellW,
      AppColors.accent,
      ThemeController.revision.value,
      AppFontPrefs.revision.value,
      context.l10n.localeName,
      AnimationPrefs.fadeListRemovals,
    );
    final old = _cells[key];
    if (old != null && old.$1 == look) return old.$2;
    final cell = build();
    _cells[key] = (look, cell);
    return cell;
  }

  /// One library poster with its Thanos wrapper. The placement [slide] goes
  /// INSIDE the RevealItem above (applied by the caller): wrapping outside
  /// would destroy the entrance state and every moved card would replay its
  /// fade-in — which reads exactly like appearing out of nowhere. The slide
  /// is always mounted (zero travel when still) so the subtree shape never
  /// changes and the cached image never remounts.
  Widget _posterCell(
    MyListEntry entry, {
    required SlideSpec slide,
    required void Function(MediaItem) onTap,
    required void Function(MyListEntry)? onMore,
    required double cellW,
    required bool isMyList,
  }) {
    final exitingKey = _entryKey(entry);
    final exiting = _exiting.contains(exitingKey);
    // Select mode (own list only): a tap or hold ticks the card instead.
    final selectMode = _selecting && isMyList;
    final picked = _picked.containsKey(exitingKey);
    // A stacked card needs margin inside the cell for the rotated side
    // peeks to show — at full cell size the front poster leaves none, so
    // the peeks were overflowing the cell and getting clipped by the grid.
    // Shrinking the whole ensemble (front card AND cellWidth together, so
    // text/badge sizing inside PosterCard stays consistent) opens that
    // margin up.
    final stacked = entry is SeriesCardEntry && entry.memberItems.length > 1;
    final effectiveCellW = stacked ? cellW * _stackedCoverScale : cellW;
    final card = PosterCard(
      title: entry.item.title,
      logoItem: entry.item,
      surface: CustomPosterSurface.library,
      // Tracker lists keep their "behind" chip; the own list shows the
      // Mihon-style unread / unwatched number.
      topLeftBadge:
          behindLabel(entry, context.l10n.comingSoonShort) ??
          (isMyList ? UnreadCounts.instance.badgeFor(entry) : null),
      topRightBadge: entry is SeriesCardEntry
          ? null
          : isMyList && entry.item.sourceId == stremioSourceId
          ? const StremioLibraryBadge()
          : entry.isPrivate
          ? const PrivateTrackerBadge()
          : null,
      imageUrl: entry.item.cover,
      wideImageUrl: entry.item.banner,
      genres: entry.item.genres,
      isAdult: entry.item.isAdult,
      progressBadge: entry.progress == null
          ? null
          : '${entry.item.type == ProviderType.manga || entry.item.type == ProviderType.novel ? 'Ch' : 'EP'} ${entry.progress}',
      headers: entry.item.coverHeaders,
      cellWidth: effectiveCellW,
      onTap: () => selectMode
          ? _togglePick(entry)
          : entry is SeriesCardEntry
          ? Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => SeriesScreen(
                  group: entry.group,
                  members: entry.memberItems,
                ),
              ),
            )
          : onTap(entry.item),
      // Long-press opens the per-card edit sheet (own list →
      // status/remove; tracker → the tracker editor).
      // Own list: long-press selects (Mihon-style); the edit sheet is in
      // the selection's ⋮ menu.
      onLongPress: isMyList
          ? () => _togglePick(entry)
          : onMore == null
          ? null
          : () => onMore(entry),
    );
    final canContinue =
        isMyList &&
        !_selecting &&
        entry is! SeriesCardEntry &&
        (entry.item.type == ProviderType.manga ||
            entry.item.type == ProviderType.novel) &&
        (UnreadCounts.instance.unreadFor(entry.item) ?? 0) > 0;
    // Always a Stack, so the poster's subtree keeps its shape (and its cached
    // image) when select mode starts and ends.
    final decorated = Stack(
      children: [
        card,
        if (canContinue)
          Positioned(
            top: 6,
            right: 6,
            child: _ContinueButton(onTap: () => _continueReading(entry.item)),
          ),
        if (picked)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.28),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.accent, width: 2.5),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.check_circle_rounded,
                  color: Colors.white,
                  size: 34,
                ),
              ),
            ),
          ),
      ],
    );
    final visual = stacked
        ? Center(
            child: FractionallySizedBox(
              widthFactor: _stackedCoverScale,
              heightFactor: _stackedCoverScale,
              child: SeriesStackedCover(
                covers: entry.memberItems,
                child: decorated,
              ),
            ),
          )
        : decorated;
    return PlacementSlide(
      from: slide.from,
      duration: slide.duration,
      onDone: slide.unplace,
      child: DisintegratingPoster(
        disintegrating: exiting,
        fade: AnimationPrefs.fadeListRemovals,
        onDisintegrated: () => _commitExiting(exitingKey),
        child: visual,
      ),
    );
  }

  // ── Selection (Mihon-style) ────────────────────────────────────────────

  Widget _selectionBar(BuildContext context) {
    final n = _picked.length;
    final single = n == 1 && _editEntry != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
      child: Container(
        height: 56,
        decoration: BoxDecoration(
          color: AppColors.surface2,
          borderRadius: BorderRadius.circular(28),
        ),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.close_rounded),
              color: AppColors.textSecondary,
              onPressed: _exitSelect,
            ),
            Expanded(
              child: Text(
                '$n ausgewählt',
                style: AppText.body.copyWith(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_cats != null)
              IconButton(
                tooltip: 'Kategorien ändern',
                icon: const Icon(Icons.label_rounded),
                color: AppColors.accent,
                onPressed: n == 0 ? null : _categorizePicked,
              ),
            IconButton(
              tooltip: 'Als gelesen markieren',
              icon: const Icon(Icons.done_all_rounded),
              color: AppColors.textSecondary,
              onPressed: n == 0 ? null : () => _markPicked(read: true),
            ),
            IconButton(
              tooltip: 'Aus der Liste entfernen',
              icon: const Icon(Icons.delete_outline_rounded),
              color: Colors.redAccent,
              onPressed: n == 0 ? null : _deletePicked,
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert_rounded),
              iconColor: AppColors.textSecondary,
              color: AppColors.surface2,
              onSelected: (v) {
                switch (v) {
                  case 'read':
                    _markPicked(read: true);
                  case 'unread':
                    _markPicked(read: false);
                  case 'all':
                    setState(() {
                      for (final e in _selectable) {
                        _picked[_entryKey(e)] = e;
                      }
                    });
                  case 'invert':
                    setState(() {
                      final before = Map.of(_picked);
                      _picked.clear();
                      for (final e in _selectable) {
                        final k = _entryKey(e);
                        if (!before.containsKey(k)) _picked[k] = e;
                      }
                    });
                  case 'migrate':
                    final items = <MediaItem>[
                      for (final e in _picked.values)
                        if (e is SeriesCardEntry) ...e.memberItems else e.item,
                    ];
                    _exitSelect();
                    unawaited(MigrateScreen.open(context, items));
                  case 'edit':
                    final e = _picked.values.first;
                    final more = _editEntry;
                    _exitSelect();
                    more?.call(e);
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'read',
                  child: Text('Alle markierten als gelesen'),
                ),
                const PopupMenuItem(
                  value: 'unread',
                  child: Text('Alle markierten als ungelesen'),
                ),
                const PopupMenuItem(
                  value: 'migrate',
                  child: Text('Migrieren (andere Quelle) …'),
                ),
                const PopupMenuItem(
                  value: 'all',
                  child: Text('Alle auswählen'),
                ),
                const PopupMenuItem(
                  value: 'invert',
                  child: Text('Auswahl umkehren'),
                ),
                if (single)
                  const PopupMenuItem(
                    value: 'edit',
                    child: Text('Bearbeiten …'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Chapter / episode list of one title: stored copy first, else the source.
  Future<List<Episode>?> _episodesOf(MediaItem item) async {
    final cached = DetailDiskCache.read(item.sourceId, item.url)?.episodes;
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      return await sl<CatalogueRepository>()
          .episodes(item.url, sourceId: item.sourceId)
          .timeout(const Duration(seconds: 45));
    } catch (_) {
      return null;
    }
  }

  Future<void> _markPicked({required bool read}) async {
    final items = <MediaItem>[];
    for (final e in _picked.values) {
      if (e is SeriesCardEntry) {
        items.addAll(e.memberItems);
      } else {
        items.add(e.item);
      }
    }
    _exitSelect();
    showGlobalSnack(
      read
          ? '${items.length} Titel werden als gelesen markiert …'
          : '${items.length} Titel werden als ungelesen markiert …',
    );
    var failed = 0;
    final readStore = sl<ReadStore>();
    final resume = sl<ResumeStore>();
    final batch = <({String sourceId, String showId, String chapterId})>[];
    for (final item in items) {
      var ids = UnreadCounts.instance.chapterIds(item);
      if (ids == null) {
        final eps = await _episodesOf(item);
        if (eps == null) {
          failed++;
          continue;
        }
        UnreadCounts.instance.remember(item, eps);
        ids = [for (final e in eps) e.id];
      }
      final reading =
          item.type == ProviderType.manga || item.type == ProviderType.novel;
      if (reading) {
        for (final id in ids) {
          batch.add((sourceId: item.sourceId, showId: item.id, chapterId: id));
        }
      } else {
        for (final id in ids) {
          await resume.setWatched(item.sourceId, item.url, id, watched: read);
        }
      }
    }
    if (batch.isNotEmpty) {
      if (read) {
        await readStore.setReadMany(batch);
      } else {
        await readStore.setUnreadMany(batch);
      }
    }
    showGlobalSnack(
      failed == 0
          ? (read ? 'Als gelesen markiert' : 'Als ungelesen markiert')
          : '${items.length - failed} markiert, $failed Quellen nicht erreichbar',
    );
  }

  /// The play button on a cover: opens the first unread chapter.
  Future<void> _continueReading(MediaItem item) async {
    final eps = await _episodesOf(item);
    if (!mounted) return;
    if (eps == null || eps.isEmpty) {
      showGlobalSnack('Kapitel konnten nicht geladen werden');
      return;
    }
    UnreadCounts.instance.remember(item, eps);
    // The reader wants the chapters oldest → newest. Sources list them
    // newest first; with chapter numbers we sort, otherwise reverse.
    final List<Episode> ordered;
    if (eps.every((e) => e.number != null)) {
      final idx = [for (var i = 0; i < eps.length; i++) i]
        ..sort((a, b) {
          final c = eps[a].number!.compareTo(eps[b].number!);
          return c != 0 ? c : b.compareTo(a);
        });
      ordered = [for (final i in idx) eps[i]];
    } else {
      ordered = eps.reversed.toList();
    }
    final read = sl<ReadStore>();
    final start = ordered.indexWhere(
      (e) => !read.finished(item.sourceId, item.id, e.id),
    );
    if (start < 0) {
      showGlobalSnack('Alles gelesen');
      return;
    }
    final chapters = ordered;
    final route = MaterialPageRoute<void>(
      builder: (_) => item.type == ProviderType.novel
          ? NovelReaderScreen(
              sourceId: item.sourceId,
              showId: item.id,
              showUrl: item.url,
              showTitle: item.title,
              cover: item.cover,
              chapters: chapters,
              startIndex: start,
            )
          : MangaReaderScreen(
              sourceId: item.sourceId,
              showId: item.id,
              showUrl: item.url,
              showTitle: item.title,
              cover: item.cover,
              chapters: chapters,
              startIndex: start,
            ),
    );
    await Navigator.of(context).push(route);
  }

  /// Search narrows every tab, not just the one on screen — the counts in the
  /// row stay whole so you can still see where the rest of your list is.
  bool _matchesQuery(MyListEntry e) {
    if (_query.isEmpty) return true;
    // English titles count too: plenty of entries are filed under a romaji
    // name nobody would think to type.
    final q = _query.toLowerCase();
    return e.item.title.toLowerCase().contains(q) ||
        (e.item.englishTitle?.toLowerCase() ?? '').contains(q);
  }

  /// Tab really shown (may differ from [_selectedTabId] when "Alle" is
  /// hidden and nothing was picked yet).
  String? _shownTabId;
  LibraryTab? _shownView;
  bool _tileOpen = false;
  String get _shownTab => _shownTabId ?? _selectedTabId;

  /// The selection, in the same id space the tabs use.
  String get _selectedTabId {
    if (_categoryFilter != null) return 'cat:$_categoryFilter';
    if (_uncategorizedFilter) return uncategorizedTabId;
    if (_customListFilter != null) return 'list:$_customListFilter';
    if (_statusFilter != null) return 'status:${_statusFilter!.name}';
    return 'all';
  }

  void _selectTab(String id) {
    setState(() {
      _pickedTab = true;
      _statusFilter = null;
      _categoryFilter = null;
      _customListFilter = null;
      _uncategorizedFilter = id == uncategorizedTabId;
      if (id.startsWith('status:')) {
        final name = id.substring(7);
        _statusFilter = WatchStatus.values.firstWhere((s) => s.name == name);
      } else if (id.startsWith('cat:')) {
        _categoryFilter = id.substring(4);
      } else if (id.startsWith('list:')) {
        _customListFilter = id.substring(5);
      }
    });
  }

  /// Open a tracker entry.
  ///
  /// The stub carries no provider, but it does carry the id the metadata
  /// catalogue is keyed by, which is the same identity a `zm://` title uses.
  /// So the title opens directly instead of dumping you into a search for its
  /// own name. Search stays the fallback for an entry with no id to go on.
  ///
  /// This goes through the shared [playableTrackerItem] on purpose. A local
  /// copy of that logic used to live here and fell behind it: the copy knew
  /// only MAL and TMDB ids, so every AniList manga without a MAL id — which is
  /// a lot of them — took the search fallback despite having an `al:` id the
  /// catalogue resolves perfectly well.
  void _openTrackerItem(BuildContext context, MediaItem stub) {
    final tracker = context.read<TrackerListCubit>().state.tracker;
    final item = playableTrackerItem(
      stub,
      // Saved from here, it stays this tracker's title.
      savedFrom: tracker?.displayName,
    );
    if (item != null) {
      _openItem(context, prefer: _providerOf(tracker), item);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(initialQuery: stub.title),
      ),
    );
  }

  /// Drop the selected category when it does not belong to [k].
  ///
  /// The mode row only ever changed the kind, and [_categoryFitsKind] keeps
  /// the SELECTED category visible whatever the mode — so a category picked
  /// under Streaming followed you into Manga as a selected, empty tab, and
  /// defeated the mode a category is stamped with.
  ///
  /// Categories from before the stamp carry no mode and are genuinely shared,
  /// so those keep their selection.
  void _dropCategoryForeignTo(ContentMode k) {
    final id = _categoryFilter;
    if (id == null) return;
    final made = _cats
        ?.all()
        .where((c) => c.id == id)
        .map((c) => c.kind)
        .firstOrNull;
    if (made != null && made != k.name) _categoryFilter = null;
  }

  /// Whether [c] earns a tab for the kind currently on screen.
  ///
  /// A category made since categories started remembering belongs to the mode
  /// it was made in, full stop — that is what stops a new Streaming list from
  /// showing up as an empty tab under Manga and Novel.
  ///
  /// Older ones carry no mode and keep the rules they always had: kept if they
  /// hold something of this kind, if you are looking at one right now, or if
  /// they are empty everywhere. That last rule is why a new category used to
  /// appear in all three modes, and it is left alone here so the categories
  /// already on people's devices do not look deleted from two of them.
  bool Function(ListCategory) _categoryFitsKind(Map<String, int> counts) {
    final cats = _cats;
    return (c) {
      if (cats == null) return false;
      if (_categoryFilter == c.id) return true;
      final madeIn = c.kind;
      if (madeIn != null) return madeIn == _kind.name;
      if ((counts[c.id] ?? 0) > 0) return true;
      return (_categoryCounts?.total(c.id) ?? 0) == 0;
    };
  }

  // ── Empty / sign-in ────────────────────────────────────────────────────────

  Widget _empty(BuildContext context) {
    final auth = context.watch<AuthCubit>().state;
    if (!auth.isLoggedIn) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.bookmark_outline,
                size: 56,
                color: AppColors.textTertiary,
              ),
              const SizedBox(height: 16),
              Text(
                context.l10n.signInToBuildYourList,
                style: AppText.body,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: 180,
                child: PrimaryButton(
                  label: context.l10n.signIn,
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const LoginScreen()),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return EmptyState(
      icon: Icons.bookmark_outline,
      message: myListEmptyMessage(context.l10n, sl<ContentModeCubit>().state),
    );
  }
}

/// EmptyState message for My List's per-status/type filter turning up
/// nothing (the mode filter itself is applied before this — see [_grid]).
/// Anime mode's wording is unchanged; a reading mode names its own content
/// type instead of the generic "Nothing".
String myListFilteredEmptyMessage(AppLocalizations l10n, ContentMode mode) =>
    switch (mode) {
      ContentMode.anime => l10n.nothingHereInThisFilter,
      ContentMode.manga => l10n.noMangaHereInThisFilter,
      ContentMode.novel => l10n.noNovelsHereInThisFilter,
    };

/// EmptyState message for a genuinely empty My List (nothing saved yet, of
/// ANY type). Anime mode's wording is unchanged.
String myListEmptyMessage(AppLocalizations l10n, ContentMode mode) =>
    switch (mode) {
      ContentMode.anime => l10n.titlesYouAddAppearHere,
      ContentMode.manga => l10n.mangaYouAddAppearHere,
      ContentMode.novel => l10n.novelsYouAddAppearHere,
    };

/// Note on top of "Ohne Kategorie": what it is and how to empty it.
class _UncategorizedHint extends StatelessWidget {
  const _UncategorizedHint();

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      children: [
        Icon(Icons.info_rounded, size: 20, color: AppColors.accent),
        const SizedBox(width: 11),
        Expanded(
          child: Text(
            'Lange drücken und in eine Kategorie legen. Ist alles '
            'einsortiert, verschwindet dieser Bereich.',
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
        ),
      ],
    ),
  );
}

/// Mihon-style round "continue reading" button on a library cover.
class _ContinueButton extends StatelessWidget {
  const _ContinueButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black.withValues(alpha: 0.6),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.9),
              width: 1.5,
            ),
          ),
          child: const Icon(
            Icons.play_arrow_rounded,
            color: Colors.white,
            size: 20,
          ),
        ),
      ),
    );
  }
}
