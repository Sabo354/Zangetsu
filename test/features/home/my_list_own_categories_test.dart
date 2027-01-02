// Manga in the own list shows the user's categories only; what is in none of
// them turns up under "Ohne Kategorie". Anime keeps its status tiles.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/mode/content_mode_cubit.dart';
import 'package:watch_app/core/supabase/auth_user.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/watch_status.dart';
import 'package:watch_app/core/playback/category_store.dart';
import 'package:watch_app/core/playback/list_status_store.dart';
import 'package:watch_app/core/playback/my_list.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/playback/series_groups.dart';
import 'package:watch_app/core/prefs/library_layout_prefs.dart';
import 'package:watch_app/core/reading/read_store.dart';
import 'package:watch_app/core/reading/unread_counts.dart';
import 'package:watch_app/core/tracker/tracker_hub.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';
import 'package:watch_app/features/home/my_list_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

class _Store implements MyListStore {
  _Store(this.items);
  final List<MediaItem> items;
  @override
  final revision = ValueNotifier<int>(0);
  @override
  List<MediaItem> all() => List.of(items);
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Statuses implements ListStatusStore {
  @override
  final revision = ValueNotifier<int>(0);
  @override
  WatchStatus? statusOf(MediaItem m) => WatchStatus.watching;
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Series implements SeriesGroupStore {
  @override
  final revision = ValueNotifier<int>(0);
  @override
  List<SeriesGroup> all() => const [];
  @override
  SeriesGroup? groupOf(String key) => null;
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Mode extends Cubit<ContentMode> implements ContentModeCubit {
  _Mode(super.initial);
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Auth extends Cubit<AuthState> implements AuthCubit {
  _Auth()
    : super(
        const AuthState(
          status: AuthStatus.authenticated,
          user: AuthUser(id: 'u1', name: 'T', email: 't@example.com'),
        ),
      );
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

MediaItem _title(String id, ProviderType type) =>
    MediaItem(id: id, title: id, url: '', type: type, sourceId: 's');

void main() {
  late CategoryStore cats;

  setUp(() async {
    await sl.reset();
    await Hive.openBox(CategoryStore.boxName, bytes: Uint8List(0));
    await Hive.openBox(LibraryLayoutPrefs.boxName, bytes: Uint8List(0));
    cats = CategoryStore();
    sl.registerSingleton<AppMode>(const AppMode(isTv: false));
    sl.registerSingleton<TrackerHub>(TrackerHub(const []));
    sl.registerSingleton<ListStatusStore>(_Statuses());
    sl.registerSingleton<SeriesGroupStore>(_Series());
    sl.registerSingleton<CategoryStore>(cats);
    sl.registerSingleton<MyListStore>(
      _Store([
        for (final id in ['Filed', 'Loose One', 'Loose Two', 'Hidden'])
          _title(id, ProviderType.manga),
        _title('Show', ProviderType.anime),
      ]),
    );
    await cats.create('Fantasy', kind: 'manga');
    await cats.create('Friends', kind: 'anime');
    final [fantasy, friends] = cats.all();
    await cats.setMembership(
      _title('Filed', ProviderType.manga),
      fantasy.id,
      true,
    );
    // Only in a category that manga never shows.
    await cats.setMembership(
      _title('Hidden', ProviderType.manga),
      friends.id,
      true,
    );
  });

  tearDown(() async {
    await sl.reset();
    await Hive.close();
  });

  Future<void> open(WidgetTester t, ContentMode mode) async {
    sl.registerSingleton<ContentModeCubit>(_Mode(mode));
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.625;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BlocProvider<AuthCubit>(
          create: (_) => _Auth(),
          child: const MyListScreen(),
        ),
      ),
    );
    await t.pumpAndSettle();
    // Lets the one-off cover prefetch timer run out.
    await t.pump(const Duration(seconds: 9));
  }

  testWidgets('manga: own categories and the rest, no status', (t) async {
    await LibraryLayoutPrefs.setLayout(LibraryLayout.tiles);
    await open(t, ContentMode.manga);

    expect(find.text('Fantasy'), findsOneWidget);
    expect(find.text('Ohne Kategorie'), findsOneWidget);
    expect(find.text('3 Titel'), findsOneWidget);
    expect(find.text('Am Lesen'), findsNothing);
    expect(find.text('Friends'), findsNothing);
  });

  testWidgets('filing the last loose titles closes the tile', (t) async {
    await LibraryLayoutPrefs.setLayout(LibraryLayout.tiles);
    await open(t, ContentMode.manga);
    await t.tap(find.text('Ohne Kategorie'));
    await t.pumpAndSettle();
    expect(find.text('Filed'), findsNothing);

    await t.longPress(find.text('Loose One'));
    await t.pumpAndSettle();
    await t.tap(find.text('Loose Two'));
    await t.tap(find.text('Hidden'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Kategorien ändern'));
    await t.pumpAndSettle();
    expect(find.text('Kategorien für 3 Titel'), findsOneWidget);
    expect(find.text('Friends'), findsNothing);
    await t.tap(find.widgetWithText(CheckboxListTile, 'Fantasy'));
    await t.pump();
    await t.tap(find.text('Speichern'));
    await t.pumpAndSettle();

    final fantasy = cats.all().first.id;
    for (final id in ['Filed', 'Loose One', 'Loose Two', 'Hidden']) {
      expect(cats.isIn(_title(id, ProviderType.manga), fantasy), isTrue);
    }
    // Back on the tiles, and the empty one is gone.
    expect(find.text('Ohne Kategorie'), findsNothing);
    expect(find.text('Fantasy'), findsOneWidget);
    expect(find.text('4 Titel'), findsWidgets);
  });

  testWidgets('anime: status first, own categories below', (t) async {
    await LibraryLayoutPrefs.setLayout(LibraryLayout.tiles);
    await open(t, ContentMode.anime);

    expect(find.text('Status'), findsOneWidget);
    expect(find.text('Am Schauen'), findsOneWidget);
    expect(find.text('Ohne Kategorie'), findsNothing);
    final status = t.getTopLeft(find.text('Am Schauen')).dy;
    final own = t.getTopLeft(find.text('Meine Kategorien')).dy;
    expect(own, greaterThan(status));
    expect(t.getTopLeft(find.text('Friends')).dy, greaterThan(own));
  });

  testWidgets('the unread number on a cover follows reading', (t) async {
    for (final name in [
      ReadStore.boxName,
      ResumeStore.boxName,
      UnreadCounts.boxName,
    ]) {
      await Hive.openBox<Map>(name, bytes: Uint8List(0));
    }
    final read = ReadStore();
    sl.registerSingleton<ReadStore>(read);
    sl.registerSingleton<ResumeStore>(ResumeStore());
    const item = MediaItem(
      id: 'Loose One',
      title: 'Loose One',
      url: '/x',
      type: ProviderType.manga,
      sourceId: 's',
    );
    (sl<MyListStore>() as _Store).items[1] = item;
    await Hive.box<Map>(UnreadCounts.boxName).put('s::Loose One', {
      'ids': ['1', '2', '3', '4', '5', '6', '7'],
      'at': DateTime.now().millisecondsSinceEpoch,
    });
    await LibraryLayoutPrefs.setLayout(LibraryLayout.tiles);
    await open(t, ContentMode.manga);
    await t.tap(find.text('Ohne Kategorie'));
    await t.pumpAndSettle();
    expect(find.text('7'), findsOneWidget);

    await read.setRead('s', 'Loose One', '1', read: true);
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('7'), findsNothing);
    expect(find.text('6'), findsOneWidget);
  });

  testWidgets('tab layout leaves the status out for manga too', (t) async {
    await open(t, ContentMode.manga);
    expect(find.text('Ohne Kategorie'), findsOneWidget);
    expect(find.text('Am Lesen'), findsNothing);
  });
}
