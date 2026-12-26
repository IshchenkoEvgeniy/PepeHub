import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../data/repository.dart';

/// Online catalogs a media card can be filled from. Nothing is requested
/// without the user asking: the editor's «Найти в интернете» button.
const mediaOnlineSources = {
  'tmdb': 'TMDB',
  'shikimori': 'Shikimori',
  'tvmaze': 'TVmaze',
  'anilist': 'AniList',
};

/// Which sources know which kind of work.
const mediaOnlineSourceTypes = {
  'tmdb': {'movie', 'series', 'anime'},
  'shikimori': {'movie', 'anime'},
  'tvmaze': {'series', 'anime'},
  'anilist': {'movie', 'anime'},
};

/// Makes the HTTP client of the online search; tests replace it.
http.Client Function() mediaOnlineHttpClient = http.Client.new;

/// Prefix of the sources left checked for each type of work, e.g.
/// `media-online-sources:anime` = `shikimori,anilist`. Device-local.
const mediaOnlineSourcesKey = 'media-online-sources:';

/// Device-local: the token is a credential and never enters the library
/// folder, a backup or another device.
const mediaTmdbTokenKey = 'media-online-tmdb-token';

const mediaTmdbNotice =
    'This product uses the TMDB API but is not endorsed or certified by TMDB.';

/// Limits that keep a card small: it is synchronized to every device.
const _castLimit = 15;
const _descriptionLimit = 2000;
const _episodeLimit = 500;

/// One search result.
class MediaOnlineHit {
  final String source, id;

  /// `movie`, `series` or `anime`.
  final String type;
  final String title, originalTitle;
  final int? year;
  final String? posterUrl;

  /// «TV, 28 серий», «Фильм».
  final String note;
  const MediaOnlineHit({
    required this.source,
    required this.id,
    required this.type,
    required this.title,
    this.originalTitle = '',
    this.year,
    this.posterUrl,
    this.note = '',
  });
}

class MediaOnlineEpisode {
  final int number;
  final String title;

  /// `yyyy-mm-dd`, when known.
  final String? date;
  const MediaOnlineEpisode(this.number, {this.title = '', this.date});

  Map<String, dynamic> toJson() => {
    'n': number,
    if (title.isNotEmpty) 't': title,
    'd': ?date,
  };

  static List<MediaOnlineEpisode> list(Object? value) => [
    if (value is List)
      for (final row in value)
        if (row is Map && row['n'] is num)
          MediaOnlineEpisode(
            (row['n'] as num).toInt(),
            title: row['t'] is String ? row['t'] as String : '',
            date: row['d'] is String ? row['d'] as String : null,
          ),
  ];
}

class MediaOnlineSeason {
  final int number;
  final String title;
  final String? date, posterUrl, description;
  final int? episodeCount;

  /// Episodes out so far, when the source does not know how many there will
  /// be: a season still airing.
  final int? airedCount;
  final List<MediaOnlineEpisode> episodes;

  /// A season that is a work of its own in the source (an anime season
  /// gathered from a franchise): its source, ID and own values.
  final Map<String, dynamic>? reference;
  final Map<String, dynamic> own;
  const MediaOnlineSeason(
    this.number, {
    this.title = '',
    this.date,
    this.posterUrl,
    this.description,
    this.episodeCount,
    this.airedCount,
    this.episodes = const [],
    this.reference,
    this.own = const {},
  });

  int? get year => _year(date);
  int? get total => episodes.isNotEmpty ? episodes.length : episodeCount;
}

/// Everything a source told about one work.
class MediaOnlineDetails {
  final String source, id, type;
  final String title, originalTitle;
  final int? year;

  /// First release, `yyyy-mm-dd`.
  final String? date;
  final String description;
  final List<String> genres, creators, cast, countries;

  /// A film's minutes.
  final int? runtime;

  /// Minutes of one episode of a series.
  final int? episodeRuntime;

  /// «16+», «PG-13», «TV-MA».
  final String? ageRating;

  /// Scores out of ten by source key: `tmdb`, `shikimori`, `anilist`,
  /// `tvmaze`.
  final Map<String, double> ratings;
  final String? imdbId;

  /// A series' channels or platforms, a film's studios.
  final List<String> networks;
  final String? posterUrl;

  /// A series' seasons; one for an anime entry, which is a season itself.
  final List<MediaOnlineSeason> seasons;

  /// What the franchise is looked up by: a TMDB collection, a MyAnimeList
  /// ID (Shikimori uses the same IDs).
  final int? collectionId, malId;
  const MediaOnlineDetails({
    required this.source,
    required this.id,
    required this.type,
    required this.title,
    this.originalTitle = '',
    this.year,
    this.date,
    this.description = '',
    this.genres = const [],
    this.creators = const [],
    this.cast = const [],
    this.countries = const [],
    this.runtime,
    this.episodeRuntime,
    this.ageRating,
    this.ratings = const {},
    this.imdbId,
    this.networks = const [],
    this.posterUrl,
    this.seasons = const [],
    this.collectionId,
    this.malId,
  });

  /// The same work with other seasons: an anime gathered from a franchise.
  MediaOnlineDetails withSeasons(List<MediaOnlineSeason> seasons) =>
      MediaOnlineDetails(
        source: source,
        id: id,
        type: type,
        title: title,
        originalTitle: originalTitle,
        year: year,
        date: date,
        description: description,
        genres: genres,
        creators: creators,
        cast: cast,
        countries: countries,
        runtime: runtime,
        episodeRuntime: episodeRuntime,
        ageRating: ageRating,
        ratings: ratings,
        imdbId: imdbId,
        networks: networks,
        posterUrl: posterUrl,
        seasons: seasons,
        collectionId: collectionId,
        malId: malId,
      );

  String get sourceLabel => mediaOnlineSources[source] ?? source;

  MediaOnlineSeason? season(int number) =>
      seasons.where((s) => s.number == number).firstOrNull;

  /// Values of the whole work: what every season of a series shares.
  Map<String, dynamic> sharedValues() => {
    'originalTitle': ?_nonEmpty(originalTitle),
    if (creators.isNotEmpty) 'author': creators,
    if (genres.isNotEmpty) 'genre': genres,
    if (cast.isNotEmpty) 'cast': cast,
    if (countries.isNotEmpty) 'country': countries.join(', '),
    'description': ?_nonEmpty(description),
    'episodeRuntime': ?(type == 'movie' ? null : episodeRuntime),
    'ageRating': ?ageRating,
    if (ratings.isNotEmpty) 'ratings': ratings,
    'imdbId': ?imdbId,
    if (networks.isNotEmpty) 'network': networks.join(', '),
  };

