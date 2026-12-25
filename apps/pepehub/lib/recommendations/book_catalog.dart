import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

import 'recommendation_import.dart';
import 'recommendation_store.dart';

class CatalogSearch {
  final List<CatalogBook> books;
  final Map<String, String> failures;
  final Set<String> completedSources;
  const CatalogSearch(
    this.books,
    this.failures, {
    this.completedSources = const {},
  });
}

/// A person found in the catalog.
class CatalogAuthor {
  final String id, name, description;
  const CatalogAuthor({
    required this.id,
    required this.name,
    this.description = '',
  });
}

/// One series of an author, its books in reading order.
class CatalogSeries {
  final String id, name;
  final List<CatalogBook> books;
  const CatalogSeries({
    required this.id,
    required this.name,
    required this.books,
  });
}

class AuthorBibliography {
  final CatalogAuthor author;
  final List<CatalogSeries> series;
  final List<CatalogBook> standalone;

  /// Only the first few hundred works were read.
  final bool truncated;
  const AuthorBibliography({
    required this.author,
    required this.series,
    required this.standalone,
    this.truncated = false,
  });
  int get count =>
      standalone.length + series.fold(0, (n, s) => n + s.books.length);
}

/// Genres the catalog gives for a record, in the source's words, and whom
/// or what it took them from.
class GenreSuggestion {
  final List<String> genres;
  final String matched;

  /// Only a surname or a similar title matched: worth a look.
  final bool unsure;
  const GenreSuggestion(this.genres, this.matched, {this.unsure = false});
}

int compareCatalogBooks(CatalogBook a, CatalogBook b, String query) {
  final exactA = a.title.toLowerCase() == query.toLowerCase();
  final exactB = b.title.toLowerCase() == query.toLowerCase();
  if (exactA != exactB) return exactA ? -1 : 1;
  final source = catalogSources.keys
      .toList()
      .indexOf(a.source)
      .compareTo(catalogSources.keys.toList().indexOf(b.source));
  final title = a.title.compareTo(b.title);
  return source != 0
      ? source
      : title != 0
      ? title
      : a.sourceId.compareTo(b.sourceId);
}

String catalogText(dynamic value) {
  if (value is Map) value = value['value'];
  if (value is! String) return '';
  final document = html.parse(
    value
        .substring(0, value.length.clamp(0, 100000))
        .replaceAll(
          RegExp(r'<\s*(?:br\s*/?|/p|/div)\s*>', caseSensitive: false),
          '\n',
        ),
  );
  for (final node in document.querySelectorAll('script,style')) {
    node.remove();
  }
  return (document.body?.text ?? '')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n\s*\n\s*\n+'), '\n\n')
      .trim();
}

int? _positive(dynamic value) {
  final number = int.tryParse('$value');
  return number != null && number > 0 ? number : null;
}

/// Bounded public requests, a small memory cache, and serial pacing per host.
/// A failed provider does not turn the whole search into a failure.
class CatalogTransport {
  final http.Client client;
  final Duration interval;
  final Map<String, Future<void>> _queues = {};
  final Map<String, DateTime> _started = {};
  final Map<String, ({DateTime time, String body})> _cache = {};
  int _cacheBytes = 0;
  void invalidate(Uri uri) {
    final removed = _cache.remove(uri.toString());
    if (removed != null) _cacheBytes -= removed.body.length * 2;
  }

  CatalogTransport(
    this.client, {
    this.interval = const Duration(milliseconds: 1100),
  });

  Future<String> get(Uri uri, {bool guest = false}) async {
    final cached = _cache[uri.toString()];
    if (cached != null &&
        DateTime.now().difference(cached.time) < const Duration(hours: 12)) {
      return cached.body;
    }
    final previous = _queues[uri.host] ?? Future<void>.value();
    final request = previous.then((_) async {
      final last = _started[uri.host];
      if (last != null) {
        final wait = interval - DateTime.now().difference(last);
        if (wait > Duration.zero) await Future<void>.delayed(wait);
      }
      _started[uri.host] = DateTime.now();
      return _request(uri, guest: guest);
    });
    _queues[uri.host] = request.then<void>((_) {}, onError: (Object _) {});
    return request;
  }

