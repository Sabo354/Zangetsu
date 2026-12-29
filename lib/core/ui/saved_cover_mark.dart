import 'package:flutter/material.dart';

import '../di/injector.dart';
import '../models/media_item.dart';
import '../playback/library_index.dart';
import '../playback/my_list.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// Mihon-style "already in your library" mark over a search/browse cover:
/// a saved title is dimmed with a "Gespeichert" chip; one that is saved from a
/// different source only gets the quieter "Andere Quelle" chip.
///
/// Fills its parent [Stack]; follows the list live, so adding a title marks it
/// without a refresh.
class SavedCoverMark extends StatelessWidget {
  const SavedCoverMark({
    super.key,
    required this.item,
    this.belowBadges = false,
  });

  final MediaItem item;

  /// The card's top corners are taken; sit on the line under them.
  final bool belowBadges;

  @override
  Widget build(BuildContext context) {
    final index = LibraryIndex.instance;
    if (index == null) return const SizedBox.shrink();
    return ValueListenableBuilder<int>(
      valueListenable: sl<MyListStore>().revision,
      builder: (context, _, _) {
        final state = index.stateOf(item);
        if (state == SavedState.none) return const SizedBox.shrink();
        final saved = state == SavedState.saved;
        return IgnorePointer(
          child: Container(
            color: saved ? Colors.black.withValues(alpha: 0.45) : null,
            padding: EdgeInsets.fromLTRB(6, belowBadges ? 30 : 6, 6, 0),
            alignment: Alignment.topLeft,
            // Shrinks on a narrow cover rather than cutting the word off.
            child: FittedBox(fit: BoxFit.scaleDown, child: _chip(saved)),
          ),
        );
      },
    );
  }

  Widget _chip(bool saved) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
    decoration: BoxDecoration(
      color: saved ? AppColors.accent : Colors.black.withValues(alpha: 0.72),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          saved ? Icons.bookmark_rounded : Icons.bookmarks_outlined,
          size: 11,
          color: Colors.white,
        ),
        const SizedBox(width: 3),
        Text(
          saved ? 'Gespeichert' : 'Andere Quelle',
          maxLines: 1,
          style: TextStyle(
            fontFamily: AppText.fontFamily,
            fontFamilyFallback: AppText.fontFamilyFallback,
            fontSize: 10,
            height: 1.1,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ],
    ),
  );
}
