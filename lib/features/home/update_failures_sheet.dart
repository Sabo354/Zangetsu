import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/models/media_item.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/reading/unread_counts.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/global_messenger.dart';
import '../detail/detail_screen.dart';

/// Shows the summary of a finished library update. When titles failed, the
/// snack gets a "Details" button that lists them with the reason.
void reportLibraryUpdate(
  ({int titles, int newItems, int failed, int skipped}) r, {
  String what = 'Bibliothek',
  bool? reading,
}) {
  final String news;
  if (r.newItems == 0) {
    news = reading == null
        ? 'Keine neuen Kapitel oder Folgen'
        : reading
            ? 'Keine neuen Kapitel'
            : 'Keine neuen Folgen';
  } else {
    final unit = reading == null
        ? 'neue'
        : reading
            ? (r.newItems == 1 ? 'neues Kapitel' : 'neue Kapitel')
            : (r.newItems == 1 ? 'neue Folge' : 'neue Folgen');
    news = '${r.newItems} $unit';
  }
  final ok = r.titles - r.failed;
  final failed = r.failed == 0 ? '' : ' · ${r.failed} fehlgeschlagen';
  final skipped = r.skipped == 0 ? '' : ' · ${r.skipped} übersprungen';
  final tail = r.newItems > 0 && r.failed == 0 ? ' · siehe Neuigkeiten' : '';
  showGlobalSnack(
    '$what aktualisiert ($ok/${r.titles}): $news$failed$skipped$tail',
    actionLabel: r.failed > 0 ? 'Details' : null,
    onAction: r.failed > 0 ? showUpdateFailures : null,
  );
}

/// Bottom sheet listing the titles the last library update could not
/// refresh, with source and reason. Tap opens the title; "Erneut versuchen"
/// re-checks only those.
void showUpdateFailures([BuildContext? context]) {
  final ctx = context ?? rootNavigatorKey.currentContext;
  if (ctx == null) return;
  unawaited(
    showModalBottomSheet<void>(
      context: ctx,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => const _FailuresSheet(),
    ),
  );
}

class _FailuresSheet extends StatelessWidget {
  const _FailuresSheet();

  String _source(MediaItem item) {
    try {
      return sl<CatalogueRepository>().displayName(item.sourceId);
    } catch (_) {
      return item.sourceId;
    }
  }

  Future<void> _retry(BuildContext context, List<UpdateFailure> list) async {
    final counts = UnreadCounts.instance;
    if (counts.isUpdating) {
      showGlobalSnack('Bibliothek wird schon aktualisiert …');
      return;
    }
    Navigator.pop(context);
    showGlobalSnack('${list.length} Titel werden erneut geprüft …');
    final r = await counts.updateNow(
      [for (final f in list) f.item],
      applySkips: false,
    );
    if (r == null) return;
    reportLibraryUpdate(r, what: 'Erneuter Versuch');
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.75,
        ),
        child: ValueListenableBuilder<List<UpdateFailure>>(
          valueListenable: UnreadCounts.instance.lastFailures,
          builder: (context, list, _) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                  child: Text(
                    list.isEmpty
                        ? 'Alles aktualisiert'
                        : '${list.length} Titel nicht aktualisiert',
                    style: AppText.title.copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                if (list.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                    child: Text(
                      'Beim letzten Update gab es keine Fehler.',
                      style: AppText.body.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  )
                else ...[
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const Divider(
                        height: 1,
                        color: AppColors.hairline,
                      ),
                      itemBuilder: (context, i) {
                        final f = list[i];
                        return ListTile(
                          leading: const Icon(
                            Icons.error_outline_rounded,
                            color: Colors.orangeAccent,
                          ),
                          title: Text(
                            f.item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${_source(f.item)}\n${f.reason}',
                            style: AppText.caption.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                          isThreeLine: true,
                          onTap: () => Navigator.push(
                            context,
                            DetailScreen.route(f.item),
                          ),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.accent,
                      ),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Erneut versuchen'),
                      onPressed: () => unawaited(_retry(context, list)),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Settings sheet: which titles a library update may skip (like Mihon's
/// "Einschränkungen"). Everything off = every title is checked.
void showUpdateSkipSettings(BuildContext context) {
  final counts = UnreadCounts.instance;
  final skips = {...counts.updateSkips};
  unawaited(
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 2),
                child: Text(
                  'Bibliothek-Update',
                  style: AppText.title.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Text(
                  'Übersprungene Titel werden nicht geprüft – das macht das '
                  'Update schneller. Alles aus = alles wird geprüft.',
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              for (final s in UpdateSkip.values)
                SwitchListTile(
                  value: skips.contains(s),
                  activeThumbColor: AppColors.accent,
                  title: Text(s.label),
                  subtitle: Text(
                    s.hint,
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  onChanged: (v) {
                    setLocal(() => v ? skips.add(s) : skips.remove(s));
                    unawaited(counts.setUpdateSkips(skips));
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    ),
  );
}
