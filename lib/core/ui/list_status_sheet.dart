import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/tv/tv_list_focusable.dart';

import '../app_mode.dart';
import '../di/injector.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import '../models/watch_status.dart';
import '../playback/list_status_store.dart';
import '../playback/category_store.dart';
import '../playback/series_groups.dart';
import '../../features/home/series_sheet.dart';
import '../../features/search/duplicate_guard.dart';
import 'category_picker_sheet.dart';
import '../../features/auth/auth_screens.dart' show requireLogin;
import '../playback/my_list.dart';
import '../repository/catalogue_repository.dart';
import '../../l10n/l10n.dart';
import '../theme/app_colors.dart';
import '../tracker/tracker_item_url.dart';
import '../zmode/zmode_ids.dart';
import '../theme/app_text.dart';
import '../tracker/tracker.dart';
import '../tracker/tracker_hub.dart';
import '../../features/auth/auth_cubit.dart';

/// Sentinel popped by [ListStatusSheet] for the "Remove from list" row.
const String _kRemove = '__remove__';

/// Sentinel for the "Categories" row. Shown wherever the category store is
/// registered, so a title can be filed from anywhere it can be added — detail,
/// home rows, history, My List — rather than only from the library screen.
const String _kCategories = '__categories__';

/// Sentinel for the "Add to series" row. Same reach as the Categories row
/// above: anywhere a title can be added, it can be grouped into a series.
const String _kSeries = '__series__';

/// Show the Add-to-List status picker for [item] and apply the choice
/// everywhere: My List membership, the local [WatchStatus], and a push to every
/// connected tracker. The local update is instant; tracker sync runs in the
/// background (resolving the MAL/TMDB id from the detail when the caller doesn't
/// already have it — e.g. a Home-banner card). [onChanged] fires after the
/// local update so the caller can rebuild its button.
/// [onRemove], when provided, takes over the "Remove from list" row: the sheet
/// pops, then [onRemove] runs with the item and a [commit] that performs the
/// exact removal below (store + status + tracker sync). Used by grids that
/// animate the delete (Thanos-style) before committing it. Callers that don't
/// pass it keep the current remove-it-now behavior.
Future<void> showListStatusSheet(
  BuildContext context, {
  required MediaItem item,
  int? malId,
  int? tmdbId,
  bool tmdbIsTv = false,
  String? imdbId,
  VoidCallback? onChanged,
  Future<void> Function(MediaItem item, Future<void> Function() commit)?
  onRemove,
}) async {
  final myList = sl<MyListStore>();
  final statusStore = sl<ListStatusStore>();
  final current = statusStore.statusOf(item);
  final inList = current != null || myList.contains(item);

  // Sabo: already saved from another source? Ask before making a second entry.
  if (!inList && !await confirmNotDuplicate(context, item)) {
    onChanged?.call();
    return;
  }
  if (!context.mounted) return;

  // Single source of truth for "is this a reading title" — derived from the
  // ITEM, not the global content mode. The label (below) and the tracker
  // kind (in _syncToTrackers) both read this same value, so they can never
  // disagree with each other again.
  final reading =
      item.type == ProviderType.manga || item.type == ProviderType.novel;

  // Manga files titles into the user's own categories, not into the
  // Reading/Completed/… statuses: the sheet lists the categories straight
  // away and tucks the statuses behind a "⋮ Status" row. Anime keeps the
  // status-first sheet (its statuses pair with AniList).
  final categoriesFirst =
      item.type == ProviderType.manga && sl.isRegistered<CategoryStore>();

  // Ticking a category implies the title belongs in the list at all.
  Future<bool> ensureInList() async {
    if (!context.mounted) return false;
    final signedIn = context.read<AuthCubit>().state.isLoggedIn;
    if (!signedIn && !requireLogin(context, action: 'manage My List')) {
      return false;
    }
    if (!myList.contains(item)) {
      await myList.add(item);
      onChanged?.call();
    }
    return true;
  }

  final picked = await showModalBottomSheet<Object?>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => ListStatusSheet(
      current: current,
      inList: inList,
      reading: reading,
      showCategories: sl.isRegistered<CategoryStore>(),
      showSeries: sl.isRegistered<SeriesGroupStore>(),
      categoryItem: categoriesFirst ? item : null,
      ensureInList: categoriesFirst ? ensureInList : null,
    ),
  );
  if (picked == null) return;
  if (!context.mounted) return;

  final signedIn = context.read<AuthCubit>().state.isLoggedIn;

  if (picked == _kCategories) {
    if (!signedIn && !requireLogin(context, action: 'manage My List')) return;
    // Adding to a category implies the title belongs in the list at all.
    if (!inList) {
      await myList.add(item);
      onChanged?.call();
    }
    if (context.mounted) await showCategoryPicker(context, item);
    return;
  }

  if (picked == _kSeries) {
    if (!signedIn && !requireLogin(context, action: 'manage My List')) return;
    if (!inList) {
      await myList.add(item);
      onChanged?.call();
    }
    if (context.mounted) await showSeriesSheet(context, item);
    return;
  }

  final isAnime = item.type == ProviderType.anime;

  if (picked == _kRemove) {
    Future<void> commit() async {
      await removeFromLibrary(
        item,
        malId: malId,
        tmdbId: tmdbId,
        tmdbIsTv: tmdbIsTv,
        imdbId: imdbId,
      );
      onChanged?.call();
    }

    if (onRemove != null) {
      await onRemove(item, commit);
      return;
    }
    await commit();
    return;
  }

  final status = picked as WatchStatus;
  if (signedIn) {
    await myList.add(item);
    await statusStore.setStatus(item, status);
    await myList.pushStatus(item); // sync the watch status to the cloud row
  }
  onChanged?.call();
  _syncToTrackers(
    item,
    status,
    malId,
    tmdbId,
    tmdbIsTv,
    imdbId,
    isAnime,
    reading: reading,
  );
}

