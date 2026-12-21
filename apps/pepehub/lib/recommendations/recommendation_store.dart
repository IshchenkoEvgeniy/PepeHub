import 'dart:convert';

import '../data/repository.dart';

const catalogSources = {
  'inventaire': 'Inventaire',
  'openlibrary': 'Open Library',
  'author.today': 'Author.Today',
};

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
  String get sourceLabel => catalogSources[source] ?? 'Вручную';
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

/// The only stage a recommendation keeps by hand: «В очереди».
const recommendationQueue = 'queue';

class RecommendedBook {
  final String id, notes, createdAt;
  final CatalogBook catalog;

  /// 'book', 'author' or 'series'. An author or a series keeps its name in
  /// the catalog title (a series also its author) until books are chosen.
  final String kind;

  /// Each category owns its optional top position; a book can belong to many.
  final Map<String, int?> categories;

  /// The board stage a book was moved to by hand: [recommendationQueue], or
  /// null for «Подобраны». «Читаю» and «Прочитано» come from the files and
  /// the library, never from here.
  final String? stage;
  const RecommendedBook({
    required this.id,
    required this.catalog,
    required this.notes,
    required this.categories,
    required this.createdAt,
    this.kind = 'book',
    this.stage,
  });
  bool get isBook => kind == 'book';

  /// The catalog did not know this author or series when books were picked.
  bool get notFound => catalog.data['catalogNotFound'] == true;
  RecommendedBook withCatalog(CatalogBook next) => copyWith(catalog: next);
  RecommendedBook copyWith({
    CatalogBook? catalog,
    String? notes,
    Map<String, int?>? categories,
    String? kind,
    String? Function()? stage,
  }) => RecommendedBook(
    id: id,
    catalog: catalog ?? this.catalog,
    notes: notes ?? this.notes,
    categories: categories ?? this.categories,
    createdAt: createdAt,
    kind: kind ?? this.kind,
    stage: stage == null ? this.stage : stage(),
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'catalog': catalog.toJson(),
    'notes': notes,
    'categories': categories,
    'createdAt': createdAt,
    // Absent for books, so older versions read the shelf unchanged.
    if (kind != 'book') 'kind': kind,
    if (stage != null) 'stage': stage,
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
        stage: value['stage'] == recommendationQueue
            ? recommendationQueue
            : null,
      );
}

class RecommendationShelf {
  final List<RecommendationCategory> categories;
  final List<RecommendedBook> books;
  const RecommendationShelf(this.categories, this.books);
  Map<String, dynamic> toJson() => {
    'version': 1,
    'categories': categories.map((c) => c.toJson()).toList(),
    'books': books.map((b) => b.toJson()).toList(),
  };
  factory RecommendationShelf.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1) {
      throw const FormatException('Неизвестная версия подборок');
    }
    return RecommendationShelf(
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
    );
  }
}

enum RecommendationSort { top, title, recent, author }

int compareRecommendations(
  RecommendedBook a,
  RecommendedBook b, {
  required RecommendationSort sort,
  String? category,
}) {
  int order = 0;
  switch (sort) {
    case RecommendationSort.top:
      order = (a.categories[category] ?? 100000).compareTo(
        b.categories[category] ?? 100000,
      );
    case RecommendationSort.recent:
      order = (DateTime.tryParse(b.createdAt) ?? DateTime(1970)).compareTo(
        DateTime.tryParse(a.createdAt) ?? DateTime(1970),
      );
    case RecommendationSort.author:
      order = a.catalog.authors
          .join(', ')
          .toLowerCase()
          .compareTo(b.catalog.authors.join(', ').toLowerCase());
    case RecommendationSort.title:
      break;
  }
  if (order != 0) return order;
  order = a.catalog.title.toLowerCase().compareTo(
    b.catalog.title.toLowerCase(),
  );
  return order != 0 ? order : a.id.compareTo(b.id);
}