  Future<String> _request(Uri uri, {required bool guest}) async {
    final abort = Completer<void>();
    final request =
        http.AbortableRequest('GET', uri, abortTrigger: abort.future)
          ..headers.addAll({
            'User-Agent':
                'PepeHub/0.18 (+https://github.com/IshchenkoEvgeniy/PepeHub)',
            'Accept': uri.host == 'author.today'
                ? 'text/html'
                : 'application/json',
            if (guest) 'Authorization': 'Bearer guest',
          });
    try {
      return await (() async {
        final response = await client.send(request);
        if (response.statusCode != 200) {
          await response.stream.listen((_) {}).cancel();
          if (response.statusCode == 429) {
            throw StateError('Лимит запросов. Повторите поиск позже.');
          }
          if (response.statusCode == 404) {
            throw StateError('Карточка не найдена в источнике');
          }
          throw StateError('Источник недоступен (HTTP ${response.statusCode})');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > 8 * 1024 * 1024) {
            throw StateError('Слишком большой ответ источника');
          }
          bytes.add(chunk);
        }
        final body = utf8.decode(bytes.takeBytes());
        invalidate(uri);
        if (body.length * 2 <= 12 * 1024 * 1024) {
          while (_cache.isNotEmpty &&
              (_cache.length >= 80 ||
                  _cacheBytes + body.length * 2 > 12 * 1024 * 1024)) {
            invalidate(Uri.parse(_cache.keys.first));
          }
          _cache[uri.toString()] = (time: DateTime.now(), body: body);
          _cacheBytes += body.length * 2;
        }
        return body;
      })().timeout(const Duration(seconds: 25));
    } finally {
      if (!abort.isCompleted) abort.complete();
    }
  }

  Future<Map<String, dynamic>> json(Uri uri, {bool guest = false}) async {
    try {
      return Map<String, dynamic>.from(
        jsonDecode(await get(uri, guest: guest)) as Map,
      );
    } catch (_) {
      invalidate(uri);
      rethrow;
    }
  }

  Future<List<dynamic>> list(Uri uri, {bool guest = false}) async {
    try {
      return jsonDecode(await get(uri, guest: guest)) as List;
    } catch (_) {
      invalidate(uri);
      rethrow;
    }
  }
}

class BookCatalog {
  final CatalogTransport transport;
  BookCatalog(
    http.Client client, {
    Duration interval = const Duration(milliseconds: 1100),
  }) : transport = CatalogTransport(client, interval: interval);

  Future<Map<String, dynamic>> _checkedJson(
    Uri uri,
    bool Function(Map<String, dynamic>) valid,
    String message, {
    bool guest = false,
  }) async {
    final value = await transport.json(uri, guest: guest);
    if (!valid(value)) {
      transport.invalidate(uri);
      throw FormatException(message);
    }
    return value;
  }

  Future<Map<String, dynamic>> _titledJson(Uri uri, {bool guest = false}) =>
      _checkedJson(
        uri,
        (value) => catalogText(value['title']).isNotEmpty,
        'Изменилась структура карточки источника',
        guest: guest,
      );

  String? _openLibraryKey(dynamic value, String kind, String suffix) {
    if (value is! String) return null;
    final key = value.startsWith('/') ? value : '/$kind/$value';
    return RegExp('^/$kind/OL\\d+$suffix\$').hasMatch(key) ? key : null;
  }

  Future<T?> _optional<T>(
    String label,
    List<String> warnings,
    Future<T> Function() request,
  ) async {
    try {
      return await request();
    } catch (e) {
      warnings.add('$label: ${_message(e)}');
      return null;
    }
  }

  Future<CatalogSearch> search(
    String query,
    Set<String> sources, {
    void Function(CatalogSearch)? onProgress,
  }) async {
    query = query.trim();
    if (query.length < 2 || query.length > 300) {
      throw ArgumentError('Введите от 2 до 300 символов');
    }
    final books = <CatalogBook>[];
    final failures = <String, String>{};
    final completed = <String>{};
    CatalogSearch snapshot() {
      final sorted = [...books]
        ..sort((a, b) => compareCatalogBooks(a, b, query));
      return CatalogSearch(
        List.unmodifiable(sorted),
        Map.unmodifiable(failures),
        completedSources: Set.unmodifiable(completed),
      );
    }

    await Future.wait(
      sources.where(catalogSources.containsKey).map((source) async {
        try {
          final results = await switch (source) {
            'inventaire' => _inventaireSearch(query),
            'openlibrary' => _openLibrarySearch(query),
            _ => _authorSearch(query),
          };
          books.addAll(results);
        } catch (error) {
          failures[source] = _message(error);
        }
        completed.add(source);
        onProgress?.call(snapshot());
      }),
    );
    // Deterministic order even when providers finish in a different order.
    return snapshot();
  }

  Future<CatalogBook> details(CatalogBook book) async {
    final full = await switch (book.source) {
      'inventaire' => _inventaireDetails(book),
      'openlibrary' => _openLibraryDetails(book),
      'author.today' => _authorDetails(book.sourceId),
      _ => Future<CatalogBook>.value(book),
    };
    // Detail payloads sometimes omit an image or title present in search.
    final merged = full.fillMissing(book);
    return merged.withData({
      ...merged.data,
      'fetchWarnings': strings(full.data['fetchWarnings']),
      if (full.data.containsKey('sourceUpdatedAt'))
        'sourceUpdatedAt': full.data['sourceUpdatedAt'],
      'fetchedAt': DateTime.now().toUtc().toIso8601String(),
    });
  }

