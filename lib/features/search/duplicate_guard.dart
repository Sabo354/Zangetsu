import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/mode/content_mode.dart';
import '../../core/models/media_item.dart';
import '../../core/playback/category_store.dart';
import '../../core/playback/library_index.dart';
import '../../core/repository/source_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/global_messenger.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../l10n/l10n.dart';
import '../detail/detail_screen.dart';
import '../migrate/migrate_screen.dart';

/// Sabo: the Mihon-style "you already have this" warnings for a title that is
/// saved from a different source.

String _sourceNameOf(MediaItem m) {
  if (m.sourceId == ZmodeIds.sourceId) return m.savedFrom ?? 'Zangetsu';
  return sl.isRegistered<SourceRepository>()
      ? sl<SourceRepository>().displayName(m.sourceId)
      : m.sourceId;
}

String _whereSaved(MediaItem m) {
  final source = _sourceNameOf(m);
  if (!sl.isRegistered<CategoryStore>()) return source;
  final store = sl<CategoryStore>();
  final ids = store.categoriesOf(m);
  final names = [
    for (final c in store.all())
      if (ids.contains(c.id)) c.name,
  ];
  return names.isEmpty ? source : '$source · ${names.join(', ')}';
}

/// Migrating matches chapters, so it needs a real reading source at both ends.
bool _canMigrate(MediaItem from, MediaItem to) =>
    libraryKindOf(to) != ContentMode.anime &&
    from.sourceId != ZmodeIds.sourceId &&
    to.sourceId != ZmodeIds.sourceId;

enum _Choice { add, open, migrate }

/// Asks before [item] becomes a second entry of a title already saved from
/// another source. True when it should be added (always, if there is none).
Future<bool> confirmNotDuplicate(BuildContext context, MediaItem item) async {
  final found = LibraryIndex.instance?.duplicatesOf(item) ?? const [];
  if (found.isEmpty) return true;
  final old = found.first;
  final picked = await showDialog<_Choice>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text('Schon gespeichert', style: AppText.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '„${old.title}“ hast du schon aus einer anderen Quelle:',
            style: AppText.body,
          ),
          const SizedBox(height: 8),
          for (final m in found.take(4))
            Text(
              '• ${_whereSaved(m)}',
              style: AppText.body.copyWith(color: AppColors.textPrimary),
            ),
        ],
      ),
      actionsOverflowButtonSpacing: 4,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(ctx.l10n.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, _Choice.open),
          child: const Text('Gespeicherten öffnen'),
        ),
        if (_canMigrate(old, item))
          TextButton(
            onPressed: () => Navigator.pop(ctx, _Choice.migrate),
            child: const Text('Hierher migrieren'),
          ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.accent),
          onPressed: () => Navigator.pop(ctx, _Choice.add),
          child: const Text('Trotzdem hinzufügen'),
        ),
      ],
    ),
  );
  if (!context.mounted) return false;
  switch (picked) {
    case _Choice.add:
      return true;
    case _Choice.open:
      await Navigator.of(context).push(DetailScreen.route(old));
    case _Choice.migrate:
      await MigrateScreen.openFor(context, old, item);
    case null:
      break;
  }
  return false;
}

/// Short notice when a title is opened that is saved from another source.
void showDuplicateHint(BuildContext context, MediaItem item) {
  final found = LibraryIndex.instance?.duplicatesOf(item) ?? const [];
  if (found.isEmpty) return;
  final old = found.first;
  showGlobalSnack(
    'Schon gespeichert: ${_whereSaved(old)}',
    actionLabel: 'Öffnen',
    duration: const Duration(seconds: 4),
    onAction: () {
      if (context.mounted) Navigator.of(context).push(DetailScreen.route(old));
    },
  );
}
