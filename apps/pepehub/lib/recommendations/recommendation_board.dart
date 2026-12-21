import 'book_catalog.dart';
import 'recommendation_import.dart';
import 'recommendation_store.dart';

/// The columns of the recommendations board, left to right.
enum BoardStage { waiting, picked, queue, reading, done }

const boardStageNames = {
  BoardStage.waiting: 'Ждут выбора',
  BoardStage.picked: 'Подобраны',
  BoardStage.queue: 'В очереди',
  BoardStage.reading: 'Читаю',
  BoardStage.done: 'Прочитано',
};

/// What the files and the library say about a recommended book.
enum ReadingProgress { reading, done }

typedef ProgressLookup = ReadingProgress? Function(
  String title,
  List<String> authors,
);

/// «Прочитано» is a finished card of the library; «Читаю» a book started on
/// the «Книги» or «Аудиокниги» shelf. [items] carry canonical statuses
/// (`finished`, `active`, …); a finished card wins over a started file.
ProgressLookup progressLookup(
  Iterable<({String title, String authors, String status})> items,
) {
  final byTitle =
      <String, List<({String authors, ReadingProgress progress})>>{};
  for (final item in items) {
    final progress = switch (item.status) {
      'finished' => ReadingProgress.done,
      'active' => ReadingProgress.reading,
      _ => null,
    };
    final key = normalizedTitle(item.title);
    if (progress == null || key.isEmpty) continue;
    (byTitle[key] ??= []).add((authors: item.authors, progress: progress));
  }
  return (title, authors) {
    final found = byTitle[normalizedTitle(title)];
    if (found == null) return null;
    final author = authors.join(' ');
    ReadingProgress? best;
    for (final item in found) {
      if (author.isNotEmpty &&
          item.authors.isNotEmpty &&
          !sameAuthor(author, item.authors)) {
        continue;
      }
      if (item.progress == ReadingProgress.done) return ReadingProgress.done;
      best = item.progress;
    }
    return best;
  };
}

/// The board for one category ([category] null: every recommendation).
class RecommendationBoard {
  /// «Ждут выбора»: authors and series with no books chosen yet, and those
  /// the catalog did not know.
  final List<RecommendedBook> authors, series, notFound;
  final Map<BoardStage, List<RecommendedBook>> books;
  const RecommendationBoard({
    required this.authors,
    required this.series,
    required this.notFound,
    required this.books,
  });

  List<RecommendedBook> get waiting => [...authors, ...series, ...notFound];
  int count(BoardStage stage) => stage == BoardStage.waiting
      ? authors.length + series.length + notFound.length
      : books[stage]!.length;
  List<RecommendedBook> column(BoardStage stage) =>
      stage == BoardStage.waiting ? waiting : books[stage]!;
}

String _seriesOf(RecommendedBook b) =>
    '${b.catalog.data['series'] ?? ''}'.split(' · ').first.trim();

/// The books of a shelf by author word and by series, so finding what was
/// chosen for hundreds of authors does not compare every pair.
class _ChosenBooks {
  final _byWord = <String, List<Set<String>>>{};
  final _bySeries = <String, List<String>>{};
  _ChosenBooks(Iterable<RecommendedBook> shelf) {
    for (final b in shelf.where((b) => b.isBook)) {
      for (final author in b.catalog.authors) {
        final words = authorWords(author);
        for (final w in words) {
          (_byWord[w] ??= []).add(words);
        }
      }
      final series = normalizedTitle(_seriesOf(b));
      if (series.isNotEmpty) {
        (_bySeries[series] ??= []).add(b.catalog.authors.join(' '));
      }
    }
  }

  /// [sameAuthor] against every author of the shelf's books.
  bool byAuthor(String name) {
    final x = authorWords(name);
    for (final w in x) {
      for (final y in _byWord[w] ?? const <Set<String>>[]) {
        if (x.length <= y.length ? y.containsAll(x) : x.containsAll(y)) {
          return true;
        }
      }
    }
    return false;
  }

  bool inSeries(String title, String author) =>
      (_bySeries[normalizedTitle(title)] ?? const <String>[]).any(
        (a) => author.isEmpty || a.isEmpty || sameAuthor(author, a),
      );

  /// True when nothing on the shelf was chosen for an author or a series yet.
  /// The whole shelf counts, not one category: books picked into another
  /// category still answer the entry.
  bool waiting(RecommendedBook entry) => entry.isBook
      ? false
      : entry.kind == 'author'
      ? !byAuthor(entry.catalog.title)
      : !inSeries(entry.catalog.title, entry.catalog.authors.join(' '));
}

/// See [_ChosenBooks.waiting]; for one entry.
bool isWaiting(RecommendedBook entry, List<RecommendedBook> shelf) =>
    _ChosenBooks(shelf).waiting(entry);

BoardStage stageOf(RecommendedBook book, ProgressLookup? progress) {
  switch (progress?.call(book.catalog.title, book.catalog.authors)) {
    case ReadingProgress.done:
      return BoardStage.done;
    case ReadingProgress.reading:
      return BoardStage.reading;
    case null:
      return book.stage == recommendationQueue
          ? BoardStage.queue
          : BoardStage.picked;
  }
}

