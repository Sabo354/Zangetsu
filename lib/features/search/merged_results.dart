import 'package:flutter/material.dart';

import '../../core/i18n/source_languages.dart';
import '../../core/models/media_item.dart';
import '../../core/playback/library_index.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/poster_card.dart';
import '../../core/ui/source_icon_tile.dart';

/// Sabo: "Nach Titel" for the all-sources search. The same title found in
/// several sources becomes ONE entry that lists the sources it is in, instead
/// of the same cover once per source.

/// One title and every source it was found in, best match first.
class MergedTitle {
  MergedTitle(MediaItem first) : items = [first];

  final List<MediaItem> items;

  MediaItem get lead => items.first;

  /// The entry already in the library, if one of these is.
  MediaItem? get saved {
    final index = LibraryIndex.instance;
    if (index == null) return null;
    for (final m in items) {
      if (index.stateOf(m) == SavedState.saved) return m;
    }
    return null;
  }

  /// What picking this title means until the user says otherwise: the saved
  /// entry (so it can't be added a second time), else the best match.
  MediaItem get preferred => saved ?? lead;

  /// A source lists two works under one name on purpose (a remake, a coloured
  /// edition), and differing catalogue ids say the same — never merge those.
  bool _accepts(MediaItem m) {
    for (final own in items) {
      if (own.sourceId == m.sourceId) return false;
      if (own.malId != null && m.malId != null && own.malId != m.malId) {
        return false;
      }
      if (own.anilistId != null &&
          m.anilistId != null &&
          own.anilistId != m.anilistId) {
        return false;
      }
    }
    return true;
  }
}

/// Normalising is the expensive part and results stream in source by source,
/// so each item's keys are worked out once.
final Expando<List<String>> _keyCache = Expando('merged title keys');

List<String> _keysOf(MediaItem m) => _keyCache[m] ??= () {
  final kind = libraryKindOf(m).name;
  return {
    for (final title in [m.title, m.englishTitle])
      if (title != null)
        if (normalizeTitle(title) case final t when t.isNotEmpty) '$kind:$t',
  }.toList(growable: false);
}();

/// Folds [items] into one [MergedTitle] per title, keeping their order.
List<MergedTitle> mergeByTitle(Iterable<MediaItem> items) {
  final out = <MergedTitle>[];
  final byKey = <String, List<MergedTitle>>{};
  for (final m in items) {
    final keys = _keysOf(m);
    MergedTitle? home;
    for (final key in keys) {
      for (final entry in byKey[key] ?? const <MergedTitle>[]) {
        if (entry._accepts(m)) {
          home = entry;
          break;
        }
      }
      if (home != null) break;
    }
    if (home == null) {
      out.add(home = MergedTitle(m));
    } else {
      home.items.add(m);
    }
    for (final key in keys) {
      final entries = byKey[key] ??= [];
      if (!entries.contains(home)) entries.add(home);
    }
  }
  return out;
}

/// How a source is drawn next to a title.
typedef SourceLook = ({String name, String? icon, String? lang});

/// "de" → "Deutsch"; null when the source doesn't say.
String? _languageName(String? code) {
  if (code == null || code.isEmpty) return null;
  final base = sourceLangBase(code);
  return switch (base) {
    '' => 'Mehrere Sprachen',
    'de' => 'Deutsch',
    'en' => 'Englisch',
    _ => sourceLangLabel(base),
  };
}

const int _kMaxChips = 3;

/// One title in the merged list: cover, name, and the sources as buttons.
class MergedTitleCard extends StatelessWidget {
  const MergedTitleCard({
    super.key,
    required this.title,
    required this.lookOf,
    required this.onTap,
    required this.onLongPress,
    required this.onOpenSource,
    required this.onChangeSource,
    this.tags = const [],
    this.picking = false,
    this.pickedItem,
  });

  final MergedTitle title;
  final SourceLook Function(String sourceId) lookOf;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final ValueChanged<MediaItem> onOpenSource;
  final VoidCallback onChangeSource;
  final List<String> tags;
  final bool picking;

  /// The entry that will be added, when this title is picked.
  final MediaItem? pickedItem;

  static const double _coverWidth = 82;

