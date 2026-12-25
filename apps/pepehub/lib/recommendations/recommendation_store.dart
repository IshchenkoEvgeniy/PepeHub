import 'dart:convert';

import '../data/repository.dart';
import '../library/cover_sync.dart';
import '../library/library_repository.dart';
import '../library/models.dart';
import '../library/personal_library.dart';
import 'recommendation_cards.dart';
import 'recommendation_genres.dart';
import 'recommendation_import.dart' show normalizedTitle;

const catalogSources = {
  'inventaire': 'Inventaire',
  'openlibrary': 'Open Library',
  'author.today': 'Author.Today',
};

/// Source of the books an AI assistant named: no catalog card behind them.
const aiSource = 'ai';

class CatalogBook {
  final String source, sourceId, sourceUrl;
  final Map<String, dynamic> data;
  const CatalogBook({
    required this.source,
    required this.sourceId,
    required this.sourceUrl,
    required this.data,
  });
  String get title => data['title'] as String? ?? '';
  List<String> get authors => strings(data['authors']);
  String? get coverUrl => safeWebUrl(data['coverUrl']);
  String get sourceLabel =>
      source == aiSource ? 'ИИ' : catalogSources[source] ?? 'Вручную';
  CatalogBook withData(Map<String, dynamic> next) => CatalogBook(
    source: source,
    sourceId: sourceId,
    sourceUrl: sourceUrl,
    data: next,
  );

  /// Enrichment only fills gaps. Local corrections and personal fields survive.
  CatalogBook fillMissing(CatalogBook other) {
    if (source != other.source || sourceId != other.sourceId) {
      throw ArgumentError(
        'Нельзя объединять разные карточки по одному названию',
      );
    }
    return withData({
      ...other.data,
      for (final entry in data.entries)
        if (entry.value != null &&
            entry.value != '' &&
            !(entry.value is List && (entry.value as List).isEmpty))
          entry.key: entry.value,
      // Diagnostics and fetch times describe the latest request, not a manual edit.
      for (final key in ['fetchWarnings', 'fetchedAt', 'sourceUpdatedAt'])
        if (other.data.containsKey(key)) key: other.data[key],
    });
  }

  Map<String, dynamic> toJson() => {
    'source': source,
    'sourceId': sourceId,
    'sourceUrl': sourceUrl,
    'data': data,
  };
  factory CatalogBook.fromJson(Map<String, dynamic> json) => CatalogBook(
    source: json['source'] as String,
    sourceId: json['sourceId'] as String,
    sourceUrl: json['sourceUrl'] as String,
    data: Map<String, dynamic>.from(json['data'] as Map),
  );
}

List<String> strings(dynamic value) => value is List
    ? value
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList()
    : value is String && value.trim().isNotEmpty
    ? [value.trim()]
    : [];

String? safeWebUrl(dynamic value, {Uri? base}) {
  if (value is! String || value.isEmpty || value.length > 4096) return null;
  Uri? uri;
  try {
    uri = base?.resolve(value) ?? Uri.tryParse(value);
  } on FormatException {
    return null;
  }
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.host == 'localhost' ||
      RegExp(r'^[\d.:]+$').hasMatch(uri.host) ||
      !uri.host.contains('.')) {
    return null;
  }
  return uri.toString();
}

class RecommendationCategory {
  final String id, name;
  const RecommendationCategory(this.id, this.name);
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
  factory RecommendationCategory.fromJson(Map<String, dynamic> value) =>
      RecommendationCategory(value['id'] as String, value['name'] as String);
}

/// What a recommendation names: one book, an author whose books are still to
/// be chosen, or a series of an author.
const recommendationKinds = {
  'book': 'Книга',
  'author': 'Автор',
  'series': 'Серия',
};

const _longestTag = 40;

/// Tags as they are stored: lower case, without «#», words joined by «-»,
/// each once.
List<String> cleanTags(Iterable<String> raw) => {
  for (final tag in raw.map(
    (t) => t
        .trim()
        .replaceFirst(RegExp(r'^#+'), '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s,;#]+'), '-'),
  ))
    if (tag.isNotEmpty)
      tag.length > _longestTag ? tag.substring(0, _longestTag) : tag,
}.toList();

/// Genre names as they are stored; a standard shelf keeps its spelling.
List<String> cleanGenres(Iterable<String> raw) {
  final seen = <String>{};
  return [
    for (final name in raw.map((g) => g.trim()))
      if (name.isNotEmpty && seen.add(name.toLowerCase()))
        standardGenres
                .where((g) => g.toLowerCase() == name.toLowerCase())
                .firstOrNull ??
            name,
  ];
}

