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
import 'package:pepehub/video/media_online_page.dart';
import 'package:pepehub/video/media_work_page.dart';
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
          if (request.url.host == 'graphql.anilist.co') {
            expect(jsonDecode(request.body)['variables'], {'m': 52991});
            return _json({
              'data': {
                'Media': {'averageScore': 90},
              },
            });
          }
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
              'score': '9.24',
              'rating': 'pg_13',
              'myanimelist_id': 52991,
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
      expect(details.ratings, {'shikimori': 9.2, 'anilist': 9.0});
      expect(details.ageRating, 'PG-13');
      expect(details.episodeRuntime, 24);
      expect(details.malId, 52991);
      final card = details.cardValues(season: 1);
      expect(card['ratings'], {'shikimori': 9.2, 'anilist': 9.0});
      expect(card['episodeRuntime'], 24);
      expect(card['ageRating'], 'PG-13');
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

    test('TMDB film: Russian age rating, IMDb, score, collection', () async {
      final catalog = MediaOnlineCatalog(
        MockClient((request) async {
          switch (request.url.path) {
            case '/3/movie/438631':
              expect(
                request.url.queryParameters['append_to_response'],
                'credits,release_dates',
              );
              return _json({
                'title': 'Дюна',
                'original_title': 'Dune',
                'release_date': '2021-09-15',
                'runtime': 155,
                'vote_average': 7.786,
                'vote_count': 12000,
                'imdb_id': 'tt1160419',
                'genres': [],
                'production_companies': [
                  {'name': 'Legendary Pictures'},
                ],
                'belongs_to_collection': {'id': 726871},
                'credits': {
                  'cast': [],
                  'crew': [
                    {'job': 'Director', 'name': 'Дени Вильнёв'},
                  ],
                },
                'release_dates': {
                  'results': [
                    {
                      'iso_3166_1': 'US',
                      'release_dates': [
                        {'certification': 'PG-13'},
                      ],
                    },
                    {
                      'iso_3166_1': 'RU',
                      'release_dates': [
                        {'certification': ''},
                        {'certification': '12+'},
                      ],
                    },
                  ],
                },
              });
            case '/3/collection/726871':
              return _json({
                'name': 'Дюна (Коллекция)',
                'parts': [
                  {
                    'id': 693134,
                    'title': 'Дюна: Часть вторая',
                    'release_date': '2024-02-27',
                  },
                  {'id': 438631, 'title': 'Дюна', 'release_date': '2021-09-15'},
                  {'id': 1, 'title': 'Дюна: Мессия'},
                ],
              });
          }
          return _json({}, 404);
        }),
        tmdbToken: 'long-bearer-token-for-tests',
      );
      final details = await catalog.details(
        const MediaOnlineHit(
          source: 'tmdb',
          id: 'movie/438631',
          type: 'movie',
          title: '',
        ),
      );
      expect(details.ageRating, '12+');
      expect(details.imdbId, 'tt1160419');
      expect(details.ratings, {'tmdb': 7.8});
      expect(details.networks, ['Legendary Pictures']);
      expect(details.creators, ['Дени Вильнёв']);
      expect(details.cardValues()['total'], 155);
      expect(details.cardValues()['network'], 'Legendary Pictures');

      final franchise = (await catalog.franchise(details))!;
      expect(franchise.name, 'Дюна');
      expect(franchise.parts.map((p) => p.hit.title), [
        'Дюна',
        'Дюна: Часть вторая',
        'Дюна: Мессия',
      ], reason: 'release order, undated last');
      expect(franchise.parts.first.current, isTrue);
    });

    test('TMDB series without creators names its channel', () async {
      final catalog = MediaOnlineCatalog(
        MockClient((request) async {
          if (request.url.path == '/3/tv/34634') {
            return _json({
              'name': 'Золотая лихорадка',
              'first_air_date': '2010-12-03',
              'created_by': [],
              'networks': [
                {'name': 'Discovery'},
              ],
              'episode_run_time': [],
              'vote_average': 7.4,
              'vote_count': 2,
              'seasons': [
                {'season_number': 1, 'episode_count': 3},
              ],
              'content_ratings': {
                'results': [
                  {'iso_3166_1': 'US', 'rating': 'TV-PG'},
                ],
              },
              'external_ids': {'imdb_id': 'tt1800864'},
            });
          }
          return _json({
            'episodes': [
              for (final (n, minutes) in [(1, 43), (2, 44), (3, 90)].indexed)
                {'episode_number': n + 1, 'runtime': minutes.$2},
            ],
          });
        }),
        tmdbToken: 'long-bearer-token-for-tests',
      );
      final details = await catalog.details(
        const MediaOnlineHit(
          source: 'tmdb',
          id: 'tv/34634',
          type: 'series',
          title: '',
        ),
      );
      expect(details.creators, ['Discovery']);
      expect(details.networks, ['Discovery']);
      expect(details.episodeRuntime, 44, reason: 'median of the episodes');
      expect(details.ageRating, 'TV-PG');
      expect(details.imdbId, 'tt1800864');
      expect(details.ratings, isEmpty, reason: 'two votes are not a score');
      expect(await catalog.franchise(details), isNull);
    });

    test(
      'a Shikimori franchise keeps the sequel line as the main one',
      () async {
        final catalog = MediaOnlineCatalog(
          MockClient((request) async {
            expect(request.url.path, '/api/animes/2/franchise');
            Map node(int id, String kind, int year) => {
              'id': id,
              'name': 'Часть $id',
              'kind': kind,
              'year': year,
              'date': DateTime.utc(year).millisecondsSinceEpoch ~/ 1000,
              'image_url': 'https://shikimori.io/system/animes/x96/$id.jpg',
            };
            Map link(int a, int b, String relation) => {
              'source_id': a,
              'target_id': b,
              'relation': relation,
            };
            return _json({
              'current_id': 2,
              'nodes': [
                node(3, 'TV Сериал', 2015),
                node(1, 'TV Сериал', 2013),
                node(2, 'TV Сериал', 2014),
                node(4, 'Клип', 2014),
                node(5, 'TV Сериал', 2016),
                node(6, 'OVA', 2014),
              ],
              'links': [
                link(1, 2, 'sequel'),
                link(3, 2, 'prequel'),
                link(1, 5, 'spin_off'),
                link(2, 6, 'side_story'),
                link(2, 4, 'other'),
              ],
            });
          }),
        );
        const details = MediaOnlineDetails(
          source: 'anilist',
          id: '99',
          type: 'anime',
          title: 'Часть 2',
          malId: 2,
        );
        final franchise = (await catalog.franchise(details))!;
        expect(franchise.name, 'Часть 1');
        expect(franchise.mainParts.map((p) => p.hit.id), ['1', '2', '3']);
        expect(franchise.parts.where((p) => !p.main).map((p) => p.hit.id), [
          '6',
          '5',
        ], reason: 'spin-off and OVA offered, the clip left out');
        expect(franchise.parts.firstWhere((p) => p.current).hit.id, '2');
        expect(
          franchise.parts.first.hit.posterUrl,
          'https://shikimori.io/system/animes/original/1.jpg',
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
      final seriesField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Название сериала',
      );
      expect(
        tester.widget<TextField>(seriesField).controller!.text,
        'Breaking Bad',
        reason: 'the series name is visible, not only stored',
      );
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

    testWidgets('an anime from Shikimori adds its franchise as one cycle', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final previous = mediaOnlineHttpClient;
      mediaOnlineHttpClient = () => _franchiseClient();
      addTearDown(() => mediaOnlineHttpClient = previous);

      final item = mediaLibraryItem('anime', {
        ...mediaDraftValues('anime'),
        'title': 'Титаны 2',
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.data(Brightness.dark),
          home: MediaEditorPage(library: media, item: item, isNew: true),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('media-online-fill')));
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('media-online-hit:shikimori:2')),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-online-keep')));
      await _settle(tester);
      // The franchise: parts 1 and 3 are offered and checked.
      expect(find.byKey(const ValueKey('media-franchise:1')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-franchise-add')));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('media-franchise-pending')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('media-editor-save')));
      await _settle(tester);

      final cycle = media.cycles.single;
      expect(cycle.name, 'Титаны');
      final parts = {
        for (final e in cycle.entries) e.item.value('seriesIndex'): e.item,
      };
      expect(parts.keys.toSet(), {1, 2, 3});
      expect(parts[2]!.id, item.id);
      expect(parts[2]!.value('status'), 'finished');
      expect(parts[1]!.value('status'), mediaUnwatchedStatus);
      expect(parts[3]!.value('title'), 'Титаны 3');
      expect(parts[3]!.value('total'), 12);
      expect(parts[3]!.values['ratings'], {'shikimori': 8.0});
      expect({
        for (final p in parts.values) p.values['pepehub_series_id'],
      }, hasLength(1));
    });

    testWidgets('an anime series takes its seasons from the franchise', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final previous = mediaOnlineHttpClient;
      mediaOnlineHttpClient = () => _franchiseClient();
      addTearDown(() => mediaOnlineHttpClient = previous);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.data(Brightness.dark),
          home: MediaSeriesEditorPage(library: media, type: 'anime'),
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('media-series-title')),
        'Титаны',
      );
      await tester.tap(find.byKey(const ValueKey('media-series-online')));
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('media-online-hit:shikimori:2')),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-online-replace')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-franchise-add')));
      await _settle(tester);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('media-series-count')))
            .controller!
            .text,
        '3',
      );
      await tester.tap(find.byKey(const ValueKey('media-series-save')));
      await _settle(tester);

      final seasons = {
        for (final e in media.cycles.single.entries)
          e.item.value('seriesIndex'): e.item,
      };
      expect(media.cycles.single.name, 'Титаны');
      expect(seasons.keys.toSet(), {1, 2, 3});
      expect(seasons[3]!.value('title'), 'Титаны 3');
      expect(seasons[3]!.value('total'), 12);
      expect(seasons[3]!.values['pepehub_online'], {
        'source': 'shikimori',
        'id': '3',
      });
      expect(seasons[1]!.values['year'], 2013);
    });

    testWidgets('a cycle is completed from its franchise, renumbered', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final previous = mediaOnlineHttpClient;
      mediaOnlineHttpClient = () => _franchiseClient();
      addTearDown(() => mediaOnlineHttpClient = previous);

      final watched = mediaLibraryItem('anime', {
        ...mediaDraftValues('anime'),
        'title': 'Титаны 2',
        'series': 'Титаны',
        'seriesIndex': 1,
        'year': 2014,
        'pepehub_series_id': 'titans',
        'pepehub_online': {'source': 'shikimori', 'id': '2'},
      });
      await media.save(watched);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.data(Brightness.dark),
          home: MediaCyclePage(
            library: media,
            cycleKey: librarySeriesKeyOf(media, watched.id),
          ),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-cycle-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-cycle-extend')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-franchise-add')));
      await _settle(tester);

      final parts = {
        for (final e in media.cycles.single.entries)
          e.item.value('seriesIndex'): e.item,
      };
      expect(parts.keys.toSet(), {1, 2, 3});
      expect(parts[2]!.id, watched.id);
      expect(parts[1]!.value('title'), 'Титаны');
      expect(parts[1]!.value('status'), mediaUnwatchedStatus);
      expect(parts[3]!.value('title'), 'Титаны 3');
      expect(
        {for (final p in parts.values) p.values['pepehub_series_id']},
        {'titans'},
      );
    });

    testWidgets('unchecked sources stay unchecked per type, across visits', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = MockClient((_) async => _json([]));
      Future<void> openSearch() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.data(Brightness.dark),
            home: MediaOnlineSearchPage(
              library: media,
              type: 'anime',
              query: '',
              client: client,
            ),
          ),
        );
        await _settle(tester);
      }

      bool checked(String source) => tester
          .widget<FilterChip>(
            find.byKey(ValueKey('media-online-source:$source')),
          )
          .selected;

      await openSearch();
      expect(checked('tvmaze'), isTrue, reason: 'all at first');
      await tester.tap(
        find.byKey(const ValueKey('media-online-source:tvmaze')),
      );
      await tester.pumpAndSettle();
      expect(checked('tvmaze'), isFalse);

      await tester.tap(find.byKey(const ValueKey('media-online-type:series')));
      await tester.pumpAndSettle();
      expect(checked('tvmaze'), isTrue, reason: 'series keep their own choice');
      await tester.tap(find.byKey(const ValueKey('media-online-type:anime')));
      await tester.pumpAndSettle();
      expect(checked('tvmaze'), isFalse);
      expect(checked('shikimori'), isTrue);

      await openSearch();
      expect(checked('tvmaze'), isFalse, reason: 'remembered on the device');
      expect(checked('anilist'), isTrue);
      expect(
        await media.local.meta('${mediaOnlineSourcesKey}anime'),
        'shikimori,anilist',
      );
    });
  });
}