  @override
  Widget build(BuildContext context) {
    final saved = title.saved;
    final shown = saved ?? title.lead;
    final picked = pickedItem;
    final count = title.items.length;
    return Material(
      color: picked == null
          ? AppColors.surface
          : Color.alphaBlend(
              AppColors.accent.withValues(alpha: 0.14),
              AppColors.surface,
            ),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(9),
          child: Row(
            children: [
              SizedBox(
                width: _coverWidth,
                height: _coverWidth * 1.5,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    PosterCard(
                      title: shown.title,
                      showTitle: false,
                      logoItem: shown,
                      surface: CustomPosterSurface.search,
                      markSaved: true,
                      imageUrl: shown.cover,
                      isAdult: shown.isAdult,
                      headers: shown.coverHeaders,
                      cellWidth: _coverWidth,
                      wideOverride: false,
                    ),
                    if (picked != null) const _PickedMark(),
                  ],
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.lead.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.body.copyWith(
                        fontSize: 15.5,
                        height: 1.25,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        'in $count ${count == 1 ? 'Quelle' : 'Quellen'}',
                        ...tags,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (picked != null)
                      _addFrom(picked)
                    else
                      Wrap(spacing: 6, runSpacing: 6, children: _chips(saved)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _chips(MediaItem? saved) {
    // The saved source leads, so it is never the one hidden behind "+2".
    final order = [
      ?saved,
      for (final m in title.items)
        if (!identical(m, saved)) m,
    ];
    final shown = order.length > _kMaxChips + 1
        ? order.take(_kMaxChips).toList()
        : order;
    return [
      for (final m in shown)
        _SourceChip(
          look: lookOf(m.sourceId),
          saved: identical(m, saved),
          // While picking, a chip belongs to the card: tapping it picks.
          onTap: picking ? null : () => onOpenSource(m),
        ),
      if (shown.length < order.length)
        _ChipShell(
          onTap: picking ? null : onTap,
          child: Text(
            '+${order.length - shown.length}',
            style: AppText.caption.copyWith(
              fontSize: 11.5,
              color: AppColors.textSecondary,
            ),
          ),
        ),
    ];
  }

  Widget _addFrom(MediaItem item) {
    final several = title.items.length > 1;
    final look = lookOf(item.sourceId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Hinzufügen aus',
          style: AppText.caption.copyWith(
            fontSize: 11.5,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 4),
        _ChipShell(
          accent: true,
          onTap: several ? onChangeSource : null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SourceIconTile(name: look.name, icon: look.icon, size: 18),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  look.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    fontSize: 13,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              if (several) ...[
                const SizedBox(width: 2),
                const Icon(
                  Icons.expand_more_rounded,
                  size: 18,
                  color: AppColors.textPrimary,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _PickedMark extends StatelessWidget {
  const _PickedMark();

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.accent, width: 2.5),
      ),
      child: const Icon(
        Icons.check_circle_rounded,
        color: Colors.white,
        size: 34,
      ),
    ),
  );
}

class _ChipShell extends StatelessWidget {
  const _ChipShell({required this.child, this.onTap, this.accent = false});

  final Widget child;
  final VoidCallback? onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) => Material(
    color: accent
        ? AppColors.accent.withValues(alpha: 0.2)
        : AppColors.surface2,
    borderRadius: BorderRadius.circular(9),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
        child: child,
      ),
    ),
  );
}

class _SourceChip extends StatelessWidget {
  const _SourceChip({required this.look, required this.saved, this.onTap});

  final SourceLook look;
  final bool saved;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => _ChipShell(
    accent: saved,
    onTap: onTap,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SourceIconTile(name: look.name, icon: look.icon, size: 18),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            look.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(
              fontSize: 11.5,
              color: saved ? AppColors.accent : AppColors.textPrimary,
            ),
          ),
        ),
        if (saved) ...[
          const SizedBox(width: 4),
          Icon(Icons.bookmark_rounded, size: 13, color: AppColors.accent),
        ],
      ],
    ),
  );
}

/// Every source [title] was found in. Returns the chosen entry, or null.
///
/// With [current] set it asks which source to add from and ticks that one;
/// without it, it asks which one to open and shows what is already saved.
Future<MediaItem?> showTitleSourcesSheet(
  BuildContext context, {
  required MergedTitle title,
  required SourceLook Function(String sourceId) lookOf,
  MediaItem? current,
}) {
  final index = LibraryIndex.instance;
  final saved = title.saved;
  final rows = [
    ?saved,
    for (final m in title.items)
      if (!identical(m, saved)) m,
  ];
  return showModalBottomSheet<MediaItem>(
    context: context,
    backgroundColor: AppColors.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: 12, bottom: 14),
                decoration: BoxDecoration(
                  color: AppColors.hairline,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title.lead.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.headline,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    current != null
                        ? 'Aus welcher Quelle hinzufügen?'
                        : 'in ${rows.length} Quellen gefunden',
                    style: AppText.caption,
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: AppColors.hairline),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                children: [
                  for (final m in rows)
                    _sourceRow(
                      ctx,
                      m,
                      lookOf(m.sourceId),
                      current: current,
                      state: index?.stateOf(m) ?? SavedState.none,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _sourceRow(
  BuildContext context,
  MediaItem m,
  SourceLook look, {
  required MediaItem? current,
  required SavedState state,
}) {
  final language = _languageName(look.lang);
  return ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 18),
    leading: SourceIconTile(name: look.name, icon: look.icon, size: 38),
    title: Text(
      look.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppText.body.copyWith(
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
      ),
    ),
    subtitle: language == null ? null : Text(language, style: AppText.caption),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (state != SavedState.none) _SavedLabel(state),
        const SizedBox(width: 6),
        if (current == null)
          const Icon(Icons.chevron_right_rounded, color: AppColors.textTertiary)
        else
          Icon(
            identical(m, current)
                ? Icons.radio_button_checked_rounded
                : Icons.radio_button_unchecked_rounded,
            color: identical(m, current)
                ? AppColors.accent
                : AppColors.textTertiary,
          ),
      ],
    ),
    onTap: () => Navigator.pop(context, m),
  );
}

class _SavedLabel extends StatelessWidget {
  const _SavedLabel(this.state);

  final SavedState state;

  @override
  Widget build(BuildContext context) {
    final saved = state == SavedState.saved;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: BoxDecoration(
        color: saved ? AppColors.accent : AppColors.surface2,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        saved ? 'Gespeichert' : 'Andere Quelle',
        style: AppText.caption.copyWith(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: saved ? Colors.white : AppColors.textSecondary,
        ),
      ),
    );
  }
}