  /// Values of one card: a film, or the season [number] of a series.
  Map<String, dynamic> cardValues({int? season}) {
    final part = season == null ? null : this.season(season);
    final episodes = part?.episodes ?? const <MediaOnlineEpisode>[];
    final date = part?.date ?? (season == null ? this.date : null);
    return {
      ...sharedValues(),
      if (type == 'movie') 'total': ?runtime else 'total': ?part?.total,
      'year': ?(_year(date) ?? (season == null ? year : null)),
      'releaseDate': ?date,
      'description':
          ?(_nonEmpty(part?.description ?? '') ?? _nonEmpty(description)),
      if (episodes.isNotEmpty)
        'episodes': [for (final e in episodes) e.toJson()],
      'pepehub_online':
          part?.reference ?? {'source': source, 'id': id, 'season': ?season},
      ...?part?.own,
    };
  }
}

/// A search over several sources: one failing does not fail the others.
class MediaOnlineSearch {
  final List<MediaOnlineHit> hits;
  final Map<String, String> failures;
  const MediaOnlineSearch(this.hits, this.failures);
}

/// One work of a franchise: a film of a collection, a season or a film of
/// an anime.
class MediaOnlinePart {
  final MediaOnlineHit hit;
  final String? date;

  /// On the main line: the collection, or the anime's sequels and prequels.
  /// Spin-offs, specials and side stories are offered unchecked.
  final bool main;

  /// The work the card was filled from.
  final bool current;

  /// «TV Сериал», «Фильм», «OVA».
  final String kind;
  const MediaOnlinePart(
    this.hit, {
    this.date,
    this.main = true,
    this.current = false,
    this.kind = '',
  });
}

class MediaOnlineFranchise {
  /// The cycle's name: the collection, or the anime's first part.
  final String name;

  /// In release order.
  final List<MediaOnlinePart> parts;
  const MediaOnlineFranchise(this.name, this.parts);

  List<MediaOnlinePart> get mainParts => [
    for (final p in parts)
      if (p.main) p,
  ];

  /// Numbers of the [chosen] parts in the cycle: their place among the main
  /// parts and the chosen ones, in release order. A main part left out
  /// keeps its number, so the next one is not taken for the first.
  Map<MediaOnlinePart, int> numbers(Iterable<MediaOnlinePart> chosen) {
    final picked = chosen.toSet();
    final result = <MediaOnlinePart, int>{};
    var number = 0;
    for (final part in parts) {
      if (!part.main && !picked.contains(part)) continue;
      number++;
      if (picked.contains(part)) result[part] = number;
    }
    return result;
  }
}

class MediaOnlineException implements Exception {
  final String message;
  const MediaOnlineException(this.message);
  @override
  String toString() => message;
}

/// The four catalogs behind one client. [tmdbToken] is the user's own
/// TMDB key: the long read access token or the short API key.
class MediaOnlineCatalog {
  final http.Client client;
  final String? tmdbToken;
  final Duration timeout;
  MediaOnlineCatalog(
    this.client, {
    this.tmdbToken,
    this.timeout = const Duration(seconds: 20),
  });

  static const shikimoriBase = 'https://shikimori.io';
  static const _userAgent =
      'PepeHub (+https://github.com/IshchenkoEvgeniy/PepeHub)';

  bool get hasTmdb => (tmdbToken ?? '').trim().isNotEmpty;

  /// Sources that can answer for [type] with the keys at hand.
  Set<String> sourcesFor(String type) => {
    for (final e in mediaOnlineSourceTypes.entries)
      if (e.value.contains(type) && (e.key != 'tmdb' || hasTmdb)) e.key,
  };

  Future<MediaOnlineSearch> search(
    String query,
    String type,
    Set<String> sources,
  ) async {
    final text = query.trim();
    if (text.isEmpty) return const MediaOnlineSearch([], {});
    final hits = <MediaOnlineHit>[];
    final failures = <String, String>{};
    final wanted = sources.where(
      (s) => mediaOnlineSourceTypes[s]?.contains(type) ?? false,
    );
    await Future.wait([
      for (final source in wanted)
        () async {
          try {
            final found = switch (source) {
              'tmdb' => await _tmdbSearch(text, type),
              'shikimori' => await _shikimoriSearch(text, type),
              'tvmaze' => await _tvmazeSearch(text),
              _ => await _anilistSearch(text, type),
            };
            hits.addAll(found);
          } catch (e) {
            failures[source] = _message(e);
          }
        }(),
    ]);
    final order = mediaOnlineSources.keys.toList();
    final rank = <MediaOnlineHit, int>{
      for (final (i, hit) in hits.indexed) hit: i,
    };
    hits.sort((a, b) {
      final exact = _exact(b, text).compareTo(_exact(a, text));
      if (exact != 0) return exact;
      final source = order.indexOf(a.source).compareTo(order.indexOf(b.source));
      return source != 0 ? source : rank[a]!.compareTo(rank[b]!);
    });
    return MediaOnlineSearch(hits, failures);
  }

  static int _exact(MediaOnlineHit hit, String query) {
    final q = query.toLowerCase();
    return hit.title.toLowerCase() == q || hit.originalTitle.toLowerCase() == q
        ? 1
        : 0;
  }

  /// With [season], a source that lists seasons one by one is asked for the
  /// episodes of that one alone.
  Future<MediaOnlineDetails> details(MediaOnlineHit hit, {int? season}) =>
      switch (hit.source) {
        'tmdb' => _tmdbDetails(hit.id, season),
        'shikimori' => _shikimoriDetails(hit.id),
        'tvmaze' => _tvmazeDetails(hit.id, hit.type),
        _ => _anilistDetails(hit.id),
      };

  /// Same work by its stored source and ID, for «Обновить данные».
  Future<MediaOnlineDetails> refresh(Map reference, String type) => details(
    MediaOnlineHit(
      source: '${reference['source']}',
      id: '${reference['id']}',
      type: type,
      title: '',
    ),
    season: (reference['season'] as num?)?.toInt(),
  );

  // --- transport -----------------------------------------------------------

