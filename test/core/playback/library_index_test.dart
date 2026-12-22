import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/playback/library_index.dart';
import 'package:watch_app/core/playback/my_list.dart';
import 'package:watch_app/core/ui/poster_card.dart';
import 'package:watch_app/features/search/duplicate_guard.dart';

class _FakeList implements MyListStore {
  final List<MediaItem> items = [];
  int reads = 0;

  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  @override
  String profileId = 'default';

  @override
  bool contains(MediaItem m) =>
      items.any((i) => i.sourceId == m.sourceId && i.id == m.id);

  @override
  List<MediaItem> all() {
    reads++;
    return List.of(items);
  }

  void save(MediaItem m) {
    items.add(m);
    revision.value++;
  }

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

MediaItem _item(
  String title, {
  String source = 'mihon:1',
  String id = 'a',
  ProviderType type = ProviderType.manga,
  String? english,
  int? malId,
}) => MediaItem(
  id: id,
  title: title,
  englishTitle: english,
  url: '/$id',
  type: type,
  sourceId: source,
  malId: malId,
);

void main() {
  late _FakeList list;
  late LibraryIndex index;

  setUp(() {
    list = _FakeList();
    sl.registerSingleton<MyListStore>(list);
    index = LibraryIndex.instance!;
  });
  tearDown(() => sl.reset());

  test(
    'the entry itself is saved, the same title elsewhere is a duplicate',
    () {
      list.save(_item('One Piece'));
      expect(index.stateOf(_item('One Piece')), SavedState.saved);
      expect(
        index.stateOf(_item('ONE PIECE!', source: 'mihon:2', id: 'x')),
        SavedState.otherSource,
      );
      expect(
        index.stateOf(_item('Naruto', source: 'mihon:2')),
        SavedState.none,
      );
    },
  );

  test('the English title matches too', () {
    list.save(_item('Shingeki no Kyojin', english: 'Attack on Titan'));
    expect(
      index.stateOf(_item('Attack on Titan', source: 'mihon:2')),
      SavedState.otherSource,
    );
  });

  test('manga and anime of the same name are not duplicates', () {
    list.save(_item('One Piece'));
    expect(
      index.stateOf(
        _item('One Piece', source: 'cs:x', type: ProviderType.anime),
      ),
      SavedState.none,
    );
  });

  test('same source or a different MAL id is another work', () {
    list.save(_item('Hunter', malId: 1));
    expect(index.stateOf(_item('Hunter', id: 'b')), SavedState.none);
    expect(
      index.stateOf(_item('Hunter', source: 'mihon:2', malId: 2)),
      SavedState.none,
    );
  });

  test('titles without letters never match each other', () {
    list.save(_item('???'));
    expect(index.stateOf(_item('!!!', source: 'mihon:2')), SavedState.none);
  });

  test('the list is only re-read after a change', () {
    list.save(_item('A'));
    for (var i = 0; i < 50; i++) {
      index.stateOf(_item('B$i', source: 'mihon:2'));
    }
    expect(list.reads, 1);
    list.save(_item('B1', id: 'b'));
    expect(
      index.stateOf(_item('B1', source: 'mihon:2')),
      SavedState.otherSource,
    );
    expect(list.reads, 2);
    list.profileId = 'kid';
    index.stateOf(_item('B1', source: 'mihon:2'));
    expect(list.reads, 3);
  });

  testWidgets('the cover is marked as soon as the title is saved', (t) async {
    final item = _item('One Piece');
    await t.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 116,
            height: 220,
            child: PosterCard(
              title: item.title,
              logoItem: item,
              markSaved: true,
              scoreBadge: 86,
              cellWidth: 116,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Gespeichert'), findsNothing);
    list.save(_item('One Piece', source: 'mihon:2'));
    await t.pump();
    expect(find.text('Andere Quelle'), findsOneWidget);
    list.save(item);
    await t.pump();
    expect(find.text('Gespeichert'), findsOneWidget);
    expect(
      t.getTopLeft(find.text('Gespeichert')).dy,
      greaterThan(t.getBottomLeft(find.text('8.6')).dy),
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('adding a duplicate asks first', (t) async {
    list.save(_item('One Piece'));
    late BuildContext ctx;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(await confirmNotDuplicate(ctx, _item('Naruto')), isTrue);

    final copy = _item('One Piece', source: 'mihon:2');
    var answer = confirmNotDuplicate(ctx, copy);
    await t.pumpAndSettle();
    expect(find.text('Schon gespeichert'), findsOneWidget);
    expect(find.text('Hierher migrieren'), findsOneWidget);
    await t.tap(find.text('Trotzdem hinzufügen'));
    await t.pumpAndSettle();
    expect(await answer, isTrue);

    answer = confirmNotDuplicate(ctx, copy);
    await t.pumpAndSettle();
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
    expect(await answer, isFalse);
  });
}
