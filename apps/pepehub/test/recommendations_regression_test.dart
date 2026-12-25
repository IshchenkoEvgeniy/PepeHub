import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/ui/recommendations_page.dart';

const openLibraryBook = CatalogBook(
  source: 'openlibrary',
  sourceId: '/works/OL1W',
  sourceUrl: 'https://openlibrary.org/works/OL1W',
  data: {
    'title': 'Book',
    'authors': ['Author'],
  },
);

void main() {
  test(
    'metadata retry updates fetch time without changing personal corrections',
    () {
      final stored = openLibraryBook.withData({
        'title': 'My correction',
        'fetchedAt': 'old',
        'fetchWarnings': ['old failure'],
      });
      final fresh = stored.fillMissing(
        openLibraryBook.withData({
          'title': 'Source title',
          'fetchedAt': 'new',
          'fetchWarnings': [],
        }),
      );
      expect(fresh.title, 'My correction');
      expect(fresh.data['fetchedAt'], 'new');
      expect(fresh.data['fetchWarnings'], isEmpty);
    },
  );

  testWidgets(
    'two save taps before the next frame create only one manual card',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = RecommendationStore(Repository(db));
      final shelf = await store.load();
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendationEditor(store: store, shelf: shelf),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('recommendation-title')),
        'Book',
      );
      await tester.tap(find.text('Сохранить'));
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect((await store.load()).books, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );
}
