import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/library_features.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/video/media_franchise.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/media_library_filters.dart';
import 'package:pepehub/video/media_library_page.dart';
import 'package:pepehub/video/media_online.dart';
import 'package:pepehub/video/media_statistics_page.dart';
import 'package:pepehub/video/media_upcoming.dart';
import 'package:pepehub/video/media_work_page.dart';

String _iso(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

LibraryItem _card(
  String title, {
  String type = 'movie',
  String status = 'finished',
  List<String> genres = const [],
  List<String> cast = const [],
  String? series,
  int? season,
  String? seriesId,
  num? progress,
  num? total,
  num? rating,
  Map<String, double>? ratings,
  List<Map<String, dynamic>>? episodes,
  int? runtime,
  String? endDate,
  String? releaseDate,
  bool online = true,
}) => mediaLibraryItem(type, {
  ...mediaDraftValues(type, status: status),
  'title': title,
  'genre': genres,
  if (cast.isNotEmpty) 'cast': cast,
  'series': ?series,
  'seriesIndex': ?season,
  'pepehub_series_id': ?seriesId,
  'progress': ?progress,
  'total': ?total,
  'rating': ?rating,
  'ratings': ?ratings,
  'episodes': ?episodes,
  'episodeRuntime': ?runtime,
  'endDate': ?endDate,
  'releaseDate': ?releaseDate,
  if (online) 'pepehub_online': {'source': 'tvmaze', 'id': title},
});

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

Future<void> _show(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(1280, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(theme: AppTheme.data(Brightness.dark), home: home),
  );
  await _settle(tester);
}

void main() {
  final now = DateTime(2026, 12, 7);

  group('filters', () {
    test('by outcome and by person, actor or creator', () {
      final cache = MediaFactsCache();
      final dune = _card('Дюна', cast: ['Тимоти Шаламе — Пол Атрейдес']);
      final dark = _card('Тьма', type: 'series', status: 'paused');
      final byStatus = MediaLibraryFilter(statuses: {'paused'});
      expect(byStatus.matches(dark, cache.facts(dark)), isTrue);
      expect(byStatus.matches(dune, cache.facts(dune)), isFalse);
      final byPerson = MediaLibraryFilter(people: {'Тимоти Шаламе'});
      expect(byPerson.matches(dune, cache.facts(dune)), isTrue);
      expect(byPerson.matches(dark, cache.facts(dark)), isFalse);
      expect(byPerson.count, 1);
    });

    test('titles of one franchise share a stem', () {
      expect(mediaFranchiseStem('Декстер'), 'декстер');
      expect(mediaFranchiseStem('Декстер: Новая кровь'), 'декстер');
      expect(mediaFranchiseStem('Декстер. Первородный грех'), 'декстер');
      expect(mediaFranchiseStem('Декстер (2006)'), 'декстер');
    });
  });

  group('upcoming', () {
    final airing = _card(
      'Сезон 2',
      type: 'series',
      status: 'paused',
      series: 'Тьма',
      season: 2,
      progress: 3,
      total: 8,
      episodes: [
        for (var n = 1; n <= 8; n++)
          {'n': n, 'd': _iso(now.add(Duration(days: (n - 6) * 7)))},
      ],
    );

    test('new episodes are past what was watched and aired lately', () {
      // Episodes 1–6 aired on weeks −5…0; 4–6 are within 30 days and
      // past the third watched.
      expect(
        mediaFreshEpisodes(airing, now: now).map((e) => e.episode.number),
        [4, 5, 6],
      );
      expect(
        mediaComingEpisodes(airing, now: now).map((e) => e.episode.number),
        [7, 8],
      );
      final watched = mediaLibraryItem('series', {
        ...airing.values,
        'status': 'finished',
      });
      expect(mediaFreshEpisodes(watched, now: now), isEmpty);
    });

    test('collects films still to come and picks cards to refresh', () {
      final film = _card(
        'Дюна: Часть 3',
        releaseDate: _iso(now.add(const Duration(days: 90))),
      );
      final old = _card(
        'Сезон 1',
        type: 'series',
        series: 'Тьма',
        season: 1,
        episodes: [
          {'n': 1, 'd': '2017-12-01'},
        ],
      );
      final upcoming = MediaUpcoming.of([airing, film, old], now: now);
      expect(upcoming.fresh, hasLength(3));
      expect(upcoming.coming, hasLength(2));
      expect(upcoming.films.single.$1.id, film.id);
      expect(
        mediaRefreshCandidates([airing, film, old], now: now).map((e) => e.id),
        unorderedEquals([airing.id, film.id]),
      );
    });
  });

  test('a season marked watched has every aired episode watched', () {
    final episodes = [
      for (var n = 1; n <= 10; n++)
        {'n': n, 'd': _iso(now.add(Duration(days: (n - 8) * 7)))},
    ];
    final watched = _card(
      'Сезон 1',
      type: 'series',
      series: 'Тьма',
      season: 1,
      episodes: episodes,
    );
    final list = mediaEpisodes(watched.values);
    // No «Просмотрено серий»: the eight aired are watched, not the two to come.
    expect(mediaWatchedEpisodes(watched, list, now: now), 8);
    final paused = _card(
      'Сезон 1',
      type: 'series',
      status: 'paused',
      progress: 3,
      episodes: episodes,
    );
    expect(mediaWatchedEpisodes(paused, list, now: now), 3);
  });

  test('statistics of a year', () {
    final items = [
      _card(
        'Дюна',
        genres: ['Фантастика'],
        cast: ['Тимоти Шаламе — Пол'],
        total: 155,
        rating: 9,
        ratings: {'tmdb': 8},
        endDate: '2026-03-04',
      ),
      _card(
        'Сезон 1',
        type: 'series',
        series: 'Тьма',
        season: 1,
        genres: ['Фантастика', 'Драма'],
        total: 10,
        runtime: 50,
        rating: 6,
        ratings: {'tvmaze': 8},
        endDate: '2026-03-20',
      ),
      _card('Старое', endDate: '2025-01-01'),
      _card('Без даты'),
      _card('Брошено', status: 'abandoned', endDate: '2026-05-01'),
    ];
    final stats = MediaYearStats.of(items, 2026);
    expect(stats.films, 1);
    expect(stats.seasons, 1);
    expect(stats.episodes, 10);
    expect(stats.minutes, 155 + 500);
    expect(stats.months[2], 2);
    expect(stats.genres.first, ('Фантастика', 2));
    expect(stats.people.single, ('Тимоти Шаламе', 1));
    // +1 and −2: the user rates 0.5 lower than the sources.
    expect(stats.ratingGap, closeTo(-.5, 1e-9));
    final all = MediaYearStats.of(items, null);
    expect(all.films + all.seasons, 4);
    expect(all.undated, 1);
  });

  group('library', () {
    late AppDatabase db;
    late MediaLibrary media;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      media = MediaLibrary(Repository(db));
    });
    tearDown(() async {
      media.dispose();
      await db.close();
    });

    testWidgets('new episodes are marked; the badge opens «Скоро выйдет»', (
      tester,
    ) async {
      final today = DateTime.now();
      DateTime day(int offset) => DateTime(
        today.year,
        today.month,
        today.day,
      ).add(Duration(days: offset));
      final season = _card(
        'Сезон 1',
        type: 'series',
        status: 'paused',
        series: 'Тьма',
        season: 1,
        progress: 1,
        total: 3,
        episodes: [
          {'n': 1, 'd': _iso(day(-14))},
          {'n': 2, 'd': _iso(day(-2)), 't': 'Возвращение'},
          {'n': 3, 'd': _iso(day(5))},
        ],
      );
      await media.saveAll([season, _card('Дюна')]);
      await _show(tester, Scaffold(body: MediaLibraryView(library: media)));
      expect(find.byKey(ValueKey('media-row-fresh:${season.id}')), findsOne);
      expect(find.text('Вышла новая серия'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-library-upcoming')));
      await _settle(tester);
      expect(find.text('Скоро выйдет'), findsOneWidget);
      expect(find.byKey(ValueKey('media-upcoming:${season.id}:2')), findsOne);
      expect(find.byKey(ValueKey('media-upcoming:${season.id}:3')), findsOne);
      expect(find.textContaining('Возвращение'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-upcoming-auto')));
      await _settle(tester);
      expect(await media.local.meta(mediaUpcomingAutoKey), '1');
    });

    testWidgets('posters in a grid, remembered', (tester) async {
      await media.saveAll([_card('Дюна'), _card('Тьма', type: 'series')]);
      await _show(tester, Scaffold(body: MediaLibraryView(library: media)));
      expect(find.byType(SliverGrid), findsNothing);
      await tester.tap(find.byKey(const ValueKey('media-library-sort')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-library-layout:grid')));
      await _settle(tester);
      expect(find.byType(SliverGrid), findsOneWidget);
      expect(find.text('Дюна'), findsOneWidget);
      expect(await media.local.meta('media-library-layout'), 'grid');

      await tester.pumpWidget(const SizedBox());
      await _show(tester, Scaffold(body: MediaLibraryView(library: media)));
      expect(find.byType(SliverGrid), findsOneWidget);
    });

    testWidgets('tiles fit a phone and a wide window, long titles too', (
      tester,
    ) async {
      await media.saveAll([
        for (var i = 0; i < 12; i++)
          _card(
            'Очень длинное название фильма номер $i, которое не влезает',
            type: i.isEven ? 'movie' : 'series',
            status: i % 3 == 0 ? 'paused' : 'finished',
            rating: 8,
          ),
      ]);
      await media.local.setMeta('media-library-layout', 'grid');
      for (final size in [const Size(360, 780), const Size(1280, 900)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.data(Brightness.dark),
            home: Scaffold(body: MediaLibraryView(library: media)),
          ),
        );
        await _settle(tester);
        expect(find.byType(SliverGrid), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });

    test(
      'marked watched in a batch, a season has all episodes watched',
      () async {
        final season = _card(
          'Сезон 1',
          type: 'series',
          status: 'paused',
          progress: 2,
          total: 10,
        );
        final film = _card('Дюна', status: 'paused', total: 155);
        await media.saveAll([season, film]);
        await media.setStatus([season.id, film.id], 'finished');
        expect(media.byId(season.id)!.item.value('progress'), 10);
        expect(media.byId(film.id)!.item.value('progress'), isNull);
      },
    );

    testWidgets('a franchise is disbanded from its own page', (tester) async {
      final a = _card('Декстер', type: 'series');
      final b = _card('Декстер: Новая кровь', type: 'series');
      await media.saveAll([a, b]);
      await media.setFranchise([a.id, b.id], {'id': 'f', 'name': 'Декстер'});
      await _show(tester, MediaFranchisePage(library: media, franchiseId: 'f'));
      await tester.tap(find.byKey(const ValueKey('media-franchise-edit')));
      await tester.pumpAndSettle();
      expect(find.text('Распустить франшизу'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-franchise-leave')));
      await _settle(tester);
      expect(media.franchises, isEmpty);
    });

    testWidgets('a genre or an actor on a work opens the library by it', (
      tester,
    ) async {
      final dune = _card(
        'Дюна',
        genres: ['Фантастика'],
        cast: ['Тимоти Шаламе — Пол Атрейдес'],
      );
      await media.saveAll([
        dune,
        _card('Бегущий по лезвию', genres: ['Фантастика']),
        _card('Чудо', cast: ['Тимоти Шаламе — Генри']),
        _card('Мелодрама', genres: ['Драма']),
      ]);
      await _show(tester, MediaWorkPage(library: media, id: dune.id));
      await tester.tap(
        find.byKey(const ValueKey('media-work-link:Жанры:Фантастика')),
      );
      await _settle(tester);
      expect(find.text('Бегущий по лезвию'), findsOneWidget);
      expect(find.text('Мелодрама'), findsNothing);
      expect(find.text('Чудо'), findsNothing);
      await tester.pageBack();
      await _settle(tester);

      await tester.tap(
        find.byKey(
          const ValueKey('media-work-cast:Тимоти Шаламе — Пол Атрейдес'),
        ),
      );
      await _settle(tester);
      expect(find.text('Чудо'), findsOneWidget);
      expect(find.text('Бегущий по лезвию'), findsNothing);
    });

    testWidgets('series of one franchise become one row', (tester) async {
      final parts = [
        _card(
          'Сезон 1',
          type: 'series',
          series: 'Декстер',
          season: 1,
          seriesId: 'dexter',
        ),
        _card(
          'Сезон 2',
          type: 'series',
          series: 'Декстер',
          season: 2,
          seriesId: 'dexter',
        ),
        _card(
          'Сезон 1',
          type: 'series',
          series: 'Декстер: Новая кровь',
          season: 1,
          seriesId: 'blood',
        ),
        _card('Дюна'),
      ];
      await media.saveAll(parts);
      final key = librarySeriesKey(parts.first);
      await _show(tester, MediaCyclePage(library: media, cycleKey: key));
      await tester.tap(find.byKey(const ValueKey('media-cycle-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-cycle-franchise')));
      await tester.pumpAndSettle();
      // The alike series is offered checked, the film is not offered.
      final blood = find.byKey(
        ValueKey('media-franchise-member:${parts[2].id}'),
      );
      expect(tester.widget<CheckboxListTile>(blood).value, isTrue);
      expect(find.text('Дюна'), findsNothing);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('media-franchise-name')),
            )
            .controller!
            .text,
        'Декстер',
      );
      await tester.tap(find.byKey(const ValueKey('media-franchise-save')));
      await _settle(tester);
      expect(media.franchises.values.toSet(), {'Декстер'});
      expect(media.franchise(media.franchises.keys.single), hasLength(3));

      await tester.pumpWidget(const SizedBox());
      await _show(tester, Scaffold(body: MediaLibraryView(library: media)));
      final id = media.franchises.keys.single;
      expect(find.byKey(ValueKey('media-franchise-row:$id')), findsOneWidget);
      expect(find.text('Декстер: Новая кровь'), findsNothing);
      await tester.tap(find.byKey(ValueKey('media-franchise-row:$id')));
      await _settle(tester);
      expect(find.text('Декстер: Новая кровь'), findsOneWidget);
      expect(find.text('Декстер'), findsWidgets);
    });

    testWidgets('statistics: the year\'s goal', (tester) async {
      await media.saveAll([
        _card('Дюна', total: 155, endDate: '2026-03-04'),
        _card('Тьма', type: 'series', total: 10, endDate: '2026-04-01'),
      ]);
      await _show(
        tester,
        MediaStatisticsPage(library: media, clock: () => now),
      );
      expect(find.text('Цель на 2026 год не задана'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-goal-edit')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('media-goal-input')),
        '10',
      );
      await tester.tap(find.byKey(const ValueKey('media-goal-save')));
      await _settle(tester);
      expect(find.text('Цель на 2026 год: 2 из 10'), findsOneWidget);
      expect(await media.local.meta('${mediaYearGoalPrefix}2026'), '10');
    });
  });
}
