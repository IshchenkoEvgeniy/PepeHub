import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/epub.dart';
import 'package:pepehub/reader/reader_layout.dart';
import 'package:pepehub/reader/reader_page.dart';
import 'package:pepehub/reader/reading_library.dart';

import 'reader_improvements_test.dart' show settle;

void main() {
  for (final back in [true, false]) {
    testWidgets(
      'closing after opening a note ${back ? 'returns to' : 'can replace'} the place',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final repo = Repository(db);
        final text = List.filled(400, 'Тихое море и далёкий берег.').join(' ');
        final document = ReaderDocument(
          EpubBook('Книга', const [], [
            for (var i = 0; i < 6; i++) EpubChapter('$i', 'Глава $i', [text]),
          ]),
        );
        await repo.setMeta(
          'reader:h',
          jsonEncode({'layoutVersion': 2, 'chapter': 4, 'textOffset': 3000}),
        );
        final note = ReadingNote(
          id: 'n',
          bookId: 'book',
          hash: 'h',
          bookTitle: 'Книга',
          chapterTitle: 'Глава 1',
          quote: 'Тихое',
          comment: '',
          color: 'yellow',
          updated: '2027-01-01T00:00:00.000Z',
          chapter: 1,
          start: 0,
          end: 5,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ReaderPage(
                      repository: repo,
                      asset: LocalAsset(
                        id: 'asset',
                        bookId: 'book',
                        filename: 'Book.txt',
                        path: 'unused',
                        hash: 'h',
                        bytes: 0,
                      ),
                      suppliedDocument: document,
                      initialNote: note,
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await settle(tester);
        await tester.binding.handlePopRoute();
        await settle(tester);
        await tester.tap(
          find.byKey(
            ValueKey(back ? 'reading-place-return' : 'reading-place-keep'),
          ),
        );
        await settle(tester);
        expect(find.byType(ReaderPage), findsNothing);
        final saved = jsonDecode((await repo.meta('reader:h'))!) as Map;
        expect(saved['chapter'], back ? 4 : 1);
        if (back) expect(saved['textOffset'], 3000);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await db.close();
      },
    );
  }
}
