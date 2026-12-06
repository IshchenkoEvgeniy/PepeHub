import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/media_library_filters.dart';
import 'package:pepehub/video/media_library_page.dart';

LibraryItem _card(
  String title, {
  String type = 'movie',
  List<String> genres = const [],
  String? country,
  String? network,
  List<String> cast = const [],
  int? year,
  Map<String, double>? ratings,
  num? rating,
  int? total,
  String? age,
  bool online = true,
}) => mediaLibraryItem(type, {
  ...mediaDraftValues(type),
  'title': title,
  'genre': genres,
  'country': ?country,
  'network': ?network,
  if (cast.isNotEmpty) 'cast': cast,
  'year': ?year,
  'ratings': ?ratings,
  'rating': ?rating,
  'total': ?total,
  'ageRating': ?age,
  if (online) 'pepehub_online': {'source': 'tmdb', 'id': title},
});

final _dune = _card(
  'Дюна',
  genres: ['Фантастика', 'Драма'],
  country: 'США, Канада',
  network: 'Legendary Pictures',
  cast: ['Тимоти Шаламе — Пол Атрейдес'],
  year: 2021,
  ratings: {'tmdb': 7.8},
  rating: 9,
  total: 155,
  age: '12+',
);
final _gold = _card(
  'Золотая лихорадка',
  type: 'series',
  genres: ['Реалити-шоу'],
  country: 'США',
  network: 'Discovery',
  year: 2010,
  ratings: {'tvmaze': 7.0},
  rating: 6,
  total: 10,
);
final _frieren = _card(
  'Фрирен',
  type: 'anime',
  genres: ['Драма', 'Фэнтези'],
  country: 'Япония',
  year: 2023,
  ratings: {'shikimori': 9.2, 'anilist': 9.0},
  age: 'PG-13',
);
final _plain = _card('Старая кассета', year: 1995, online: false);

