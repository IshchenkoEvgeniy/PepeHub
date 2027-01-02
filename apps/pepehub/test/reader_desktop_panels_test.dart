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

import 'reader_improvements_test.dart' show settle;

void main() {
  testWidgets('the contents panel stands clear of the header and footer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    final text = List.filled(200, 'Тихое море и далёкий берег.').join(' ');
    await repo.setMeta(
      'reader:h',
      jsonEncode({'layoutVersion': 2, 'chapter': 20, 'textOffset': 0}),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderPage(
          repository: repo,
          asset: LocalAsset(
            id: 'asset',
            bookId: 'book',
            filename: 'Book.txt',
            path: 'unused',
            hash: 'h',
            bytes: 0,
          ),
          suppliedDocument: ReaderDocument(
            EpubBook('Книга', const [], [
              for (var i = 0; i < 40; i++)
                EpubChapter('$i', 'Раздел ${i + 1}', [text]),
            ]),
          ),
        ),
      ),
    );
    await settle(tester);
    final footer = find.byKey(const ValueKey('reader-footer'));
    if (footer.evaluate().isEmpty) {
      await tester.tapAt(const Offset(780, 400));
      await settle(tester);
    }
    expect(footer, findsOneWidget);
    if (find.text('ОГЛАВЛЕНИЕ').hitTestable().evaluate().isEmpty) {
      await tester.tap(find.byTooltip('Оглавление'));
      await settle(tester);
    }
    final header = tester.getRect(find.byTooltip('Закрыть книгу'));
    expect(
      tester.getRect(find.text('ОГЛАВЛЕНИЕ')).top,
      greaterThanOrEqualTo(header.bottom),
    );
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    await tester.drag(find.text('Раздел 3'), const Offset(0, -4000));
    await settle(tester);
    expect(
      tester.getRect(find.text('Раздел 40')).bottom,
      lessThanOrEqualTo(tester.getRect(footer).top),
    );

    // Nothing to show: the menu says so instead of opening an empty window.
    await tester.tap(find.byTooltip('Другие действия'));
    await settle(tester);
    expect(find.text('В главе нет сносок и иллюстраций'), findsOneWidget);
    await tester.tapAt(const Offset(5, 795));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await db.close();
  });
}