/// Take [item] out of the library for good: My List, its watch status, its
/// series group, and (in the background) every connected tracker. The one place
/// that does it, so the long-press sheet and the multi-select delete can't drift.
Future<void> removeFromLibrary(
  MediaItem item, {
  int? malId,
  int? tmdbId,
  bool tmdbIsTv = false,
  String? imdbId,
}) async {
  await sl<MyListStore>().remove(item);
  await sl<ListStatusStore>().remove(item);
  // The title leaves the library entirely: drop its series membership too, or
  // the group keeps a dead key that renders as a ghost.
  if (sl.isRegistered<SeriesGroupStore>()) {
    await sl<SeriesGroupStore>().purgeTitle('${item.sourceId}::${item.id}');
  }
  _syncToTrackers(
    item,
    null,
    malId,
    tmdbId,
    tmdbIsTv,
    imdbId,
    item.type == ProviderType.anime,
    reading: item.type == ProviderType.manga || item.type == ProviderType.novel,
    remove: true,
  );
}

/// Best-effort tracker push. Resolves the MAL/TMDB id from the detail when the
/// caller didn't supply one (browse cards don't carry ids). Fire-and-forget.
Future<void> _syncToTrackers(
  MediaItem item,
  WatchStatus? status,
  int? malId,
  int? tmdbId,
  bool tmdbIsTv,
  String? imdbId,
  bool isAnime, {
  required bool reading,
  bool remove = false,
}) async {
  final hub = sl<TrackerHub>();
  if (!hub.anyConnected) return;
  final fromItem = trackerIdsFromItem(item);
  var mal = malId ?? fromItem.malId;
  var tmdb = tmdbId ?? fromItem.tmdbId;
  var imdb = imdbId ?? item.imdbId;
  var isTv = tmdbIsTv || fromItem.tmdbIsTv;
  // Source titles can still look up ids from their provider. Z-mode (`zm`)
  // is not a JS provider — asking SourceRepository throws
  // `Provider not loaded: zm` and Simkl then no-ops the remove (it needs an
  // id, not a title).
  final isZ = item.sourceId == ZmodeIds.sourceId || ZmodeIds.isZ(item.url);
  if (!isZ &&
      mal == null &&
      tmdb == null &&
      (imdb == null || imdb.isEmpty) &&
      sl.isRegistered<CatalogueRepository>()) {
    try {
      final d = await sl<CatalogueRepository>().detail(
        item.url,
        sourceId: item.sourceId,
      );
      mal = d.malId;
      tmdb = d.tmdbId;
      imdb = d.imdbId;
      isTv = d.tmdbIsTv;
    } catch (_) {
      /* leave ids null — title fallback still covers anime */
    }
  }
  // Manga/novel sources (Mihon) don't carry a malId, so — exactly like anime —
  // fall back to a title search on the tracker. Without this, reading titles
  // never reached the tracker (all ids null + no title = nothing to match).
  // Movies/TV stay null: they resolve by tmdbId/imdbId, not a title search.
  final title = (isAnime || reading) ? item.title : null;
  final kind = reading ? MediaKind.manga : MediaKind.anime;
  if (remove) {
    await hub.removeFromList(
      malId: mal,
      title: title,
      tmdbId: tmdb,
      tmdbIsTv: isTv,
      imdbId: imdb,
      kind: kind,
    );
  } else if (status != null) {
    await hub.setStatus(
      malId: mal,
      title: title,
      tmdbId: tmdb,
      tmdbIsTv: isTv,
      imdbId: imdb,
      status: status,
      kind: kind,
    );
  }
}

