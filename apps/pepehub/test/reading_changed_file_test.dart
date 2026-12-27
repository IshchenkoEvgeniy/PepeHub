import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_log.dart';

import 'support/reading_root.dart';

void main() {
  Future<void> fill(ReadingDevice device, String hash, String bookId) async {
    final repo = device.repo;
    await repo.setMeta('reader:$hash', '{"chapter":0,"textOffset":7}');
    await repo.setMeta('reading-coverage:$hash', '{"ranges":[[0,7]]}');
    await repo.setMeta('reader-layout-version:$hash', '8');
    await repo.setMeta('reader-bookmark:$hash:b1', '{"id":"b1"}');
    await repo.setMeta(
      'reading-note:n1',
      jsonEncode({'id': 'n1', 'bookId': bookId, 'hash': hash, 'quote': 'one'}),
    );
    await repo.setMeta('reading-book:$bookId', '{"favorite":true}');
  }

  test('a file edited in place stays the same book', () {
    return withReadingFolder((folder) async {
      final text = [for (var i = 1; i < 30; i++) 'word ' * (i * i % 23 + 1)]
          .join('\n\n');
      final file = await File('${folder.path}/a.txt').writeAsString(text);
      final device = await ReadingDevice.open(folder);
      try {
        await device.scan();
        final before = await device.book('a.txt');
        await ReadingLibrary(device.repo).index(device.assets, before);
        await fill(device, before.hash, before.bookId);
        final session = readingSession('s', before);
        await device.repo.setMeta('reading-session:s', jsonEncode(session));
        await file.writeAsString('$text\n\nA corrected ending.');
        final root = await device.scan();
        final after = await device.book('a.txt');
        expect(after.bookId, before.bookId);
        expect(after.hash, isNot(before.hash));
        expect(root.report!['added'], 0);
        expect(root.report!['missing'], 0);
        final repo = device.repo;
        expect(await repo.meta('reader:${after.hash}'), contains('7'));
        expect(
          await repo.meta('reading-coverage:${after.hash}'),
          contains('7'),
        );
        expect(await repo.meta('reader-layout-version:${after.hash}'), '8');
        expect(await repo.meta('reader-bookmark:${after.hash}:b1'), isNotNull);
        expect(await repo.meta('reader-bookmark:${before.hash}:b1'), isNull);
        expect(
          jsonDecode((await repo.meta('reading-note:n1'))!)['hash'],
          after.hash,
        );
        // The journal names the current file, so another device finds the book.
        await ReadingLog(repo).export(session);
        final fresh = await ReadingDevice.open(folder);
        await fresh.scan();
        expect(await fresh.repo.meta('reading-session:s'), isNotNull);
        await fresh.close();
      } finally {
        await device.close();
      }
    });
  });

  test('a new file in place of a moved one is a new book', () {
    return withReadingFolder((folder) async {
      final file = await File('${folder.path}/a.txt').writeAsString('one');
      final device = await ReadingDevice.open(folder);
      try {
        await device.scan();
        final before = await device.book('a.txt');
        await fill(device, before.hash, before.bookId);
        await file.rename('${folder.path}/moved.txt');
        await File('${folder.path}/a.txt').writeAsString('another');
        await device.scan();
        expect((await device.book('moved.txt')).bookId, before.bookId);
        expect((await device.book('a.txt')).bookId, isNot(before.bookId));
        expect(await device.repo.meta('reader:${before.hash}'), isNotNull);
      } finally {
        await device.close();
      }
    });
  });
}
