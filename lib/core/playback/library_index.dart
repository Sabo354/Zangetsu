import '../di/injector.dart';
import '../mode/content_mode.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import 'my_list.dart';

/// Whether a title is already in the library, seen from a search/browse row.
enum SavedState {
  /// Not saved.
  none,

  /// Exactly this entry (same source, same id).
  saved,

  /// The same title, but saved from a different source.
  otherSource,
}

/// Sabo: "is this already saved?" for search and browse, Mihon-style.
///
/// Posters ask this on every build, and [MyListStore.all] decodes the whole
/// list — so the titles are indexed once and only re-read after the list (or
/// the profile) actually changed.
class LibraryIndex {
  LibraryIndex(this._store);

  static LibraryIndex? _instance;

  /// Index over the registered [MyListStore], or null before startup wired it.
  static LibraryIndex? get instance {
    if (!sl.isRegistered<MyListStore>()) return null;
    final store = sl<MyListStore>();
    final current = _instance;
    if (current != null && identical(current._store, store)) return current;
    return _instance = LibraryIndex(store);
  }

  final MyListStore _store;

  Map<String, List<MediaItem>>? _byTitle;
  int? _revision;
  String? _profile;

  Map<String, List<MediaItem>> get _titles {
    final revision = _store.revision.value;
    final profile = _store.profileId;
    final cached = _byTitle;
    if (cached != null && _revision == revision && _profile == profile) {
      return cached;
    }
    final out = <String, List<MediaItem>>{};
    for (final m in _store.all()) {
      for (final key in _keysOf(m)) {
        (out[key] ??= []).add(m);
      }
    }
    _byTitle = out;
    _revision = revision;
    _profile = profile;
    return out;
  }

  SavedState stateOf(MediaItem m) {
    if (_store.contains(m)) return SavedState.saved;
    return duplicatesOf(m).isEmpty ? SavedState.none : SavedState.otherSource;
  }

  /// Saved entries with the same title from OTHER sources. Two entries of one
  /// source are two different works there (a remake, a coloured edition), so
  /// they never count as duplicates of each other.
  List<MediaItem> duplicatesOf(MediaItem m) {
    final titles = _titles;
    final out = <MediaItem>[];
    for (final key in _keysOf(m)) {
      for (final saved in titles[key] ?? const <MediaItem>[]) {
        if (saved.sourceId == m.sourceId || out.contains(saved)) continue;
        // Same name, but the catalogue ids say it is another work.
        if (m.malId != null && saved.malId != null && m.malId != saved.malId) {
          continue;
        }
        out.add(saved);
      }
    }
    return out;
  }

  /// Title keys, split by kind: a manga never matches its anime.
  static Set<String> _keysOf(MediaItem m) {
    final kind = libraryKindOf(m).name;
    return {
      for (final title in [m.title, m.englishTitle])
        if (title != null)
          if (normalizeTitle(title) case final t when t.isNotEmpty) '$kind:$t',
    };
  }
}

/// Reading sources name their kind in the id, which beats [MediaItem.type]:
/// older saved entries can carry a stale type.
ContentMode libraryKindOf(MediaItem m) {
  for (final mode in [ContentMode.manga, ContentMode.novel]) {
    if (sourceIdMatchesContentMode(m.sourceId, mode)) return mode;
  }
  return switch (m.type) {
    ProviderType.manga => ContentMode.manga,
    ProviderType.novel => ContentMode.novel,
    _ => ContentMode.anime,
  };
}
