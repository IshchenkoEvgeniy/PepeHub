import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_log.dart';

import 'support/reading_root.dart';

Future<List<File>> _journals(Directory folder) async => [
  await for (final entry in Directory(
    p.join(folder.path, '.pepehub'),
  ).list(recursive: true))
    if (entry is File && entry.path.endsWith('.json')) entry,
];

void main() {
  test(
    'a journal of a large folder holds the text index of read books only',
    () {
      return withReadingFolder((folder) async {
        for (var i = 0; i < 600; i++) {
          await File('${folder.path}/$i.txt').writeAsString('book $i');
        }
        final device = await ReadingDevice.open(folder);
        try {
          await device.scan();
          final index = jsonEncode({
            'title': 'Роман',
            'length': 900000,
            'paragraphStarts': [
              [for (var i = 0; i < 5000; i++) i * 180],
            ],
          });
          final books = await device.assets.list();
          await device.repo.db.transaction(() async {
            for (final book in books) {
              await device.repo.setMeta('reading-index:${book.hash}', index);
            }
          });
          await device.repo.setMeta(
            'reading-book:${books[1].bookId}',
            '{"favorite":true}',
          );
          final session = readingSession('s', books.first);
          await device.repo.setMeta('reading-session:s', jsonEncode(session));
          await ReadingLog(device.repo).export(session);
          final journal = (await _journals(folder)).single;
          expect(await journal.length(), lessThan(200 * 1024));
          final saved =
              (jsonDecode(await journal.readAsString()) as Map)['books']
                  as List;
          final byHash = {for (final book in saved) book['hash']: book as Map};
          expect(byHash[books.first.hash]!['reading-index'], jsonDecode(index));
          // Settings of a book not read that day still reach other devices.
          expect(byHash[books[1].hash]!['prefs'], {'favorite': true});
          // A book nothing is known about takes no space.
          expect(byHash.containsKey(books[2].hash), isFalse);
        } finally {
          await device.close();
        }
      });
    },
  );

  test('a damaged journal is reported and does not stop the history', () {
    return withReadingFolder((folder) async {
      await File('${folder.path}/a.txt').writeAsString('one');
      final device = await ReadingDevice.open(folder);
      try {
        await device.scan();
        final book = await device.book('a.txt');
        final cut = File(
          '${folder.path}/.pepehub/reading/logs/2026-04-01/reading-2026-04-01.json',
        );
        await cut.create(recursive: true);
        await cut.writeAsString('{"format":"pepe');
        final wrong = File('${cut.parent.path}/reading-2026-04-02.json');
        await wrong.writeAsString(
          jsonEncode({
            'format': 'pepehub-reading-log',
            'version': 1,
            'sessions': [5],
          }),
        );
        final root = await device.scan();
        expect(root.warnings.join(), contains('2026-04-01'));
        expect(root.warnings.join(), contains('2026-04-02'));
        final session = readingSession('s', book);
        await device.repo.setMeta('reading-session:s', jsonEncode(session));
        await ReadingLog(device.repo).export(session);
        expect(await cut.readAsString(), '{"format":"pepe');
        expect((await _journals(folder)).length, 3);
      } finally {
        await device.close();
      }
    });
  });

  test('two devices write one day without replacing each other', () {
    return withReadingFolder((folder) async {
      await File('${folder.path}/a.txt').writeAsString('one');
      final phone = await ReadingDevice.open(folder);
      final computer = await ReadingDevice.open(folder);
      try {
        await phone.scan();
        await computer.scan();
        for (final (device, id) in [
          (phone, 'phone'),
          (computer, 'computer'),
          (computer, 'computer'),
        ]) {
          final session = readingSession(id, await device.book('a.txt'));
          await device.repo.setMeta('reading-session:$id', jsonEncode(session));
          await ReadingLog(device.repo).export(session);
        }
        final fresh = await ReadingDevice.open(folder);
        await fresh.scan();
        expect(
          (await ReadingLibrary(fresh.repo).entries('reading-session:')).values
              .map((s) => s['id']),
          unorderedEquals(['phone', 'computer']),
        );
        await fresh.close();
      } finally {
        await phone.close();
        await computer.close();
      }
    });
  });

  test(
    'a deleted or shortened session does not come back from the journals',
    () {
      return withReadingFolder((folder) async {
        await File('${folder.path}/a.txt').writeAsString('one');
        final device = await ReadingDevice.open(folder);
        try {
          await device.scan();
          final book = await device.book('a.txt'),
              library = ReadingLibrary(device.repo);
          for (final id in ['gone', 'edited', 'kept']) {
            final session = readingSession(id, book, minutes: 300);
            await device.repo.setMeta(
              'reading-session:$id',
              jsonEncode(session),
            );
            await ReadingLog(device.repo).export(session);
          }
          await library.deleteSession('gone');
          await library.replaceSession(
            'edited',
            readingSession('edited', book, minutes: 5),
          );
          await ReadingLog(device.repo).export(readingSession('kept', book));
          await device.scan();
          final sessions = await library.entries('reading-session:');
          expect(
            sessions.values.map((s) => s['id']),
            unorderedEquals(['edited', 'kept']),
          );
          expect(
            sessions.values.singleWhere((s) => s['id'] == 'edited')['endedAt'],
            readingSession('edited', book, minutes: 5)['endedAt'],
          );
        } finally {
          await device.close();
        }
      });
    },
  );

  test('journals already read are not read again until books are added', () {
    return withReadingFolder((folder) async {
      await File('${folder.path}/a.txt').writeAsString('one');
      final writer = await ReadingDevice.open(folder);
      final reader = await ReadingDevice.open(folder);
      try {
        await File('${folder.path}/b.txt').writeAsString('two');
        await writer.scan();
        final hidden = await File('${folder.path}/b.txt')
            .rename('${folder.path}/b.off');
        for (final name in ['a.txt', 'b.txt']) {
          final session = readingSession(name, await writer.book(name));
          await writer.repo.setMeta(
            'reading-session:$name',
            jsonEncode(session),
          );
          await ReadingLog(writer.repo).export(session);
        }
        await reader.scan();
        expect(await reader.repo.meta('reading-session:a.txt'), isNotNull);
        // Same size and time: an unchanged journal is not opened.
        final journal = (await _journals(folder)).single;
        final modified = await journal.lastModified(),
            size = await journal.length();
        final text = await journal.readAsString();
        await journal.writeAsString('x' * size);
        await journal.setLastModified(modified);
        expect((await reader.scan()).warnings, isEmpty);
        await journal.writeAsString(text);
        await journal.setLastModified(modified);
        await hidden.rename('${folder.path}/b.txt');
        await reader.scan();
        expect(await reader.repo.meta('reading-session:b.txt'), isNotNull);
      } finally {
        await writer.close();
        await reader.close();
      }
    });
  });
}
