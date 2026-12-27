import '../data/repository.dart';
import '../reader/reading_library.dart';

/// Marks a file shelf book by hand, the same way from its menu and for a
/// selection: «finished» gets a date, any other status drops it.
Future<void> setShelfStatus(
  Repository repository,
  LibraryRecord book,
  String status,
) => repository.db.transaction(() async {
  final now = DateTime.now().toUtc().toIso8601String();
  await repository.put('book', book.id, {
    ...book.payload!,
    'status': status,
    'finishedAt': status == 'finished'
        ? book.payload!['finishedAt'] ?? now
        : null,
  });
  if (book.payload!['format'] == 'audio') {
    await repository.setMeta('audio-status-override:${book.id}', status);
    return;
  }
  final library = ReadingLibrary(repository);
  final prefs = await library.value('reading-book:${book.id}');
  final overrides = {...?prefs['overrides'] as Map?};
  await library.update('reading-book:${book.id}', {
    'overrides': {
      ...overrides,
      'status': status,
      'finishedAt': status == 'finished'
          ? overrides['finishedAt'] ?? now
          : null,
    },
  });
});