/// "Add to your list" status picker. Pops a [WatchStatus], the remove sentinel,
/// or null on dismiss.
class ListStatusSheet extends StatefulWidget {
  const ListStatusSheet({
    super.key,
    required this.current,
    required this.inList,
    required this.reading,
    this.showCategories = false,
    this.showSeries = false,
    this.categoryItem,
    this.ensureInList,
  });

  /// When set (manga), the sheet lists the user's categories inline as
  /// checkboxes for this item and hides the statuses behind a "⋮ Status" row.
  final MediaItem? categoryItem;

  /// Adds the item to My List (asking for login if needed) before a category
  /// is ticked. Returns false when the user can't/didn't sign in.
  final Future<bool> Function()? ensureInList;

  /// Adds the "Categories" row. Off unless the caller wired it up.
  final bool showCategories;

  /// Adds the "Add to series" row. Off unless the caller wired it up.
  final bool showSeries;

  final WatchStatus? current;
  final bool inList;

  /// Whether [current]'s owning item is manga/novel — derived by the caller
  /// from `item.type` (NOT the global content mode: this sheet is reachable
  /// from My List / History rows whose type can differ from whatever mode
  /// the user happens to be browsing in). Drives the Watching/Reading and
  /// Plan to Watch/Read labels below.
  final bool reading;

  @override
  State<ListStatusSheet> createState() => _ListStatusSheetState();
}

class _ListStatusSheetState extends State<ListStatusSheet> {
  bool _statusesOpen = false;

  WatchStatus? get current => widget.current;
  bool get inList => widget.inList;
  bool get reading => widget.reading;
  bool get showCategories => widget.showCategories;
  bool get showSeries => widget.showSeries;

  bool get _categoriesFirst =>
      widget.categoryItem != null && sl.isRegistered<CategoryStore>();

  Future<void> _toggleCategory(ListCategory c, bool on) async {
    final item = widget.categoryItem!;
    if (on && widget.ensureInList != null && !await widget.ensureInList!()) {
      return;
    }
    await sl<CategoryStore>().setMembership(item, c.id, on);
    if (mounted) setState(() {});
  }

  Future<void> _newCategory() async {
    final store = sl<CategoryStore>();
    final made = await promptNewCategory(context, store);
    if (made == null || !mounted) return;
    await _toggleCategory(made, true);
  }

  /// Inline category checkboxes + "New category" for the manga sheet.
  List<Widget> _categoryRows() {
    final item = widget.categoryItem!;
    final store = sl<CategoryStore>();
    final cats = store.all();
    return [
      for (var i = 0; i < cats.length; i++)
        _row(
          autofocus: i == 0,
          onTap: () => _toggleCategory(cats[i], !store.isIn(item, cats[i].id)),
          child: CheckboxListTile(
            value: store.isIn(item, cats[i].id),
            activeColor: AppColors.accent,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(
              cats[i].name,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
            ),
            onChanged: (v) => _toggleCategory(cats[i], v ?? false),
          ),
        ),
      _row(
        autofocus: cats.isEmpty,
        onTap: _newCategory,
        child: ListTile(
          leading: Icon(Icons.add_rounded, color: AppColors.accent),
          title: Text(
            'New category',
            style: AppText.body.copyWith(color: AppColors.accent),
          ),
          onTap: _newCategory,
        ),
      ),
    ];
  }

  /// The "⋮ Status" row that reveals Reading/Completed/… on demand.
  Widget _statusToggleRow() {
    void toggle() => setState(() => _statusesOpen = !_statusesOpen);
    return _row(
      onTap: toggle,
      child: ListTile(
        leading: const Icon(
          Icons.more_vert_rounded,
          color: AppColors.textSecondary,
        ),
        title: const Text('Status'),
        subtitle: current == null
            ? null
            : Text(
                labelFor(current!, reading: reading),
                style: AppText.body.copyWith(color: AppColors.accent),
              ),
        trailing: Icon(
          _statusesOpen
              ? Icons.expand_less_rounded
              : Icons.expand_more_rounded,
          color: AppColors.textSecondary,
        ),
        onTap: toggle,
      ),
    );
  }