  bool _isLink(String query) =>
      RegExp(r'^[a-z][a-z\d+.-]*://', caseSensitive: false).hasMatch(query);
  Future<List<CatalogBook>> _authorSearch(String query) async {
    if (_isLink(query)) {
      final uri = Uri.tryParse(query);
      final id = uri?.host == 'author.today'
          ? RegExp(r'^/work/(\d+)/?$').firstMatch(uri!.path)?.group(1)
          : null;
      return id == null ? [] : [await _authorDetails(id)];
    }
    final uri = Uri.https('author.today', '/search', {
      'q': query,
      'category': 'works',
    });
    final body = await transport.get(uri);
    final document = html.parse(body);
    final found = <String, CatalogBook>{};
    for (final card in document.querySelectorAll('.bookcard, .book-row')) {
      final anchor = card.querySelector('.bookcard-title a, .book-title a');
      final id = RegExp(r'^/work/(\d+)$')
          .firstMatch(anchor?.attributes['href'] ?? '')
          ?.group(1);
      final title = catalogText(anchor?.text);
      if (id == null || title.isEmpty) continue;
      final image = card.querySelector('.cover-image img');
      found[id] = CatalogBook(
        source: 'author.today',
        sourceId: id,
        sourceUrl: 'https://author.today/work/$id',
        data: {
          'title': title,
          'authors': card
              .querySelectorAll('.bookcard-authors a, .book-author a')
              .map((a) => catalogText(a.text))
              .toSet()
              .toList(),
          'coverUrl': safeWebUrl(
            image?.attributes['data-src'] ?? image?.attributes['src'],
          ),
        },
      );
      if (found.length >= 12) break;
    }
    if (found.isEmpty &&
        (document.querySelector('input[name="q"]') == null ||
            body.toLowerCase().contains('cf-chl-'))) {
      transport.invalidate(uri);
      throw StateError(
        'Поиск сайта недоступен. Можно вставить ссылку author.today/work/…',
      );
    }
    return found.values.toList();
  }

  Future<CatalogBook> _authorDetails(String id) async {
    if (!RegExp(r'^\d+$').hasMatch(id)) {
      throw const FormatException('Неверный ID Author.Today');
    }
    final value = await _titledJson(
      Uri.https('api.author.today', '/v1/work/$id/details', {
        'recommendationsCount': '0',
      }),
      guest: true,
    );
    final warnings = <String>[];
    final rawGenres =
        await _optional(
          'Жанры',
          warnings,
          () => transport.list(
            Uri.https('api.author.today', '/v1/work/genres'),
            guest: true,
          ),
        ) ??
        [];
    final genreNames = {
      for (final g in rawGenres.whereType<Map>())
        '${g['id']}': catalogText(g['title']),
    };
    return CatalogBook(
      source: 'author.today',
      sourceId: id,
      sourceUrl: 'https://author.today/work/$id',
      data: {
        'title': catalogText(value['title']),
        'authors': [
          ...strings(value['authorFIO']),
          ...strings(value['coAuthorFIO']),
          ...strings(value['secondCoAuthorFIO']),
        ],
        'coverUrl': safeWebUrl(value['coverUrl']),
        'description': catalogText(value['annotation']),
        'genres': [
          for (final g in [
            value['genreId'],
            value['firstSubGenreId'],
            value['secondSubGenreId'],
            ...value['genres'] as List? ?? [],
          ])
            if (genreNames['$g'] != null) genreNames['$g'],
        ],
        'tags': strings(value['tags']),
        'series': catalogText(value['seriesTitle']),
        'seriesNumber': value['seriesWorkNumber'],
        'textLength': _positive(value['textLength']),
        'publicationDate': value['publishTime'],
        'publicationFinished': value['isFinished'],
        'publicationCompletedAt': value['finishTime'],
        'sourceUpdatedAt': value['lastUpdateTime'],
        'format': value['format'],
        'language': 'ru',
        'fetchWarnings': warnings,
      },
    );
  }

  Future<List<CatalogBook>> _inventaireSearch(String query) async {
    if (_isLink(query)) return [];
    final value = await _checkedJson(
      Uri.https('inventaire.io', '/api/search', {
        'types': 'works',
        'search': query,
        'lang': 'ru',
        'limit': '12',
      }),
      (value) => value['results'] is List,
      'Изменилась структура поиска Inventaire',
    );
    return [
      for (final row in (value['results'] as List? ?? []).whereType<Map>())
        if (_validEntity('${row['uri']}') &&
            catalogText(row['label']).isNotEmpty)
          CatalogBook(
            source: 'inventaire',
            sourceId: row['uri'] as String,
            sourceUrl: 'https://inventaire.io/entity/${row['uri']}',
            data: {
              'title': catalogText(row['label']),
              'shortDescription': catalogText(row['description']),
              'coverUrl': safeWebUrl(
                row['image'],
                base: Uri.https('inventaire.io'),
              ),
            },
          ),
    ];
  }