class RecommendedBook {
  final String id, notes, createdAt;
  final CatalogBook catalog;

  /// 'book', 'author' or 'series'. An author or a series keeps its name in
  /// the catalog title (a series also its author) until books are chosen.
  final String kind;

  /// The folder of the record: at most one key. The value was a place in a
  /// top once and is kept null.
  final Map<String, int?> categories;

  /// Genre shelves set by hand; null leaves them to the source's genres.
  final List<String>? genres;

  /// The user's own tags, see [cleanTags]. The source's tags stay in the
  /// catalog data.
  final List<String> tags;

  /// Where the book was come across: a friend, a channel, a link.
  final String seen;

  /// Put away by hand. Books finished in the library count as read as well.
  final bool read;

  /// `pepehub-cover:<hash>` of the picture kept on the device, and the link
  /// it was made from ('' for a picture chosen from a file).
  final String? cover;
  final String coverFrom;
  const RecommendedBook({
    required this.id,
    required this.catalog,
    required this.notes,
    required this.categories,
    required this.createdAt,
    this.kind = 'book',
    this.genres,
    this.tags = const [],
    this.seen = '',
    this.read = false,
    this.cover,
    this.coverFrom = '',
  });

  /// The kept picture, unless the link was changed after it was made.
  String? get savedCover =>
      coverFrom == (catalog.coverUrl ?? '') ? cover : null;
  bool get hasCover => savedCover != null || catalog.coverUrl != null;
  String? get folder => categories.keys.firstOrNull;
  bool get isBook => kind == 'book';
  RecommendedBook withCatalog(CatalogBook next) => copyWith(catalog: next);
  RecommendedBook copyWith({
    CatalogBook? catalog,
    String? notes,
    Map<String, int?>? categories,
    String? kind,
    String? Function()? folder,
    List<String>? Function()? genres,
    List<String>? tags,
    String? seen,
    bool? read,
    String? Function()? cover,
    String? coverFrom,
  }) => RecommendedBook(
    id: id,
    catalog: catalog ?? this.catalog,
    notes: notes ?? this.notes,
    categories: folder == null
        ? categories ?? this.categories
        : {?folder(): null},
    createdAt: createdAt,
    kind: kind ?? this.kind,
    genres: genres == null ? this.genres : genres(),
    tags: tags ?? this.tags,
    seen: seen ?? this.seen,
    read: read ?? this.read,
    cover: cover == null ? this.cover : cover(),
    coverFrom: coverFrom ?? this.coverFrom,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'catalog': catalog.toJson(),
    'notes': notes,
    'categories': categories,
    'createdAt': createdAt,
    // Absent for books, so older versions read the shelf unchanged.
    if (kind != 'book') 'kind': kind,
    if (genres != null) 'genres': genres,
    if (tags.isNotEmpty) 'tags': tags,
    if (seen.isNotEmpty) 'seen': seen,
    if (read) 'read': true,
    if (cover != null) 'cover': cover,
    if (cover != null && coverFrom.isNotEmpty) 'coverFrom': coverFrom,
  };
  factory RecommendedBook.fromJson(Map<String, dynamic> value) =>
      RecommendedBook(
        id: value['id'] as String,
        catalog: CatalogBook.fromJson(
          Map<String, dynamic>.from(value['catalog'] as Map),
        ),
        notes: value['notes'] as String,
        createdAt: value['createdAt'] as String,
        categories: Map<String, int?>.from(value['categories'] as Map),
        kind: recommendationKinds.containsKey(value['kind'])
            ? value['kind'] as String
            : 'book',
        genres: value['genres'] is List
            ? cleanGenres(strings(value['genres']))
            : null,
        tags: cleanTags(strings(value['tags'])),
        seen: value['seen'] is String ? value['seen'] as String : '',
        read: value['read'] == true,
        cover: value['cover'] is String ? value['cover'] as String : null,
        coverFrom: value['coverFrom'] is String
            ? value['coverFrom'] as String
            : '',
      );
}

class RecommendationShelf {
  /// The folders.
  final List<RecommendationCategory> categories;
  final List<RecommendedBook> books;

  /// Genre shelves the user renamed or merged: the name a source gives →
  /// the user's name.
  final Map<String, String> genreNames;
  const RecommendationShelf(
    this.categories,
    this.books, {
    this.genreNames = const {},
  });

