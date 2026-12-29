import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/mode/content_mode.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/playback/category_store.dart';
import '../../core/playback/library_index.dart';
import '../../core/playback/my_list.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/category_picker_sheet.dart';
import '../../core/ui/global_messenger.dart';
import '../../l10n/l10n.dart';

/// Sabo: Mihon-style multi-select for source grids (browse, search, see all).
/// Long-press a title to start picking, tap more titles, then add them all to
/// the library / categories in one go.

String pickKey(MediaItem m) => '${m.sourceId}::${m.id}';

String _kindOf(MediaItem m) => switch (m.type) {
  ProviderType.manga => ContentMode.manga.name,
  ProviderType.novel => ContentMode.novel.name,
  _ => ContentMode.anime.name,
};

/// Asks which categories, then adds [items] to My List (and those
/// categories). Returns true once something was added.
Future<bool> addPickedToLibrary(
  BuildContext context,
  List<MediaItem> items,
) async {
  if (items.isEmpty) return false;
  final kinds = {for (final m in items) _kindOf(m)};
  final cats =
      sl<CategoryStore>()
          .all()
          .where((c) => c.kind == null || kinds.contains(c.kind))
          .toList()
        ..sort((a, b) => a.position.compareTo(b.position));
  final chosen = <String>{};
  final index = LibraryIndex.instance;
  final doubles = {
    if (index != null)
      for (final m in items)
        if (index.stateOf(m) == SavedState.otherSource) m,
  };
  var skipDoubles = true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('${items.length} Titel hinzufügen', style: AppText.title),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              if (doubles.isNotEmpty)
                CheckboxListTile(
                  value: skipDoubles,
                  activeColor: AppColors.accent,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    doubles.length == 1
                        ? '1 Titel überspringen'
                        : '${doubles.length} Titel überspringen',
                  ),
                  subtitle: const Text(
                    'Schon aus einer anderen Quelle gespeichert',
                  ),
                  onChanged: (v) => setLocal(() => skipDoubles = v ?? true),
                ),
              if (cats.isEmpty)
                Text(
                  'Du hast noch keine Kategorien. Die Titel kommen in '
                  'deine Liste (ohne Kategorie).',
                  style: AppText.body,
                ),
              for (final c in cats)
                CheckboxListTile(
                  value: chosen.contains(c.id),
                  activeColor: AppColors.accent,
                  contentPadding: EdgeInsets.zero,
                  title: Text(c.name),
                  onChanged: (v) => setLocal(() {
                    if (v == true) {
                      chosen.add(c.id);
                    } else {
                      chosen.remove(c.id);
                    }
                  }),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.accent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hinzufügen'),
          ),
        ],
      ),
    ),
  );
  if (ok != true) return false;
  if (skipDoubles && doubles.isNotEmpty) {
    items = [
      for (final m in items)
        if (!doubles.contains(m)) m,
    ];
    if (items.isEmpty) {
      showGlobalSnack('Nichts hinzugefügt, alles war schon gespeichert');
      return true;
    }
  }
  final added = await sl<MyListStore>().addAll(items);
  if (chosen.isNotEmpty) {
    final kindOfCat = {for (final c in cats) c.id: c.kind};
    final byItem = <MediaItem, Set<String>>{};
    for (final m in items) {
      // A manga never lands in an anime-only category (and vice versa).
      final k = _kindOf(m);
      final ids = chosen
          .where((id) => kindOfCat[id] == null || kindOfCat[id] == k)
          .toSet();
      if (ids.isNotEmpty) byItem[m] = ids;
    }
    if (byItem.isNotEmpty) {
      await sl<CategoryStore>().addMembershipsBulk(byItem);
    }
  }
  final already = items.length - added;
  showGlobalSnack(
    already > 0
        ? '$added neu in deiner Liste, $already waren schon drin'
              '${chosen.isEmpty ? '' : ' – Kategorien gesetzt'}'
        : '$added Titel zu deiner Liste hinzugefügt',
  );
  return true;
}