  Future<Object?> _json(
    Uri uri, {
    Map<String, String> headers = const {},
    Object? body,
  }) async {
    final request = http.Request(body == null ? 'GET' : 'POST', uri)
      ..followRedirects = true
      ..maxRedirects = 3
      ..headers.addAll({
        'User-Agent': _userAgent,
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json',
        ...headers,
      });
    if (body != null) request.body = jsonEncode(body);
    try {
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode != 200) {
        await response.stream.listen((_) {}).cancel();
        throw MediaOnlineException(switch (response.statusCode) {
          401 || 403 =>
            uri.host.contains('themoviedb')
                ? 'Ключ TMDB не подошёл. Проверьте его в настройках поиска.'
                : 'Источник отказал в доступе (HTTP ${response.statusCode})',
          404 => 'Не найдено в источнике',
          429 => 'Слишком много запросов. Повторите через минуту.',
          _ => 'Источник недоступен (HTTP ${response.statusCode})',
        });
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(timeout)) {
        bytes.add(chunk);
        if (bytes.length > 8 * 1024 * 1024) {
          throw const MediaOnlineException('Слишком большой ответ источника');
        }
      }
      return jsonDecode(utf8.decode(bytes.takeBytes()));
    } on TimeoutException {
      throw const MediaOnlineException('Источник не ответил вовремя');
    } on FormatException {
      throw const MediaOnlineException('Источник прислал непонятный ответ');
    } on http.ClientException {
      throw const MediaOnlineException(
        'Нет связи с источником. Проверьте интернет.',
      );
    }
  }

  static String _message(Object error) =>
      error is MediaOnlineException ? error.message : '$error';

  // --- TMDB ----------------------------------------------------------------

  static const _tmdbImages = 'https://image.tmdb.org/t/p/w500';

  /// A 32-character hex string is the v3 API key; anything longer is the
  /// v4 read access token, sent as a bearer token.
  bool get _tmdbKeyIsV3 =>
      RegExp(r'^[0-9a-fA-F]{32}$').hasMatch((tmdbToken ?? '').trim());

  Future<Map> _tmdb(String path, [Map<String, String> query = const {}]) async {
    if (!hasTmdb) {
      throw const MediaOnlineException(
        'Добавьте ключ TMDB в настройках поиска',
      );
    }
    final token = tmdbToken!.trim();
    final uri = Uri.https('api.themoviedb.org', '/3$path', {
      'language': 'ru-RU',
      ...query,
      if (_tmdbKeyIsV3) 'api_key': token,
    });
    final data = await _json(
      uri,
      headers: _tmdbKeyIsV3 ? const {} : {'Authorization': 'Bearer $token'},
    );
    if (data is! Map) {
      throw const MediaOnlineException('Источник прислал непонятный ответ');
    }
    return data;
  }

  static String? _tmdbPoster(Object? path) =>
      path is String && path.startsWith('/') ? '$_tmdbImages$path' : null;

  /// Animation made in Japan is anime; TMDB has no such kind.
  static String _tmdbType(Map row, String fallback) {
    final genres = [
      ...?(row['genre_ids'] as List?),
      for (final g in (row['genres'] as List?) ?? const []) (g as Map)['id'],
    ];
    final japanese =
        row['original_language'] == 'ja' ||
        ((row['origin_country'] as List?)?.contains('JP') ?? false);
    if (genres.contains(16) && japanese) return 'anime';
    return fallback;
  }

  Future<List<MediaOnlineHit>> _tmdbSearch(String query, String type) async {
    final path = switch (type) {
      'movie' => '/search/movie',
      'series' => '/search/tv',
      _ => '/search/multi',
    };
    final data = await _tmdb(path, {'query': query, 'include_adult': 'false'});
    final hits = <MediaOnlineHit>[];
    for (final row in (data['results'] as List?) ?? const []) {
      if (row is! Map) continue;
      final kind = switch (type) {
        'movie' => 'movie',
        'series' => 'tv',
        _ => '${row['media_type']}',
      };
      // An anime card looks for Japanese animation only, series or film.
      if (type == 'anime' && _tmdbType(row, '') != 'anime') continue;
      final hit = _tmdbHit(row, kind);
      if (hit != null) hits.add(hit);
    }
    return hits;
  }

  MediaOnlineHit? _tmdbHit(Map row, String kind) {
    if (kind != 'movie' && kind != 'tv') return null;
    final movie = kind == 'movie';
    final date = '${row[movie ? 'release_date' : 'first_air_date'] ?? ''}';
    final type = _tmdbType(row, movie ? 'movie' : 'series');
    return MediaOnlineHit(
      source: 'tmdb',
      id: '${movie ? 'movie' : 'tv'}/${row['id']}',
      type: movie ? 'movie' : type,
      title: _text(row[movie ? 'title' : 'name']),
      originalTitle: _text(row[movie ? 'original_title' : 'original_name']),
      year: _year(date),
      posterUrl: _tmdbPoster(row['poster_path']),
      note: movie
          ? 'Фильм'
          : type == 'anime'
          ? 'Аниме-сериал'
          : 'Сериал',
    );
  }

  Future<MediaOnlineDetails> _tmdbDetails(String id, int? only) async {
    final movie = id.startsWith('movie/');
    final data = await _tmdb('/$id', {
      'append_to_response': movie
          ? 'credits,release_dates'
          : 'aggregate_credits,content_ratings,external_ids',
    });
    final credits =
        (data[movie ? 'credits' : 'aggregate_credits'] as Map?) ?? const {};
    final cast = <String>[];
    for (final person in (credits['cast'] as List?) ?? const []) {
      if (person is! Map || cast.length >= _castLimit) continue;
      final role = movie
          ? _text(person['character'])
          : _text(
              ((person['roles'] as List?)?.firstOrNull as Map?)?['character'],
            );
      cast.add(_person(_text(person['name']), role));
    }
    final networks = _unique([
      for (final n
          in (data[movie ? 'production_companies' : 'networks'] as List?) ??
              const [])
        if (n is Map) _text(n['name']),
    ]).take(3).toList();
    final creators = movie
        ? [
            for (final crew in (credits['crew'] as List?) ?? const [])
              if (crew is Map && crew['job'] == 'Director') _text(crew['name']),
          ]
        : [
            for (final c in (data['created_by'] as List?) ?? const [])
              if (c is Map) _text(c['name']),
          ];
    final seasons = <MediaOnlineSeason>[];
    final runtimes = <int>[];
    if (!movie) {
      final rows = [
        for (final s in (data['seasons'] as List?) ?? const [])
          if (s is Map && (s['season_number'] as num? ?? 0) > 0) s,
      ];
      // One request per season, in order: a long series is a few dozen.
      for (final s in rows) {
        final number = (s['season_number'] as num).toInt();
        var episodes = const <MediaOnlineEpisode>[];
        try {
          final rows = only != null && only != number
              ? const []
              : ((await _tmdb('/$id/season/$number'))['episodes'] as List?) ??
                    const [];
          episodes = [
            for (final e in rows)
              if (e is Map && e['episode_number'] is num)
                MediaOnlineEpisode(
                  (e['episode_number'] as num).toInt(),
                  title: _text(e['name']),
                  date: _date(e['air_date']),
                ),
          ].take(_episodeLimit).toList();
          for (final e in rows) {
            final minutes = e is Map ? e['runtime'] : null;
            if (minutes is num && minutes > 0) runtimes.add(minutes.toInt());
          }
        } on MediaOnlineException {
          // The season keeps its count; its episodes stay unknown.
        }
        seasons.add(
          MediaOnlineSeason(
            number,
            title: _text(s['name']),
            date: _date(s['air_date']),
            posterUrl: _tmdbPoster(s['poster_path']),
            description: _limit(_text(s['overview'])),
            episodeCount: (s['episode_count'] as num?)?.toInt(),
            episodes: episodes,
          ),
        );
      }
    }
    if (!movie && _airingLately(seasons)) {
      final ids = (data['external_ids'] as Map?) ?? const {};
      final premieres = await _tvmazeDates(
        imdb: ids['imdb_id'],
        tvdb: ids['tvdb_id'],
      );
      if (premieres.isNotEmpty) {
        for (final (i, s) in seasons.indexed) {
          seasons[i] = MediaOnlineSeason(
            s.number,
            title: s.title,
            date: s.date,
            posterUrl: s.posterUrl,
            description: s.description,
            episodeCount: s.episodeCount,
            reference: s.reference,
            own: s.own,
            episodes: [
              for (final e in s.episodes)
                MediaOnlineEpisode(
                  e.number,
                  title: e.title,
                  date: mediaEarlierPremiere(
                    e.date,
                    premieres[(s.number, e.number)],
                  ),
                ),
            ],
          );
        }
      }
    }
    final listed = [
      for (final m in (data['episode_run_time'] as List?) ?? const [])
        if (m is num && m > 0) m.toInt(),
    ];
    final votes = (data['vote_count'] as num?) ?? 0;
    final score = (data['vote_average'] as num?)?.toDouble();
    final date = _date(data[movie ? 'release_date' : 'first_air_date']);
    final imdb = movie
        ? data['imdb_id']
        : (data['external_ids'] as Map?)?['imdb_id'];
    return MediaOnlineDetails(
      source: 'tmdb',
      id: id,
      type: movie ? 'movie' : _tmdbType(data, 'series'),
      title: _text(data[movie ? 'title' : 'name']),
      originalTitle: _text(data[movie ? 'original_title' : 'original_name']),
      year: _year(date),
      date: date,
      description: _limit(_text(data['overview'])),
      genres: [
        for (final g in (data['genres'] as List?) ?? const [])
          if (g is Map) _capitalize(_text(g['name'])),
      ].where((g) => g.isNotEmpty).toList(),
      // A reality show often names no creators: its channel stands in.
      creators: _unique(creators).isEmpty ? networks : _unique(creators),
      cast: cast,
      countries: [
        for (final c in (data['production_countries'] as List?) ?? const [])
          if (c is Map) _text(c['name']),
      ].where((c) => c.isNotEmpty).toList(),
      runtime: movie ? (data['runtime'] as num?)?.toInt() : null,
      episodeRuntime: movie
          ? null
          : listed.isNotEmpty
          ? listed.first
          : _median(runtimes),
      ageRating: movie
          ? _tmdbMovieCertification(data['release_dates'])
          : _tmdbTvCertification(data['content_ratings']),
      ratings: {
        if (score != null && score > 0 && votes >= 5) 'tmdb': _round(score),
      },
      imdbId: imdb is String && imdb.startsWith('tt') ? imdb : null,
      networks: networks,
      posterUrl: _tmdbPoster(data['poster_path']),
      seasons: seasons,
      collectionId: movie
          ? ((data['belongs_to_collection'] as Map?)?['id'] as num?)?.toInt()
          : null,
    );
  }

  /// A series with episodes aired in the last weeks or still to come: its
  /// dates are worth checking against a second source.
  static bool _airingLately(List<MediaOnlineSeason> seasons) {
    final since = DateTime.now().subtract(const Duration(days: 45));
    final from = _isoDate(since);
    return seasons.any(
      (s) =>
          s.episodes.any((e) => e.date != null && e.date!.compareTo(from) >= 0),
    );
  }

  /// Release dates TVmaze knows for a show, by season and episode. TMDB
  /// dates an episode by its TV broadcast, and a streaming premiere is
  /// often days earlier: «Декстер: Воскрешение» comes out on Paramount+ on
  /// Friday and on Showtime on Sunday. Empty when TVmaze does not know the
  /// show or does not answer.
  Future<Map<(int, int), String>> _tvmazeDates({
    Object? imdb,
    Object? tvdb,
  }) async {
    final query = imdb is String && imdb.startsWith('tt')
        ? {'imdb': imdb}
        : tvdb is num
        ? {'thetvdb': '${tvdb.toInt()}'}
        : null;
    if (query == null) return const {};
    try {
      final show = await _json(
        Uri.https('api.tvmaze.com', '/lookup/shows', query),
      );
      final id = show is Map ? show['id'] : null;
      if (id is! num) return const {};
      final rows = await _json(
        Uri.https('api.tvmaze.com', '/shows/${id.toInt()}/episodes'),
      );
      return {
        if (rows is List)
          for (final e in rows)
            if (e is Map && e['season'] is num && e['number'] is num)
              ((e['season'] as num).toInt(), (e['number'] as num).toInt()):
                  ?_date(e['airdate']),
      };
    } catch (_) {
      // The dates of the main source stay.
      return const {};
    }
  }

  /// Russia's rating, else the US one: «16+», «PG-13».
  static String? _tmdbMovieCertification(Object? value) {
    final rows = (value is Map ? value['results'] : null) as List? ?? const [];
    for (final country in ['RU', 'US']) {
      for (final row in rows) {
        if (row is! Map || row['iso_3166_1'] != country) continue;
        for (final date in (row['release_dates'] as List?) ?? const []) {
          final rating = date is Map ? _text(date['certification']) : '';
          if (rating.isNotEmpty) return rating;
        }
      }
    }
    return null;
  }

  static String? _tmdbTvCertification(Object? value) {
    final rows = (value is Map ? value['results'] : null) as List? ?? const [];
    for (final country in ['RU', 'US']) {
      for (final row in rows) {
        if (row is Map && row['iso_3166_1'] == country) {
          final rating = _text(row['rating']);
          if (rating.isNotEmpty) return rating;
        }
      }
    }
    return null;
  }

  /// A TMDB collection in release order: «Дюна», parts one and two.
  Future<MediaOnlineFranchise?> _tmdbCollection(
    MediaOnlineDetails details,
  ) async {
    final data = await _tmdb('/collection/${details.collectionId}');
    final parts = <MediaOnlinePart>[];
    for (final row in (data['parts'] as List?) ?? const []) {
      if (row is! Map || row['id'] == null) continue;
      final date = _date(row['release_date']);
      final id = 'movie/${row['id']}';
      parts.add(
        MediaOnlinePart(
          MediaOnlineHit(
            source: 'tmdb',
            id: id,
            type: 'movie',
            title: _text(row['title']),
            originalTitle: _text(row['original_title']),
            year: _year(date),
            posterUrl: _tmdbPoster(row['poster_path']),
            note: 'Фильм',
          ),
          date: date,
          current: id == details.id,
          kind: 'Фильм',
        ),
      );
    }
    _byDate(parts);
    final name = _text(data['name'])
        .replaceAll(
          RegExp(
            r'\s*[(\[]?(коллекция|collection)[)\]]?\s*$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    return parts.length < 2
        ? null
        : MediaOnlineFranchise(name.isEmpty ? details.title : name, parts);
  }

  // --- Shikimori -----------------------------------------------------------

  static String? _shikimoriImage(Object? image) {
    final path = image is Map ? image['original'] : null;
    if (path is! String || path.contains('missing_')) return null;
    return path.startsWith('http') ? path : '$shikimoriBase$path';
  }

  static String _shikimoriType(Object? kind) =>
      kind == 'movie' ? 'movie' : 'anime';

  static const _shikimoriKinds = {
    'tv': 'TV',
    'movie': 'Фильм',
    'ova': 'OVA',
    'ona': 'ONA',
    'special': 'Спешл',
    'tv_special': 'TV-спешл',
  };

  Future<List<MediaOnlineHit>> _shikimoriSearch(
    String query,
    String type,
  ) async {
    final data = await _json(
      Uri.parse('$shikimoriBase/api/animes').replace(
        queryParameters: {
          'search': query,
          'limit': '20',
          if (type == 'movie') 'kind': 'movie',
        },
      ),
    );
    return [
      for (final row in data is List ? data : const [])
        if (row is Map)
          MediaOnlineHit(
            source: 'shikimori',
            id: '${row['id']}',
            type: _shikimoriType(row['kind']),
            title: _text(row['russian']).isEmpty
                ? _text(row['name'])
                : _text(row['russian']),
            originalTitle: _text(row['name']),
            year: _year(row['aired_on']),
            posterUrl: _shikimoriImage(row['image']),
            note: [
              _shikimoriKinds[row['kind']] ?? '${row['kind'] ?? ''}',
              if ((row['episodes'] as num? ?? 0) > 1) '${row['episodes']} эп.',
            ].where((s) => s.isNotEmpty).join(', '),
          ),
    ];
  }

  Future<MediaOnlineDetails> _shikimoriDetails(
    String id, {
    bool cross = true,
  }) async {
    final data = await _json(Uri.parse('$shikimoriBase/api/animes/$id'));
    if (data is! Map) {
      throw const MediaOnlineException('Источник прислал непонятный ответ');
    }
    List roles = const [];
    try {
      final found = await _json(
        Uri.parse('$shikimoriBase/api/animes/$id/roles'),
      );
      if (found is List) roles = found;
    } on MediaOnlineException {
      // Characters are optional; the rest of the card is still useful.
    }
    String name(Object? row) => row is Map
        ? (_text(row['russian']).isEmpty
              ? _text(row['name'])
              : _text(row['russian']))
        : '';
    final characters = <String>[];
    final directors = <String>[];
    for (final row in roles.whereType<Map>()) {
      final kinds = (row['roles'] as List?) ?? const [];
      if (row['character'] != null && kinds.contains('Main')) {
        if (characters.length < _castLimit) {
          characters.add(name(row['character']));
        }
      } else if (row['person'] != null && kinds.contains('Director')) {
        directors.add(name(row['person']));
      }
    }
    final kind = data['kind'];
    final type = _shikimoriType(kind);
    final date = _date(data['aired_on']);
    final episodes = (data['episodes'] as num?)?.toInt();
    final studios = [
      for (final s in (data['studios'] as List?) ?? const [])
        if (s is Map) _text(s['name']),
    ];
    final mal = (data['myanimelist_id'] as num?)?.toInt() ?? int.tryParse(id);
    final score = double.tryParse('${data['score'] ?? ''}');
    final ratings = <String, double>{
      if (score != null && score > 0) 'shikimori': _round(score),
    };
    if (cross && mal != null) {
      // The same anime on AniList, by its MyAnimeList ID: a second score.
      try {
        final found = await _anilistQuery(
          r'query($m:Int){Media(idMal:$m,type:ANIME){averageScore}}',
          {'m': mal},
        );
        final value = (found['Media'] as Map?)?['averageScore'];
        if (value is num && value > 0) ratings['anilist'] = _round(value / 10);
      } on MediaOnlineException {
        // One score is enough.
      }
    }
    return MediaOnlineDetails(
      source: 'shikimori',
      id: id,
      type: type,
      title: name(data),
      originalTitle: _text(data['name']),
      year: _year(date),
      date: date,
      description: _limit(_stripMarkup(_text(data['description']))),
      genres: [
        for (final g in (data['genres'] as List?) ?? const [])
          if (g is Map) name(g),
      ].where((g) => g.isNotEmpty).toList(),
      // A film names its director; an anime its studio, as the card does.
      creators: _unique(
        type == 'movie' && directors.isNotEmpty ? directors : studios,
      ),
      cast: characters.where((c) => c.isNotEmpty).toList(),
      countries: const ['Япония'],
      runtime: type == 'movie' ? (data['duration'] as num?)?.toInt() : null,
      episodeRuntime: type == 'movie' ? null : _positive(data['duration']),
      ageRating: _shikimoriRatings[data['rating']],
      ratings: ratings,
      posterUrl: _shikimoriImage(data['image']),
      malId: mal,
      seasons: [
        if (type != 'movie')
          MediaOnlineSeason(
            1,
            date: date,
            // While it airs the total may be unknown: what is out so far is
            // not the whole season.
            episodeCount: episodes != null && episodes > 0
                ? episodes
                : data['status'] == 'released'
                ? _positive(data['episodes_aired'])
                : null,
            airedCount: _positive(data['episodes_aired']),
          ),
      ],
    );
  }

  static const _shikimoriRatings = {
    'g': 'G',
    'pg': 'PG',
    'pg_13': 'PG-13',
    'r': 'R-17+',
    'r_plus': 'R+',
    'rx': 'Rx',
  };

  /// Kinds of a franchise worth a card; clips and adverts are left out.
  static const _franchiseKinds = {
    'TV Сериал',
    'Фильм',
    'ONA',
    'OVA',
    'TV Спецвыпуск',
    'Спецвыпуск',
  };

  /// An anime's franchise from Shikimori: the sequel and prequel line of
  /// [malId] is the main one; other parts are offered unchecked.
  Future<MediaOnlineFranchise?> _shikimoriFranchise(int malId) async {
    final data = await _json(
      Uri.parse('$shikimoriBase/api/animes/$malId/franchise'),
    );
    if (data is! Map) return null;
    final nodes = <int, Map>{
      for (final n in (data['nodes'] as List?) ?? const [])
        if (n is Map && n['id'] is num) (n['id'] as num).toInt(): n,
    };
    final next = <int, Set<int>>{};
    for (final link in (data['links'] as List?) ?? const []) {
      if (link is! Map) continue;
      if (link['relation'] != 'sequel' && link['relation'] != 'prequel') {
        continue;
      }
      final a = (link['source_id'] as num?)?.toInt();
      final b = (link['target_id'] as num?)?.toInt();
      if (a == null || b == null) continue;
      (next[a] ??= {}).add(b);
      (next[b] ??= {}).add(a);
    }
    final main = <int>{malId};
    final queue = [malId];
    while (queue.isNotEmpty) {
      for (final other in next[queue.removeLast()] ?? const <int>{}) {
        if (main.add(other)) queue.add(other);
      }
    }
    final parts = <MediaOnlinePart>[];
    for (final MapEntry(key: id, value: node) in nodes.entries) {
      final kind = _text(node['kind']);
      if (!main.contains(id) && !_franchiseKinds.contains(kind)) continue;
      if (main.contains(id) && (kind == 'Клип' || kind == 'Реклама')) continue;
      final stamp = node['date'];
      final date = stamp is num
          ? _isoDate(
              DateTime.fromMillisecondsSinceEpoch(
                stamp.toInt() * 1000,
                isUtc: true,
              ),
            )
          : null;
      final image = _text(node['image_url']);
      parts.add(
        MediaOnlinePart(
          MediaOnlineHit(
            source: 'shikimori',
            id: '$id',
            type: kind == 'Фильм' ? 'movie' : 'anime',
            title: _text(node['name']),
            year: (node['year'] as num?)?.toInt() ?? _year(date),
            posterUrl: image.isEmpty || image.contains('missing_')
                ? null
                : image.replaceFirst('/x96/', '/original/'),
            note: kind,
          ),
          date: date,
          main: main.contains(id),
          current: id == malId,
          kind: kind,
        ),
      );
    }
    _byDate(parts);
    final first = parts.where((p) => p.main).firstOrNull;
    if (parts.where((p) => p.main).length < 2 || first == null) return null;
    return MediaOnlineFranchise(first.hit.title, parts);
  }

  /// The franchise of a work, when its source knows one: a film's TMDB
  /// collection, an anime's Shikimori franchise. Null otherwise.
  Future<MediaOnlineFranchise?> franchise(MediaOnlineDetails details) async {
    if (details.source == 'tmdb' && details.collectionId != null) {
      return _tmdbCollection(details);
    }
    final mal = details.malId;
    if ((details.source == 'shikimori' || details.source == 'anilist') &&
        mal != null) {
      return _shikimoriFranchise(mal);
    }
    return null;
  }

  /// Everything about the selected parts of a franchise, one after another;
  /// a part that fails keeps what the franchise itself told.
  Future<List<MediaOnlineDetails?>> partDetails(
    List<MediaOnlinePart> parts, {
    void Function(int done)? progress,
  }) async {
    final result = <MediaOnlineDetails?>[];
    for (final part in parts) {
      try {
        result.add(
          part.hit.source == 'shikimori'
              ? await _shikimoriDetails(part.hit.id, cross: false)
              : await details(part.hit),
        );
      } on MediaOnlineException {
        result.add(null);
      }
      progress?.call(result.length);
    }
    return result;
  }

  // --- TVmaze --------------------------------------------------------------

  Future<List<MediaOnlineHit>> _tvmazeSearch(String query) async {
    final data = await _json(
      Uri.https('api.tvmaze.com', '/search/shows', {'q': query}),
    );
    return [
      for (final row in data is List ? data : const [])
        if (row is Map && row['show'] is Map) _tvmazeHit(row['show'] as Map),
    ];
  }

  static String _tvmazeType(Map show) =>
      show['type'] == 'Animation' && show['language'] == 'Japanese'
      ? 'anime'
      : 'series';

  MediaOnlineHit _tvmazeHit(Map show) => MediaOnlineHit(
    source: 'tvmaze',
    id: '${show['id']}',
    type: _tvmazeType(show),
    title: _text(show['name']),
    year: _year(show['premiered']),
    posterUrl: _https((show['image'] as Map?)?['original']),
    note: [
      if (show['network'] is Map) _text((show['network'] as Map)['name']),
      if (show['webChannel'] is Map) _text((show['webChannel'] as Map)['name']),
    ].where((s) => s.isNotEmpty).join(', '),
  );

  Future<MediaOnlineDetails> _tvmazeDetails(String id, String type) async {
    final data = await _json(
      Uri.parse(
        'https://api.tvmaze.com/shows/${Uri.encodeComponent(id)}'
        '?embed[]=cast&embed[]=episodes&embed[]=crew',
      ),
    );
    if (data is! Map) {
      throw const MediaOnlineException('Источник прислал непонятный ответ');
    }
    final embedded = (data['_embedded'] as Map?) ?? const {};
    final bySeason = <int, List<MediaOnlineEpisode>>{};
    for (final e in (embedded['episodes'] as List?) ?? const []) {
      if (e is! Map || e['season'] is! num || e['number'] is! num) continue;
      final list = bySeason.putIfAbsent((e['season'] as num).toInt(), () => []);
      if (list.length < _episodeLimit) {
        list.add(
          MediaOnlineEpisode(
            (e['number'] as num).toInt(),
            title: _text(e['name']),
            date: _date(e['airdate']),
          ),
        );
      }
    }
    final cast = <String>[];
    for (final row in (embedded['cast'] as List?) ?? const []) {
      if (row is! Map || cast.length >= _castLimit) continue;
      cast.add(
        _person(
          _text((row['person'] as Map?)?['name']),
          _text((row['character'] as Map?)?['name']),
        ),
      );
    }
    final country =
        ((data['network'] as Map?)?['country'] as Map?)?['name'] ??
        ((data['webChannel'] as Map?)?['country'] as Map?)?['name'];
    final date = _date(data['premiered']);
    final networks = _unique([
      _text((data['network'] as Map?)?['name']),
      _text((data['webChannel'] as Map?)?['name']),
    ]);
    final creators = _unique([
      for (final row in (embedded['crew'] as List?) ?? const [])
        if (row is Map && row['type'] == 'Creator')
          _text((row['person'] as Map?)?['name']),
    ]);
    final score = ((data['rating'] as Map?)?['average'] as num?)?.toDouble();
    final imdb = (data['externals'] as Map?)?['imdb'];
    return MediaOnlineDetails(
      source: 'tvmaze',
      id: id,
      type: _tvmazeType(data),
      title: _text(data['name']),
      year: _year(date),
      date: date,
      description: _limit(_stripMarkup(_text(data['summary']))),
      genres: [
        for (final g in (data['genres'] as List?) ?? const [])
          if (g is String) g,
      ],
      creators: creators.isEmpty ? networks : creators,
      cast: cast.where((c) => c.isNotEmpty).toList(),
      countries: [if (country is String && country.isNotEmpty) country],
      episodeRuntime:
          _positive(data['averageRuntime']) ?? _positive(data['runtime']),
      ratings: {if (score != null && score > 0) 'tvmaze': _round(score)},
      imdbId: imdb is String && imdb.startsWith('tt') ? imdb : null,
      networks: networks,
      posterUrl: _https((data['image'] as Map?)?['original']),
      seasons: [
        for (final number in bySeason.keys.toList()..sort())
          if (number > 0)
            MediaOnlineSeason(
              number,
              date: bySeason[number]!.map((e) => e.date).nonNulls.firstOrNull,
              episodes: bySeason[number]!,
            ),
      ],
    );
  }

  // --- AniList -------------------------------------------------------------

  static final _anilist = Uri.parse('https://graphql.anilist.co');

  Future<Map> _anilistQuery(
    String query,
    Map<String, dynamic> variables,
  ) async {
    final data = await _json(
      _anilist,
      body: {'query': query, 'variables': variables},
    );
    if (data is! Map || data['data'] is! Map) {
      final errors = data is Map ? data['errors'] : null;
      throw MediaOnlineException(
        errors is List && errors.isNotEmpty && errors.first is Map
            ? 'AniList: ${(errors.first as Map)['message']}'
            : 'Источник прислал непонятный ответ',
      );
    }
    return data['data'] as Map;
  }

  static String _anilistTitle(Map? title) => title == null
      ? ''
      : [title['english'], title['romaji'], title['native']]
                .whereType<String>()
                .where((t) => t.trim().isNotEmpty)
                .firstOrNull ??
            '';

  static String? _anilistDate(Object? value) {
    if (value is! Map || value['year'] is! num) return null;
    final y = value['year'], m = value['month'], d = value['day'];
    if (m is! num) return null;
    return '$y-${'$m'.padLeft(2, '0')}-${'${d is num ? d : 1}'.padLeft(2, '0')}';
  }

  Future<List<MediaOnlineHit>> _anilistSearch(String query, String type) async {
    final data = await _anilistQuery(
      r'query($s:String,$f:[MediaFormat]){Page(perPage:15){media(search:$s,'
      r'type:ANIME,format_in:$f,isAdult:false){id format episodes '
      r'title{romaji english native} startDate{year} coverImage{large}}}}',
      {
        's': query,
        'f': type == 'movie'
            ? ['MOVIE']
            : ['TV', 'TV_SHORT', 'ONA', 'OVA', 'SPECIAL', 'MOVIE'],
      },
    );
    return [
      for (final row in ((data['Page'] as Map?)?['media'] as List?) ?? const [])
        if (row is Map)
          MediaOnlineHit(
            source: 'anilist',
            id: '${row['id']}',
            type: row['format'] == 'MOVIE' ? 'movie' : 'anime',
            title: _anilistTitle(row['title'] as Map?),
            originalTitle: _text((row['title'] as Map?)?['native']),
            year: ((row['startDate'] as Map?)?['year'] as num?)?.toInt(),
            posterUrl: _https((row['coverImage'] as Map?)?['large']),
            note: [
              '${row['format'] ?? ''}',
              if ((row['episodes'] as num? ?? 0) > 1) '${row['episodes']} эп.',
            ].where((s) => s.isNotEmpty).join(', '),
          ),
    ];
  }

  Future<MediaOnlineDetails> _anilistDetails(String id) async {
    final data = await _anilistQuery(
      r'query($id:Int){Media(id:$id,type:ANIME){id idMal format episodes '
      r'duration averageScore isAdult '
      r'countryOfOrigin title{romaji english native} startDate{year month day} '
      r'description(asHtml:false) genres studios(isMain:true){nodes{name}} '
      r'coverImage{extraLarge large} '
      r'characters(sort:[ROLE,RELEVANCE],perPage:15){edges{role '
      r'node{name{full}} voiceActors(language:JAPANESE){name{full}}}} '
      r'staff(sort:[RELEVANCE],perPage:25){edges{role node{name{full}}}} '
      r'airingSchedule(perPage:200){nodes{episode airingAt}}}}',
      {'id': int.tryParse(id) ?? 0},
    );
    final media = data['Media'];
    if (media is! Map) {
      throw const MediaOnlineException('Не найдено в источнике');
    }
    final type = media['format'] == 'MOVIE' ? 'movie' : 'anime';
    final cast = <String>[];
    for (final edge
        in ((media['characters'] as Map?)?['edges'] as List?) ?? const []) {
      if (edge is! Map || cast.length >= _castLimit) continue;
      final character = _text(
        ((edge['node'] as Map?)?['name'] as Map?)?['full'],
      );
      final voice = _text(
        (((edge['voiceActors'] as List?)?.firstOrNull as Map?)?['name']
            as Map?)?['full'],
      );
      cast.add(voice.isEmpty ? character : _person(voice, character));
    }
    final directors = [
      for (final edge
          in ((media['staff'] as Map?)?['edges'] as List?) ?? const [])
        if (edge is Map && edge['role'] == 'Director')
          _text(((edge['node'] as Map?)?['name'] as Map?)?['full']),
    ];
    final studios = [
      for (final node
          in ((media['studios'] as Map?)?['nodes'] as List?) ?? const [])
        if (node is Map) _text(node['name']),
    ];
    final episodes = <MediaOnlineEpisode>[
      for (final node
          in ((media['airingSchedule'] as Map?)?['nodes'] as List?) ?? const [])
        if (node is Map && node['episode'] is num && node['airingAt'] is num)
          MediaOnlineEpisode(
            (node['episode'] as num).toInt(),
            date: _isoDate(
              DateTime.fromMillisecondsSinceEpoch(
                (node['airingAt'] as num).toInt() * 1000,
                isUtc: true,
              ),
            ),
          ),
    ]..sort((a, b) => a.number.compareTo(b.number));
    final date = _anilistDate(media['startDate']);
    final cover = media['coverImage'] as Map?;
    final mal = (media['idMal'] as num?)?.toInt();
    final score = media['averageScore'];
    final ratings = <String, double>{
      if (score is num && score > 0) 'anilist': _round(score / 10),
    };
    if (mal != null) {
      // Shikimori shares MyAnimeList's IDs: its score, by the same number.
      try {
        final found = await _json(Uri.parse('$shikimoriBase/api/animes/$mal'));
        final value = double.tryParse(
          '${found is Map ? found['score'] ?? '' : ''}',
        );
        if (value != null && value > 0) ratings['shikimori'] = _round(value);
      } on MediaOnlineException {
        // One score is enough.
      }
    }
    return MediaOnlineDetails(
      source: 'anilist',
      id: id,
      type: type,
      title: _anilistTitle(media['title'] as Map?),
      originalTitle: _text((media['title'] as Map?)?['native']),
      year: ((media['startDate'] as Map?)?['year'] as num?)?.toInt(),
      date: date,
      description: _limit(_stripMarkup(_text(media['description']))),
      genres: [
        for (final g in (media['genres'] as List?) ?? const [])
          if (g is String) g,
      ],
      creators: _unique(
        type == 'movie' && directors.isNotEmpty ? directors : studios,
      ),
      cast: cast.where((c) => c.isNotEmpty).toList(),
      countries: [?_countries[media['countryOfOrigin']]],
      runtime: type == 'movie' ? (media['duration'] as num?)?.toInt() : null,
      episodeRuntime: type == 'movie' ? null : _positive(media['duration']),
      ageRating: media['isAdult'] == true ? '18+' : null,
      ratings: ratings,
      malId: mal,
      posterUrl: _https(cover?['extraLarge']) ?? _https(cover?['large']),
      seasons: [
        if (type != 'movie')
          MediaOnlineSeason(
            1,
            date: date,
            episodeCount: (media['episodes'] as num?)?.toInt(),
            // A partial schedule would understate the season: keep it only
            // when it covers every episode.
            episodes: episodes.length >= ((media['episodes'] as num?) ?? 1e9)
                ? episodes.take(_episodeLimit).toList()
                : const [],
          ),
      ],
    );
  }

  static const _countries = {
    'JP': 'Япония',
    'CN': 'Китай',
    'KR': 'Южная Корея',
    'TW': 'Тайвань',
  };
}

// --- poster download --------------------------------------------------------

/// Downloads a poster over HTTPS only, at most 16 MiB and three redirects.
Future<Uint8List> downloadMediaPoster(http.Client client, String url) async {
  var uri = Uri.parse(url);
  final data = BytesBuilder(copy: false);
  for (var redirect = 0; ; redirect++) {
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty || redirect > 3) {
      throw const MediaOnlineException('Небезопасный адрес обложки');
    }
    final response = await client
        .send(http.Request('GET', uri)..followRedirects = false)
        .timeout(const Duration(seconds: 20));
    if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
      await response.stream.listen((_) {}).cancel();
      uri = uri.resolve(response.headers['location'] ?? '');
      continue;
    }
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > 16777216) {
      await response.stream.listen((_) {}).cancel();
      throw const MediaOnlineException('Не удалось скачать обложку');
    }
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 20),
    )) {
      data.add(chunk);
      if (data.length > 16777216) {
        throw const MediaOnlineException('Обложка больше 16 МиБ');
      }
    }
    return data.takeBytes();
  }
}

