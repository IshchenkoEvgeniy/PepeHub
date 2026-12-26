import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/recommendations/ai_request.dart';
import 'package:pepehub/recommendations/recommendation_cards.dart';
import 'package:pepehub/recommendations/recommendation_groups.dart';
import 'package:pepehub/recommendations/recommendation_import.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/ui/recommendations_page.dart';

RecommendedBook _record(
  String id,
  String title, {
  String author = '',
  String kind = 'book',
}) => RecommendedBook(
  id: id,
  kind: kind,
  catalog: CatalogBook(
    source: 'manual',
    sourceId: '',
    sourceUrl: '',
    data: {
      'title': title,
      'authors': [if (author.isNotEmpty) author],
    },
  ),
  notes: '',
  categories: const {},
  createdAt: '2026-12-26T10:00:00.000Z',
);

List<String> _merged(List<RecommendedBook> books) => [
  for (final b in mergeRepeatedRecords(
    RecommendationShelf(const [], books),
  ).books)
    b.id,
];

void main() {
  group('names in any script', () {
    test('different books are never joined', () {
      expect(
        _merged([
          _record('1', '海辺のカフカ', author: '村上春樹'),
          _record('2', 'ノルウェイの森', author: '村上春樹'),
          _record('3', 'Βίος και πολιτεία', author: 'Νίκος Καζαντζάκης'),
          _record(
            '4',
            'Ο Χριστός ξανασταυρώνεται',
            author: 'Νίκος Καζαντζάκης',
          ),
          _record('5', '???'),
          _record('6', '!!!'),
        ]),
        ['1', '2', '3', '4', '5', '6'],
      );
      // Authors: one-letter Korean words are words, not initials.
      expect(
        _merged([
          _record('1', '한 강', kind: 'author'),
          _record('2', '김 훈', kind: 'author'),
        ]),
        ['1', '2'],
      );
    });

    test('the same book is still joined', () {
      expect(
        _merged([
          _record('1', '海辺のカフカ', author: '村上春樹'),
          _record('2', '海辺のカフカ', author: '村上春樹'),
          _record('3', 'Ёлка!', author: 'А. Иванов'),
          _record('4', 'елка', author: 'Иванов'),
        ]),
        ['1', '3'],
      );
    });

    test('an answer keeps every book with an original title', () {
      final answer = parseAiAnswer(
        '{"author":"Харуки Мураками","books":['
        '{"title":"Кафка на пляже","original":"海辺のカフカ"},'
        '{"title":"Норвежский лес","original":"ノルウェイの森"},'
        '{"title":"Охота на овец","original":"—"},'
        '{"title":"Дэнс, дэнс, дэнс","original":"…"}],"complete":true}',
      )!;
      expect(answer.books, hasLength(4));
    });
  });

  test('an answer about numbered lines keeps each line, once', () {
    final answer = parseAiAnswer(
      '{"books":['
      '{"line":1,"title":"Ведьмак","author":"Анджей Сапковский"},'
      '{"line":2,"title":"Ведьмак","author":"Анджей Сапковский"},'
      '{"line":2,"title":"Ведьмак","author":"Анджей Сапковский"}],'
      '"complete":true}',
    )!;
    expect(answer.books.map((b) => b.data['line']), [1, 2]);
  });

  group('numbers and initials that belong to the text', () {
    test('a quick line keeps them', () {
      expect(
        quickEntry('451 градус по Фаренгейту').title,
        '451 градус по Фаренгейту',
      );
      expect(quickEntry('12 стульев').title, '12 стульев');
      expect(quickEntry('1984 Оруэлл').title, '1984 Оруэлл');
      final henry = quickEntry('О. Генри — Дары волхвов');
      expect(henry.author, 'О. Генри');
      expect(henry.title, 'Дары волхвов');
    });

    test('several such titles are not a numbered list', () {
      expect(
        parseRecommendationList(
          '12 стульев\n451 градус по Фаренгейту\nО. Генри — Дары волхвов',
        ).map((e) => e.name),
        ['12 стульев', '451 градус по Фаренгейту', 'Дары волхвов'],
      );
    });

    test('a list numbered without dots is still one', () {
      expect(
        parseRecommendationList('1 Дюна\n2 Город и звёзды\n4 12 стульев')
            .map((e) => e.name),
        ['Дюна', 'Город и звёзды', '12 стульев'],
      );
    });
  });

  testWidgets('writing books down keeps what changed in the record meanwhile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = RecommendationStore(Repository(db));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? {
              'text': '{"author":"Роджер Желязны","books":[{"title":"Джек из Тени"}],"complete":true}',
            }
          : null,
    );
    final author = _record('z', 'Желязны', kind: 'author');
    await store.addMany([author]);
    await tester.pumpWidget(
      MaterialApp(
        home: RecommendationBooksPage(store: store, entry: author),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-paste')));
    await tester.pumpAndSettle();
    // The library folder brings a note and a tag written on the phone.
    await store.saveBook(
      author.copyWith(notes: 'совет друга', tags: ['фэнтези']),
    );
    await tester.tap(find.byType(Checkbox).last);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('books-add')));
    await tester.pumpAndSettle();
    final shelf = await store.load();
    expect(shelf.books, hasLength(2));
    final live = shelf.books.singleWhere((b) => b.id == 'z');
    expect(live.catalog.title, 'Роджер Желязны');
    expect(live.notes, 'совет друга');
    expect(live.tags, ['фэнтези']);
  });
}