  RecommendationShelf copyWith({
    List<RecommendationCategory>? categories,
    List<RecommendedBook>? books,
    Map<String, String>? genreNames,
  }) => RecommendationShelf(
    categories ?? this.categories,
    books ?? this.books,
    genreNames: genreNames ?? this.genreNames,
  );

  /// The genre shelves of a record: the ones set by hand, else what the
  /// source's genres amount to.
  List<String> genresOf(RecommendedBook book) =>
      book.genres ?? sourceGenres(book);

  List<String> sourceGenres(RecommendedBook book) => cleanGenres(
    genresFromSource(strings(book.catalog.data['genres']))
        .map((g) => genreNames[g] ?? g),
  );

  static const _layout = 2;
  Map<String, dynamic> toJson() => {
    'version': 1,
    'layout': _layout,
    'categories': categories.map((c) => c.toJson()).toList(),
    if (genreNames.isNotEmpty) 'genreNames': genreNames,
    'books': books.map((b) => b.toJson()).toList(),
  };

  /// A shelf from before folders and tags, still to be converted.
  static bool isOld(Map<String, dynamic> json) =>
      json['version'] == 1 && json['layout'] == null;

  factory RecommendationShelf.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1) {
      throw const FormatException('Неизвестная версия подборок');
    }
    final shelf = RecommendationShelf(
      (json['categories'] as List)
          .map(
            (c) => RecommendationCategory.fromJson(
              Map<String, dynamic>.from(c as Map),
            ),
          )
          .toList(),
      (json['books'] as List)
          .map(
            (b) =>
                RecommendedBook.fromJson(Map<String, dynamic>.from(b as Map)),
          )
          .toList(),
      genreNames: json['genreNames'] is Map
          ? {
              for (final e in (json['genreNames'] as Map).entries)
                '${e.key}': '${e.value}',
            }
          : const {},
    );
    if (!isOld(json)) return shelf;
    // Collections become folders. A record stands in one folder, so its
    // other collections, and «В очереди» of the board, become tags.
    final queued = {
      for (final b in (json['books'] as List).whereType<Map>())
        if (b['stage'] == 'queue') b['id'],
    };
    return shelf.copyWith(
      books: [
        for (final b in shelf.books)
          if (shelf.categories.where((c) => b.categories.containsKey(c.id))
              case final own)
            b.copyWith(
              folder: () => own.firstOrNull?.id,
              tags: cleanTags([
                ...b.tags,
                ...own.skip(1).map((c) => c.name),
                if (queued.contains(b.id)) 'в очереди',
              ]),
            ),
      ],
    );
  }
}

/// Records are kept one row each in a catalog of their own, like the media
/// library: separate from reading sessions and from library cards, and ready
/// for the library folder (see `RecommendationLibrary`).
class RecommendationStore {
  final Repository repository;
  static const namespace = 'recommendations';
  static const catalogKey = 'recommendations-catalog-v1';

  /// What was moved out of [storageKey], kept untouched.
  static const movedShelfKey = 'recommendations-shelf-moved-v1';

  /// The whole shelf as one value, the way versions before 0.42 kept it.
  static const storageKey = 'recommendations-shelf-v1';

  /// The shelf as it was before folders and tags, with the places in tops.
  static const oldShelfKey = 'recommendations-shelf-before-folders';
  RecommendationStore(this.repository);

  /// Where covers are kept, when the device keeps them.
  CoverSync? covers;
  LibraryRepository get cards =>
      LibraryRepository(repository, namespace, storageKey: catalogKey);
  Future<RecommendationShelf> load() => repository.db.transaction(() async {
    final stored = await repository.meta(storageKey);
    if (stored != null) {
      final json = jsonDecode(stored) as Map<String, dynamic>;
      final old = RecommendationShelf.fromJson(json);
      if (RecommendationShelf.isOld(json)) {
        await repository.setMeta(oldShelfKey, stored);
      }
      await repository.setMeta(movedShelfKey, stored);
      // What the catalog already has is newer than the old value.
      final now = await _read();
      final folders = {for (final c in now.categories) c.id};
      final ids = {for (final b in now.books) b.id};
      await _write(
        RecommendationShelf(
          [
            ...now.categories,
            ...old.categories.where((c) => !folders.contains(c.id)),
          ],
          [...now.books, ...old.books.where((b) => !ids.contains(b.id))],
          genreNames: {...old.genreNames, ...now.genreNames},
        ),
      );
      await repository.db.customStatement('DELETE FROM metadata WHERE key=?', [
        storageKey,
      ]);
    }
    return _read();
  });
  Future<RecommendationShelf> _read() async =>
      readShelfCards((await cards.entries()).values);
  Future<void> _write(RecommendationShelf shelf) =>
      cards.mutate((cards) async => writeShelfCards(cards, shelf));