/// The existing SQLite metadata table provides durable, transactional storage.
/// These curated lists are separate from reading sessions and library cards.
class RecommendationStore {
  final Repository repository;
  static const storageKey = 'recommendations-shelf-v1';
  RecommendationStore(this.repository);
  Future<RecommendationShelf> load() => repository.db.transaction(() async {
    final stored = await repository.meta(storageKey);
    if (stored != null) {
      return RecommendationShelf.fromJson(
        jsonDecode(stored) as Map<String, dynamic>,
      );
    }
    final initial = RecommendationShelf([
      RecommendationCategory(uuid.v4(), 'Хочу прочитать'),
      RecommendationCategory(uuid.v4(), 'Топ магической фантастики'),
      RecommendationCategory(uuid.v4(), 'Советовали друзья'),
    ], []);
    await _write(initial);
    return initial;
  });
  Future<void> _write(RecommendationShelf shelf) =>
      repository.setMeta(storageKey, jsonEncode(shelf.toJson()));
  Future<T> _change<T>(Future<T> Function(RecommendationShelf) action) =>
      repository.db.transaction(() async => action(await load()));

  Future<String> saveCategory(String name, {String? id}) =>
      _change((shelf) async {
        name = name.trim();
        if (name.isEmpty || name.length > 80) {
          throw ArgumentError('Название категории: от 1 до 80 символов');
        }
        if (shelf.categories.any(
          (c) => c.id != id && c.name.toLowerCase() == name.toLowerCase(),
        )) {
          throw StateError('Категория с таким названием уже есть');
        }
        if (id != null && !shelf.categories.any((c) => c.id == id)) {
          throw StateError('Категория удалена');
        }
        final nextId = id ?? uuid.v4();
        final categories = [...shelf.categories];
        final index = categories.indexWhere((c) => c.id == nextId);
        if (index < 0) {
          categories.add(RecommendationCategory(nextId, name));
        } else {
          categories[index] = RecommendationCategory(nextId, name);
        }
        await _write(RecommendationShelf(categories, shelf.books));
        return nextId;
      });
  Future<void> deleteCategory(String id) => _change((shelf) async {
    final books = shelf.books
        .map((b) => b.copyWith(categories: {...b.categories}..remove(id)))
        .toList();
    await _write(
      RecommendationShelf(
        shelf.categories.where((c) => c.id != id).toList(),
        books,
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
        'Эта карточка уже есть в подборках. Откройте её и добавьте категорию.',
      );
    }
    final valid = shelf.categories.map((c) => c.id).toSet();
    if (book.categories.keys.any((id) => !valid.contains(id))) {
      throw StateError('Категория удалена. Откройте карточку снова.');
    }
    if (book.categories.values.any(
      (rank) => rank != null && (rank < 1 || rank > 99999),
    )) {
      throw ArgumentError('Место в топе: от 1 до 99999');
    }
    await _write(
      RecommendationShelf(shelf.categories, [
        ...shelf.books.where((b) => b.id != book.id),
        book,
      ]),
    );
  });

  /// Read the live card inside the transaction so quick actions cannot replace
  /// a newer note, catalog correction, or a rank in another category.
  Future<void> setBookCategories(String bookId, Set<String> selected) =>
      _change((shelf) async {
        if (!shelf.books.any((b) => b.id == bookId)) {
          throw StateError('Рекомендация удалена');
        }
        final valid = shelf.categories.map((c) => c.id).toSet();
        if (!valid.containsAll(selected)) throw StateError('Категория удалена');
        await _write(
          RecommendationShelf(shelf.categories, [
            for (final b in shelf.books)
              if (b.id != bookId)
                b
              else
                b.copyWith(
                  categories: {for (final id in selected) id: b.categories[id]},
                ),
          ]),
        );
      });

  List<RecommendedBook> _top(RecommendationShelf shelf, String categoryId) {
    if (!shelf.categories.any((c) => c.id == categoryId)) {
      throw StateError('Категория удалена');
    }
    return shelf.books
        .where((b) => b.categories.containsKey(categoryId))
        .toList()
      ..sort(
        (a, b) => compareRecommendations(
          a,
          b,
          sort: RecommendationSort.top,
          category: categoryId,
        ),
      );
  }

