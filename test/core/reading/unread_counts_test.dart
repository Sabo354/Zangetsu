// The library's unread numbers are kept per title. They must still follow
// every read mark, a changed chapter list and a profile switch.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/profiles/viewer_profile.dart';
import 'package:watch_app/core/reading/read_store.dart';
import 'package:watch_app/core/reading/unread_counts.dart';

class _Profiles implements ViewerProfileStore {
  @override
  String dataProfileId = 'default';
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

MediaItem _item(String id, ProviderType type) =>
    MediaItem(id: id, title: id, url: '/$id', type: type, sourceId: 's');

void main() {
  final manga = _item('a', ProviderType.manga);
  final other = _item('b', ProviderType.manga);
  final show = _item('c', ProviderType.anime);
  final counts = UnreadCounts.instance;
  late _Profiles profiles;
  late ReadStore read;
  late ResumeStore resume;

  setUp(() async {
    await sl.reset();
    for (final name in [
      ReadStore.boxName,
      ResumeStore.boxName,
      UnreadCounts.boxName,
    ]) {
      await Hive.openBox<Map>(name, bytes: Uint8List(0));
    }
    profiles = _Profiles();
    read = ReadStore(currentProfileId: () => profiles.dataProfileId);
    resume = ResumeStore(currentProfileId: () => profiles.dataProfileId);
    sl.registerSingleton<ViewerProfileStore>(profiles);
    sl.registerSingleton<ReadStore>(read);
    sl.registerSingleton<ResumeStore>(resume);
    await counts.seedMany({
      manga: ['1', '2', '3'],
      other: ['1', '2'],
      show: ['e1', 'e2'],
    });
  });

  tearDown(() async {
    await sl.reset();
    await Hive.close();
  });

  test('a read mark recounts that title and leaves the others', () async {
    expect(counts.unreadFor(manga), 3);
    expect(counts.unreadFor(other), 2);

    await read.setRead('s', 'a', '1', read: true);
    expect(counts.unreadFor(manga), 2);
    expect(counts.unreadFor(other), 2);

    await read.setRead('s', 'a', '1', read: false);
    expect(counts.unreadFor(manga), 3);

    // Reading through to the end counts without a hand-set mark.
    await read.save('s', 'a', '2', pos: 19, total: 20);
    expect(counts.unreadFor(manga), 2);
  });

  test('marking many titles at once recounts all of them', () async {
    counts.unreadFor(manga);
    counts.unreadFor(other);
    final both = [
      (sourceId: 's', showId: 'a', chapterId: '1'),
      (sourceId: 's', showId: 'b', chapterId: '1'),
    ];
    await read.setReadMany(both);
    expect((counts.unreadFor(manga), counts.unreadFor(other)), (2, 1));
    await read.setUnreadMany(both);
    expect((counts.unreadFor(manga), counts.unreadFor(other)), (3, 2));
  });

  test('watched episodes are filed under the url', () async {
    expect(counts.unreadFor(show), 2);
    await resume.setWatched('s', '/c', 'e1', watched: true);
    expect(counts.unreadFor(show), 1);
    await resume.save(
      's',
      '/c',
      'e2',
      const Duration(minutes: 23),
      const Duration(minutes: 24),
    );
    expect(counts.unreadFor(show), 0);
    await resume.setWatched('s', '/c', 'e1', watched: false);
    expect(counts.unreadFor(show), 1);
  });

  test('each profile has its own number', () async {
    await read.setRead('s', 'a', '1', read: true);
    expect(counts.unreadFor(manga), 2);
    profiles.dataProfileId = 'kid';
    expect(counts.unreadFor(manga), 3);
    await read.setRead('s', 'a', '1', read: true);
    await read.setRead('s', 'a', '2', read: true);
    expect(counts.unreadFor(manga), 1);
    profiles.dataProfileId = 'default';
    expect(counts.unreadFor(manga), 2);
  });

  test('a bump without a title counts everything again', () async {
    counts.unreadFor(manga);
    await Hive.box<Map>(ReadStore.boxName).put('s::a::1', {'read': true});
    ReadStore.changes.value++;
    expect(counts.unreadFor(manga), 2);
  });
}
