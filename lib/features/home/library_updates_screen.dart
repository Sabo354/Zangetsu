import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/cache/app_image_cache.dart';
import '../../core/di/injector.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/category_store.dart';
import '../../core/mode/content_mode.dart';
import '../../core/playback/my_list.dart';
import '../../core/ui/global_messenger.dart';
import '../../core/reading/library_updates.dart';
import '../../core/reading/unread_counts.dart';
import '../../core/reading/read_store.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../detail/detail_screen.dart';
import 'update_failures_sheet.dart';

enum _UpdatesFilter { all, reading, video }

/// "Neuigkeiten": every new chapter / episode the library found, newest
/// first and grouped by day — like the Updates tab in Mihon / Komikku.
class LibraryUpdatesScreen extends StatefulWidget {
  const LibraryUpdatesScreen({
    super.key,
    this.startOnReading = true,
    this.onUpdateAll,
    this.asTab = false,
  });

  /// Shown as its own tab in the bottom bar (no back button; updates the
  /// whole library itself).
  final bool asTab;

  /// Checks the whole library (all categories) for new chapters.
  final Future<void> Function()? onUpdateAll;

  /// Opens on the manga side when coming from the manga library.
  final bool startOnReading;

  @override
  State<LibraryUpdatesScreen> createState() => _LibraryUpdatesScreenState();
}

class _LibraryUpdatesScreenState extends State<LibraryUpdatesScreen> {
  late _UpdatesFilter _filter = widget.startOnReading
      ? _UpdatesFilter.reading
      : _UpdatesFilter.video;