// --- the stored TMDB key ------------------------------------------------------

Future<String?> readMediaTmdbToken(Repository local) async {
  final value = (await local.meta(mediaTmdbTokenKey))?.trim();
  return value == null || value.isEmpty ? null : value;
}

Future<void> writeMediaTmdbToken(Repository local, String? token) async {
  final value = (token ?? '').trim();
  if (value.isEmpty) {
    await local.db.customStatement('DELETE FROM metadata WHERE key=?', [
      mediaTmdbTokenKey,
    ]);
  } else {
    await local.setMeta(mediaTmdbTokenKey, value);
  }
}

// --- helpers ----------------------------------------------------------------

String _text(Object? value) =>
    value is String ? value.replaceAll(RegExp(r'\s+'), ' ').trim() : '';

String? _nonEmpty(String value) => value.trim().isEmpty ? null : value.trim();

String _person(String name, String role) =>
    role.isEmpty ? name : (name.isEmpty ? role : '$name — $role');

String _limit(String value) => value.length <= _descriptionLimit
    ? value
    : '${value.substring(0, _descriptionLimit).trimRight()}…';

String _capitalize(String value) =>
    value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);

List<String> _unique(Iterable<String> values) {
  final seen = <String>{};
  return [
    for (final v in values)
      if (v.trim().isNotEmpty && seen.add(v.trim().toLowerCase())) v.trim(),
  ];
}