/// Shikimori with a franchise of three TV seasons, ids 1–3.
MockClient _franchiseClient() => MockClient((request) async {
  if (request.url.host != 'shikimori.io') return _json({'data': {}});
  final path = request.url.path;
  Map anime(int id) => {
    'id': id,
    'name': 'Titans $id',
    'russian': id == 1 ? 'Титаны' : 'Титаны $id',
    'kind': 'tv',
    'episodes': 12,
    'aired_on': '${2012 + id}-04-01',
    'score': '8.0',
    'myanimelist_id': id,
    'studios': [
      {'name': 'Wit'},
    ],
    'image': {'original': '/assets/globals/missing_original.jpg'},
  };
  if (path == '/api/animes') return _json([anime(2)]);
  if (path.endsWith('/roles')) return _json([]);
  if (path.endsWith('/franchise')) {
    return _json({
      'nodes': [
        for (final id in [1, 2, 3])
          {
            'id': id,
            'name': id == 1 ? 'Титаны' : 'Титаны $id',
            'kind': 'TV Сериал',
            'year': 2012 + id,
            'date': DateTime.utc(2012 + id).millisecondsSinceEpoch ~/ 1000,
          },
      ],
      'links': [
        {'source_id': 1, 'target_id': 2, 'relation': 'sequel'},
        {'source_id': 2, 'target_id': 3, 'relation': 'sequel'},
      ],
    });
  }
  final id = int.tryParse(path.split('/').last);
  return id == null ? _json({}, 404) : _json(anime(id));
});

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
