import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/video/media_editor_page.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/media_online.dart';
import 'package:pepehub/video/media_series_editor_page.dart';

http.Response _json(Object value, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  status,
  headers: {'content-type': 'application/json'},
);

/// TVmaze's «Breaking Bad» cut down to two seasons.
Map<String, dynamic> get _tvmazeShow => {
  'id': 169,
  'name': 'Breaking Bad',
  'type': 'Scripted',
  'language': 'English',
  'genres': ['Drama', 'Crime'],
  'premiered': '2008-01-20',
  'summary': '<p><b>Breaking Bad</b> follows Walter White &amp; family.</p>',
  'network': {
    'name': 'AMC',
    'country': {'name': 'United States'},
  },
  'image': {'original': 'https://static.tvmaze.com/bb.jpg'},
  '_embedded': {
    'cast': [
      {
        'person': {'name': 'Bryan Cranston'},
        'character': {'name': 'Walter White'},
      },
    ],
    'crew': [
      {
        'type': 'Creator',
        'person': {'name': 'Vince Gilligan'},
      },
      {
        'type': 'Producer',
        'person': {'name': 'Someone Else'},
      },
    ],
    'episodes': [
      for (var n = 1; n <= 7; n++)
        {
          'season': 1,
          'number': n,
          'name': 'S1E$n',
          'airdate': '2008-01-${(19 + n).toString().padLeft(2, '0')}',
        },
      for (var n = 1; n <= 13; n++)
        {
          'season': 2,
          'number': n,
          'name': 'S2E$n',
          'airdate': '2009-03-${n.toString().padLeft(2, '0')}',
        },
    ],
  },
};