  /// Joins the same books written down on two devices, see
  /// [mergeRepeatedRecords]. Returns whether anything was joined.
  Future<bool> mergeRepeated() => _change((shelf) async {
    final merged = mergeRepeatedRecords(shelf);
    if (identical(merged, shelf)) return false;
    await _write(merged);
    return true;
  });

  /// Keeps found covers: by record ID, the link, and the saved picture when
  /// it could be downloaded. Records deleted meanwhile are passed over.
  Future<void> attachCovers(Map<String, ({String url, String? cover})> found) =>
      _change((shelf) async {
        if (found.isEmpty) return;
        await _write(
          shelf.copyWith(
            books: [
              for (final b in shelf.books)
                if (found[b.id] case final hit?
                    // Not over a link or a picture chosen meanwhile.
                    when b.catalog.coverUrl == hit.url || !b.hasCover)
                  b.copyWith(
                    catalog: b.catalog.withData({
                      ...b.catalog.data,
                      'coverUrl': hit.url,
                    }),
                    cover: hit.cover == null ? null : () => hit.cover,
                    coverFrom: hit.cover == null ? null : hit.url,
                  )
                else
                  b,
            ],
          ),
        );
      });

  static String _worksId(String author) => recommendationCardId(
    recommendationWorksType,
    // Numbers matter: «Отряд 1» and «Отряд 2» are different series.
    (normalizedTitle(author).split(' ')..sort()).join(' '),
  );