/// Sabo: change the categories of titles already in My List, all at once. A
/// dash means only some of them are in that category; it stays untouched unless
/// tapped. Returns true once saved.
Future<bool> editPickedCategories(
  BuildContext context,
  List<MediaItem> items,
) async {
  if (items.isEmpty) return false;
  final store = sl<CategoryStore>();
  final kinds = {for (final m in items) _kindOf(m)};
  final current = {for (final m in items) m: store.categoriesOf(m)};
  // Ticked / unticked by hand; everything else keeps what it has.
  final changed = <String, bool>{};
  bool fits(ListCategory c, MediaItem m) =>
      c.kind == null || c.kind == _kindOf(m);
  bool? valueOf(ListCategory c) {
    final set = changed[c.id];
    if (set != null) return set;
    final able = items.where((m) => fits(c, m));
    final n = able.where((m) => current[m]!.contains(c.id)).length;
    return n == 0 ? false : (n == able.length ? true : null);
  }

  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final cats = store
            .all()
            .where((c) => c.kind == null || kinds.contains(c.kind))
            .toList();
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    'Kategorien für ${items.length} Titel',
                    style: AppText.title,
                  ),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final c in cats)
                      CheckboxListTile(
                        value: valueOf(c),
                        tristate: true,
                        activeColor: AppColors.accent,
                        title: Text(
                          c.name,
                          style: AppText.body.copyWith(
                            color: AppColors.textPrimary,
                          ),
                        ),
                        // Never back to the dash: a tap means all or none.
                        onChanged: (_) => setLocal(
                          () => changed[c.id] = valueOf(c) != true,
                        ),
                      ),
                    ListTile(
                      leading: Icon(Icons.add_rounded, color: AppColors.accent),
                      title: Text(
                        ctx.l10n.newCategory,
                        style: AppText.body.copyWith(color: AppColors.accent),
                      ),
                      onTap: () async {
                        final made = await promptNewCategory(
                          ctx,
                          store,
                          kind: kinds.length == 1 ? kinds.first : null,
                        );
                        if (made == null || !ctx.mounted) return;
                        setLocal(() => changed[made.id] = true);
                      },
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.accent,
                    ),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Speichern'),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
  if (ok != true) return false;
  final byId = {for (final c in store.all()) c.id: c};
  await store.changeMembershipsBulk({
    for (final m in items)
      m: (
        add: {
          for (final e in changed.entries)
            // A manga never lands in an anime-only category (and vice versa).
            if (e.value && byId[e.key] != null && fits(byId[e.key]!, m)) e.key,
        },
        remove: {
          for (final e in changed.entries)
            if (!e.value) e.key,
        },
      ),
  });
  return true;
}

/// Accent tint + check mark over a picked poster.
Widget pickedOverlay(Widget card, bool picked) {
  if (!picked) return card;
  return Stack(
    children: [
      card,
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
}

/// The bar shown instead of the normal AppBar / search bar while picking.
class PickBar extends StatelessWidget implements PreferredSizeWidget {
  const PickBar({
    super.key,
    required this.count,
    required this.onClose,
    required this.onAdd,
    required this.onSelectAll,
    required this.onInvert,
    this.onInfo,
  });

  final int count;
  final VoidCallback onClose;
  final VoidCallback onAdd;
  final VoidCallback onSelectAll;
  final VoidCallback onInvert;

  /// Shown only when exactly one title is picked (long-press used to open
  /// the info card there).
  final VoidCallback? onInfo;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      backgroundColor: AppColors.surface2,
      automaticallyImplyLeading: false,
      leading: IconButton(
        icon: const Icon(Icons.close_rounded),
        onPressed: onClose,
      ),
      title: Text('$count ausgewählt', style: AppText.headline),
      actions: [
        if (onInfo != null && count == 1)
          IconButton(
            tooltip: 'Info',
            icon: const Icon(Icons.info_outline_rounded),
            onPressed: onInfo,
          ),
        IconButton(
          tooltip: 'Zur Bibliothek hinzufügen',
          icon: const Icon(Icons.library_add_rounded),
          onPressed: onAdd,
        ),
        PopupMenuButton<String>(
          color: AppColors.surface2,
          onSelected: (v) {
            switch (v) {
              case 'add':
                onAdd();
              case 'all':
                onSelectAll();
              case 'invert':
                onInvert();
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(
              value: 'add',
              child: Text('Alle markierten in Kategorie einfügen'),
            ),
            PopupMenuItem(value: 'all', child: Text('Alle auswählen')),
            PopupMenuItem(value: 'invert', child: Text('Auswahl umkehren')),
          ],
        ),
      ],
    );
  }
}

/// Picking state shared by the screens: add / toggle / select all / invert.
mixin MultiPickState<T extends StatefulWidget> on State<T> {
  final Map<String, MediaItem> picked = {};

  /// What "select all" / "invert" act on — the titles currently shown.
  List<MediaItem> get pickable;

  bool get picking => picked.isNotEmpty;
  bool isPicked(MediaItem m) => picked.containsKey(pickKey(m));

  void togglePick(MediaItem m) => setState(() {
    if (picked.remove(pickKey(m)) == null) picked[pickKey(m)] = m;
  });

  void clearPicks() => setState(picked.clear);

  void pickAll() => setState(() {
    for (final m in pickable) {
      picked[pickKey(m)] = m;
    }
  });

  void invertPicks() => setState(() {
    final before = Map.of(picked);
    // Read before clearing: the merged search lists the picked source of a
    // title, and falls back to its default one once nothing is picked.
    final all = pickable;
    picked.clear();
    for (final m in all) {
      if (!before.containsKey(pickKey(m))) picked[pickKey(m)] = m;
    }
  });

  Future<void> addPicks() async {
    final done = await addPickedToLibrary(context, picked.values.toList());
    if (done && mounted) clearPicks();
  }

  PickBar pickBar({VoidCallback? onInfo, VoidCallback? onAdd}) => PickBar(
    count: picked.length,
    onClose: clearPicks,
    onAdd: onAdd ?? addPicks,
    onSelectAll: pickAll,
    onInvert: invertPicks,
    onInfo: onInfo,
  );
}
