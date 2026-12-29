import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/prefs/library_layout_prefs.dart';
import '../../core/cache/app_image_cache.dart';
import '../../core/mihon/mihon_image_provider.dart';
import '../../core/models/media_item.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import 'cubit/my_list_cubit.dart';

/// One tab in the library row: a label, the test that fills its page, and the
/// long-press that manages it (categories only).
class LibraryTab {
  const LibraryTab({
    required this.id,
    required this.label,
    required this.count,
    required this.test,
    this.onLongPress,
    this.badge,
  });

  /// Stable across rebuilds, so the selected tab survives the list changing
  /// under it — an index would silently move when a status empties out.
  final String id;
  final String label;

  /// Counted before the search box narrows anything, so the row still shows
  /// where the rest of the list is while you are typing.
  final int count;
  final bool Function(MyListEntry) test;
  final VoidCallback? onLongPress;

  /// Number in the tile's corner (unwatched episodes); null or 0 shows none.
  final int? Function()? badge;
}

/// The status row and the grid it filters, as a real [TabBar]/[TabBarView]
/// pair.
///
/// Was a horizontal `ListView` of tap targets over a single grid rebuilt by
/// `setState`: correct, but the pages could not be swiped and the underline
/// jumped between tabs instead of tracking the gesture. The detail screen
/// already uses a TabController for the same job, so this matches it.
class LibraryTabs extends StatefulWidget {
  const LibraryTabs({
    required this.tabs,
    required this.selectedId,
    required this.onSelected,
    this.onOpenTileChanged,
    required this.bodyFor,
    this.onAdd,
    this.tiled = false,
    this.coversFor,
    this.sectioned = false,
    this.onArrange,
    this.badgeChanges,
  });

  /// Tile layout (Settings → Appearance, per profile): one tile per list
  /// with a cover collage instead of the tab row; tap a tile to open it.
  final bool tiled;

  /// Up to four titles of a list, for its tile's cover collage.
  final List<MediaItem> Function(LibraryTab)? coversFor;

  /// Tile layout: status tiles first, the user's own categories below them,
  /// each under its heading.
  final bool sectioned;

  /// Opens the ordering page from the section heading.
  final VoidCallback? onArrange;

  /// Refreshes the tiles' [LibraryTab.badge] numbers.
  final Listenable? badgeChanges;

  final List<LibraryTab> tabs;
  final String selectedId;
  final ValueChanged<String> onSelected;

  /// Tile view: called with the opened tile's id, or null back on the tiles.
  final ValueChanged<String?>? onOpenTileChanged;
  final Widget Function(LibraryTab) bodyFor;

  /// Pinned to the right of the row rather than being its last item: it is an
  /// action, and a swipe should never land on it.
  final VoidCallback? onAdd;

  @override
  State<LibraryTabs> createState() => LibraryTabsState();
}

