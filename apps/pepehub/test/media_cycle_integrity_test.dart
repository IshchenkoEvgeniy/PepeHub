import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/library_features.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/video/media_editor_page.dart';
import 'package:pepehub/video/media_episodes.dart';
import 'package:pepehub/video/media_franchise.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/media_library_import.dart';
import 'package:pepehub/video/media_library_page.dart';
import 'package:pepehub/video/media_online.dart';
import 'package:pepehub/video/media_online_page.dart';
import 'package:pepehub/video/media_series_editor_page.dart';

http.Response _json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json'},
);

List<Map<String, dynamic>> _episodes(int from, int to, {int aired = 9999}) => [
  for (var n = from; n <= to; n++)
    {'n': n, 'd': n <= aired ? '2020-01-01' : '2099-01-01'},
];

void main() {
  late AppDatabase db;
  late MediaLibrary media;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    media = MediaLibrary(Repository(db));
  });
  tearDown(() async {
    media.dispose();
    await db.close();
  });

  LibraryItem card(String type, Map<String, dynamic> values) =>
      mediaLibraryItem(type, {
        ...mediaDraftValues(type, status: 'watching'),
        'title': 'Часть',
        ...values,
      });
  LibraryItem live(LibraryItem item) => media.byId(item.id)!.item;

  Future<void> show(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1280, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pumpAndSettle();
  }

  group('episodes', () {
    test('two quick ticks are both kept', () async {
      final item = await media.save(
        card('series', {'series': 'S', 'total': 10, 'progress': 4}),
      );
      final seen = mediaWatchedEpisodeSet(item);
      await Future.wait([
        media.markEpisodes(item.id, {...seen, 5}, seen: seen),
        media.markEpisodes(item.id, {...seen, 6}, seen: seen),
      ]);
      expect(mediaWatchedEpisodeSet(live(item)), {1, 2, 3, 4, 5, 6});
      await Future.wait([media.addEpisode(item.id), media.addEpisode(item.id)]);
      expect(live(item).value('progress'), 8);
    });

    test('taking an episode back keeps what was changed after it', () async {
      final item = await media.save(
        card('series', {'series': 'S', 'total': 10, 'progress': 4}),
      );
      final fifth = await media.addEpisode(item.id);
      await media.setRating([item.id], 9);
      await media.addEpisode(item.id);
      await media.undoEpisodes(item.id, fifth!);
      expect(live(item).value('rating'), 9);
      expect(mediaWatchedEpisodeSet(live(item)), {1, 2, 3, 4, 6});
    });

    test('a season set to unwatched has nothing watched', () async {
      final item = await media.save(
        card('series', {'series': 'S', 'total': 10, 'progress': 4}),
      );
      await media.setStatus([item.id], 'finished');
      final before = await media.setStatus([item.id], mediaUnwatchedStatus);
      expect(mediaWatchedEpisodeSet(live(item)), isEmpty);
      expect(live(item).value('endDate'), isNull);
      await media.undoStatus(before);
      expect(live(item).value('progress'), 10);
      expect(live(item).value('endDate'), isNotNull);
    });

    test('the next episode follows the numbers and dates of the source', () {
      final late = card('series', {
        'series': 'S',
        'progress': 2,
        'episodes': _episodes(62, 73),
      });
      expect(mediaWatchedEpisodeSet(late), {62, 63});
      expect(mediaNextEpisode(late), 64);
      expect(mediaEpisodeLimit(late), 12);
      expect(
        mediaEpisodeChanges(late, {62, 63, 64})[mediaWatchedEpisodesKey],
        isNull,
      );
      final airing = card('series', {
        'series': 'S',
        'total': 3,
        'progress': 1,
        'episodes': _episodes(1, 3, aired: 1),
      });
      expect(mediaNextEpisode(airing), isNull);
    });
  });

  group('a cycle', () {
    Future<void> mixed() => media.saveAll([
      card('anime', {
        'title': 'Сериал',
        'series': 'A',
        'seriesIndex': 1,
        'pepehub_series_id': 'x',
        'author': ['One'],
        'total': 12,
      }),
      card('movie', {
        'title': 'Фильм',
        'series': 'A',
        'seriesIndex': 2,
        'pepehub_series_id': 'x',
        'author': ['Two'],
        'total': 120,
      }),
    ]);

    testWidgets('renamed keeps the types and authors of its parts', (
      tester,
    ) async {
      await mixed();
      await show(
        tester,
        MediaSeriesEditorPage(library: media, cycleKey: 'series-id:x'),
      );
      await tester.enterText(
        find.byKey(const ValueKey('media-series-title')),
        'B',
      );
      await tester.tap(find.byKey(const ValueKey('media-series-save')));
      await tester.pumpAndSettle();
      final [first, second] = media.cycle('series-id:x');
      expect(first.item.value('series'), 'B');
      expect(first.item.value('author'), ['One']);
      expect(second.item.value('series'), 'B');
      expect(second.item.mediaType, 'movie');
      expect(second.item.values['unit'], 'minutes');
      expect(second.item.value('author'), ['Two']);
    });

    test('gives a new season its franchise', () async {
      await mixed();
      await media.setFranchise(
        [for (final e in media.entries) e.item.id],
        {'id': 'f', 'name': 'F'},
      );
      expect(media.cycleDefaults('series-id:x')['pepehub_franchise'], {
        'id': 'f',
        'name': 'F',
      });
    });

    testWidgets('linked by name only stays whole after an edit', (
      tester,
    ) async {
      await media.saveAll([
        for (var n = 1; n <= 2; n++)
          card('series', {
            'title': 'Сезон $n',
            'series': 'A',
            'seriesIndex': n,
          }),
      ]);
      final item = media.cycle('series:a').first.item;
      await show(tester, MediaEditorPage(library: media, item: item));
      await tester.tap(find.byKey(const ValueKey('media-editor-save')));
      await tester.pumpAndSettle();
      expect(media.cycles, hasLength(1));
    });

    test('is found at once in a large library', () async {
      await media.saveAll([
        for (var i = 0; i < 3000; i++)
          card('series', {
            'title': 'Сезон',
            'series': 'Сериал ${i ~/ 5}',
            'seriesIndex': i % 5 + 1,
          }),
      ]);
      final keys = {for (final e in media.entries) librarySeriesKey(e.item)}
          .toList();
      media.cycle(keys.first);
      final watch = Stopwatch()..start();
      for (final key in keys) {
        expect(media.cycle(key), hasLength(5));
      }
      // Every series of the library, not only the visible ones.
      expect(watch.elapsedMilliseconds, lessThan(300));
    });

    test('parts without a date keep their places among new ones', () {
      expect(
        mediaCycleOrder(
          [('2001', 'a'), (null, 'b'), ('2010', 'c')],
          [('2005', 'n'), (null, 'z')],
        ),
        ['a', 'b', 'n', 'c', 'z'],
      );
    });
  });

  testWidgets('a batch changes only the seasons of this list', (tester) async {
    await media.saveAll([
      for (final (n, status) in ['watching', 'planned'].indexed)
        card('series', {
          'title': 'Сезон ${n + 1}',
          'series': 'Тьма',
          'seriesIndex': n + 1,
          'pepehub_series_id': 'dark',
          'status': status,
        }),
    ]);
    await show(tester, Scaffold(body: MediaLibraryView(library: media)));
    await tester.longPress(find.text('Тьма'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('media-batch-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Просмотрено').last);
    await tester.pumpAndSettle();
    List<String> statuses() => [
      for (final e in media.cycle('series-id:dark')) mediaStatus(e.item),
    ];
    expect(statuses(), ['finished', 'planned']);
    await tester.tap(find.text('Вернуть'));
    await tester.pumpAndSettle();
    expect(statuses(), ['watching', 'planned']);
  });

  test('a folder with part of the season does not finish it', () async {
    await media.save(
      card('series', {
        'series': 'S',
        'seriesIndex': 1,
        'pepehub_series_id': 's',
        'total': 10,
        'progress': 2,
      }),
    );
    final plan = mediaPlanSeasons(media, [
      MediaLibraryProposal(
        card('series', {
          'seriesIndex': 1,
          'status': 'finished',
          'total': 5,
          'progress': 5,
          'endDate': '2024-01-01',
        }),
        const MediaLibraryLink('v'),
        watched: true,
        files: 5,
        watchedFiles: 5,
      ),
    ], cycle: media.cycles.single);
    final item = plan.single.item;
    expect(mediaStatus(item), 'watching');
    expect(item.value('progress'), 5);
    expect(item.value('endDate'), isNull);
  });

  group('online', () {
    Map anime({int episodes = 0, int aired = 7, String status = 'ongoing'}) => {
      'id': 3,
      'name': 'Titans',
      'russian': 'Титаны',
      'kind': 'tv',
      'status': status,
      'episodes': episodes,
      'episodes_aired': aired,
      'myanimelist_id': 3,
    };
    MockClient shikimori(Map data) => MockClient(
      (request) async => request.url.host != 'shikimori.io'
          ? _json({'data': {}})
          : request.url.path.endsWith('/roles')
          ? _json([])
          : _json(data),
    );
    Future<LibraryItem> season(int? total) => media.save(
      card('anime', {
        'series': 'Титаны',
        'seriesIndex': 3,
        'total': total,
        'pepehub_online': {'source': 'shikimori', 'id': '3'},
      }),
    );

    test('an airing anime has no total yet', () async {
      final item = await season(5);
      await refreshMediaOnline(media, item, client: shikimori(anime()));
      expect(live(item).value('total'), isNull);
      final own = await season(24);
      await refreshMediaOnline(media, own, client: shikimori(anime()));
      expect(live(own).value('total'), 24);
    });

    test('a season taken from a franchise gets its new episodes', () async {
      final item = await season(5);
      await refreshMediaOnline(
        media,
        item,
        client: shikimori(anime(episodes: 12, status: 'released')),
      );
      expect(live(item).value('total'), 12);
    });

    test('one season is refreshed without asking for the others', () async {
      await writeMediaTmdbToken(media.local, 'a' * 32);
      final asked = <String>[];
      final item = await media.save(
        card('series', {
          'series': 'S',
          'seriesIndex': 2,
          'pepehub_online': {'source': 'tmdb', 'id': 'tv/1', 'season': 2},
        }),
      );
      await refreshMediaOnline(
        media,
        item,
        client: MockClient((request) async {
          asked.add(request.url.path);
          return request.url.path.contains('/season/')
              ? _json({
                  'episodes': [
                    {'episode_number': 1, 'air_date': '2020-01-01'},
                  ],
                })
              : _json({
                  'id': 1,
                  'name': 'S',
                  'seasons': [
                    for (var n = 1; n <= 5; n++)
                      {'season_number': n, 'episode_count': 8},
                  ],
                });
        }),
      );
      expect(asked, ['/3/tv/1', '/3/tv/1/season/2']);
      expect(live(item).value('total'), 1);
    });
  });
}