  bool _validEntity(String id) =>
      RegExp(r'^(wd:Q\d+|inv:[a-f\d]{32}|isbn:[\dXx-]+)$').hasMatch(id);
  Future<Map<String, dynamic>> _entities(List<String> uris) async {
    if (uris.any((id) => !_validEntity(id))) {
      throw const FormatException('Неверный ID Inventaire');
    }
    final response = await _checkedJson(
      Uri.https('inventaire.io', '/api/entities/by-uris', {
        'uris': uris.join('|'),
        'lang': 'ru',
      }),
      (value) => value['entities'] is Map,
      'Изменилась структура сущностей Inventaire',
    );
    return Map<String, dynamic>.from(response['entities'] as Map? ?? {});
  }

  String _label(dynamic entity) {
    final labels = entity is Map ? entity['labels'] : null;
    if (labels is! Map) return '';
    return catalogText(
      labels['ru'] ?? labels['en'] ?? labels.values.firstOrNull,
    );
  }

  String? _originalLabel(Map entity, String title) {
    final labels = entity['labels'];
    final original = labels is Map ? catalogText(labels['en']) : '';
    return original.isEmpty || original == title ? null : original;
  }

  static bool _sameWork(CatalogBook wanted, String title, String authors) {
    final key = normalizedTitle(title);
    if (key.isEmpty) return false;
    final writers = wanted.authors.join(' ');
    return {
          normalizedTitle(wanted.title),
          normalizedTitle('${wanted.data['originalTitle'] ?? ''}'),
        }.contains(key) &&
        (writers.isEmpty || authors.isEmpty || _sameWriter(wanted, authors));
  }

  /// «Роджер Желязны» and «Roger Zelazny»: names in different alphabets
  /// cannot be compared, so the title alone decides.
  static bool _sameWriter(CatalogBook wanted, String authors) {
    final cyrillic = RegExp('[а-яё]', caseSensitive: false);
    final names = [
      ...wanted.authors,
      '${wanted.data['originalAuthor'] ?? ''}',
    ].where((n) => n.isNotEmpty).toList();
    return names.any((n) => sameAuthor(n, authors)) ||
        names.every((n) => cyrillic.hasMatch(n) != cyrillic.hasMatch(authors));
  }

  /// A cover of [book] from the catalogs of [sources], or null when none of
  /// them has one. Throws only when no source answered.
  Future<String?> findCover(CatalogBook book, Set<String> sources) async {
    final original = '${book.data['originalTitle'] ?? ''}'.trim();
    final writer = '${book.data['originalAuthor'] ?? ''}'.trim();
    final author = book.authors.firstOrNull ?? '';
    Object? failure;
    var answered = false;
    Future<String?> look(Future<List<CatalogBook>> Function() search) async {
      try {
        final found = await search();
        answered = true;
        for (final b in found) {
          if (b.coverUrl == null) continue;
          if (_sameWork(book, b.title, b.authors.join(' ')) ||
              _sameWork(
                book,
                '${b.data['originalTitle'] ?? ''}',
                b.authors.join(' '),
              )) {
            return b.coverUrl;
          }
        }
      } catch (e) {
        failure = e;
      }
      return null;
    }

    // A Russian edition first where the source has them.
    if (sources.contains('author.today') && original.isEmpty) {
      final url = await look(() => _authorSearch('${book.title} $author'));
      if (url != null) return url;
    }
    if (sources.contains('openlibrary')) {
      final url = await look(
        () => _openLibrarySearch(
          original.isEmpty
              ? '${book.title} $author'.trim()
              : '$original $writer'.trim(),
        ),
      );
      if (url != null) return url;
    }
    if (sources.contains('inventaire')) {
      final url = await look(() => _inventaireSearch(book.title));
      if (url != null) return url;
    }
    if (!answered && failure != null) throw failure!;
    return null;
  }