  @override
  void initState() {
    super.initState();
    ReadStore.changes.addListener(_onChange);
    ResumeStore.changes.addListener(_onChange);
    // Opening the screen counts as having seen everything in it.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(LibraryUpdates.instance.markAllSeen()),
    );
  }

  @override
  void dispose() {
    ReadStore.changes.removeListener(_onChange);
    ResumeStore.changes.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  /// The whole library of this profile (used when shown as a tab).
  Future<void> _updateAll() async {
    if (widget.onUpdateAll != null) return widget.onUpdateAll!();
    final items = sl<MyListStore>().all();
    showGlobalSnack('Bibliothek wird aktualisiert (${items.length} Titel) …');
    final r = await UnreadCounts.instance.updateNow(items);
    if (r == null) return;
    reportLibraryUpdate(r);
  }

  Future<void> _toggleDone(LibraryUpdate u) async {
    final done = _isDone(u);
    if (u.isReading) {
      await sl<ReadStore>()
          .setRead(u.item.sourceId, u.item.id, u.episodeId, read: !done);
    } else {
      await sl<ResumeStore>().setWatched(
        u.item.sourceId,
        u.item.url,
        u.episodeId,
        watched: !done,
      );
    }
  }

  bool _isDone(LibraryUpdate u) {
    if (u.isReading) {
      return sl<ReadStore>().finished(u.item.sourceId, u.item.id, u.episodeId);
    }
    return sl<ResumeStore>()
            .get(u.item.sourceId, u.item.url, u.episodeId)
            ?.finished ??
        false;
  }

  String _dayLabel(DateTime d) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Heute';
    if (diff == 1) return 'Gestern';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year}';
  }


  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Verlauf leeren?'),
        content: const Text(
          'Alle Einträge in den Neuigkeiten werden gelöscht. '
          'Deine Bibliothek und dein Lesefortschritt bleiben erhalten.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Abbrechen'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Leeren'),
          ),
        ],
      ),
    );
    if (ok == true) await LibraryUpdates.instance.clear();
  }

  /// Which categories show up here (Manga and Anime separately).
  Future<void> _pickCategories() async {
    final cats = sl<CategoryStore>().all().toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    final reading = [
      for (final c in cats)
        if (c.kind == ContentMode.manga.name || c.kind == ContentMode.novel.name)
          c,
    ];
    final video = [
      for (final c in cats)
        if (c.kind == null || c.kind == ContentMode.anime.name) c,
    ];
    final hidden = {...LibraryUpdates.instance.hiddenCategories};
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Widget tile(String id, String name) => CheckboxListTile(
                dense: true,
                value: !hidden.contains(id),
                activeColor: AppColors.accent,
                title: Text(name),
                onChanged: (v) {
                  setLocal(() {
                    if (v == true) {
                      hidden.remove(id);
                    } else {
                      hidden.add(id);
                    }
                  });
                  LibraryUpdates.instance.setHiddenCategories(hidden);
                },
              );
          Widget head(String t) => Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 2),
                child: Text(
                  t,
                  style: AppText.caption.copyWith(
                    color: AppColors.accent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              );
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.8,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                    child: Text('Was in den Neuigkeiten erscheint',
                        style: AppText.title),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Text(
                      'Abgehakte Kategorien werden gezeigt. Gilt für dieses '
                      'Profil; auch die Zahl am Glocken-Knopf zählt nur diese.',
                      style: AppText.caption,
                    ),
                  ),
                  if (reading.isNotEmpty) head('MANGA & ROMANE'),
                  for (final c in reading) tile(c.id, c.name),
                  if (video.isNotEmpty) head('ANIME & SERIEN'),
                  for (final c in video) tile(c.id, c.name),
                  head('SONSTIGES'),
                  tile(LibraryUpdates.noCategory, 'Ohne Kategorie'),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        automaticallyImplyLeading: !widget.asTab,
        titleSpacing: widget.asTab ? 20 : null,
        title: Text(
          widget.asTab ? 'Neues' : 'Neuigkeiten',
          style: AppText.headline.copyWith(fontWeight: FontWeight.w800),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: ValueListenableBuilder<double?>(
            valueListenable: UnreadCounts.instance.updateProgress,
            builder: (context, p, _) => p == null
                ? const SizedBox(height: 3)
                : LinearProgressIndicator(
                    value: p,
                    minHeight: 3,
                    color: AppColors.accent,
                    backgroundColor: AppColors.surface2,
                  ),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Alles aktualisieren',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => unawaited(_updateAll()),
          ),
          // Titles the last update could not refresh → tap for the list.
          ValueListenableBuilder<List<UpdateFailure>>(
            valueListenable: UnreadCounts.instance.lastFailures,
            builder: (context, failed, _) => failed.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: 'Nicht aktualisiert (${failed.length})',
                    icon: Badge(
                      label: Text('${failed.length}'),
                      child: const Icon(
                        Icons.error_outline_rounded,
                        color: Colors.orangeAccent,
                      ),
                    ),
                    onPressed: () => showUpdateFailures(context),
                  ),
          ),
          ListenableBuilder(
            listenable: LibraryUpdates.instance,
            builder: (context, _) => IconButton(
              tooltip: 'Kategorien auswählen',
              icon: Icon(
                Icons.filter_list_rounded,
                color: LibraryUpdates.instance.hiddenCategories.isEmpty
                    ? null
                    : AppColors.accent,
              ),
              onPressed: _pickCategories,
            ),
          ),
          IconButton(
            tooltip: 'Verlauf leeren',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: _confirmClear,
          ),
        ],
      ),
      body: RefreshIndicator(
        color: AppColors.accent,
        backgroundColor: AppColors.surface,
        notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
        onRefresh: () async {
          unawaited(_updateAll());
        },
        child: _body(),
      ),
    );
  }

  Widget _body() {
    return ListenableBuilder(
        listenable: LibraryUpdates.instance,
        builder: (context, _) {
          final all = LibraryUpdates.instance.all();
          final shown = [
            for (final u in all)
              if (_filter == _UpdatesFilter.all ||
                  (_filter == _UpdatesFilter.reading) == u.isReading)
                u,
          ];
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Row(
                  children: [
                    _chip('Manga', _UpdatesFilter.reading),
                    const SizedBox(width: 8),
                    _chip('Anime & Serien', _UpdatesFilter.video),
                    const SizedBox(width: 8),
                    _chip('Alle', _UpdatesFilter.all),
                  ],
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? _empty()
                    : ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.only(
                          bottom: MediaQuery.paddingOf(context).bottom +
                              (widget.asTab ? 110 : 24),
                        ),
                        itemCount: shown.length,
                        itemBuilder: (context, i) {
                          final u = shown[i];
                          final header =
                              i == 0 ||
                              _dayLabel(shown[i - 1].foundAt) !=
                                  _dayLabel(u.foundAt);
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (header) _dayHeader(shown, i),
                              _row(u),
                            ],
                          );
                        },
                      ),
              ),
            ],
          );
        },
      );
  }

  Widget _chip(String label, _UpdatesFilter value) {
    final selected = _filter == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      selectedColor: AppColors.accent,
      backgroundColor: AppColors.surface2,
      side: BorderSide.none,
      labelStyle: AppText.caption.copyWith(
        color: selected ? Colors.white : AppColors.textSecondary,
        fontWeight: FontWeight.w700,
      ),
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Widget _empty() => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(
        'Noch keine Neuigkeiten.\n\n'
        'Zieh in der Bibliothek nach unten oder tippe auf '
        '„Bibliothek aktualisieren“ – neue Kapitel und Folgen erscheinen dann hier.',
        textAlign: TextAlign.center,
        style: AppText.body.copyWith(color: AppColors.textTertiary),
      ),
    ),
  );

  Widget _dayHeader(List<LibraryUpdate> shown, int i) {
    final label = _dayLabel(shown[i].foundAt);
    var count = 0;
    for (var j = i; j < shown.length; j++) {
      if (_dayLabel(shown[j].foundAt) != label) break;
      count++;
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      child: Row(
        children: [
          Text(
            label,
            style: AppText.title.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.accent,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              '$count',
              style: AppText.caption.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Mihon-style row: cover, title, "● Kapitel 190" (dot = unread), read
  /// rows dimmed; the circle on the right marks read / unread.
  Widget _row(LibraryUpdate u) {
    final done = _isDone(u);
    final cover = u.item.cover;
    final titleColor = done ? AppColors.textTertiary : AppColors.textPrimary;
    return InkWell(
      onTap: () => Navigator.push(context, DetailScreen.route(u.item)),
      onLongPress: () => unawaited(_toggleDone(u)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 7),
        child: Row(
          children: [
            Opacity(
              opacity: done ? 0.55 : 1,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 54,
                  height: 76,
                  child: cover == null || cover.isEmpty
                      ? Container(color: AppColors.surface2)
                      : CachedNetworkImage(
                          imageUrl: cover,
                          cacheManager: AppImageCache.manager,
                          httpHeaders: u.item.coverHeaders,
                          memCacheWidth: 160,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) =>
                              Container(color: AppColors.surface2),
                        ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    u.item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body.copyWith(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                      color: titleColor,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      if (!done) ...[
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: AppColors.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          u.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.body.copyWith(
                            color: done
                                ? AppColors.textTertiary
                                : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: done ? 'Als ungelesen markieren' : 'Als gelesen markieren',
              onPressed: () => unawaited(_toggleDone(u)),
              icon: Icon(
                done
                    ? Icons.check_circle_rounded
                    : Icons.check_circle_outline_rounded,
                size: 28,
                color: done ? AppColors.textTertiary : AppColors.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
