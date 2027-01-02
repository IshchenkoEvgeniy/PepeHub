import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/ui/recommendations_page.dart';

RecommendedBook card(
  String id, {
  String? title,
  String author = '',
  String date = '2026-01-01T00:00:00Z',
  Map<String, int?> categories = const {},
  String notes = 'Personal note',
  String description = '',
  String source = 'manual',
  String sourceId = '',
}) => RecommendedBook(
  id: id,
  notes: notes,
  createdAt: date,
  categories: categories,
  catalog: CatalogBook(
    source: source,
    sourceId: sourceId,
    sourceUrl: '',
    data: {
      'title': title ?? id,
      'authors': [if (author.isNotEmpty) author],
      'description': description,
    },
  ),
);

void main() {
  late AppDatabase db;
  late RecommendationStore store;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    store = RecommendationStore(Repository(db));
  });
  tearDown(() => db.close());

  void size(WidgetTester tester, Size value) {
    tester.view.physicalSize = value;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> page(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(home: RecommendationsPage(store: store)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the home screen «+» opens an empty new record', (tester) async {
    size(tester, const Size(390, 844));
    final shared = ValueNotifier<String?>('');
    addTearDown(shared.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RecommendationsPage(store: store, shared: shared),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RecommendationQuickAdd), findsOneWidget);
    expect(RecommendationsPage.adding, isTrue);
    expect(shared.value, isNull);
    Navigator.of(tester.element(find.byType(RecommendationQuickAdd))).pop();
    await tester.pumpAndSettle();
    expect(RecommendationsPage.adding, isFalse);
  });

  testWidgets('mobile tap opens the full card before explicit editing', (
    tester,
  ) async {
    size(tester, const Size(390, 844));
    final description = List.generate(30, (i) => 'Paragraph $i.').join('\n');
    await store.saveBook(card('Book', description: description));
    await page(tester);
    await tester.tap(find.byKey(const ValueKey('recommendation-grouping:all')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Book'));
    await tester.pumpAndSettle();
    expect(find.byType(RecommendationDetailPage), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing);
    expect(tester.widget<Text>(find.text(description)).maxLines, isNull);
    await tester.ensureVisible(find.text('Изменить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить'));
    await tester.pumpAndSettle();
    expect(find.byType(RecommendationEditor), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('recommendation-title')),
      'Corrected',
    );
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.byType(RecommendationDetailPage), findsOneWidget);
    expect(find.text('Corrected'), findsWidgets);
    expect((await store.load()).books.single.notes, 'Personal note');
    expect(tester.takeException(), isNull);
  });

  for (final width in [360.0, 860.0, 1180.0, 1440.0]) {
    testWidgets('recommendation controls fit width $width with larger text', (
      tester,
    ) async {
      size(tester, Size(width, 1000));
      await store.saveBook(
        card('Book', title: 'A long book title', author: 'An Author'),
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: RecommendationsPage(store: store),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Без жанра'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('recommendation-group:Без жанра')),
      );
      await tester.pumpAndSettle();
      expect(find.text('An Author', skipOffstage: false), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('recommendation-view')));
      await tester.pumpAndSettle();
      expect(find.text('An Author'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