  /// Looks the books an AI assistant named for one author up in the
  /// catalogs. A book found there really exists: it comes back with
  /// `confirmed` true and, when there is one, a cover; the others with
  /// false. With no answer from any source [books] come back as they are.
  Future<List<CatalogBook>> confirmWorks(
    String author,
    String originalAuthor,
    List<CatalogBook> books,
    Set<String> sources,
  ) async {
    final known = <({String title, String? cover})>[];
    Future<void> quietly(Future<void> Function() load) async {
      try {
        await load();
      } catch (_) {}
    }

    await Future.wait([
      if (sources.contains('openlibrary'))
        quietly(() async {
          final value = await _checkedJson(
            Uri.https('openlibrary.org', '/search.json', {
              'author': originalAuthor.isEmpty ? author : originalAuthor,
              'limit': '500',
              'fields': 'key,title,cover_i',
            }),
            (value) => value['docs'] is List,
            'Изменилась структура поиска Open Library',
          );
          for (final row in (value['docs'] as List).whereType<Map>()) {
            known.add((
              title: normalizedTitle(catalogText(row['title'])),
              cover: _positive(row['cover_i']) == null
                  ? null
                  : 'https://covers.openlibrary.org/b/id/${row['cover_i']}-L.jpg?default=false',
            ));
          }
        }),
      if (sources.contains('inventaire'))
        quietly(() async {
          final who = (await findAuthors(author))
              .where((a) => sameAuthor(a.name, author))
              .firstOrNull;
          if (who == null) return;
          final works = await authorBibliography(who);
          for (final b in [
            for (final s in works.series) ...s.books,
            ...works.standalone,
          ]) {
            for (final title in [b.title, '${b.data['originalTitle'] ?? ''}']) {
              known.add((title: normalizedTitle(title), cover: b.coverUrl));
            }
          }
        }),
      if (sources.contains('author.today') && originalAuthor.isEmpty)
        quietly(() async {
          for (final b in await _authorSearch(author)) {
            if (!sameAuthor(author, b.authors.join(' '))) continue;
            known.add((title: normalizedTitle(b.title), cover: b.coverUrl));
          }
        }),
    ]);
    if (known.isEmpty) return books;
    final titles = <String, String?>{};
    for (final k in known) {
      if (k.title.isNotEmpty) titles[k.title] = titles[k.title] ?? k.cover;
    }
    return [
      for (final b in books)
        if ([
              normalizedTitle(b.title),
              normalizedTitle('${b.data['originalTitle'] ?? ''}'),
            ].where(titles.containsKey).toList()
            case final hits when hits.isNotEmpty)
          b.withData({
            ...b.data,
            'confirmed': true,
            if (b.coverUrl == null)
              'coverUrl': ?hits
                  .map((h) => titles[h])
                  .whereType<String>()
                  .firstOrNull,
          })
        else
          b.withData({...b.data, 'confirmed': false}),
    ];
  }

  /// People named [name] in Inventaire (Wikidata), best match first.
  Future<List<CatalogAuthor>> findAuthors(String name) async {
    name = name.trim();
    if (name.length < 2 || name.length > 200) return [];
    final value = await _checkedJson(
      Uri.https('inventaire.io', '/api/search', {
        'types': 'humans',
        'search': name,
        'lang': 'ru',
        'limit': '6',
      }),
      (value) => value['results'] is List,
      'Изменилась структура поиска Inventaire',
    );
    return [
      for (final row in (value['results'] as List).whereType<Map>())
        if (_validEntity('${row['uri']}') &&
            catalogText(row['label']).isNotEmpty)
          CatalogAuthor(
            id: row['uri'] as String,
            name: catalogText(row['label']),
            description: catalogText(row['description']),
          ),
    ];
  }

