// The all-sources search folds the same title from several sources into one
// entry ("Nach Titel"). First the folding itself, then the real screen.
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/models/home_section.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/playback/my_list.dart';
import 'package:watch_app/core/playback/search_history.dart';
import 'package:watch_app/core/playback/search_prefs.dart';
import 'package:watch_app/core/playback/search_source_prefs.dart';
import 'package:watch_app/core/playback/source_health_store.dart';
import 'package:watch_app/core/repository/catalogue_repository.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/search/title_suggestion_service.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/core/theme/app_colors.dart';
import 'package:watch_app/core/zmode/metadata_repository.dart';
import 'package:watch_app/core/zmode/zmode_prefs.dart';
import 'package:watch_app/features/home/search_screen.dart';
import 'package:watch_app/features/search/merged_results.dart';

import '../../support/picker_deps.dart';

MediaItem _manga(
  String title,
  String source, {
  String? english,
  int? malId,
  String? id,
}) => MediaItem(
  id: id ?? '$source/$title',
  title: title,
  englishTitle: english,
  url: 'https://x/$source/$title',
  type: ProviderType.manga,
  sourceId: source,
  malId: malId,
);

const _names = {
  'mihon:1': 'Alpha',
  'mihon:2': 'Beta',
  'mihon:3': 'Gamma',
  'mihon:4': 'Delta',
  'mihon:5': 'Omega',
};

class _Sources implements SourceRepository {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
  @override
  List<({String id, String name})> get pickableSources => loadedSources;
  @override
  List<({String id, String name})> get loadedSources => [
    for (final e in _names.entries) (id: e.key, name: e.value),
  ];
  @override
  String get sourceId => 'mihon:1';
  @override
  String displayName(String id) => _names[id] ?? id;
  @override
  bool hasSource(String id) => _names.containsKey(id);
  @override
  String? languageFor(String sourceId) => sourceId == 'mihon:1' ? 'de' : 'en';
  @override
  void syncSearchCache() {}
  @override
  Future<List<HomeSection>> home({
    String category = 'sub',
    String? sourceId,
  }) async => const [];
  @override
  Future<({List<MediaItem> items, SourceOutcome outcome})> searchStatus(
    String query, {
    String category = 'sub',
    String? sourceId,
    String? filtersJson,
    bool cache = false,
    int page = 1,
  }) async {
    final s = sourceId!;
    if (s == 'mihon:5') {
      return (items: const <MediaItem>[], outcome: SourceOutcome.timeout);
    }
    return (
      items: [
        _manga('Klinge', s),
        if (s == 'mihon:1' || s == 'mihon:2') _manga('Klinge Zero', s),
        if (s == 'mihon:3') _manga('Garten der Klinge', s),
      ],
      outcome: SourceOutcome.ok,
    );
  }
}