void main() {
  group('filter', () {
    final cache = MediaFactsCache();
    List<String> pick(MediaLibraryFilter filter) => [
      for (final item in [_dune, _gold, _frieren, _plain])
        if (filter.matches(item, cache.facts(item))) item.title,
    ];

    test('facts split lists and average the scores', () {
      final facts = cache.facts(_frieren);
      expect(facts.score, closeTo(9.1, 1e-9));
      expect(cache.facts(_dune).countries, ['США', 'Канада']);
      expect(cache.facts(_dune).runtime, 155);
      expect(cache.facts(_plain).online, isFalse);
    });

    test('each condition narrows; values within one condition widen', () {
      expect(pick(const MediaLibraryFilter(genres: {'драма'})), [
        'Дюна',
        'Фрирен',
      ]);
      expect(pick(const MediaLibraryFilter(genres: {'драма', 'реалити-шоу'})), [
        'Дюна',
        'Золотая лихорадка',
        'Фрирен',
      ]);
      expect(
        pick(const MediaLibraryFilter(genres: {'драма'}, countries: {'сша'})),
        ['Дюна'],
      );
      expect(pick(const MediaLibraryFilter(networks: {'discovery'})), [
        'Золотая лихорадка',
      ]);
      expect(pick(const MediaLibraryFilter(ages: {'pg-13'})), ['Фрирен']);
      expect(pick(const MediaLibraryFilter(yearFrom: 2000, yearTo: 2021)), [
        'Дюна',
        'Золотая лихорадка',
      ]);
      expect(pick(const MediaLibraryFilter(minScore: 7.5)), ['Дюна', 'Фрирен']);
      expect(pick(const MediaLibraryFilter(minRating: 7)), ['Дюна']);
      expect(pick(const MediaLibraryFilter(online: 'without')), [
        'Старая кассета',
      ]);
      expect(MediaLibraryFilter.none.isEmpty, isTrue);
      expect(const MediaLibraryFilter(genres: {'драма'}, minScore: 5).count, 2);
    });

    test('options offer the most common values first', () {
      final options = MediaFilterOptions.of([
        _dune,
        _gold,
        _frieren,
        _plain,
      ], cache);
      expect(options.genres.keys.first, 'драма');
      expect(options.genres['драма'], 'Драма');
      expect(options.countries.keys.first, 'сша');
      expect(options.minYear, 1995);
      expect(options.maxYear, 2023);
      expect(options.online, 3);
      expect(options.total, 4);
    });

    test('three thousand cards filter and sort facts quickly', () {
      final many = [
        for (var i = 0; i < 3000; i++)
          _card(
            'Фильм $i',
            genres: ['Жанр ${i % 40}', 'Драма'],
            country: 'Страна ${i % 30}',
            network: 'Канал ${i % 50}',
            cast: [for (var a = 0; a < 15; a++) 'Актёр ${i + a}'],
            year: 1950 + i % 70,
            ratings: {'tmdb': (i % 100) / 10},
          ),
      ];
      final big = MediaFactsCache();
      final watch = Stopwatch()..start();
      final options = MediaFilterOptions.of(many, big);
      const filter = MediaLibraryFilter(genres: {'жанр 3'}, minScore: 5);
      final found = many.where((m) => filter.matches(m, big.facts(m))).length;
      final words = many
          .where((m) => big.haystack(m).contains('актёр 1500'))
          .length;
      watch.stop();
      expect(options.genres, hasLength(41));
      expect(found, 30);
      expect(words, 15);
      // Generous for slow machines; the cache makes repeats near-free.
      expect(watch.elapsedMilliseconds, lessThan(3000));
      final again = Stopwatch()..start();
      for (final m in many) {
        filter.matches(m, big.facts(m));
      }
      again.stop();
      expect(again.elapsedMilliseconds, lessThan(200));
    });
  });

  group('library view', () {
    late AppDatabase db;
    late MediaLibrary media;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      media = MediaLibrary(Repository(db));
      await media.saveAll([_dune, _gold, _frieren, _plain]);
    });
    tearDown(() async {
      media.dispose();
      await db.close();
    });

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.data(Brightness.dark),
          home: Scaffold(body: MediaLibraryView(library: media)),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    List<String> shown(WidgetTester tester) {
      final titles = ['Дюна', 'Золотая лихорадка', 'Фрирен', 'Старая кассета'];
      final positions = {
        for (final t in titles)
          if (find.text(t).evaluate().isNotEmpty)
            t: tester.getTopLeft(find.text(t).first).dy,
      };
      return positions.keys.toList()
        ..sort((a, b) => positions[a]!.compareTo(positions[b]!));
    }

    testWidgets('search finds actors and channels, word by word', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(
        find.byKey(const ValueKey('media-library-search')),
        'шаламе',
      );
      await tester.pumpAndSettle();
      expect(shown(tester), ['Дюна']);
      await tester.enterText(
        find.byKey(const ValueKey('media-library-search')),
        'discovery сша',
      );
      await tester.pumpAndSettle();
      expect(shown(tester), ['Золотая лихорадка']);
    });

    testWidgets('the filter sheet narrows the list; a chip clears it', (
      tester,
    ) async {
      await open(tester);
      expect(shown(tester), hasLength(4));
      await tester.tap(find.byKey(const ValueKey('media-library-filters')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-filter:genre:драма')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-filter-apply')));
      await tester.pumpAndSettle();
      expect(shown(tester), unorderedEquals(['Дюна', 'Фрирен']));
      expect(find.widgetWithText(InputChip, 'Драма'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('media-filter-clear')));
      await tester.pumpAndSettle();
      expect(shown(tester), hasLength(4));
    });

    testWidgets('sorting by the sources\' score, and turned round', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('media-library-sort')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          CheckedPopupMenuItem<String>,
          'По рейтингу источников',
        ),
      );
      await tester.pumpAndSettle();
      expect(shown(tester), [
        'Фрирен',
        'Дюна',
        'Золотая лихорадка',
        'Старая кассета',
      ]);
      await tester.tap(find.byKey(const ValueKey('media-library-sort')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('media-library-sort-reverse')),
      );
      await tester.pumpAndSettle();
      expect(shown(tester).first, 'Старая кассета');
      expect(
        await media.local.meta('media-library-sort-reversed'),
        '1',
        reason: 'the order is remembered',
      );
    });
  });
}