/// Lays the shelf out on the board. In a category the columns follow its
/// top: ranked books by place, then the others in the order they were added.
RecommendationBoard buildBoard(
  List<RecommendedBook> shelf, {
  String? category,
  ProgressLookup? progress,
  String query = '',
}) {
  final q = query.trim().toLowerCase();
  final order = {for (var i = 0; i < shelf.length; i++) shelf[i].id: i};
  bool inView(RecommendedBook b) =>
      (category == null ||
          (category == ''
              ? b.categories.isEmpty
              : b.categories.containsKey(category))) &&
      (q.isEmpty ||
          '${b.catalog.title} ${b.catalog.authors.join(' ')} ${b.notes}'
              .toLowerCase()
              .contains(q));
  int byPlace(RecommendedBook a, RecommendedBook b) {
    if (category != null && category.isNotEmpty) {
      final ra = a.categories[category], rb = b.categories[category];
      if (ra != null || rb != null) {
        if (ra == null) return 1;
        if (rb == null) return -1;
        if (ra != rb) return ra.compareTo(rb);
      }
    }
    return order[a.id]!.compareTo(order[b.id]!);
  }

  final authors = <RecommendedBook>[],
      series = <RecommendedBook>[],
      notFound = <RecommendedBook>[];
  final chosen = _ChosenBooks(shelf);
  final books = {
    for (final s in BoardStage.values)
      if (s != BoardStage.waiting) s: <RecommendedBook>[],
  };
  for (final b in shelf.where(inView)) {
    if (b.isBook) {
      books[stageOf(b, progress)]!.add(b);
    } else if (!chosen.waiting(b)) {
      continue;
    } else if (b.notFound) {
      notFound.add(b);
    } else {
      (b.kind == 'author' ? authors : series).add(b);
    }
  }
  for (final list in [authors, series, notFound, ...books.values]) {
    list.sort(byPlace);
  }
  return RecommendationBoard(
    authors: authors,
    series: series,
    notFound: notFound,
    books: books,
  );
}

/// Every entry of [category] in the order the board shows: by place in the
/// top, then the unranked ones in the order they were added.
List<String> topOrder(List<RecommendedBook> shelf, String category) {
  final order = {for (var i = 0; i < shelf.length; i++) shelf[i].id: i};
  final entries =
      shelf.where((b) => b.categories.containsKey(category)).toList()
        ..sort((a, b) {
          final ra = a.categories[category], rb = b.categories[category];
          if (ra != null && rb != null && ra != rb) return ra.compareTo(rb);
          if ((ra == null) != (rb == null)) return ra == null ? 1 : -1;
          return order[a.id]!.compareTo(order[b.id]!);
        });
  return entries.map((b) => b.id).toList();
}

/// The new top of [category] after [movedId] is dropped in its column before
/// [beforeId] (null: after the column's last card). [top] is every entry of
/// the category in its current order; [column] the ids of the column.
List<String> reorderedTop(
  List<String> top,
  List<String> column,
  String movedId, {
  String? beforeId,
}) {
  final ids = [...top]..remove(movedId);
  var at = beforeId == null ? -1 : ids.indexOf(beforeId);
  if (at < 0) {
    final rest = column.where((id) => id != movedId && ids.contains(id));
    at = rest.isEmpty ? ids.length : ids.indexOf(rest.last) + 1;
  }
  return ids..insert(at, movedId);
}

/// The catalog series an entry names («Мифическая серия» finds «МИФические
/// приключения»), or null.
CatalogSeries? matchSeries(String focus, AuthorBibliography works) {
  if (focus.isEmpty) return null;
  CatalogSeries? match;
  var best = 0.0;
  for (final s in works.series) {
    final score = titleMatch(focus, s.name);
    if (score > best && score >= .5) {
      best = score;
      match = s;
    }
  }
  return match;
}

/// Books picked without asking: the first three of the named series, else
/// the first book of each of the author's three largest series, else the
/// first three books outside series. Books already on the shelf are left.
List<CatalogBook> firstBooks(
  RecommendedBook entry,
  AuthorBibliography works, {
  Set<String> onShelf = const {},
  int count = 3,
}) {
  bool fresh(CatalogBook b) => !onShelf.contains('${b.source}:${b.sourceId}');
  if (entry.kind == 'series') {
    final match = matchSeries(entry.catalog.title, works);
    if (match != null) return match.books.where(fresh).take(count).toList();
  }
  final largest = [...works.series]
    ..sort((a, b) => b.books.length.compareTo(a.books.length));
  final picked = [
    for (final s in largest.take(count)) ?s.books.where(fresh).firstOrNull,
  ];
  for (final b in works.standalone.where(fresh)) {
    if (picked.length >= count) break;
    picked.add(b);
  }
  return picked;
}

/// The entry after books were chosen for it: the catalog's spelling, so the
/// books group under it; what the list said stays in `importedAs`.
RecommendedBook chosenEntry(
  RecommendedBook entry,
  CatalogAuthor who,
  Set<String> chosenSeries,
) {
  final newTitle = entry.kind == 'author'
      ? who.name
      : chosenSeries.length == 1
      ? chosenSeries.first
      : entry.catalog.title;
  final data = {
    ...entry.catalog.data,
    'title': newTitle,
    if (entry.kind == 'series') 'series': newTitle,
    if (entry.kind == 'series') 'authors': [who.name],
    'catalogAuthor': who.id,
    if (newTitle != entry.catalog.title &&
        entry.catalog.data['importedAs'] == null)
      'importedAs': entry.catalog.title,
  }..remove('catalogNotFound');
  return entry.withCatalog(entry.catalog.withData(data));
}