class _Metadata implements MetadataRepository {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _MyList implements MyListStore {
  final items = <MediaItem>[];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
  @override
  String get profileId => 'default';
  @override
  List<MediaItem> all() => items;
  @override
  bool contains(MediaItem m) =>
      items.any((e) => e.sourceId == m.sourceId && e.id == m.id);
  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
}

void main() {
  group('mergeByTitle', () {
    test('one entry per title, in first-seen order', () {
      final out = mergeByTitle([
        _manga('Klinge', 'mihon:1'),
        _manga('Zero', 'mihon:1'),
        _manga('KLINGE!', 'mihon:2'),
      ]);
      expect(out.map((t) => t.lead.title), ['Klinge', 'Zero']);
      expect(out.first.items.map((m) => m.sourceId), ['mihon:1', 'mihon:2']);
    });

    test('an English title joins its romaji twin', () {
      final out = mergeByTitle([
        _manga('Yaiba', 'mihon:1', english: 'Blade'),
        _manga('Blade', 'mihon:2'),
      ]);
      expect(out, hasLength(1));
    });

    test('two entries of ONE source stay apart', () {
      final out = mergeByTitle([
        _manga('Klinge', 'mihon:1', id: 'a'),
        _manga('Klinge', 'mihon:1', id: 'b'),
        _manga('Klinge', 'mihon:2'),
      ]);
      expect(out.map((t) => t.items.length), [2, 1]);
    });

    test('different catalogue ids are different works', () {
      final out = mergeByTitle([
        _manga('Klinge', 'mihon:1', malId: 1),
        _manga('Klinge', 'mihon:2', malId: 2),
      ]);
      expect(out, hasLength(2));
    });

    test('a manga never merges with its anime; blank titles never merge', () {
      const anime = MediaItem(
        id: 'x',
        title: 'Klinge',
        url: 'u',
        type: ProviderType.anime,
        sourceId: 'ani:1',
      );
      expect(mergeByTitle([_manga('Klinge', 'mihon:1'), anime]), hasLength(2));
      expect(
        mergeByTitle([_manga('!!', 'mihon:1'), _manga('??', 'mihon:2')]),
        hasLength(2),
      );
    });
  });

  group('search screen', () {
    late Directory dir;
    late _MyList list;

    setUp(() async {
      VisibilityDetectorController.instance.updateInterval = Duration.zero;
      dir = await Directory.systemTemp.createTemp('merged_results');
      Hive.init(dir.path);
      await SearchHistory.init();
      await SearchPrefs.init();
      await SearchSourcePrefs.init();
      await SourceHealthStore.init();
      await ZModePrefs.init();
      await registerPickerDeps(mode: ContentMode.manga);
      final repo = _Sources();
      final prefs = SearchPrefs();
      await prefs.setCurrentSourceOnly(false);
      list = _MyList();
      sl
        ..registerSingleton<SearchHistory>(SearchHistory())
        ..registerSingleton<SearchPrefs>(prefs)
        ..registerSingleton<SearchSourcePrefs>(SearchSourcePrefs())
        ..registerSingleton<SourceHealthStore>(SourceHealthStore())
        ..registerSingleton<SourceRepository>(repo)
        ..registerSingleton<CatalogueRepository>(repo)
        ..registerSingleton<MetadataRepository>(_Metadata())
        ..registerSingleton<MyListStore>(list)
        ..registerSingleton<TitleSuggestionService>(
          TitleSuggestionService(Dio()),
        );
    });

    tearDown(() async {
      await disposePickerDeps();
      await sl.reset();
      await Hive.close();
      await dir.delete(recursive: true);
    });

    Future<void> open(WidgetTester t) async {
      t.view.physicalSize = const Size(412 * 2, 892 * 2);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      // The search writes health marks and history to Hive: real async.
      await t.runAsync(() async {
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(
              scaffoldBackgroundColor: AppColors.bg,
            ),
            home: BlocProvider<ActiveSourceCubit>.value(
              value: sl<ActiveSourceCubit>(),
              child: const SearchScreen(
                forceSources: true,
                initialQuery: 'Klinge',
              ),
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(milliseconds: 500));
    }

    testWidgets('each title once, with progress and the failed source', (
      t,
    ) async {
      await open(t);
      expect(t.takeException(), isNull);
      expect(find.text('5 von 5 Quellen durchsucht'), findsOneWidget);
      expect(find.text('3 Titel'), findsOneWidget);
      expect(find.byType(MergedTitleCard), findsNWidgets(3));
      expect(find.text('in 4 Quellen'), findsOneWidget);
      expect(find.text('Omega'), findsOneWidget); // failed, with a retry
    });

    testWidgets('tapping a title lists its sources', (t) async {
      list.items.add(_manga('Klinge', 'mihon:2'));
      await open(t);
      await t.tap(find.text('in 4 Quellen'));
      await t.pumpAndSettle();
      expect(find.text('in 4 Quellen gefunden'), findsOneWidget);
      expect(find.text('Deutsch'), findsOneWidget);
      expect(find.text('Andere Quelle'), findsNWidgets(3));
      expect(t.takeException(), isNull);
    });

    testWidgets('picking, changing the source, unpicking', (t) async {
      await open(t);
      await t.longPress(find.text('in 4 Quellen'));
      await t.pumpAndSettle();
      expect(find.text('1 Titel zur Liste hinzufügen'), findsOneWidget);
      expect(find.text('Hinzufügen aus'), findsOneWidget);

      await t.tap(find.byIcon(Icons.expand_more_rounded));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(ListTile, 'Gamma'));
      await t.pumpAndSettle();
      // Still ONE title picked, now from the other source.
      expect(find.text('1 Titel zur Liste hinzufügen'), findsOneWidget);
      final card = t.widget<MergedTitleCard>(
        find.byType(MergedTitleCard).first,
      );
      expect(card.pickedItem?.sourceId, 'mihon:3');

      await t.tap(find.text('in 4 Quellen'));
      await t.pumpAndSettle();
      expect(find.textContaining('zur Liste hinzufügen'), findsNothing);
    });

    testWidgets('invert drops a title whose source was changed', (t) async {
      await open(t);
      await t.longPress(find.text('in 4 Quellen'));
      await t.pumpAndSettle();
      await t.tap(find.byIcon(Icons.expand_more_rounded));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(ListTile, 'Gamma'));
      await t.pumpAndSettle();
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Auswahl umkehren'));
      await t.pumpAndSettle();
      expect(find.text('2 Titel zur Liste hinzufügen'), findsOneWidget);
    });

    testWidgets('"Nach Quelle" shows a section per source and is kept', (
      t,
    ) async {
      await open(t);
      await t.runAsync(() async {
        await t.tap(find.text('Nach Quelle'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await t.pump(const Duration(seconds: 1));
      expect(t.takeException(), isNull);
      expect(find.byType(MergedTitleCard), findsNothing);
      expect(find.text('7 Treffer'), findsOneWidget);
      expect(find.text('Alpha'), findsWidgets);
      expect(sl<SearchPrefs>().groupByTitle, isFalse);
    });
  });
}
