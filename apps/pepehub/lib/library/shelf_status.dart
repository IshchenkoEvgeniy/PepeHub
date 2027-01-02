import '../data/repository.dart';
import '../reader/reading_library.dart';

/// Status of a text book on the shelf and in its card: a mark set by hand,
/// then a decision stored with the book, then what the progress says.
String textShelfStatus({
  required String? manual,
  required String stored,
  required double fraction,
}) {
  if (manual != null) return manual;
  if (['finished', 'paused', 'abandoned'].contains(stored)) return stored;
  return fraction >= 1
      ? 'finished'
      : fraction > 0
      ? 'active'
      : stored;
}

/// Status offered when a shelf book is added to the library, which has no
/// «reading now»: a book that is not read to the end must not be finished.
String libraryStatusForShelf(String status) => switch (status) {
  'active' || 'paused' => 'paused',
  'abandoned' => 'abandoned',
  _ => 'finished',
};

/// Remembers the marks of [books]; the returned call puts them back, leaving
/// everything else changed meanwhile as it is.
Future<Future<void> Function()> shelfStatusSnapshot(
  Repository repository,
  Iterable<LibraryRecord> books,
) async {
  final library = ReadingLibrary(repository);
  const marks = ['status', 'finishedAt'];
  final before = [
    for (final book in books)
      (
        id: book.id,
        payload: {...?(await repository.record(book.id))?.payload},
        audio: await repository.meta('audio-status-override:${book.id}'),
        overrides: {
          ...?(await library.value('reading-book:${book.id}'))['overrides']
              as Map?,
        },
      ),
  ];
  Map<String, dynamic> restored(Map now, Map old) => {
    for (final e in now.entries)
      if (!marks.contains(e.key)) '${e.key}': e.value,
    for (final key in marks)
      if (old.containsKey(key)) key: old[key],
  };
  return () => repository.db.transaction(() async {
    for (final old in before) {
      final book = await repository.record(old.id);
      if (book?.payload == null || book!.deleted) continue;
      await repository.put(
        'book',
        old.id,
        restored(book.payload!, old.payload),
      );
      if (book.payload!['format'] == 'audio') {
        final key = 'audio-status-override:${old.id}';
        if (old.audio == null) {
          await repository.db.customStatement(
            'DELETE FROM metadata WHERE key=?',
            [key],
          );
        } else {
          await repository.setMeta(key, old.audio!);
        }
        continue;
      }
      final now = await library.value('reading-book:${old.id}');
      await library.update('reading-book:${old.id}', {
        'overrides': restored(now['overrides'] as Map? ?? {}, old.overrides),
      });
    }
  });
}

/// Marks a file shelf book by hand, the same way from its menu and for a
/// selection: «finished» gets a date, any other status drops it.
Future<void> setShelfStatus(
  Repository repository,
  LibraryRecord book,
  String status,
) => repository.db.transaction(() async {
  final now = DateTime.now().toUtc().toIso8601String();
  final library = ReadingLibrary(repository);
  final audio = book.payload!['format'] == 'audio';
  final prefs = audio
      ? const <String, dynamic>{}
      : await library.value('reading-book:${book.id}');
  final overrides = {...?prefs['overrides'] as Map?};
  // A book already read to its end keeps the day it was finished. An override
  // without a date says that reading was started again since.
  final known = audio || overrides.containsKey('finishedAt')
      ? overrides['finishedAt']
      : (await library.value('reading-dates:${book.id}'))['finishedAt'];
  await repository.put('book', book.id, {
    ...book.payload!,
    'status': status,
    'finishedAt': status == 'finished'
        ? book.payload!['finishedAt'] ?? known ?? now
        : null,
  });
  if (audio) {
    await repository.setMeta('audio-status-override:${book.id}', status);
    return;
  }
  await library.update('reading-book:${book.id}', {
    'overrides': {
      ...overrides,
      'status': status,
      'finishedAt': status == 'finished' ? known ?? now : null,
    },
  });
});