/// HTML of TVmaze, BBCode of Shikimori and AniList's `<br>`: plain text.
String _stripMarkup(String value) => value
    .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll(RegExp(r'\[/?[a-z_]+(?:=[^\]]*)?\]', caseSensitive: false), '')
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#039;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

String? _https(Object? value) =>
    value is String && value.startsWith('https://') ? value : null;

/// The date an episode first comes out: [other]'s when it is up to a week
/// before [date] (a streaming premiere before the TV broadcast), else
/// [date]. Further apart, the sources likely number the episode
/// differently, and [date] stays.
String? mediaEarlierPremiere(String? date, String? other) {
  if (other == null) return date;
  if (date == null) return other;
  final a = DateTime.tryParse(date), b = DateTime.tryParse(other);
  if (a == null || b == null) return date;
  final days = a.difference(b).inDays;
  return days > 0 && days <= 7 ? other : date;
}

String? _date(Object? value) {
  final text = '${value ?? ''}'.trim();
  return RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text) ? text : null;
}

int? _year(Object? value) {
  final match = RegExp(r'^(\d{4})').firstMatch('${value ?? ''}');
  final year = match == null ? null : int.parse(match.group(1)!);
  return year != null && year > 1850 && year < 2200 ? year : null;
}

int? _positive(Object? value) =>
    value is num && value > 0 ? value.round() : null;

