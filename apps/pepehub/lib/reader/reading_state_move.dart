import '../data/repository.dart';

/// Marks a place that came from a journal and was not read on here:
/// its value is the time of that place.
const restoredPositionKey = 'reading-restored-position';

/// Set when notes and progress of a file were deleted for good: older journals
/// do not bring them back.
const erasedStateKey = 'reading-erased-state';

/// Deletes notes, bookmarks and progress of a book. Statistics stay.
Future<void> eraseReadingState(
  Repository repository,
  String bookId,
  Iterable<String> hashes,
) async {
  final db = repository.db;
  final now = DateTime.now().toUtc().toIso8601String();
  await db.customStatement(
    "DELETE FROM metadata WHERE key>='reading-note:' AND key<'reading-note;' "
    "AND json_valid(value) AND json_extract(value,'\$.bookId')=?",
    [bookId],
  );
  await db.customStatement('DELETE FROM metadata WHERE key=?', [
    'reading-dates:$bookId',
  ]);
  for (final hash in hashes) {
    await db.customStatement('DELETE FROM metadata WHERE key>=? AND key<?', [
      'reader-bookmark:$hash:',
      'reader-bookmark:$hash;',
    ]);
    for (final prefix in [
      'reader',
      'reading-coverage',
      'reader-layout-version',
      'pdf',
      'pdf-view',
      'reading-recovered-position',
      restoredPositionKey,
    ]) {
      await db.customStatement('DELETE FROM metadata WHERE key=?', [
        '$prefix:$hash',
      ]);
    }
    await repository.setMeta('$erasedStateKey:$hash', now);
  }
}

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
    restoredPositionKey,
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
  // The time already read counts for the plan and goes on in the journals.
  await repository.db.customStatement(
    "UPDATE metadata SET value=json_set(value,'\$.hash',?) "
    "WHERE key>='reading-session:' AND key<'reading-session;' AND json_valid(value) "
    "AND json_extract(value,'\$.hash')=? AND json_extract(value,'\$.bookId')=?",
    [to, from, bookId],
  );
  // The index describes the former file; the shelf builds a new one.
  await repository.db.customStatement('DELETE FROM metadata WHERE key=?', [
    'reading-index:$from',
  ]);
}
