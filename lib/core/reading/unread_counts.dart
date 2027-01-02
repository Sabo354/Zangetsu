import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive/hive.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:watch_app/core/hive/safe_box.dart';

import '../../features/home/cubit/my_list_cubit.dart';
import '../di/injector.dart';
import '../models/episode.dart';
import '../models/media_item.dart';
import '../playback/my_list.dart';
import '../models/provider_info.dart';
import '../playback/resume_store.dart';
import '../profiles/profile_scope.dart';
import '../profiles/viewer_profile.dart';
import '../repository/catalogue_repository.dart';
import '../zmode/zmode_ids.dart';
import 'library_updates.dart';
import 'read_store.dart';

/// A title the library update could not refresh, and why.
class UpdateFailure {
  const UpdateFailure(this.item, this.reason);
  final MediaItem item;
  final String reason;
}

/// Mihon-style unread counter for the library.
///
/// Remembers each saved title's chapter/episode id list (Hive box
/// [boxName]) and counts how many of them are not finished yet:
///  - manga / novel: chapters not finished in [ReadStore]
///  - anime / series: episodes not finished in [ResumeStore]
///
/// Lists are fetched from the title's source in the background (2 at a time)
/// when the library shows a title without a cached list, or when the cached
/// list is older than [maxAge]. Read/watch progress is local, so the numbers
/// update right away while reading.
class UnreadCounts extends ChangeNotifier {
  UnreadCounts._() {
    ReadStore.changes.addListener(
      () => _onProgressChanged(ReadStore.changedShows),
    );
    ResumeStore.changes.addListener(
      () => _onProgressChanged(ResumeStore.changedShows),
    );
  }

  static final UnreadCounts instance = UnreadCounts._();