class LibraryTabsState extends State<LibraryTabs>
    with TickerProviderStateMixin {
  late TabController _c;

  // Not lazily: the tile layout never touches it, so its first use would be in
  // dispose(), where a ticker can no longer be made.
  @override
  void initState() {
    super.initState();
    _c = _makeController();
  }

  int get _wantedIndex {
    final i = widget.tabs.indexWhere((t) => t.id == widget.selectedId);
    return i < 0 ? 0 : i;
  }

  TabController _makeController() => TabController(
    length: widget.tabs.length,
    initialIndex: _wantedIndex,
    vsync: this,
  )..addListener(_onTabChanged);

  void _onTabChanged() {
    // Fires twice per tap (start and end of the animation) and mid-way through
    // a swipe; only the settled index is worth reporting up.
    if (_c.indexIsChanging || !mounted) return;
    final id = widget.tabs[_c.index].id;
    if (id != widget.selectedId) widget.onSelected(id);
  }

  @override
  void didUpdateWidget(LibraryTabs old) {
    super.didUpdateWidget(old);
    // The open tile is gone (its last title was filed elsewhere): back to the
    // overview, and don't jump into it again should it come back later.
    if (widget.tiled &&
        _openTileId != null &&
        !widget.tabs.any((t) => t.id == _openTileId)) {
      _openTileId = null;
      widget.onOpenTileChanged?.call(null);
    }
    // A tab appearing or disappearing (a status emptying out, a category made)
    // invalidates the controller's length, which is fixed at construction.
    if (widget.tabs.length != _c.length) {
      _c.removeListener(_onTabChanged);
      _c.dispose();
      _c = _makeController();
    } else if (_c.index != _wantedIndex) {
      // Moved from outside — creating a category lands on its new tab.
      _c.animateTo(_wantedIndex);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_onTabChanged);
    _c.dispose();
    super.dispose();
  }

  /// Tile layout: the list that is open, or null for the tile overview.
  String? _openTileId;

  void _setOpenTile(String? id) {
    setState(() => _openTileId = id);
    widget.onOpenTileChanged?.call(id);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.tiled) return _buildTiled(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 42,
          child: Row(
            children: [
              Expanded(
                // Rebuilt against the controller's animation so the labels
                // recolour with the underline as the page slides, instead of
                // snapping once the swipe settles.
                child: AnimatedBuilder(
                  animation: _c.animation ?? _c,
                  builder: (context, _) => TabBar(
                    controller: _c,
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    padding: const EdgeInsetsDirectional.only(start: 16),
                    labelPadding: const EdgeInsetsDirectional.only(end: 22),
                    indicatorSize: TabBarIndicatorSize.label,
                    indicator: UnderlineTabIndicator(
                      borderSide: BorderSide(
                        color: AppColors.accent,
                        width: 2.5,
                      ),
                    ),
                    // The row sat under a hairline; the grid below it reads as
                    // its own block without one.
                    dividerColor: Colors.transparent,
                    splashFactory: NoSplash.splashFactory,
                    overlayColor: const WidgetStatePropertyAll(
                      Colors.transparent,
                    ),
                    tabs: [
                      for (var i = 0; i < widget.tabs.length; i++)
                        _tab(widget.tabs[i], i),
                    ],
                  ),
                ),
              ),
              if (widget.onAdd != null)
                GestureDetector(
                  onTap: widget.onAdd,
                  child: const Padding(
                    padding: EdgeInsets.fromLTRB(4, 8, 16, 10),
                    child: Icon(
                      Icons.add_rounded,
                      size: 20,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: TabBarView(
            controller: _c,
            // Built when its page shows: filtering and sorting every tab up
            // front froze the first open of a big list.
            children: [
              for (final t in widget.tabs)
                Builder(key: ValueKey(t.id), builder: (_) => widget.bodyFor(t)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTiled(BuildContext context) {
    LibraryTab? open;
    for (final t in widget.tabs) {
      if (t.id == _openTileId) open = t;
    }
    if (open != null) {
      final tab = open;
      return PopScope(
        // Back closes the list and returns to the tiles, not the app.
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _setOpenTile(null);
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    color: AppColors.textSecondary,
                    onPressed: () => _setOpenTile(null),
                  ),
                  Expanded(
                    child: GestureDetector(
                      onLongPress: tab.onLongPress,
                      child: Text(
                        tab.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.body.copyWith(
                          color: AppColors.accent,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 16, left: 8),
                    child: Text(
                      '${tab.count}',
                      style: AppText.caption.copyWith(
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(child: widget.bodyFor(tab)),
          ],
        ),
      );
    }
    if (widget.sectioned) return _buildSections();
    return GridView.builder(
      // Keep the tiles above / below the screen built, so scrolling back up
      // shows them at once instead of loading them again.
      cacheExtent: 3000,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
      gridDelegate: _tileGrid,
      itemCount: widget.tabs.length + (widget.onAdd != null ? 1 : 0),
      itemBuilder: (context, i) =>
          i == widget.tabs.length ? _addTile() : _tile(widget.tabs[i]),
    );
  }

  SliverGridDelegate get _tileGrid {
    final columns = LibraryLayoutPrefs.tileColumns;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      mainAxisSpacing: columns > 2 ? 10 : 14,
      crossAxisSpacing: columns > 2 ? 10 : 14,
      childAspectRatio: 3 / 4,
    );
  }

  Widget _tile(LibraryTab t) => _KeepTile(
    key: ValueKey(t.id),
    child: _LibraryListTile(
      tab: t,
      covers: widget.coversFor?.call(t) ?? const [],
      badgeChanges: widget.badgeChanges,
      onTap: () {
        _setOpenTile(t.id);
        if (t.id != widget.selectedId) widget.onSelected(t.id);
      },
    ),
  );

  Widget _buildSections() {
    final own = widget.tabs.where((t) => t.id.startsWith('cat:')).toList();
    final status = widget.tabs.where((t) => !t.id.startsWith('cat:')).toList();
    Widget grid(List<LibraryTab> tabs, {bool add = false}) => SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverGrid.builder(
        gridDelegate: _tileGrid,
        itemCount: tabs.length + (add ? 1 : 0),
        itemBuilder: (context, i) =>
            i == tabs.length ? _addTile() : _tile(tabs[i]),
      ),
    );
    return CustomScrollView(
      cacheExtent: 3000,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (status.isNotEmpty) ...[
          _sectionTitle('Status', arrange: true),
          grid(status),
        ],
        if (own.isNotEmpty || widget.onAdd != null) ...[
          _sectionTitle('Meine Kategorien', arrange: status.isEmpty),
          grid(own, add: widget.onAdd != null),
        ],
        const SliverPadding(padding: EdgeInsets.only(bottom: 120)),
      ],
    );
  }

  Widget _sectionTitle(String title, {required bool arrange}) =>
      SliverToBoxAdapter(
        child: SizedBox(
          height: 44,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 16, end: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: AppText.title.copyWith(fontSize: 17),
                  ),
                ),
                if (arrange && widget.onArrange != null)
                  TextButton.icon(
                    onPressed: widget.onArrange,
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.accent,
                    ),
                    icon: const Icon(Icons.swap_vert_rounded, size: 17),
                    label: const Text('Ordnen'),
                  ),
              ],
            ),
          ),
        ),
      );

  Widget _addTile() => GestureDetector(
    onTap: widget.onAdd,
    child: Container(
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(18),
      ),
      child: const Center(
        child: Icon(Icons.add_rounded, size: 32, color: AppColors.textSecondary),
      ),
    ),
  );

  Widget _tab(LibraryTab t, int i) {
    // Distance from this tab, so a half-finished swipe is half-coloured.
    final at = _c.animation?.value ?? _c.index.toDouble();
    final near = (1 - (at - i).abs()).clamp(0.0, 1.0);
    final label = Color.lerp(AppColors.textSecondary, AppColors.accent, near)!;
    final count = Color.lerp(AppColors.textTertiary, AppColors.accent, near)!;
    return Tab(
      height: 42,
      child: GestureDetector(
        onLongPress: t.onLongPress,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              t.label,
              style: AppText.body.copyWith(
                color: label,
                fontWeight: FontWeight.w700,
                fontSize: 14.5,
              ),
            ),
            const SizedBox(width: 4),
            Text(
              '${t.count}',
              style: AppText.caption.copyWith(color: count, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}


/// One list as a big tile: 2×2 cover collage (or one cover), name and count.
class _LibraryListTile extends StatelessWidget {
  const _LibraryListTile({
    required this.tab,
    required this.covers,
    required this.onTap,
    this.badgeChanges,
  });

  final Listenable? badgeChanges;
  final LibraryTab tab;
  final List<MediaItem> covers;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(18);
    return GestureDetector(
      onTap: onTap,
      onLongPress: tab.onLongPress,
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: AppColors.surface2, child: _collage()),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [0.4, 1.0],
                  colors: [Colors.transparent, Color(0xDD000000)],
                ),
              ),
            ),
            if (tab.badge != null)
              Positioned(
                top: 8,
                right: 8,
                child: badgeChanges == null
                    ? _badge()
                    : ListenableBuilder(
                        listenable: badgeChanges!,
                        builder: (_, _) => _badge(),
                      ),
              ),
            Positioned(
              left: LibraryLayoutPrefs.tileColumns > 2 ? 8 : 12,
              right: LibraryLayoutPrefs.tileColumns > 2 ? 8 : 12,
              bottom: LibraryLayoutPrefs.tileColumns > 2 ? 8 : 12,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    tab.label.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: const [16.0, 16.0, 16.0, 13.0, 11.5][
                          LibraryLayoutPrefs.tileColumns],
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    tab.count == 1 ? '1 Titel' : '${tab.count} Titel',
                    style: AppText.caption.copyWith(
                      color: Colors.white.withValues(alpha: 0.8),
                      fontSize: LibraryLayoutPrefs.tileColumns > 2 ? 10.5 : null,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge() {
    final n = tab.badge!() ?? 0;
    if (n <= 0) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      constraints: const BoxConstraints(minWidth: 22),
      decoration: BoxDecoration(
        color: AppColors.accent,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(
        '$n',
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _collage() {
    if (covers.isEmpty) {
      return const Center(
        child: Icon(
          Icons.collections_bookmark_outlined,
          size: 36,
          color: AppColors.textTertiary,
        ),
      );
    }
    if (covers.length < 4) return _cover(covers.first);
    return Column(
      children: [
        for (final row in [covers.sublist(0, 2), covers.sublist(2, 4)])
          Expanded(
            child: Row(
              children: [
                for (final m in row) Expanded(child: _cover(m)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _cover(MediaItem m) {
    final url = m.cover;
    if (url == null || url.isEmpty) return const SizedBox.expand();
    final mihonSrc = m.coverHeaders?['x-mihon-src'];
    final ImageProvider image = mihonSrc != null && int.tryParse(mihonSrc) != null
        // Mihon covers go through the extension (headers / Cloudflare cookie).
        // Decoded small (a quarter of a tile): full-size covers are ~5 MB
        // each, so a handful of collages filled the image cache and tiles
        // further up had to reload every time they scrolled back in.
        ? ResizeImage(MihonImage(int.parse(mihonSrc), url), width: 300,
            policy: ResizeImagePolicy.fit)
        : CachedNetworkImageProvider(
            url,
            headers: m.coverHeaders,
            cacheManager: AppImageCache.manager,
            maxWidth: 300,
          );
    return Image(
      image: image,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => const SizedBox.expand(),
    );
  }
}


/// Keeps a tile alive when it scrolls out of view (there are only a few dozen).
class _KeepTile extends StatefulWidget {
  const _KeepTile({super.key, required this.child});
  final Widget child;
  @override
  State<_KeepTile> createState() => _KeepTileState();
}

class _KeepTileState extends State<_KeepTile>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
