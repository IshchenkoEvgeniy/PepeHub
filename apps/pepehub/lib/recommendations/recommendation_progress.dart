import 'book_catalog.dart';
import 'recommendation_import.dart';
import 'recommendation_store.dart';

/// What the files and the library say about a recommended book.
enum ReadingProgress { reading, done }

typedef ProgressLookup = ReadingProgress? Function(
  String title,
  List<String> authors,
);

/// Read is a finished card of the library; reading, a book started on the
/// «Книги» or «Аудиокниги» shelf. [items] carry canonical statuses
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

/// A book file on this device.
typedef ShelfFile = ({String bookId, bool audio});
typedef FileLookup = ShelfFile? Function(String title, List<String> authors);

/// Finds the file of a recorded book by its title, and author when both
/// sides know it.
FileLookup fileLookup(
  Iterable<({String title, String authors, ShelfFile file})> items,
) {
  final byTitle = <String, List<({String authors, ShelfFile file})>>{};
  for (final item in items) {
    final key = normalizedTitle(item.title);
    if (key.isEmpty) continue;
    (byTitle[key] ??= []).add((authors: item.authors, file: item.file));
  }
  return (title, authors) {
    final author = authors.join(' ');
    for (final item in byTitle[normalizedTitle(title)] ?? const []) {
      if (author.isEmpty ||
          item.authors.isEmpty ||
          sameAuthor(author, item.authors)) {
        return item.file;
      }
    }
    return null;
  };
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
    if (who.id != aiSource) 'catalogAuthor': who.id,
    if (newTitle != entry.catalog.title &&
        entry.catalog.data['importedAs'] == null)
      'importedAs': entry.catalog.title,
  }..remove('catalogNotFound');
  return entry.withCatalog(entry.catalog.withData(data));
}