  /// An author's books from Inventaire, by series in their order, then the
  /// books outside any series. Russian titles where Wikidata has them.
  Future<AuthorBibliography> authorBibliography(CatalogAuthor author) async {
    if (!_validEntity(author.id)) {
      throw const FormatException('Неверный ID Inventaire');
    }
    final value = await _checkedJson(
      Uri.https('inventaire.io', '/api/entities', {
        'action': 'author-works',
        'uri': author.id,
      }),
      (value) => value['works'] is List && value['series'] is List,
      'Изменилась структура списка книг Inventaire',
    );
    final rows = [
      for (final row in (value['works'] as List).whereType<Map>())
        if (_validEntity('${row['uri']}')) row,
    ].take(_bibliographyLimit).toList();
    final seriesIds = [
      for (final row in (value['series'] as List).whereType<Map>())
        if (_validEntity('${row['uri']}')) row['uri'] as String,
    ];
    for (final row in rows) {
      final serie = row['serie'];
      if (serie is String &&
          _validEntity(serie) &&
          !seriesIds.contains(serie)) {
        seriesIds.add(serie);
      }
    }
    final ids = {...seriesIds, for (final row in rows) row['uri'] as String};
    final entities = <String, dynamic>{};
    final list = ids.toList();
    for (var i = 0; i < list.length; i += 50) {
      entities.addAll(
        await _entities(list.sublist(i, (i + 50).clamp(0, list.length))),
      );
    }
    final books = <String, List<CatalogBook>>{};
    final standalone = <CatalogBook>[];
    for (final row in rows) {
      final uri = row['uri'] as String;
      final entity = entities[uri];
      final title = _label(entity);
      if (entity is! Map || title.isEmpty) continue;
      final claims = entity['claims'] as Map? ?? {};
      final serie = row['serie'] is String ? row['serie'] as String : null;
      final cover = entity['image'];
      final date = '${row['date'] ?? ''}';
      final book = CatalogBook(
        source: 'inventaire',
        sourceId: uri,
        sourceUrl: 'https://inventaire.io/entity/$uri',
        data: {
          'title': title,
          'originalTitle': ?_originalLabel(entity, title),
          'authors': [author.name],
          if (serie != null && _label(entities[serie]).isNotEmpty)
            'series': _label(entities[serie]),
          'seriesIndex': num.tryParse(
            strings(claims['wdt:P1545']).firstOrNull ?? '',
          ),
          'publicationDate': RegExp(r'^\d{4}').stringMatch(date),
          'coverUrl': safeWebUrl(
            cover is Map ? cover['url'] : cover,
            base: Uri.https('inventaire.io'),
          ),
        },
      );
      if (serie != null && seriesIds.contains(serie)) {
        (books[serie] ??= []).add(book);
      } else {
        standalone.add(book);
      }
    }
    int byOrder(CatalogBook a, CatalogBook b) {
      final ia = a.data['seriesIndex'] as num?,
          ib = b.data['seriesIndex'] as num?;
      if (ia != null && ib != null && ia != ib) return ia.compareTo(ib);
      if ((ia == null) != (ib == null)) return ia == null ? 1 : -1;
      final ya = '${a.data['publicationDate'] ?? '9999'}',
          yb = '${b.data['publicationDate'] ?? '9999'}';
      return ya != yb ? ya.compareTo(yb) : a.title.compareTo(b.title);
    }

    final series = [
      for (final id in seriesIds)
        if (books[id] case final list? when list.isNotEmpty)
          CatalogSeries(
            id: id,
            name: _label(entities[id]).isEmpty ? 'Серия' : _label(entities[id]),
            books: list..sort(byOrder),
          ),
    ]..sort((a, b) => byOrder(a.books.first, b.books.first));
    return AuthorBibliography(
      author: author,
      series: series,
      standalone: standalone..sort(byOrder),
      truncated: (value['works'] as List).length > _bibliographyLimit,
    );
  }

  static const _bibliographyLimit = 400;

  /// The genres of an author's works: Wikidata keeps none for the person.
  /// Each genre is repeated as often as the works name it.
  Future<List<String>> _authorGenres(CatalogAuthor author) async {
    final value = await _checkedJson(
      Uri.https('inventaire.io', '/api/entities', {
        'action': 'author-works',
        'uri': author.id,
      }),
      (value) => value['works'] is List && value['series'] is List,
      'Изменилась структура списка книг Inventaire',
    );
    final ids = [
      for (final row in [
        ...value['series'] as List,
        ...value['works'] as List,
      ].whereType<Map>())
        if (_validEntity('${row['uri']}')) row['uri'] as String,
    ].take(50).toList();
    if (ids.isEmpty) return [];
    return _genresOf((await _entities(ids)).values);
  }