  static const String boxName = 'unread_chapter_lists';
  static const Duration maxAge = Duration(hours: 6);
  static const int _parallel = 2;

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await openBoxSafely<Map>(boxName);
    }
  }

  Box<Map>? get _box =>
      Hive.isBoxOpen(boxName) ? Hive.box<Map>(boxName) : null;

  final Set<String> _inFlight = {};
  // Failed fetches wait a while before the next try, so a dead source isn't
  // hammered on every rebuild.
  final Map<String, int> _failedAt = {};
  static const Duration _retryAfter = Duration(minutes: 30);
  final List<MediaItem> _queue = [];
  int _running = 0;
  Timer? _debounce;

  String _key(MediaItem item) => '${item.sourceId}::${item.id}';

  /// Titles we can count: source-backed (not metadata-only `zm://`), and not
  /// one-shot movies.
  bool supports(MediaItem item) {
    if (item.url.isEmpty || ZmodeIds.isZ(item.url)) return false;
    return item.type != ProviderType.movie;
  }

  bool _isReading(MediaItem item) =>
      item.type == ProviderType.manga || item.type == ProviderType.novel;

  List<String>? _cachedIds(MediaItem item) {
    final raw = _box?.get(_key(item));
    if (raw == null) return null;
    final ids = raw['ids'];
    if (ids is! List) return null;
    return ids.map((e) => '$e').toList();
  }

  /// Stored chapter / episode ids of a title (null when unknown).
  List<String>? chapterIds(MediaItem item) => _cachedIds(item);

  bool _isFresh(MediaItem item) {
    final raw = _box?.get(_key(item));
    final at = (raw?['at'] as num?)?.toInt();
    if (at == null) return false;
    return DateTime.now().millisecondsSinceEpoch - at < maxAge.inMilliseconds;
  }

  /// Unread chapters (manga/novel) or unwatched episodes (anime/series) of
  /// one title. Null while the list is unknown.
  // Counted values, kept per title until that title changes (keeps library
  // rebuilds cheap: reading one chapter recounts one title, not every chapter
  // of the whole library).
  final Map<String, int?> _memo = {};
  String? _memoProfile;

  // Same shape as the stores' changedShows: reading progress is filed under
  // the title's id, watch progress under its url.
  String _memoKey(MediaItem item) =>
      '${item.sourceId}::${_isReading(item) ? item.id : item.url}';

  int? unreadFor(MediaItem item) {
    if (!supports(item)) return null;
    final profile = sl.isRegistered<ViewerProfileStore>()
        ? sl<ViewerProfileStore>().dataProfileId
        : kDefaultProfileId;
    if (profile != _memoProfile) {
      _memo.clear();
      _memoProfile = profile;
    }
    final key = _memoKey(item);
    if (_memo.containsKey(key)) return _memo[key];
    return _memo[key] = _countUnread(item);
  }

  /// Stores a title's chapter / episode ids and drops its old count.
  Future<void>? _store(MediaItem item, List<String> ids, int at) {
    final written = _box?.put(_key(item), {'ids': ids, 'at': at});
    _memo.remove(_memoKey(item));
    return written;
  }

  int? _countUnread(MediaItem item) {
    final ids = _cachedIds(item);
    if (ids == null) return null;
    return _isReading(item)
        ? sl<ReadStore>().unfinishedCount(item.sourceId, item.id, ids)
        : sl<ResumeStore>().unfinishedCount(item.sourceId, item.url, ids);
  }

  /// Same for a library row — a grouped series card sums its members.
  /// Falls back to the tracker's "behind" count for tracker lists.
  int? unreadForEntry(MyListEntry entry) {
    if (entry is SeriesCardEntry) {
      int? sum;
      for (final m in entry.memberItems) {
        final n = unreadFor(m);
        if (n != null) sum = (sum ?? 0) + n;
      }
      return sum;
    }
    return unreadFor(entry.item) ?? behindCount(entry);
  }

  /// Badge text for a library card: the number, or null when there is nothing
  /// unread / nothing known.
  String? badgeFor(MyListEntry entry) {
    final n = entry is SeriesCardEntry
        ? unreadForEntry(entry)
        : unreadFor(entry.item);
    if (n == null || n <= 0) return null;
    return '$n';
  }

  /// Make sure every shown title has a (fresh) list. Cheap to call on every
  /// build: titles already cached, queued or loading are skipped.
  void ensure(Iterable<MediaItem> items, {bool force = false}) {
    if (_box == null) return;
    var added = false;
    for (final item in items) {
      if (!supports(item)) continue;
      final key = _key(item);
      if (_inFlight.contains(key)) continue;
      if (!force && _isFresh(item)) continue;
      final failed = _failedAt[key];
      if (!force &&
          failed != null &&
          DateTime.now().millisecondsSinceEpoch - failed <
              _retryAfter.inMilliseconds) {
        continue;
      }
      _inFlight.add(key);
      _queue.add(item);
      added = true;
    }
    if (added) _pump();
  }

  void ensureForEntries(Iterable<MyListEntry> entries, {bool force = false}) {
    ensure([
      for (final e in entries)
        if (e is SeriesCardEntry) ...e.memberItems else e.item,
    ], force: force);
  }

  void _pump() {
    while (_running < _parallel && _queue.isNotEmpty) {
      final item = _queue.removeAt(0);
      _running++;
      unawaited(
        _fetch(item).whenComplete(() {
          _running--;
          _inFlight.remove(_key(item));
          _pump();
        }),
      );
    }
  }

  /// Loads [item]'s list from its source. Null on success, else a short
  /// German reason that the library update shows for the title.
  Future<String?> _fetch(
    MediaItem item, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    try {
      final episodes = await sl<CatalogueRepository>()
          .episodes(item.url, sourceId: item.sourceId)
          .timeout(timeout);
      // An empty answer is usually a hiccup, not "the title lost every
      // chapter" — keep the old list then.
      if (episodes.isEmpty && _cachedIds(item) != null) {
        _failedAt[_key(item)] = DateTime.now().millisecondsSinceEpoch;
        return 'Quelle lieferte keine Kapitel (alte Liste behalten)';
      }
      _failedAt.remove(_key(item));
      _logNew(item, episodes);
      final ids = [for (final e in episodes) e.id];
      // Most refreshes find the list as it was. Nothing on screen depends on
      // the time stamp, so only a changed list redraws the library.
      final changed = !listEquals(_cachedIds(item), ids);
      await _store(item, ids, DateTime.now().millisecondsSinceEpoch);
      if (changed) _notifySoon();
      return null;
    } catch (e) {
      _failedAt[_key(item)] = DateTime.now().millisecondsSinceEpoch;
      debugPrint('[unread] could not load list for ${item.title}: $e');
      return describeError(e);
    }
  }

  /// Turns a fetch error into something readable.
  static String describeError(Object e) {
    if (e is TimeoutException) return 'Zeitüberschreitung – Quelle antwortet nicht';
    var raw = '$e';
    if (e is PlatformException) {
      raw = [e.message, e.details].whereType<Object>().join(' ');
      if (raw.trim().isEmpty) raw = e.code;
    }
    final low = raw.toLowerCase();
    String? hint;
    if (low.contains('cloudflare') || RegExp(r'\b(403|503)\b').hasMatch(low)) {
      hint = 'Zugriff blockiert (Cloudflare?) – Titel einmal in WebView öffnen';
    } else if (RegExp(r'\b404\b').hasMatch(low)) {
      hint = 'Titel nicht gefunden (404) – evtl. migrieren';
    } else if (RegExp(r'\b429\b').hasMatch(low)) {
      hint = 'Zu viele Anfragen (429) – später erneut versuchen';
    } else if (low.contains('unknownhost') ||
        low.contains('failed host lookup') ||
        low.contains('socket') ||
        low.contains('connection')) {
      hint = 'Keine Verbindung zur Quelle';
    } else if (low.contains('not installed') ||
        low.contains('no provider') ||
        (low.contains('not found') && low.contains('source'))) {
      hint = 'Quelle nicht installiert/aktiv';
    }
    var detail = raw.replaceFirst(RegExp(r'^(Exception|Error):\s*'), '').trim();
    if (detail.length > 160) detail = '${detail.substring(0, 160)}…';
    if (hint == null) return detail.isEmpty ? 'Unbekannter Fehler' : detail;
    return detail.isEmpty ? hint : '$hint\n$detail';
  }

  /// Progress of a manual library update (0..1), null when none is running.
  final ValueNotifier<double?> updateProgress = ValueNotifier(null);
  bool get isUpdating => updateProgress.value != null;

  /// Titles the last manual update could not refresh, with the reason.
  /// Empty when everything worked (or no update ran yet).
  final ValueNotifier<List<UpdateFailure>> lastFailures = ValueNotifier(
    const [],
  );

  // Manual update tuning: several sources at once, but only a few requests
  // per source so no site rate-limits / blocks us. Each title gets a second
  // try before it counts as failed.
  static const int _updateParallel = 8;
  static const int _perSource = 3;
  static const Duration _updateTimeout = Duration(seconds: 30);
  static const Duration _retryDelay = Duration(seconds: 2);

  // Android: a foreground service ("Bibliothek wird aktualisiert") keeps the
  // app alive while an update runs, like Mihon, so it goes on when the app is
  // left or swiped away. Its "Abbrechen" button calls [cancelUpdate].
  static const MethodChannel _native = MethodChannel('zangetsu/library_update');
  bool _nativeHooked = false;
  bool _cancelRequested = false;

  /// Stops a running manual update after the titles already in progress.
  void cancelUpdate() {
    if (isUpdating) _cancelRequested = true;
  }

  bool get _useService =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> _nativeCall(String method, [Map<String, Object?>? args]) async {
    if (!_useService) return;
    if (!_nativeHooked) {
      _nativeHooked = true;
      _native.setMethodCallHandler((call) async {
        if (call.method == 'cancel') cancelUpdate();
        return null;
      });
    }
    try {
      await _native.invokeMethod<Object?>(method, args);
    } catch (_) {
      // Older build without the service / TV: update just runs in the app.
    }
  }

  /// Manual library update (pull-to-refresh / menu button), like Mihon's
  /// "Update library": re-reads every given title's chapter / episode list
  /// right now. Up to [_updateParallel] at once, at most [_perSource] per
  /// source; a failed title is retried once at the end.
  ///
  /// Returns how many titles were updated, how many new chapters/episodes
  /// turned up, and how many could not be refreshed (details in
  /// [lastFailures]). Null when an update is already running.
  Future<({int titles, int newItems, int failed})?> updateNow(
    Iterable<MediaItem> items,
  ) async {
    if (isUpdating || _box == null) return null;
    final seen = <String>{};
    final todo = [
      for (final item in items)
        if (supports(item) && seen.add(_key(item))) item,
    ];
    if (todo.isEmpty) {
      lastFailures.value = const [];
      return (titles: 0, newItems: 0, failed: 0);
    }
    updateProgress.value = 0;
    _cancelRequested = false;
    var done = 0, newItems = 0;
    final errors = <String, UpdateFailure>{};
    if (_useService) {
      // Without it Android 13+ hides the progress notification (the update
      // still keeps running in the background).
      unawaited(Permission.notification.isDenied.then((denied) async {
        if (denied) await Permission.notification.request();
      }).catchError((_) {}));
    }
    unawaited(_nativeCall('start', {'total': todo.length}));
    // Notification updates at most ~3x a second (Android drops faster ones).
    var lastNotify = 0;
    void notifyNative(String title) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastNotify < 300 && done < todo.length) return;
      lastNotify = now;
      unawaited(_nativeCall('progress', {
        'done': done,
        'total': todo.length,
        'title': title,
      }));
    }

    // Round-robin over the sources, so a big source doesn't hold back the
    // others and every source runs from the start.
    final bySource = <String, List<MediaItem>>{};
    for (final item in todo) {
      (bySource[item.sourceId] ??= []).add(item);
    }
    final queue = <MediaItem>[];
    for (var i = 0; queue.length < todo.length; i++) {
      for (final list in bySource.values) {
        if (i < list.length) queue.add(list[i]);
      }
    }

    Future<void> runOne(MediaItem item, {required bool countDone}) async {
      final key = _key(item);
      _inFlight.add(key);
      try {
        final before = _cachedIds(item)?.toSet();
        final err = await _fetch(item, timeout: _updateTimeout);
        if (err != null) {
          errors[key] = UpdateFailure(item, err);
        } else {
          errors.remove(key);
          if (before != null) {
            final after = _cachedIds(item) ?? const <String>[];
            newItems += after.where((id) => !before.contains(id)).length;
          }
        }
      } finally {
        _inFlight.remove(key);
        if (countDone) {
          done++;
          updateProgress.value = done / todo.length * 0.95;
          notifyNative(item.title);
        }
      }
    }

    Future<void> runAll(List<MediaItem> list, {required bool first}) async {
      final running = <String, int>{};
      final waiting = List<MediaItem>.of(list);
      final active = <Future<void>>{};
      while (waiting.isNotEmpty || active.isNotEmpty) {
        // Cancelled: start nothing new, let the running ones finish.
        if (_cancelRequested) waiting.clear();
        // Start whatever fits: global cap + per-source cap.
        var i = 0;
        while (active.length < _updateParallel && i < waiting.length) {
          final item = waiting[i];
          final n = running[item.sourceId] ?? 0;
          if (n >= _perSource) {
            i++;
            continue;
          }
          waiting.removeAt(i);
          running[item.sourceId] = n + 1;
          late final Future<void> f;
          f = runOne(item, countDone: first).whenComplete(() {
            running[item.sourceId] = (running[item.sourceId] ?? 1) - 1;
            active.remove(f);
          });
          active.add(f);
        }
        if (active.isEmpty) break;
        await Future.any(active);
      }
    }

    try {
      await runAll(queue, first: true);
      // Second chance for what failed (hiccups, short rate limits).
      if (errors.isNotEmpty && !_cancelRequested) {
        final again = [for (final f in errors.values) f.item];
        await Future<void>.delayed(_retryDelay);
        await runAll(again, first: false);
      }
    } finally {
      unawaited(_nativeCall('finish', {
        'titles': todo.length,
        'newItems': newItems,
        'failed': errors.length,
        'canceled': _cancelRequested,
      }));
      _cancelRequested = false;
      updateProgress.value = null;
      lastFailures.value = List.unmodifiable(
        errors.values.toList()
          ..sort((a, b) => a.item.title.toLowerCase().compareTo(
                b.item.title.toLowerCase(),
              )),
      );
      notifyListeners();
    }
    return (titles: todo.length, newItems: newItems, failed: errors.length);
  }

  /// Takes the chapter / episode list the detail page just loaded, so the
  /// library count matches it without another network call. Writes only
  /// when the list actually changed.
  void remember(MediaItem item, List<Episode> episodes) {
    if (!supports(item) || _box == null) return;
    // Only titles in the library are counted (and logged as updates).
    if (!sl.isRegistered<MyListStore>() || !sl<MyListStore>().contains(item)) {
      return;
    }
    final list = [for (final e in episodes) e.id];
    if (list.isEmpty) return;
    final old = _cachedIds(item);
    if (old != null && listEquals(old, list) && _isFresh(item)) return;
    _logNew(item, episodes);
    unawaited(_store(item, list, DateTime.now().millisecondsSinceEpoch));
    _notifySoon();
  }

  /// Starts a title's count from a known chapter list (e.g. a Mihon backup)
  /// when nothing is cached yet. Marked stale, so the next update still
  /// fetches the live list — and anything newer shows up as news.
  /// [seed] for many titles in one batch write (backup import).
  Future<void> seedMany(Map<MediaItem, List<String>> lists) async {
    final box = _box;
    if (box == null) return;
    final writes = <String, Map>{};
    for (final e in lists.entries) {
      if (!supports(e.key) || e.value.isEmpty) continue;
      if (_cachedIds(e.key) != null) continue;
      writes[_key(e.key)] = {'ids': e.value, 'at': 0};
    }
    if (writes.isEmpty) return;
    await box.putAll(writes);
    _memo.clear();
    _notifySoon();
  }

  void seed(MediaItem item, List<String> ids) {
    if (!supports(item) || _box == null || ids.isEmpty) return;
    if (_cachedIds(item) != null) return;
    unawaited(_store(item, ids, 0));
    _notifySoon();
  }

  /// Writes chapters / episodes that weren't in the cached list into the
  /// Updates history. The first list of a title is the baseline, not news.
  void _logNew(MediaItem item, List<Episode> episodes) {
    final before = _cachedIds(item)?.toSet();
    if (before == null) return;
    final added = [
      for (final e in episodes)
        if (!before.contains(e.id)) e,
    ];
    if (added.isEmpty) return;
    LibraryUpdates.instance.record(item, added);
  }

  void _onProgressChanged(Set<String> shows) {
    // No titles named (a restored backup): count everything again.
    if (shows.isEmpty) {
      _memo.clear();
    } else {
      shows.forEach(_memo.remove);
    }
    _notifySoon();
  }

  void _notifySoon() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), notifyListeners);
  }
}
