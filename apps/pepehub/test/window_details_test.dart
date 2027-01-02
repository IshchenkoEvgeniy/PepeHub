import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/reading_collections.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_plan.dart';
import 'package:pepehub/reader/reading_roots.dart';
import 'package:pepehub/ui/dialogs.dart';

void main() {
  late AppDatabase db;
  late Repository repo;
  late Directory dir;
  late AssetStore assets;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repository(db);
    dir = await Directory.systemTemp.createTemp('pepehub_details_');
    assets = AssetStore(repo, Directory(p.join(dir.path, 'managed')));
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  Future<(Directory, File)> folderWithCopy() async {
    final books = await Directory(p.join(dir.path, 'books')).create();
    await File(p.join(books.path, 'a.txt')).writeAsString('Текст книги.');
    await ReadingRoots(assets).connectFromScan(books.path);
    final downloads = await Directory(p.join(dir.path, 'Downloads')).create();
    final copy = await File(p.join(downloads.path, 'a (1).txt'))
        .writeAsString('Текст книги.');
    return (books, copy);
  }

  test('a copy from Downloads leaves the folder file in use', () async {
    final (books, copy) = await folderWithCopy();
    final opened = await assets.addBook(XFile(copy.path));
    expect(p.equals(opened.path, p.join(books.path, 'a.txt')), isTrue);
    expect(opened.filename, 'a.txt');
    expect(await repo.records('book'), hasLength(1));
  });

  test('without the folder file the opened copy is used', () async {
    final (books, copy) = await folderWithCopy();
    await File(p.join(books.path, 'a.txt')).delete();
    final opened = await assets.addBook(XFile(copy.path));
    expect(p.equals(opened.path, copy.path), isTrue);
  });

  test('an EPUB cut short is reported and not added', () async {
    final books = await Directory(p.join(dir.path, 'books')).create();
    await File(p.join(books.path, 'good.txt')).writeAsString('Текст.');
    final bad = await File(p.join(books.path, 'bad.epub'))
        .writeAsBytes([0x50, 0x4B, 3, 4, ...List.filled(90000, 7)]);
    final roots = ReadingRoots(assets);
    await roots.connectFromScan(books.path);
    expect(await repo.records('book'), hasLength(1));
    // The next check goes by what was remembered about the file.
    await roots.connectFromScan(books.path);
    expect(await repo.records('book'), hasLength(1));
    final root = (await ReadingLibrary(repo).entries('reading-library-root:'))
        .values
        .single;
    expect(jsonEncode(root['warnings']), contains('повреждён'));
    expect(await bad.exists(), isTrue);
  });

  test(
    'time written down by hand counts for today and keeps its date',
    () async {
      await repo.put('book', 'b', {'title': 'B', 'format': 'epub'});
      final book = (await repo.record('b'))!;
      final now = DateTime.now();
      await repo.addSession(
        book,
        30,
        start: DateTime(now.year, now.month, now.day - 3, 12),
      );
      Future<int> today() async {
        final data = await ReadingPlans(repo).load('b');
        return forecastReading(
          plan: const ReadingPlan(),
          bookId: 'b',
          hash: 'some-file',
          length: 0,
          coverage: const [],
          sessions: data.sessions,
          now: DateTime.now(),
        ).todayMs;
      }

      expect(await today(), 0);
      final midnight = DateTime(now.year, now.month, now.day);
      final minutes = now.difference(midnight).inMinutes;
      if (minutes > 1) {
        await repo.addSession(book, 1);
        expect(await today(), 60000);
      }
      expect(
        () => repo.addSession(book, 30, start: now),
        throwsA(isA<ArgumentError>()),
      );
    },
  );

  testWidgets('a session starts «только что» until a date is chosen', (
    tester,
  ) async {
    ({int minutes, DateTime? start})? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showDialog(
              context: context,
              builder: (_) => const SessionDialog(),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Только что'), findsOneWidget);
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(result, (minutes: 20, start: null));
  });

  testWidgets('several books go to a new collection and keep their own', (
    tester,
  ) async {
    final library = ReadingLibrary(repo);
    await tester.runAsync(() async {
      await library.update('reading-collection:old', {'name': 'Старая'});
      await library.update('reading-book:a', {
        'collections': ['old'],
      });
    });
    String? name;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                name = await addBooksToCollection(context, repo, ['a', 'b']),
            child: const Text('open'),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.tap(find.text('open'));
    await settle();
    expect(find.text('Старая'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Новая');
    await tester.tap(find.text('Создать'));
    await settle();
    expect(name, 'Новая');
    await tester.runAsync(() async {
      final a = (await library.value('reading-book:a'))['collections'] as List;
      final b = (await library.value('reading-book:b'))['collections'] as List;
      expect(a, hasLength(2));
      expect(a, contains('old'));
      expect(b, [a.last]);
    });
  });
}
