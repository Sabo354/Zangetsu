import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:background_downloader/background_downloader.dart';
import 'package:path_provider/path_provider.dart';

import '../cache/detail_disk_cache.dart';
import '../di/injector.dart';
import '../models/episode.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import '../playback/category_store.dart';
import '../playback/my_list.dart';
import '../playback/resume_store.dart';
import '../reading/read_store.dart';
import '../reading/unread_counts.dart';

/// Result of [MihonBackupExport.run].
class MihonExportResult {
  MihonExportResult({
    required this.path,
    required this.manga,
    required this.anime,
    required this.skipped,
    required this.categories,
  });
  final String? path;
  final int manga;
  final int anime;
  final int skipped;
  final int categories;
}

/// Writes the active profile's library as a Mihon / Aniyomi backup
/// (`.tachibk`: gzip + protobuf) — titles, categories and read / watched
/// chapters. AnymeX (and Mihon, Komikku, Aniyomi) restore this format.
///
/// Only titles from Mihon manga extensions (`mihon:`) and Aniyomi anime
/// extensions (`ani:`) can be written: those formats address a title by
/// the extension's numeric source id + url, which other source kinds lack.
class MihonBackupExport {
  static Future<MihonExportResult> run() async {
    final items = sl<MyListStore>().all();
    final cats = sl<CategoryStore>();
    final allCats = cats.all().toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    final mangaCats = [
      for (final c in allCats)
        if (c.kind == null || c.kind == 'manga' || c.kind == 'novel') c,
    ];
    final animeCats = [
      for (final c in allCats)
        if (c.kind == null || c.kind == 'anime' || c.kind == 'movie') c,
    ];
    final mangaOrder = {
      for (var i = 0; i < mangaCats.length; i++) mangaCats[i].id: i,
    };
    final animeOrder = {
      for (var i = 0; i < animeCats.length; i++) animeCats[i].id: i,
    };

    final out = _W();
    final sources = <int, String>{};
    final animeSources = <int, String>{};
    var manga = 0, anime = 0, skipped = 0;
    final read = sl<ReadStore>();
    final resume = sl<ResumeStore>();

    for (final m in items) {
      final isManga = m.type == ProviderType.manga &&
          m.sourceId.startsWith('mihon:');
      final isAnime = m.sourceId.startsWith('ani:') &&
          m.type != ProviderType.manga &&
          m.type != ProviderType.novel;
      final src = _numericSource(m.sourceId);
      if ((!isManga && !isAnime) || src == null) {
        skipped++;
        continue;
      }
      final entry = _W()
        ..int64(1, src)
        ..str(2, m.url)
        ..str(3, m.title)
        ..rstrings(7, m.genres)
        ..str(9, m.cover ?? '')
        ..int64(13, m.savedAtMs ?? DateTime.now().millisecondsSinceEpoch)
        ..boolean(100, true);
      final order = isManga ? mangaOrder : animeOrder;
      for (final cid in cats.categoriesOf(m)) {
        final o = order[cid];
        if (o != null) entry.int64(17, o);
      }
      for (final ch in _chapters(m)) {
        final done = isManga
            ? read.finished(m.sourceId, m.id, ch.id)
            : (resume.get(m.sourceId, m.url, ch.id)?.finished ?? false);
        final c = _W()
          ..str(1, ch.url.isNotEmpty ? ch.url : ch.id)
          ..str(2, ch.title)
          ..boolean(4, done)
          ..float(9, ch.number ?? -1);
        entry.msg(16, c);
      }
      if (isManga) {
        out.msg(1, entry);
        sources[src] = m.sourceId;
        manga++;
      } else {
        out.msg(501, entry);
        animeSources[src] = m.sourceId;
        anime++;
      }
    }
    for (var i = 0; i < mangaCats.length; i++) {
      out.msg(2, _W()..str(1, mangaCats[i].name)..int64(2, i)..int64(3, i));
    }
    for (var i = 0; i < animeCats.length; i++) {
      out.msg(502, _W()..str(1, animeCats[i].name)..int64(2, i)..int64(3, i));
    }
    for (final e in sources.entries) {
      out.msg(101, _W()..str(1, e.value)..int64(2, e.key));
    }
    for (final e in animeSources.entries) {
      out.msg(503, _W()..str(1, e.value)..int64(2, e.key));
    }

    final gz = gzip.encode(out.bytes());
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final name =
        'zangetsu-fuer-anymex_${now.year}-${two(now.month)}-${two(now.day)}_'
        '${two(now.hour)}-${two(now.minute)}.tachibk';
    final tmp = File('${(await getTemporaryDirectory()).path}/$name');
    await tmp.writeAsBytes(gz, flush: true);
    String? path;
    try {
      path = await FileDownloader().moveFileToSharedStorage(
        tmp.path,
        SharedStorage.downloads,
        directory: 'Zangetsu',
      );
    } catch (_) {}
    return MihonExportResult(
      path: path,
      manga: manga,
      anime: anime,
      skipped: skipped,
      categories: mangaCats.length + animeCats.length,
    );
  }