  Future<void> _writeOrder(
    RecommendationShelf shelf,
    String categoryId,
    List<String> ids,
  ) async {
    if (ids.length > 99999) throw StateError('В топе слишком много книг');
    final ranks = {for (var i = 0; i < ids.length; i++) ids[i]: i + 1};
    await _write(
      RecommendationShelf(shelf.categories, [
        for (final b in shelf.books)
          if (!ranks.containsKey(b.id))
            b
          else
            b.copyWith(categories: {...b.categories, categoryId: ranks[b.id]}),
      ]),
    );
  }

  Future<void> moveInTop(String categoryId, String bookId, int delta) =>
      _change((shelf) async {
        if (delta != -1 && delta != 1) throw ArgumentError('Шаг: -1 или 1');
        final ids = _top(shelf, categoryId).map((b) => b.id).toList();
        final index = ids.indexOf(bookId);
        if (index < 0) throw StateError('Книги больше нет в подборке');
        final target = index + delta;
        if (target < 0 || target >= ids.length) return;
        ids.insert(target, ids.removeAt(index));
        await _writeOrder(shelf, categoryId, ids);
      });

  Future<void> reorderTop(String categoryId, List<String> ids) =>
      _change((shelf) async {
        final existing = _top(shelf, categoryId).map((b) => b.id).toSet();
        if (ids.length != existing.length ||
            ids.toSet().length != ids.length ||
            !existing.containsAll(ids)) {
          throw StateError('Состав подборки изменился. Обновите список.');
        }
        await _writeOrder(shelf, categoryId, ids);
      });
  Future<void> fillMissing(String id, CatalogBook incoming) =>
      _change((shelf) async {
        await _write(
          RecommendationShelf(
            shelf.categories,
            shelf.books
                .map(
                  (b) => b.id == id
                      ? b.withCatalog(b.catalog.fillMissing(incoming))
                      : b,
                )
                .toList(),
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
          categories: {
            for (final e in book.categories.entries)
              if (valid.contains(e.key)) e.key: e.value,
          },
        ),
      );
    }
    if (added.isEmpty && replace.isEmpty) return 0;
    await _write(
      RecommendationShelf(shelf.categories, [
        for (final b in shelf.books) replace[b.id] ?? b,
        ...added,
      ]),
    );
    return added.length;
  });

  /// Moves a book to «В очереди» ([recommendationQueue]) or back to
  /// «Подобраны» (null). Authors and series have no stage.
  Future<void> setStage(String id, String? stage) => _change((shelf) async {
    if (stage != null && stage != recommendationQueue) {
      throw ArgumentError('Неизвестный этап');
    }
    final book = shelf.books.where((b) => b.id == id).firstOrNull;
    if (book == null) throw StateError('Рекомендация удалена');
    if (!book.isBook) throw StateError('Сначала подберите книги');
    if (book.stage == stage) return;
    await _write(
      RecommendationShelf(shelf.categories, [
        for (final b in shelf.books)
          b.id == id ? b.copyWith(stage: () => stage) : b,
      ]),
    );
  });

  /// Remembers that the catalog did not know an author or series, so the
  /// board shows it under «Не найдены» instead of offering it again.
  Future<void> setNotFound(String id, bool notFound) => _change((shelf) async {
    final book = shelf.books.where((b) => b.id == id).firstOrNull;
    if (book == null || book.notFound == notFound) return;
    final data = {...book.catalog.data};
    notFound ? data['catalogNotFound'] = true : data.remove('catalogNotFound');
    await _write(
      RecommendationShelf(shelf.categories, [
        for (final b in shelf.books)
          b.id == id ? b.withCatalog(b.catalog.withData(data)) : b,
      ]),
    );
  });

  Future<void> deleteBook(String id) => _change(
    (shelf) async => _write(
      RecommendationShelf(
        shelf.categories,
        shelf.books.where((b) => b.id != id).toList(),
      ),
    ),
  );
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