  List<Widget> _statusRows(List<WatchStatus> statuses) => [
    for (var i = 0; i < statuses.length; i++)
                _row(
                  autofocus: i == 0 && !_categoriesFirst,
                  onTap: () => Navigator.pop(context, statuses[i]),
                  child: ListTile(
                    leading: Icon(
                      _iconFor(statuses[i]),
                      color: current == statuses[i]
                          ? AppColors.accent
                          : AppColors.textSecondary,
                    ),
                    title: Text(
                      labelFor(statuses[i], reading: reading),
                      style: AppText.body.copyWith(
                        color: current == statuses[i]
                            ? AppColors.accent
                            : AppColors.textPrimary,
                        fontWeight: current == statuses[i]
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    trailing: current == statuses[i]
                        ? Icon(Icons.check_rounded, color: AppColors.accent)
                        : null,
                    onTap: () => Navigator.pop(context, statuses[i]),
                  ),
                ),
  ];

  @override
  Widget build(BuildContext context) {
    final statuses = WatchStatus.values;
    final categoriesFirst = _categoriesFirst;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.hairline,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text('Add to your list', style: AppText.headline),
                ),
              ),
              if (categoriesFirst) ..._categoryRows(),
              if (!categoriesFirst) ..._statusRows(statuses),
              if (showSeries) ...[
                const Divider(height: 1, color: AppColors.hairline),
                _row(
                  onTap: () => Navigator.pop(context, _kSeries),
                  child: ListTile(
                    leading: const Icon(
                      Icons.dynamic_feed_rounded,
                      color: AppColors.textSecondary,
                    ),
                    title: Text(context.l10n.addToSeries),
                    trailing: const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.textSecondary,
                      size: 20,
                    ),
                    onTap: () => Navigator.pop(context, _kSeries),
                  ),
                ),
              ],
              if (showCategories && !categoriesFirst) ...[
                const Divider(height: 1, color: AppColors.hairline),
                _row(
                  onTap: () => Navigator.pop(context, _kCategories),
                  child: ListTile(
                    leading: const Icon(
                      Icons.folder_outlined,
                      color: AppColors.textSecondary,
                    ),
                    title: const Text('Categories'),
                    trailing: const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.textSecondary,
                      size: 20,
                    ),
                    onTap: () => Navigator.pop(context, _kCategories),
                  ),
                ),
              ],
              if (categoriesFirst) ...[
                const Divider(height: 1, color: AppColors.hairline),
                _statusToggleRow(),
                if (_statusesOpen) ..._statusRows(statuses),
              ],
              if (inList) ...[
                const Divider(height: 1, color: AppColors.hairline),
                _row(
                  onTap: () => Navigator.pop(context, _kRemove),
                  child: ListTile(
                    leading: Icon(
                      Icons.delete_outline_rounded,
                      color: AppColors.accent,
                    ),
                    title: Text(
                      'Remove from list',
                      style: AppText.body.copyWith(color: AppColors.accent),
                    ),
                    onTap: () => Navigator.pop(context, _kRemove),
                  ),
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// Phone keeps the ListTile as-is. TV wraps it so D-pad OK can pick a status
  /// after a held-OK on a My List poster (ListTile alone has no TV key path).
  Widget _row({
    required Widget child,
    required VoidCallback onTap,
    bool autofocus = false,
  }) {
    if (!sl.isRegistered<AppMode>() || !sl<AppMode>().isTv) return child;
    return TvListFocusable(
      autofocus: autofocus,
      onTap: onTap,
      child: Focus(
        canRequestFocus: false,
        descendantsAreFocusable: false,
        child: child,
      ),
    );
  }

  IconData _iconFor(WatchStatus s) => switch (s) {
    WatchStatus.planning => Icons.bookmark_add_outlined,
    WatchStatus.watching => Icons.play_circle_outline_rounded,
    WatchStatus.completed => Icons.check_circle_outline_rounded,
    WatchStatus.paused => Icons.pause_circle_outline_rounded,
    WatchStatus.dropped => Icons.cancel_outlined,
  };
}
