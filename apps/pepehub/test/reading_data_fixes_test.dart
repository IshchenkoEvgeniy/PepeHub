import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show Response;
import 'package:http/testing.dart';
import 'package:pepehub/audio/audio_folder.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/book_trash.dart';
import 'package:pepehub/library/library_service.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_log.dart';
import 'package:pepehub/reader/same_book.dart';
import 'package:pepehub/ui/hidden_deleted_page.dart';

import 'support/reading_root.dart';
import 'video_player_tools_widget_test.dart' show ready;

/// A text whose paragraphs differ in length, as in a real book.
String novel(int seed, {int paragraphs = 40}) => [
  for (var i = 0; i < paragraphs; i++)
    'Абзац $i. ${'слово ' * (3 + (i * i * seed + i * 7 + seed) % 41)}',
].join('\n\n');

void main() {
  Future<void> devices(
    int count,
    Future<void> Function(Directory folder, List<ReadingDevice> devices) body,
  ) => withReadingFolder((folder) async {
    final all = [
      for (var i = 0; i < count; i++) await ReadingDevice.open(folder),
    ];
    try {
      await body(folder, all);
    } finally {
      for (final device in all) {
        await device.close();
      }
    }
  });

  /// Reads [book] on a device: a position, a session and the day's journal.
  Future<Map<String, dynamic>> read(
    ReadingDevice device,
    String filename,
    String id,
    DateTime at, {
    int chapter = 0,
  }) async {
    final book = await device.book(filename);
    await device.repo.setMeta(
      'reader:${book.hash}',
      jsonEncode({
        'chapter': chapter,
        'textOffset': 1,
        'updatedAt': at.toUtc().toIso8601String(),
      }),
    );
    final session = readingSession(id, book, start: at);
    await device.repo.setMeta('reading-session:$id', jsonEncode(session));
    await ReadingLog(device.repo).export(session);
    return session;
  }

  Future<int?> chapterOn(ReadingDevice device, String filename) async {
    final book = await device.book(filename);
    return (await ReadingLibrary(device.repo)
            .value('reader:${book.hash}'))['chapter']
        as int?;
  }

  test('another book under the same name starts from the beginning', () {
    return devices(1, (folder, all) async {
      final device = all.single;
      final file = File('${folder.path}/book.txt');
      await file.writeAsString(novel(3));
      await device.scan();
      final old = await device.book('book.txt');
      await ReadingLibrary(device.repo).index(device.assets, old);
      await device.repo.setMeta('reader:${old.hash}', '{"chapter":3}');

      await file.writeAsString(novel(11));
      final root = await device.scan();
      final fresh = (await device.assets.list()).singleWhere(
        (a) => a.hash != old.hash,
      );
      expect(fresh.bookId, isNot(old.bookId));
      expect(await device.repo.meta('reader:${fresh.hash}'), isNull);
      expect(await device.repo.meta('reader:${old.hash}'), isNotNull);
      expect(root.report!['added'], 1);
    });
  });

  test('a corrected book keeps its history here and on a new device', () {
    return devices(2, (folder, all) async {
      final [device, other] = all;
      final file = File('${folder.path}/book.txt');
      await file.writeAsString(novel(3));
      await device.scan();
      final old = await device.book('book.txt');
      await ReadingLibrary(device.repo).index(device.assets, old);
      await read(device, 'book.txt', 's', DateTime(2026, 11, 20, 10));

      await file.writeAsString('${novel(3)}\n\nИсправленная последняя строка.');
      await device.scan();
      final fresh = await device.book('book.txt');
      expect(fresh.bookId, old.bookId);
      expect(
        (await ReadingLibrary(device.repo).value('reading-session:s'))['hash'],
        fresh.hash,
      );
      await other.scan();
      expect(await other.repo.meta('reading-session:s'), isNotNull);
    });
  });

  test('a PDF is the same book only with the same first page', () {
    const pdf = {'title': 'a', 'pdfPages': 12};
    expect(sameBookIndex(pdf, pdf, sameCover: true), isTrue);
    expect(sameBookIndex(pdf, pdf, sameCover: false), isFalse);
    expect(
      sameBookIndex(pdf, {...pdf, 'pdfPages': 13}, sameCover: true),
      isFalse,
    );
  });

  test('a correction from another device does not undo a deletion', () {
    return devices(2, (folder, all) async {
      final [device, other] = all;
      await File('${folder.path}/a.txt').writeAsString('Книга А.');
      await device.scan();
      final session = await read(
        device,
        'a.txt',
        's',
        DateTime(2026, 11, 20, 10),
      );
      await ReadingLibrary(device.repo).replaceSession('s', session);
      await ReadingLog(device.repo).export(session);
      await other.repo.setMeta(
        '${ReadingLibrary.changedSessionPrefix}s',
        'deleted${ReadingLibrary.remoteChange}',
      );
      await other.scan();
      expect(await other.repo.meta('reading-session:s'), isNull);
    });
  });

  test('a half-written file leaves the book as it was', () {
    return devices(1, (folder, all) async {
      final device = all.single;
      final file = File('${folder.path}/book.fb2');
      await file.writeAsString(
        '<FictionBook><body><section>'
        '${novel(3).split('\n\n').map((p) => '<p>$p</p>').join()}'
        '</section></body></FictionBook>',
      );
      await device.scan();
      final old = await device.book('book.fb2');
      await ReadingLibrary(device.repo).index(device.assets, old);
      await device.repo.setMeta('reader:${old.hash}', '{"chapter":0}');
      await file.writeAsString('<FictionBook><body><section><p>Абз');
      final root = await device.scan();
      expect(root.warnings, hasLength(1));
      expect(root.report!['missing'], 0);
      expect((await device.assets.list()).single.hash, old.hash);
    });
  });

  for (final swapped in [false, true]) {
    test('a new device opens the latest place (${swapped ? 'b' : 'a'})', () {
      return devices(3, (folder, all) async {
        final [one, two, fresh] = all;
        await File('${folder.path}/a.txt').writeAsString('Книга А.');
        await File('${folder.path}/b.txt').writeAsString('Книга Б.');
        await one.scan();
        await two.scan();
        final (old, recent) = swapped ? (one, two) : (two, one);
        await read(old, 'a.txt', 's1', DateTime(2026, 3, 1, 10), chapter: 1);
        await read(old, 'b.txt', 's2', DateTime(2026, 12, 20, 9));
        await read(
          recent,
          'a.txt',
          's3',
          DateTime(2026, 12, 20, 12),
          chapter: 8,
        );
        await fresh.scan();
        expect(await chapterOn(fresh, 'a.txt'), 8);

        // Not opened here yet: a later place from the folder still arrives.
        await read(
          recent,
          'a.txt',
          's4',
          DateTime(2026, 12, 21, 12),
          chapter: 9,
        );
        await fresh.scan();
        expect(await chapterOn(fresh, 'a.txt'), 9);

        // Once read here, the place is this device's own.
        final book = await fresh.book('a.txt');
        await fresh.repo.setMeta(
          'reader:${book.hash}',
          '{"chapter":2,"updatedAt":"2026-12-21T20:00:00.000Z"}',
        );
        await read(
          recent,
          'a.txt',
          's5',
          DateTime(2026, 12, 22, 12),
          chapter: 10,
        );
        await fresh.scan();
        expect(await chapterOn(fresh, 'a.txt'), 2);
      });
    });
  }

  test('a deleted session does not come back from a shared journal', () {
    return devices(3, (folder, all) async {
      final [device, holder, fresh] = all;
      await File('${folder.path}/a.txt').writeAsString('Книга А.');
      await device.scan();
      final session = await read(
        device,
        'a.txt',
        'wrong',
        DateTime(2026, 11, 20, 10),
      );
      // The previous version kept one file for all devices.
      final day = Directory('${folder.path}/.pepehub/reading/logs/2026-11-20');
      final own = (await day.list().toList()).whereType<File>().single;
      await own.rename('${day.path}/reading-2026-11-20.json');
      await holder.scan();
      expect(await holder.repo.meta('reading-session:wrong'), isNotNull);

      await ReadingLibrary(device.repo).deleteSession('wrong');
      await ReadingLog(device.repo).export(session);
      await fresh.scan();
      expect(await fresh.repo.meta('reading-session:wrong'), isNull);
      await holder.scan();
      expect(await holder.repo.meta('reading-session:wrong'), isNull);
    });
  });

  test('a corrected session replaces the old one on other devices', () {
    return devices(2, (folder, all) async {
      final [device, other] = all;
      await File('${folder.path}/a.txt').writeAsString('Книга А.');
      await device.scan();
      final session = await read(
        device,
        'a.txt',
        's',
        DateTime(2026, 11, 20, 10),
      );
      await other.scan();
      for (final minutes in [5, 3]) {
        final edited = {
          ...session,
          'endedAt': DateTime(
            2026,
            11,
            20,
            10,
            minutes,
          ).toUtc().toIso8601String(),
        };
        await ReadingLibrary(device.repo).replaceSession('s', edited);
        await ReadingLog(device.repo).export(edited);
        await other.scan();
        expect(
          (await ReadingLibrary(other.repo)
              .value('reading-session:s'))['endedAt'],
          edited['endedAt'],
        );
      }
    });
  });

  test('a place from an older journal keeps its text layout', () {
    return devices(2, (folder, all) async {
      final [device, other] = all;
      await File('${folder.path}/a.txt').writeAsString('Книга А.');
      await device.scan();
      final book = await device.book('a.txt');
      await device.repo.setMeta(
        'reading-index:${book.hash}',
        jsonEncode({'title': 'А', 'layoutVersion': 8, 'length': 8}),
      );
      await read(device, 'a.txt', 's', DateTime(2026, 11, 20, 10));
      await other.scan();
      expect(await other.repo.meta('reader-layout-version:${book.hash}'), '8');
    });
  });

  group('deleting for good', () {
    Future<LocalAsset> prepare(Directory folder, ReadingDevice device) async {
      await File('${folder.path}/a.txt').writeAsString('Книга А.');
      await device.scan();
      final book = await device.book('a.txt');
      await read(device, 'a.txt', 's', DateTime(2026, 11, 20, 10), chapter: 3);
      await device.repo.setMeta(
        'reading-note:n',
        jsonEncode({'id': 'n', 'bookId': book.bookId, 'hash': book.hash}),
      );
      await device.repo.setMeta('reader-bookmark:${book.hash}:b', '{}');
      await device.repo.setMeta('reading-coverage:${book.hash}', '{}');
      await BookTrash(device.repo).move([book.bookId]);
      return book;
    }

    test('keeps notes and progress unless asked', () {
      return devices(1, (folder, all) async {
        final repo = all.single.repo;
        final book = await prepare(folder, all.single);
        await BookTrash(repo).purge([book.bookId]);
        expect(await repo.meta('reading-note:n'), isNotNull);
        expect(await repo.meta('reader:${book.hash}'), isNotNull);
        expect(await repo.meta('reader-bookmark:${book.hash}:b'), isNotNull);
      });
    });

    test('with notes and progress leaves only the statistics', () {
      return devices(1, (folder, all) async {
        final device = all.single, repo = device.repo;
        final book = await prepare(folder, device);
        await BookTrash(repo).purge([book.bookId], withNotes: true);
        for (final key in [
          'reading-note:n',
          'reader:${book.hash}',
          'reader-bookmark:${book.hash}:b',
          'reading-coverage:${book.hash}',
        ]) {
          expect(await repo.meta(key), isNull, reason: key);
        }
        expect(await repo.meta('reading-session:s'), isNotNull);

        // Added again, it starts anew: the folder's journal is older.
        await device.roots.connect(
          await scanAudioFolder(folder.path, books: true),
          skipUnreadable: true,
          restoreRemoved: true,
        );
        expect(await device.assets.list(), hasLength(1));
        expect(await repo.meta('reader:${book.hash}'), isNull);
        expect(await repo.meta('reading-note:n'), isNull);
      });
    });
  });

  testWidgets('the dialog offers to delete notes and progress', (tester) async {
    late Directory temp;
    final db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    late LibraryService library;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('reading-purge-');
      library = LibraryService(
        repo,
        MockClient((_) async => Response('', 404)),
        assets: AssetStore(repo, temp),
      );
      for (final title in ['Первая', 'Вторая']) {
        await repo.addBook(title, '', 'txt');
      }
      for (final book in await repo.records('book')) {
        await repo.setMeta(
          'reading-note:${book.title}',
          jsonEncode({'id': book.title, 'bookId': book.id, 'hash': 'h'}),
        );
        await BookTrash(repo).move([book.id]);
      }
    });
    await tester.pumpWidget(
      MaterialApp(home: HiddenDeletedPage(library: library, initialTab: 3)),
    );
    final dynamic state = tester.state(find.byType(HiddenDeletedPage));
    await ready(tester, () => !(state.loading as bool));
    for (final (title, erase) in [('Первая', false), ('Вторая', true)]) {
      await tester.enterText(find.byType(TextField), title);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Удалить навсегда'));
      await tester.pumpAndSettle();
      final choice = find.byKey(const ValueKey('purge-with-notes'));
      expect(tester.widget<CheckboxListTile>(choice).value, isFalse);
      if (erase) await tester.tap(choice);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('purge-confirm')));
      await ready(
        tester,
        () =>
            !(state.busy as bool) &&
            (state.trashBooks as List).every((b) => b.title != title),
      );
      expect(
        await tester.runAsync(() => repo.meta('reading-note:$title')),
        erase ? isNull : isNotNull,
      );
    }
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await db.close();
      await temp.delete(recursive: true);
    });
  });
}