void main() {
  group('sources', () {
    test(
      'TVmaze gives seasons with dated episodes, cast and creators',
      () async {
        final catalog = MediaOnlineCatalog(
          MockClient((request) async {
            expect(request.url.host, 'api.tvmaze.com');
            if (request.url.path == '/search/shows') {
              return _json([
                {'score': 1, 'show': _tvmazeShow},
              ]);
            }
            expect(request.url.path, '/shows/169');
            return _json(_tvmazeShow);
          }),
        );
        final found = await catalog.search('breaking bad', 'series', {
          'tvmaze',
        });
        expect(found.failures, isEmpty);
        expect(found.hits.single.title, 'Breaking Bad');
        expect(found.hits.single.year, 2008);

        final details = await catalog.details(found.hits.single);
        expect(details.seasons.map((s) => s.number), [1, 2]);
        expect(details.creators, ['Vince Gilligan']);
        expect(details.cast, ['Bryan Cranston — Walter White']);
        expect(details.countries, ['United States']);
        expect(
          details.description,
          'Breaking Bad follows Walter White & family.',
        );

        final card = details.cardValues(season: 2);
        expect(card['total'], 13);
        expect(card['year'], 2009);
        expect(card['releaseDate'], '2009-03-01');
        expect((card['episodes'] as List).first, {
          'n': 1,
          't': 'S2E1',
          'd': '2009-03-01',
        });
        expect(card['pepehub_online'], {
          'source': 'tvmaze',
          'id': '169',
          'season': 2,
        });
        expect(card['author'], ['Vince Gilligan']);
      },
    );

    test('Shikimori: Russian titles, studio as creator, no BBCode', () async {
      final catalog = MediaOnlineCatalog(
        MockClient((request) async {
          expect(request.url.host, 'shikimori.io');
          expect(request.headers['User-Agent'], contains('PepeHub'));
          return switch (request.url.path) {
            '/api/animes' => _json([
              {
                'id': 52991,
                'name': 'Sousou no Frieren',
                'russian': 'Провожающая в последний путь Фрирен',
                'kind': 'tv',
                'episodes': 28,
                'aired_on': '2023-09-29',
                'image': {'original': '/system/animes/original/52991.jpg'},
              },
            ]),
            '/api/animes/52991' => _json({
              'id': 52991,
              'name': 'Sousou no Frieren',
              'russian': 'Провожающая в последний путь Фрирен',
              'kind': 'tv',
              'episodes': 28,
              'aired_on': '2023-09-29',
              'duration': 24,
              'description':
                  'Отряд героя [character=186854]Химмеля[/character] вернулся.',
              'genres': [
                {'name': 'Drama', 'russian': 'Драма'},
              ],
              'studios': [
                {'name': 'Madhouse'},
              ],
              'image': {'original': '/system/animes/original/52991.jpg'},
            }),
            _ => _json([
              {
                'roles': ['Main'],
                'character': {'name': 'Frieren', 'russian': 'Фрирен'},
                'person': null,
              },
              {
                'roles': ['Director'],
                'character': null,
                'person': {
                  'name': 'Keiichirou Saitou',
                  'russian': 'Кэйитиро Сайто',
                },
              },
            ]),
          };
        }),
      );
      final found = await catalog.search('frieren', 'anime', {'shikimori'});
      final hit = found.hits.single;
      expect(hit.type, 'anime');
      expect(
        hit.posterUrl,
        'https://shikimori.io/system/animes/original/52991.jpg',
      );
      final details = await catalog.details(hit);
      expect(details.title, 'Провожающая в последний путь Фрирен');
      expect(details.creators, ['Madhouse']);
      expect(details.genres, ['Драма']);
      expect(details.cast, ['Фрирен']);
      expect(details.description, 'Отряд героя Химмеля вернулся.');
      expect(details.cardValues(season: 1)['total'], 28);
    });

    test(
      'AniList keeps a schedule only when it covers every episode',
      () async {
        final schedule = [
          for (var n = 1; n <= 3; n++)
            {'episode': n, 'airingAt': 1696000000 + n * 604800},
        ];
        Map media(int episodes) => {
          'data': {
            'Media': {
              'id': 1,
              'format': 'TV',
              'episodes': episodes,
              'countryOfOrigin': 'JP',
              'title': {'english': 'Show', 'native': 'ショー'},
              'startDate': {'year': 2023, 'month': 10, 'day': 6},
              'genres': ['Drama'],
              'studios': {
                'nodes': [
                  {'name': 'MADHOUSE'},
                ],
              },
              'coverImage': {'large': 'https://s4.anilist.co/x.jpg'},
              'characters': {
                'edges': [
                  {
                    'role': 'MAIN',
                    'node': {
                      'name': {'full': 'Frieren'},
                    },
                    'voiceActors': [
                      {
                        'name': {'full': 'Atsumi Tanezaki'},
                      },
                    ],
                  },
                ],
              },
              'staff': {'edges': []},
              'airingSchedule': {'nodes': schedule},
            },
          },
        };
        var episodes = 3;
        final catalog = MediaOnlineCatalog(
          MockClient((request) async {
            expect(request.method, 'POST');
            return _json(media(episodes));
          }),
        );
        const hit = MediaOnlineHit(
          source: 'anilist',
          id: '1',
          type: 'anime',
          title: '',
        );
        final full = await catalog.details(hit);
        expect(full.cast, ['Atsumi Tanezaki — Frieren']);
        expect(full.countries, ['Япония']);
        expect(full.seasons.single.episodes, hasLength(3));
        expect(full.date, '2023-10-06');

        episodes = 12;
        final partial = await catalog.details(hit);
        expect(partial.seasons.single.episodes, isEmpty);
        expect(partial.seasons.single.total, 12);
      },
    );

    test(
      'TMDB: bearer token or API key, anime detected, seasons fetched',
      () async {
        final requests = <http.BaseRequest>[];
        MockClient client() => MockClient((request) async {
          requests.add(request);
          final path = request.url.path;
          if (path == '/3/search/multi') {
            return _json({
              'results': [
                {
                  'id': 1,
                  'media_type': 'tv',
                  'name': 'Фрирен',
                  'original_name': '葬送のフリーレン',
                  'first_air_date': '2023-09-29',
                  'genre_ids': [16, 18],
                  'origin_country': ['JP'],
                  'original_language': 'ja',
                },
                {
                  'id': 2,
                  'media_type': 'tv',
                  'name': 'Breaking Bad',
                  'genre_ids': [18],
                  'origin_country': ['US'],
                  'original_language': 'en',
                },
              ],
            });
          }
          if (path == '/3/tv/1') {
            return _json({
              'name': 'Фрирен',
              'original_name': '葬送のフリーレン',
              'first_air_date': '2023-09-29',
              'original_language': 'ja',
              'genres': [
                {'id': 16, 'name': 'мультфильм'},
              ],
              'created_by': [],
              'production_countries': [
                {'name': 'Япония'},
              ],
              'poster_path': '/p.jpg',
              'seasons': [
                {'season_number': 0, 'name': 'Спецвыпуски', 'episode_count': 2},
                {
                  'season_number': 1,
                  'name': 'Сезон 1',
                  'episode_count': 28,
                  'air_date': '2023-09-29',
                },
              ],
              'aggregate_credits': {
                'cast': [
                  {
                    'name': 'Atsumi Tanezaki',
                    'roles': [
                      {'character': 'Frieren'},
                    ],
                  },
                ],
              },
            });
          }
          if (path == '/3/tv/1/season/1') {
            return _json({
              'episodes': [
                {
                  'episode_number': 1,
                  'name': 'Конец пути',
                  'air_date': '2023-09-29',
                },
              ],
            });
          }
          return _json({'status_message': 'nope'}, 404);
        });

        final bearer = MediaOnlineCatalog(
          client(),
          tmdbToken: 'eyJhbGciOi.long.token',
        );
        final found = await bearer.search('фрирен', 'anime', {'tmdb'});
        expect(found.hits.map((h) => h.title), ['Фрирен']);
        expect(found.hits.single.type, 'anime');
        expect(
          requests.last.headers['Authorization'],
          'Bearer eyJhbGciOi.long.token',
        );
        expect(requests.last.url.queryParameters['language'], 'ru-RU');

        final details = await bearer.details(found.hits.single);
        expect(details.type, 'anime');
        expect(details.genres, ['Мультфильм']);
        expect(details.seasons.map((s) => s.number), [
          1,
        ], reason: 'no specials');
        expect(details.seasons.single.episodes.single.title, 'Конец пути');
        expect(details.posterUrl, 'https://image.tmdb.org/t/p/w500/p.jpg');

        requests.clear();
        final key = MediaOnlineCatalog(
          client(),
          tmdbToken: '0123456789abcdef0123456789abcdef',
        );
        await key.search('фрирен', 'anime', {'tmdb'});
        expect(requests.single.headers['Authorization'], isNull);
        expect(
          requests.single.url.queryParameters['api_key'],
          '0123456789abcdef0123456789abcdef',
        );
      },
    );

    test('a wrong TMDB key fails TMDB only; no key means no TMDB', () async {
      final catalog = MediaOnlineCatalog(
        MockClient((request) async {
          if (request.url.host == 'api.themoviedb.org') {
            return _json({'status_message': 'Invalid API key'}, 401);
          }
          return _json([
            {'score': 1, 'show': _tvmazeShow},
          ]);
        }),
        tmdbToken: 'bad-token-that-is-long-enough',
      );
      final found = await catalog.search('breaking', 'series', {
        'tmdb',
        'tvmaze',
      });
      expect(found.hits.single.source, 'tvmaze');
      expect(found.failures['tmdb'], contains('Ключ TMDB не подошёл'));

      final keyless = MediaOnlineCatalog(MockClient((_) async => _json([])));
      expect(keyless.sourcesFor('series'), {'tvmaze'});
      expect(keyless.sourcesFor('anime'), {'shikimori', 'tvmaze', 'anilist'});
      expect(keyless.sourcesFor('movie'), {'shikimori', 'anilist'});
    });
  });

  group('library', () {
    late AppDatabase db;
    late Repository repo;
    late MediaLibrary media;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repository(db);
      media = MediaLibrary(repo);
    });
    tearDown(() async {
      media.dispose();
      await db.close();
    });

    test('the TMDB key stays in the device database only', () async {
      await writeMediaTmdbToken(repo, '  token  ');
      expect(await readMediaTmdbToken(repo), 'token');
      expect(
        mediaFolderProfile.settingPrefixes.any(
          (p) => mediaTmdbTokenKey.startsWith(p),
        ),
        isFalse,
      );
      await writeMediaTmdbToken(repo, '');
      expect(await readMediaTmdbToken(repo), isNull);
    });

    test(
      'updateParts writes each season its own values and adds seasons',
      () async {
        final first = mediaLibraryItem('series', {
          ...mediaDraftValues('series'),
          'series': 'Breaking Bad',
          'seriesIndex': 1,
          'pepehub_series_id': 'bb',
          'rating': 9,
        });
        await media.saveAll([first]);
        await media.updateParts(
          {
            first.id: {
              'episodes': [
                {'n': 1, 't': 'Pilot', 'd': '2008-01-20'},
              ],
              'total': 7,
            },
          },
          added: [
            mediaLibraryItem('series', {
              ...mediaDraftValues('series', status: mediaUnwatchedStatus),
              'series': 'Breaking Bad',
              'seriesIndex': 2,
              'pepehub_series_id': 'bb',
            }),
          ],
        );
        final cycle = media.cycle(librarySeriesKeyOf(media, first.id));
        expect(cycle, hasLength(2));
        final own = media.byId(first.id)!.item;
        expect(own.value('rating'), 9);
        expect(own.value('total'), 7);
        expect(mediaEpisodes(own.values).single.title, 'Pilot');
        expect(media.archive, hasLength(2), reason: 'season 2 is unwatched');
      },
    );

    testWidgets('the editor fills a season from TVmaze and saves it', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final previous = mediaOnlineHttpClient;
      mediaOnlineHttpClient = () => MockClient((request) async {
        if (request.url.path == '/search/shows') {
          return _json([
            {'score': 1, 'show': _tvmazeShow},
          ]);
        }
        if (request.url.path == '/shows/169') return _json(_tvmazeShow);
        return http.Response('', 404);
      });
      addTearDown(() => mediaOnlineHttpClient = previous);

      final item = mediaLibraryItem('series', {
        ...mediaDraftValues('series'),
        'title': 'Breaking Bad',
      });
      LibraryItem? saved;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.data(Brightness.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  saved = await Navigator.push<LibraryItem>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => MediaEditorPage(
                        library: media,
                        item: item,
                        isNew: true,
                      ),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-online-fill')));
      await _settle(tester);
      // Only TVmaze answers series without a TMDB key; it searched at once.
      await tester.tap(
        find.byKey(const ValueKey('media-online-hit:tvmaze:169')),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-online-season:2')));
      await _settle(tester);
      // The title was filled: replace or keep — keep the rest.
      await tester.tap(find.byKey(const ValueKey('media-online-keep')));
      await _settle(tester);
      expect(find.text('Vince Gilligan'), findsOneWidget);
      expect(find.text('Drama, Crime'), findsOneWidget);
      expect(find.text('13'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-editor-save')));
      await _settle(tester);

      expect(saved, isNotNull);
      final card = media.byId(saved!.id)!.item;
      expect(card.value('series'), 'Breaking Bad');
      expect(card.value('seriesIndex'), 2);
      expect(card.values['year'], 2009);
      expect(card.value('status'), 'finished', reason: 'outcome untouched');
      expect(mediaEpisodes(card.values), hasLength(13));
      expect(card.values['cast'], ['Bryan Cranston — Walter White']);
      expect(card.values['pepehub_online'], {
        'source': 'tvmaze',
        'id': '169',
        'season': 2,
      });
    });

    testWidgets('a new series from TVmaze becomes dated seasons', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final previous = mediaOnlineHttpClient;
      mediaOnlineHttpClient = () => MockClient((request) async {
        if (request.url.path == '/search/shows') {
          return _json([
            {'score': 1, 'show': _tvmazeShow},
          ]);
        }
        if (request.url.path == '/shows/169') return _json(_tvmazeShow);
        return http.Response('', 404);
      });
      addTearDown(() => mediaOnlineHttpClient = previous);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.data(Brightness.dark),
          home: MediaSeriesEditorPage(library: media),
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('media-series-title')),
        'breaking bad',
      );
      await tester.tap(find.byKey(const ValueKey('media-series-online')));
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('media-online-hit:tvmaze:169')),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-online-replace')));
      await _settle(tester);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('media-series-count')))
            .controller!
            .text,
        '2',
      );
      await tester.tap(find.byKey(const ValueKey('media-series-save')));
      await _settle(tester);

      final seasons = media.cycles.single.entries;
      expect(seasons, hasLength(2));
      final second = seasons
          .firstWhere((e) => e.item.value('seriesIndex') == 2)
          .item;
      expect(second.value('series'), 'Breaking Bad');
      expect(second.value('status'), mediaUnwatchedStatus);
      expect(second.value('total'), 13);
      expect(second.values['year'], 2009);
      expect(mediaEpisodes(second.values).last.date, '2009-03-13');
      expect(second.value('author'), ['Vince Gilligan']);
    });
  });
}

String librarySeriesKeyOf(MediaLibrary media, String id) =>
    media.cycles.firstWhere((c) => c.entries.any((e) => e.item.id == id)).key;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}