double _round(num value) => (value * 10).round() / 10;

int? _median(List<int> values) {
  if (values.isEmpty) return null;
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

/// Parts in release order; undated ones last, in the source's order.
void _byDate(List<MediaOnlinePart> parts) {
  final order = {for (final (i, p) in parts.indexed) p: i};
  parts.sort((a, b) {
    if (a.date == null || b.date == null) {
      if (a.date != b.date) return a.date == null ? 1 : -1;
      return order[a]!.compareTo(order[b]!);
    }
    final byDate = a.date!.compareTo(b.date!);
    return byDate != 0 ? byDate : order[a]!.compareTo(order[b]!);
  });
}

String _isoDate(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

/// Episodes a card holds, from `episodes`.
List<MediaOnlineEpisode> mediaEpisodes(Map<String, dynamic> values) =>
    MediaOnlineEpisode.list(values['episodes']);

/// «TMDB: 15 актёров, 10 серий» — what the card got online, or null.
String? mediaOnlineSummary(Map<String, dynamic> values) {
  final reference = values['pepehub_online'];
  if (reference is! Map) return null;
  final source =
      mediaOnlineSources['${reference['source']}'] ?? '${reference['source']}';
  final cast = values['cast'] is List ? (values['cast'] as List).length : 0;
  final episodes = mediaEpisodes(values).length;
  final parts = [
    if (cast > 0) '$cast в ролях',
    if (episodes > 0) '$episodes серий с датами',
  ];
  return parts.isEmpty
      ? 'Данные: $source'
      : 'Данные: $source · ${parts.join(', ')}';
}

/// A card's scores out of ten from its sources, by source key.
Map<String, double> mediaOnlineRatings(Map<String, dynamic> values) {
  final raw = values['ratings'];
  return {
    if (raw is Map)
      for (final e in raw.entries)
        if (e.value is num && (e.value as num) > 0)
          '${e.key}': (e.value as num).toDouble(),
  };
}