  static int? _numericSource(String sourceId) {
    final i = sourceId.indexOf(':');
    if (i < 0) return null;
    var rest = sourceId.substring(i + 1);
    final at = rest.indexOf('@');
    if (at > 0) rest = rest.substring(0, at);
    return int.tryParse(rest);
  }

  /// Full chapter list when the title was opened before; otherwise the ids
  /// the unread counter knows (numbers recovered from "ch-12.0").
  static List<Episode> _chapters(MediaItem m) {
    final cached = DetailDiskCache.read(m.sourceId, m.url)?.episodes;
    if (cached != null && cached.isNotEmpty) return cached;
    final ids = UnreadCounts.instance.chapterIds(m) ?? const <String>[];
    return [
      for (final id in ids)
        Episode(
          id: id,
          title: _numFromId(id) == null
              ? id
              : 'Chapter ${_fmt(_numFromId(id)!)}',
          number: _numFromId(id),
          url: '',
        ),
    ];
  }

  static double? _numFromId(String id) {
    final m = RegExp(r'^(?:ch|ep)-(\d+(?:\.\d+)?)').firstMatch(id);
    return m == null ? null : double.tryParse(m.group(1)!);
  }

  static String _fmt(double n) =>
      n == n.roundToDouble() ? n.toInt().toString() : n.toString();
}

/// Tiny protobuf writer (varint, length-delimited, fixed32 float).
class _W {
  final BytesBuilder _b = BytesBuilder(copy: false);

  void _varint(int v) {
    var x = v;
    if (x < 0) {
      // 10-byte two's complement for negative int64.
      for (var i = 0; i < 9; i++) {
        _b.addByte((x & 0x7f) | 0x80);
        x >>= 7;
      }
      _b.addByte(1);
      return;
    }
    while (x >= 0x80) {
      _b.addByte((x & 0x7f) | 0x80);
      x >>= 7;
    }
    _b.addByte(x);
  }

  void _tag(int field, int wire) => _varint((field << 3) | wire);

  void int64(int field, int v) {
    _tag(field, 0);
    _varint(v);
  }

  void boolean(int field, bool v) {
    if (!v) return;
    _tag(field, 0);
    _varint(1);
  }

  void str(int field, String s) {
    if (s.isEmpty) return;
    final bytes = Uint8List.fromList(s.codeUnits.any((c) => c > 127)
        ? _utf8(s)
        : s.codeUnits);
    _tag(field, 2);
    _varint(bytes.length);
    _b.add(bytes);
  }

  void rstrings(int field, List<String>? values) {
    for (final v in values ?? const <String>[]) {
      str(field, v);
    }
  }

  void float(int field, double v) {
    _tag(field, 5);
    final d = ByteData(4)..setFloat32(0, v, Endian.little);
    _b.add(d.buffer.asUint8List());
  }

  void msg(int field, _W m) {
    final bytes = m.bytes();
    _tag(field, 2);
    _varint(bytes.length);
    _b.add(bytes);
  }

  Uint8List bytes() => _b.toBytes();

  static List<int> _utf8(String s) => const Utf8Encoder().convert(s);
}
