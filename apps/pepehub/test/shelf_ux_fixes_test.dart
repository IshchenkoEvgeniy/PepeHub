import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/book_trash.dart';
import 'package:pepehub/library/personal_library.dart';
import 'package:pepehub/library/shelf_status.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/ui/leave_guard.dart';
import 'package:pepehub/ui/library_metadata_editor.dart';

void main() {
  group('data', () {
    late AppDatabase db;
    late Repository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repository(db);
    });
    tearDown(() => db.close());

    test('a listener told from inside a transaction reads after it', () async {
      Future<Object?>? read;
      repo.externalChanges.addListener(() {
        read = Future(() => repo.meta('x'))
            .then<Object?>((v) => v, onError: (Object e) => e);
      });
      await db.transaction(() async {
        await repo.setMeta('x', 'saved');
        repo.notifyExternalChange();
      });
      expect(await read, 'saved');
    });

    test('a batch status can be taken back', () async {
      await repo.addBook('Новая', '', 'txt');
      await repo.addBook('Дочитанная', '', 'txt');
      await repo.addBook('Аудио', '', 'audio');
      Future<Map<String, LibraryRecord>> books() async => {
        for (final b in await repo.records('book')) b.title: b,
      };
      await setShelfStatus(repo, (await books())['Дочитанная']!, 'finished');
      final before = await books();
      final key = 'reading-book:${before['Дочитанная']!.id}';
      final marks = (await ReadingLibrary(repo).value(key))['overrides'];
      final undo = await shelfStatusSnapshot(repo, before.values);
      for (final book in before.values) {
        await setShelfStatus(repo, book, 'paused');
      }
      // Changed in between: not touched by the undo.
      await ReadingLibrary(repo).update(key, {'favorite': true});
      await undo();
      final after = await books();
      for (final title in before.keys) {
        expect(after[title]!.payload, before[title]!.payload);
      }
      final saved = await ReadingLibrary(repo).value(key);
      expect(saved['overrides'], marks);
      expect(saved['favorite'], true);
      expect(
        await repo.meta('audio-status-override:${before['Аудио']!.id}'),
        isNull,
      );
    });

    test('the trash names a book as the shelf does', () async {
      await repo.addBook('b01', '', 'txt');
      final id = (await repo.records('book')).single.id;
      await db.customStatement(
        'INSERT INTO local_assets(id,sha256,path,filename,bytes,book_id) '
        "VALUES('f','h','x','b01.txt',1,?)",
        [id],
      );
      await repo.setMeta('reading-index:h', jsonEncode({'title': 'Маяк'}));
      await BookTrash(repo).move([id]);
      expect((await BookTrash(repo).list()).single.title, 'Маяк');
    });
  });

  testWidgets('leaving a form asks only when something was typed', (
    tester,
  ) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => LeaveGuard(
                  changed: () => text.text.isNotEmpty,
                  child: Scaffold(body: TextField(controller: text)),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await back();
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'текст');
    await back();
    await tester.tap(find.text('Продолжить правку'));
    await tester.pumpAndSettle();
    expect(find.text('текст'), findsOneWidget);
    await back();
    await tester.tap(find.text('Не сохранять'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('the library editor shows a plain date and keeps its time', (
    tester,
  ) async {
    const start = '2026-12-21T08:22:00.000Z';
    Map<String, dynamic>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryMetadataEditor(
          item: personalLibraryItem('a', 'book', {
            'title': 'Книга',
            'status': 'paused',
            'startDate': start,
          }),
          onSave: (values) async => saved = values,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(start, skipOffstage: false), findsNothing);
    expect(find.text('2026-12-21', skipOffstage: false), findsOneWidget);
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(saved!['startDate'], start);
  });
}
