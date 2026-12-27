import '../data/repository.dart';

/// Moves everything kept by a file's content — position, coverage, bookmarks,
/// notes — to the new content of the same book. Call inside a transaction.
Future<void> moveReadingState(
  Repository repository,
  String bookId, {
  required String from,
  required String to,
}) async {
  for (final prefix in [
    'reader',
    'reading-coverage',
    'reader-layout-version',
    'pdf',
    'pdf-view',
    'reading-recovered-position',
  ]) {
    await repository.db.customStatement(
      'UPDATE OR IGNORE metadata SET key=? WHERE key=?',
      ['$prefix:$to', '$prefix:$from'],
    );
  }
  final bookmarks = 'reader-bookmark:$from:';
  await repository.db.customStatement(
    'UPDATE OR IGNORE metadata SET key=?||substr(key,?) WHERE key>=? AND key<?',
    [
      'reader-bookmark:$to:',
      bookmarks.length + 1,
      bookmarks,
      'reader-bookmark:$from;',
    ],
  );
  await repository.db.customStatement(
    "UPDATE metadata SET value=json_set(value,'\$.hash',?) "
    "WHERE key>='reading-note:' AND key<'reading-note;' AND json_valid(value) "
    "AND json_extract(value,'\$.hash')=? AND json_extract(value,'\$.bookId')=?",
    [to, from, bookId],
  );
  // The index describes the former file; the shelf builds a new one.
  await repository.db.customStatement('DELETE FROM metadata WHERE key=?', [
    'reading-index:$from',
  ]);
}