  /// The last answer about [author]'s books, or null.
  Future<Map<String, dynamic>?> works(String author) async {
    final value =
        (await cards.entries())[_worksId(author)]?.item.values['works'];
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  Future<void> saveWorks(String author, Map<String, dynamic> works) =>
      cards.mutate((cards) async {
        final id = _worksId(author);
        cards[id] = LibraryEntry(
          personalLibraryItem(id, recommendationWorksType, {
            'title': author,
            'works': works,
          }),
        );
      });

  Future<T> _change<T>(Future<T> Function(RecommendationShelf) action) =>
      repository.db.transaction(() async => action(await load()));

  Future<String> saveCategory(String name, {String? id}) =>
      _change((shelf) async {
        name = name.trim();
        if (name.isEmpty || name.length > 80) {
          throw ArgumentError('Название папки: от 1 до 80 символов');
        }
        if (shelf.categories.any(
          (c) => c.id != id && c.name.toLowerCase() == name.toLowerCase(),
        )) {
          throw StateError('Папка с таким названием уже есть');
        }
        if (id != null && !shelf.categories.any((c) => c.id == id)) {
          throw StateError('Папка удалена');
        }
        final nextId = id ?? uuid.v4();
        final categories = [...shelf.categories];
        final index = categories.indexWhere((c) => c.id == nextId);
        if (index < 0) {
          categories.add(RecommendationCategory(nextId, name));
        } else {
          categories[index] = RecommendationCategory(nextId, name);
        }
        await _write(shelf.copyWith(categories: categories));
        return nextId;
      });
  Future<void> deleteCategory(String id) => _change((shelf) async {
    await _write(
      shelf.copyWith(
        categories: shelf.categories.where((c) => c.id != id).toList(),
        books: [
          for (final b in shelf.books)
            b.folder == id ? b.copyWith(folder: () => null) : b,
        ],
      ),
    );
  });
  Future<void> saveBook(RecommendedBook book) => _change((shelf) async {
    if (book.catalog.title.trim().isEmpty) {
      throw ArgumentError('Введите название книги');
    }
    if (book.catalog.sourceId.isNotEmpty &&
        shelf.books.any(
          (b) =>
              b.id != book.id &&
              b.catalog.source == book.catalog.source &&
              b.catalog.sourceId == book.catalog.sourceId,
        )) {
      throw StateError(
        'Эта книга уже записана. Найдите её в списке и поправьте запись.',
      );
    }
    _checkFolder(shelf, book);
    await _write(
      shelf.copyWith(
        books: [...shelf.books.where((b) => b.id != book.id), book],
      ),
    );
  });

  void _checkFolder(RecommendationShelf shelf, RecommendedBook book) {
    if (book.categories.length > 1) {
      throw ArgumentError('Запись лежит в одной папке');
    }
    if (book.folder != null &&
        !shelf.categories.any((c) => c.id == book.folder)) {
      throw StateError('Папка удалена. Откройте запись снова.');
    }
  }

  /// Changes the live records inside the transaction, so a quick action
  /// cannot bring back an older note or catalog card.
  Future<void> editBooks(
    Iterable<String> ids,
    RecommendedBook Function(RecommendedBook) change,
  ) => _change((shelf) async {
    final wanted = ids.toSet();
    if (wanted.length == 1 && !shelf.books.any((b) => b.id == wanted.single)) {
      throw StateError('Запись удалена');
    }
    final books = [
      for (final b in shelf.books) wanted.contains(b.id) ? change(b) : b,
    ];
    for (final b in books) {
      if (wanted.contains(b.id)) _checkFolder(shelf, b);
    }
    await _write(shelf.copyWith(books: books));
  });

  Future<void> deleteBooks(Set<String> ids) => _change(
    (shelf) => _write(
      shelf.copyWith(
        books: shelf.books.where((b) => !ids.contains(b.id)).toList(),
      ),
    ),
  );

  /// Renames a genre shelf. An existing name merges the two; an empty one
  /// takes the genre off its records.
  Future<void> renameGenre(String from, String to) => _change((shelf) async {
    final name = cleanGenres([to]).firstOrNull;
    if (name == from) return;
    await _write(
      shelf.copyWith(
        // Later books of the same source genre follow the new name.
        genreNames: name == null
            ? null
            : {
                for (final e in shelf.genreNames.entries)
                  e.key: e.value == from ? name : e.value,
                if (standardGenres.contains(from)) from: name,
              },
        books: [
          for (final b in shelf.books)
            if (shelf.genresOf(b) case final own when own.contains(from))
              b.genres == null && name != null
                  ? b
                  : b.copyWith(
                      genres: () => cleanGenres([
                        for (final g in own) g == from ? name ?? '' : g,
                      ]),
                    )
            else
              b,
        ],
      ),
    );
  });

  /// Renames a tag, merges it into another, or removes it ([to] is empty).
  Future<void> renameTag(String from, String to) => _change(
    (shelf) => _write(
      shelf.copyWith(
        books: [
          for (final b in shelf.books)
            b.tags.contains(from)
                ? b.copyWith(
                    tags: cleanTags([
                      for (final t in b.tags) t == from ? to : t,
                    ]),
                  )
                : b,
        ],
      ),
    ),
  );
  Future<void> fillMissing(String id, CatalogBook incoming) =>
      _change((shelf) async {
        await _write(
          shelf.copyWith(
            books: [
              for (final b in shelf.books)
                b.id == id ? b.withCatalog(b.catalog.fillMissing(incoming)) : b,
            ],
          ),
        );
      });

  /// Adds many recommendations in one write: an imported list, or the books
  /// chosen for an author. A card already on the shelf (the same source card)
  /// is skipped, so repeating an import adds nothing twice. [replace] swaps
  /// existing entries in the same write. Returns how many were added.
  Future<int> addMany(
    List<RecommendedBook> incoming, {
    Map<String, RecommendedBook> replace = const {},
  }) => _change((shelf) async {
    final valid = shelf.categories.map((c) => c.id).toSet();
    final known = {
      for (final b in shelf.books)
        if (b.catalog.sourceId.isNotEmpty)
          '${b.catalog.source}:${b.catalog.sourceId}',
    };
    final ids = shelf.books.map((b) => b.id).toSet();
    final added = <RecommendedBook>[];
    for (final book in incoming) {
      if (book.catalog.title.trim().isEmpty || !ids.add(book.id)) continue;
      final key = '${book.catalog.source}:${book.catalog.sourceId}';
      if (book.catalog.sourceId.isNotEmpty && !known.add(key)) continue;
      added.add(
        book.copyWith(
          folder: () => book.categories.keys.where(valid.contains).firstOrNull,
        ),
      );
    }
    if (added.isEmpty && replace.isEmpty) return 0;
    await _write(
      shelf.copyWith(
        books: [for (final b in shelf.books) replace[b.id] ?? b, ...added],
      ),
    );
    return added.length;
  });

  Future<void> deleteBook(String id) => deleteBooks({id});
  Future<Set<String>> enabledSources() async {
    final raw = await repository.meta('recommendations-sources');
    return raw == null
        ? catalogSources.keys.toSet()
        : strings(jsonDecode(raw)).where(catalogSources.containsKey).toSet();
  }

  Future<void> setSources(Set<String> sources) => repository.setMeta(
    'recommendations-sources',
    jsonEncode(sources.where(catalogSources.containsKey).toList()),
  );
}