  Future<List<String>> _genresOf(Iterable<dynamic> entities) async {
    final counts = <String, int>{};
    for (final entity in entities.whereType<Map>()) {
      final claims = entity['claims'];
      if (claims is! Map) continue;
      for (final id in strings(claims['wdt:P136']).where(_validEntity)) {
        counts[id] = (counts[id] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return [];
    final top = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    final labels = await _entities(top.take(20).toList());
    return [
      for (final id in top.take(20))
        for (var i = 0; i < counts[id]!; i++)
          if (_label(labels[id]) case final name when name.isNotEmpty) name,
    ];
  }

  /// Looks up the genres of a record: a book by its card or title, a series
  /// by its name, then both, and an author, by the author's works. Null when
  /// the catalog knows nothing.
  Future<GenreSuggestion?> suggestGenres(RecommendedBook record) async {
    final card = record.catalog, name = card.title.trim();
    if (name.length < 2) return null;
    final author = record.kind == 'author'
        ? name
        : card.authors.firstOrNull?.trim() ?? '';
    if (record.kind == 'book') {
      if (catalogSources.containsKey(card.source)) {
        final full = await details(card);
        final genres = strings(full.data['genres']);
        if (genres.isNotEmpty) return GenreSuggestion(genres, full.title);
      } else {
        for (final found in (await _inventaireSearch(name)).take(3)) {
          if (normalizedTitle(found.title) != normalizedTitle(name)) continue;
          final full = await details(found);
          final writers = full.authors.join(' ');
          if (author.isNotEmpty &&
              writers.isNotEmpty &&
              !sameAuthor(author, writers)) {
            continue;
          }
          final genres = strings(full.data['genres']);
          if (genres.isNotEmpty) {
            return GenreSuggestion(
              genres,
              [full.title, writers].where((s) => s.isNotEmpty).join(' · '),
              unsure: author.isEmpty,
            );
          }
        }
      }
    }
    if (author.length < 2) return null;
    final people = (await findAuthors(author))
        .where((a) => sameAuthor(a.name, author))
        .toList();
    if (people.isEmpty) return null;
    // «Кук» may be Glen or Robin.
    final unsure = people.length > 1 && authorWords(author).length < 2;
    final who = people.first;
    if (record.kind == 'series') {
      final works = await authorBibliography(who);
      CatalogSeries? match;
      var best = 0.0;
      for (final s in works.series) {
        final score = titleMatch(name, s.name);
        if (score > best) {
          best = score;
          match = s;
        }
      }
      if (match != null && best >= .5) {
        final ids = [match.id, ...match.books.map((b) => b.sourceId)];
        final genres = await _genresOf(
          (await _entities(ids.take(50).toList())).values,
        );
        if (genres.isNotEmpty) {
          return GenreSuggestion(genres, '${match.name} · ${who.name}');
        }
      }
    }
    final genres = await _authorGenres(who);
    return genres.isEmpty
        ? null
        : GenreSuggestion(
            genres,
            who.name,
            unsure: unsure || record.kind != 'author',
          );
  }

  Future<CatalogBook> _inventaireDetails(CatalogBook book) async {
    final entities = await _entities([book.sourceId]);
    final entity =
        entities[book.sourceId] as Map? ?? entities.values.firstOrNull as Map?;
    if (entity == null) throw StateError('Карточка не найдена в Inventaire');
    final claims = entity['claims'] as Map? ?? {};
    List<String> refs(String key) =>
        strings(claims[key]).where(_validEntity).toList();
    final authorIds = refs('wdt:P50'),
        seriesIds = refs('wdt:P179'),
        genreIds = refs('wdt:P136');
    final relatives = {
      ...authorIds,
      ...seriesIds,
      ...genreIds,
    }.take(30).toList();
    final warnings = <String>[];
    final labels = relatives.isEmpty
        ? <String, dynamic>{}
        : await _optional(
                'Авторы, цикл и жанры',
                warnings,
                () => _entities(relatives),
              ) ??
              {};
    List<String> names(List<String> ids) =>
        ids.map((id) => _label(labels[id])).where((s) => s.isNotEmpty).toList();
    final cover = entity['image'];
    final data = <String, dynamic>{
      'title': _label(entity),
      'authors': names(authorIds),
      'genres': names(genreIds),
      'series': names(seriesIds).join(' · '),
      'publicationDate': strings(claims['wdt:P577']).firstOrNull,
      'coverUrl': safeWebUrl(
        cover is Map ? cover['url'] : cover,
        base: Uri.https('inventaire.io'),
      ),
      'isbn': strings(claims['wdt:P212']),
      'pages': _positive((claims['wdt:P1104'] as List?)?.firstOrNull),
      'fetchWarnings': warnings,
    };
    final olId = strings(claims['wdt:P648']).firstOrNull;
    if (olId != null && RegExp(r'^OL\d+W$').hasMatch(olId)) {
      // A declared work identifier is safe to enrich; a matching title alone is not.
      final work = await _optional(
        'Аннотация Open Library',
        warnings,
        () => _titledJson(Uri.https('openlibrary.org', '/works/$olId.json')),
      );
      if (work != null) {
        data['description'] = catalogText(work['description']);
        data['openLibraryWork'] = olId;
      }
    }
    return book.withData(data);
  }

  Future<List<CatalogBook>> _openLibrarySearch(String query) async {
    if (_isLink(query)) {
      final uri = Uri.tryParse(query);
      if (uri?.host != 'openlibrary.org') return [];
      final match = RegExp(r'^/(works/OL\d+W|books/OL\d+M)(?:/[^/]*)?$')
          .firstMatch(uri!.path);
      if (match == null) return [];
      final path = '/${match[1]}';
      final seed = CatalogBook(
        source: 'openlibrary',
        sourceId: path,
        sourceUrl: 'https://openlibrary.org$path',
        data: const {},
      );
      return [await _openLibraryDetails(seed)];
    }
    final value = await _checkedJson(
      Uri.https('openlibrary.org', '/search.json', {
        'q': query,
        'lang': 'ru',
        'limit': '12',
        'fields': 'key,title,author_name,cover_i,first_publish_year,subject,editions,editions.key,editions.title,editions.language',
      }),
      (value) => value['docs'] is List,
      'Изменилась структура поиска Open Library',
    );
    final found = <CatalogBook>[];
    for (final row in (value['docs'] as List? ?? []).whereType<Map>()) {
      final key = _openLibraryKey(row['key'], 'works', 'W');
      if (key == null) continue;
      final edition =
          (row['editions'] is Map ? row['editions']['docs'] as List? : null)
              ?.whereType<Map>()
              .firstOrNull;
      final editionId = _openLibraryKey(edition?['key'], 'books', 'M');
      found.add(
        CatalogBook(
          source: 'openlibrary',
          sourceId: key,
          sourceUrl: 'https://openlibrary.org$key',
          data: {
            'title': catalogText(edition?['title'] ?? row['title']),
            'originalTitle': catalogText(row['title']),
            'authors': strings(row['author_name']),
            'genres': strings(row['subject']),
            'firstPublicationYear': row['first_publish_year'],
            'coverUrl': _positive(row['cover_i']) == null
                ? null
                : 'https://covers.openlibrary.org/b/id/${row['cover_i']}-L.jpg?default=false',
            'editionKey': ?editionId,
            'language': strings(edition?['language']).join(', '),
          },
        ),
      );
    }
    return found;
  }

  Future<CatalogBook> _openLibraryDetails(CatalogBook book) async {
    if (!RegExp(r'^/(works/OL\d+W|books/OL\d+M)$').hasMatch(book.sourceId)) {
      throw const FormatException('Неверный ID Open Library');
    }
    final record = await _titledJson(
      Uri.https('openlibrary.org', '${book.sourceId}.json'),
    );
    final warnings = <String>[];
    final directEdition = book.sourceId.startsWith('/books/');
    Map<String, dynamic> work = directEdition ? {} : record;
    Map<String, dynamic> edition = directEdition ? record : {};
    final editionKey = directEdition
        ? book.sourceId
        : _openLibraryKey(book.data['editionKey'], 'books', 'M');
    if (directEdition) {
      final references = record['works'] as List? ?? [];
      // Only follow an explicit, unambiguous parent relation, never a similar title.
      if (references.length == 1 && references.single is Map) {
        final key = _openLibraryKey(
          (references.single as Map)['key'],
          'works',
          'W',
        );
        if (key != null) {
          work =
              await _optional(
                'Сведения произведения',
                warnings,
                () => _titledJson(Uri.https('openlibrary.org', '$key.json')),
              ) ??
              {};
        }
      }
    } else if (editionKey != null) {
      edition =
          await _optional(
            'Данные выбранного издания',
            warnings,
            () => _titledJson(Uri.https('openlibrary.org', '$editionKey.json')),
          ) ??
          {};
    }
    final data = <String, dynamic>{
      'title': catalogText(edition['title'] ?? work['title']),
      'description': catalogText(edition['description']).isNotEmpty
          ? catalogText(edition['description'])
          : catalogText(work['description']),
      'genres': strings(work['subjects'] ?? edition['subjects']),
      'fetchWarnings': warnings,
    };
    final cover = (work['covers'] as List?)
        ?.where((v) => _positive(v) != null)
        .firstOrNull;
    if (cover != null) {
      data['coverUrl'] =
          'https://covers.openlibrary.org/b/id/$cover-L.jpg?default=false';
    }
    if (edition.isNotEmpty) {
      final editionCover = (edition['covers'] as List?)
          ?.where((v) => _positive(v) != null)
          .firstOrNull;
      if (editionCover != null) {
        data['coverUrl'] =
            'https://covers.openlibrary.org/b/id/$editionCover-L.jpg?default=false';
      }
      data.addAll({
        'title': catalogText(edition['title']),
        'editionKey':
            _openLibraryKey(edition['key'], 'books', 'M') ?? editionKey,
        'pages': _positive(edition['number_of_pages']),
        'isbn': [
          ...strings(edition['isbn_13']),
          ...strings(edition['isbn_10']),
        ],
        'publisher': strings(edition['publishers']).join(', '),
        'publicationDate': edition['publish_date'],
        'language': (edition['languages'] as List? ?? [])
            .whereType<Map>()
            .map((l) => '${l['key']}'.split('/').last)
            .join(', '),
      });
      if (data['description'] == '') {
        data['description'] = catalogText(edition['description']);
      }
    }
    if (book.authors.isEmpty) {
      final authors = <String>[];
      for (final ref
          in (edition['authors'] as List? ?? work['authors'] as List? ?? [])
              .whereType<Map>()
              .take(4)) {
        final key = ref['author'] is Map ? ref['author']['key'] : ref['key'];
        if (key is! String || !RegExp(r'^/authors/OL\d+A$').hasMatch(key)) {
          continue;
        }
        final author = await _optional(
          'Автор',
          warnings,
          () => transport.json(Uri.https('openlibrary.org', '$key.json')),
        );
        final name = catalogText(author?['name']);
        if (name.isNotEmpty) authors.add(name);
      }
      data['authors'] = authors;
    }
    return book.withData(data);
  }
}

String _message(Object error) => error is TimeoutException
    ? 'Источник не ответил вовремя. Повторите позже.'
    : error.toString().replaceFirst(
        RegExp(r'^(Bad state|Invalid argument\(s\)?|FormatException):\s*'),
        '',
      );
