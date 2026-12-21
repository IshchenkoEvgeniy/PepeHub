import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/recommendations/book_catalog.dart';
import 'package:pepehub/recommendations/recommendation_board.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';

RecommendedBook entry(
  String id,
  String title, {
  String kind = 'book',
  List<String> authors = const [],
  String? series,
  num? index,
  Map<String, int?> categories = const {},
  String? stage,
  bool notFound = false,
}) => RecommendedBook(
  id: id,
  kind: kind,
  stage: stage,
  catalog: CatalogBook(
    source: 'manual',
    sourceId: '',
    sourceUrl: '',
    data: {
      'title': title,
      'authors': authors,
      'series': ?series,
      'seriesIndex': ?index,
      if (notFound) 'catalogNotFound': true,
    },
  ),
  notes: '',
  categories: categories,
  createdAt: '2026-12-21T00:00:00Z',
);

CatalogBook work(String id, String title) => CatalogBook(
  source: 'inventaire',
  sourceId: id,
  sourceUrl: '',
  data: {'title': title},
);

void main() {
  group('board', () {
    test('authors and series wait until a book of theirs is chosen', () {
      final shelf = [
        entry('asprin', 'Асприн', kind: 'author'),
        entry('gaiman', 'Гейман Нил', kind: 'author'),
        entry('zykov', 'Зыков', kind: 'author', notFound: true),
        entry(
          'wheel',
          'Колесо времени',
          kind: 'series',
          authors: ['Роберт Джордан'],
        ),
        entry(
          'myth',
          'МИФические приключения',
          kind: 'series',
          authors: ['Асприн'],
        ),
        entry(
          'q1',
          'Ещё один великолепный МИФ',
          authors: ['Роберт Линн Асприн'],
          series: 'МИФические приключения · 1',
          index: 1,
        ),
      ];
      final board = buildBoard(shelf);
      expect(board.authors.map((e) => e.id), ['gaiman']);
      expect(board.series.map((e) => e.id), ['wheel']);
      expect(board.notFound.map((e) => e.id), ['zykov']);
      expect(board.count(BoardStage.waiting), 3);
      expect(board.books[BoardStage.picked]!.map((e) => e.id), ['q1']);
    });

    test('stages: queue by hand, reading and finished from the library', () {
      final shelf = [
        entry('a', 'A', authors: ['Ann']),
        entry('b', 'B', authors: ['Ann'], stage: recommendationQueue),
        entry('c', 'C', authors: ['Ann'], stage: recommendationQueue),
        entry('d', 'D', authors: ['Ann']),
      ];
      final progress = progressLookup([
        (title: 'C', authors: 'Ann', status: 'active'),
        (title: 'D', authors: 'Ann', status: 'active'),
        (title: 'D', authors: 'Ann', status: 'finished'),
        // Another author's book of the same title does not count.
        (title: 'A', authors: 'Bob', status: 'finished'),
        // Only started and finished cards move books.
        (title: 'B', authors: 'Ann', status: 'abandoned'),
      ]);
      final board = buildBoard(shelf, progress: progress);
      List<String> ids(BoardStage s) =>
          board.books[s]!.map((b) => b.id).toList();
      expect(ids(BoardStage.picked), ['a']);
      expect(ids(BoardStage.queue), ['b']);
      expect(ids(BoardStage.reading), ['c']);
      expect(ids(BoardStage.done), ['d']);
    });

    test('a category orders its columns by place, then as added', () {
      final shelf = [
        entry('x', 'X', categories: {'top': null}),
        entry('y', 'Y', categories: {'top': 2}),
        entry('z', 'Z', categories: {'top': 1}),
        entry('w', 'W'),
      ];
      final board = buildBoard(shelf, category: 'top');
      expect(board.books[BoardStage.picked]!.map((b) => b.id), ['z', 'y', 'x']);
      expect(topOrder(shelf, 'top'), ['z', 'y', 'x']);
      expect(
        buildBoard(
          shelf,
          category: '',
        ).books[BoardStage.picked]!.map((b) => b.id),
        ['w'],
      );
    });

    test('a drop rewrites the top around the target column', () {
      const top = ['a', 'b', 'c', 'd'];
      // Before a card.
      expect(reorderedTop(top, ['b', 'd'], 'd', beforeId: 'b'), [
        'a',
        'd',
        'b',
        'c',
      ]);
      // After the column's last card.
      expect(reorderedTop(top, ['a', 'b'], 'd'), ['a', 'b', 'd', 'c']);
      // An empty column: to the end.
      expect(reorderedTop(top, [], 'a'), ['b', 'c', 'd', 'a']);
    });

    test('a shelf of thousands lays out quickly', () {
      // Surnames of letters only: digits are not part of a name.
      String surname(int i) {
        final b = StringBuffer('Ф');
        do {
          b.writeCharCode(0x430 + i % 26);
          i ~/= 26;
        } while (i > 0);
        return '$b'
            'ов';
      }

      final shelf = [
        for (var i = 0; i < 400; i++)
          entry('author$i', 'Роберт ${surname(i)}', kind: 'author'),
        for (var i = 0; i < 4000; i++)
          entry(
            'book$i',
            'Книга $i',
            authors: ['Роберт ${surname(i % 300)}'],
            series: 'Серия ${i % 50}',
          ),
      ];
      final watch = Stopwatch()..start();
      final board = buildBoard(shelf);
      watch.stop();
      expect(board.authors, hasLength(100));
      expect(board.books[BoardStage.picked], hasLength(4000));
      expect(watch.elapsedMilliseconds, lessThan(1500));
    });
  });

  group('picking without asking', () {
    final works = AuthorBibliography(
      author: const CatalogAuthor(id: 'wd:1', name: 'Роберт Линн Асприн'),
      series: [
        CatalogSeries(
          id: 's1',
          name: 'МИФические приключения',
          books: [for (var i = 1; i <= 5; i++) work('m$i', 'МИФ $i')],
        ),
        CatalogSeries(
          id: 's2',
          name: 'Шуттовская рота',
          books: [work('r1', 'Шуттовская рота')],
        ),
      ],
      standalone: [work('t1', 'Тамбу'), work('t2', 'Другое')],
    );

    test('a series gets its first three books', () {
      final picked = firstBooks(
        entry('s', 'Мифическая серия', kind: 'series'),
        works,
        onShelf: {'inventaire:m1'},
      );
      expect(picked.map((b) => b.sourceId), ['m2', 'm3', 'm4']);
    });

    test('an author gets the first book of each series, then others', () {
      final picked = firstBooks(entry('a', 'Асприн', kind: 'author'), works);
      expect(picked.map((b) => b.sourceId), ['m1', 'r1', 't1']);
    });

    test('the entry takes the catalog spelling and forgets «not found»', () {
      final updated = chosenEntry(
        entry('a', 'Асприн', kind: 'author', notFound: true),
        works.author,
        {'МИФические приключения'},
      );
      expect(updated.catalog.title, 'Роберт Линн Асприн');
      expect(updated.catalog.data['importedAs'], 'Асприн');
      expect(updated.notFound, isFalse);
    });
  });

  group('store', () {
    late AppDatabase db;
    late RecommendationStore store;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      store = RecommendationStore(Repository(db));
    });
    tearDown(() => db.close());

    test(
      'the queue stage survives saving and is refused for authors',
      () async {
        final shelf = await store.load();
        final category = shelf.categories.first.id;
        await store.addMany([
          entry('book', 'Book', categories: {category: 1}),
          entry('author', 'Author', kind: 'author', categories: {category: 2}),
        ]);
        await store.setStage('book', recommendationQueue);
        expect(
          () => store.setStage('author', recommendationQueue),
          throwsStateError,
        );
        expect(() => store.setStage('book', 'reading'), throwsArgumentError);
        // Deleting another category keeps kinds and stages.
        await store.deleteCategory(shelf.categories.last.id);
        var saved = {for (final b in (await store.load()).books) b.id: b};
        expect(saved['book']!.stage, recommendationQueue);
        expect(saved['author']!.kind, 'author');
        expect(saved['book']!.toJson()['stage'], recommendationQueue);
        await store.setStage('book', null);
        saved = {for (final b in (await store.load()).books) b.id: b};
        expect(saved['book']!.stage, isNull);
        expect(saved['book']!.toJson().containsKey('stage'), isFalse);
      },
    );

    test('«not found» is remembered and can be cleared', () async {
      await store.load();
      await store.addMany([entry('z', 'Зыков', kind: 'author')]);
      await store.setNotFound('z', true);
      expect((await store.load()).books.single.notFound, isTrue);
      await store.setNotFound('z', false);
      expect((await store.load()).books.single.notFound, isFalse);
    });
  });
}
