import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';

const seed = CatalogBook(
  source: 'inventaire',
  sourceId: 'wd:Q123',
  sourceUrl: 'https://inventaire.io/entity/wd:Q123',
  data: {
    'title': 'Книга',
    'authors': ['Автор'],
  },
);

void main() {
  group('curated shelf', () {
    late AppDatabase db;
    late Repository repo;
    late RecommendationStore store;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repository(db);
      store = RecommendationStore(repo);
    });
    tearDown(() => db.close());
    test(
      'defaults are created once and changes never enter the reading outbox',
      () async {
        final first = await store.load();
        expect(first.categories, isEmpty);
        await store.saveCategory('Первая');
        await store.saveCategory('Мой топ');
        expect((await store.load()).categories.length, 2);
        expect(await repo.records('book'), isEmpty);
      },
    );
    test(
      'a record stands in one folder; deleting it keeps the record',
      () async {
        final a = await store.saveCategory('А'),
            b = await store.saveCategory('Б');
        RecommendedBook book(Map<String, int?> folders) => RecommendedBook(
          id: 'one',
          catalog: seed,
          notes: 'Совет от друга',
          categories: folders,
          createdAt: '2026-10-03',
        );
        await expectLater(
          store.saveBook(book({a: null, b: null})),
          throwsArgumentError,
        );
        await store.saveBook(book({b: null}));
        await store.saveCategory('Новая', id: b);
        await store.deleteCategory(a);
        expect((await store.load()).books.single.folder, b);
        expect((await store.load()).categories.single.name, 'Новая');
        await store.deleteCategory(b);
        final saved = (await store.load()).books.single;
        expect(saved.folder, isNull);
        expect(saved.notes, 'Совет от друга');
      },
    );
    test('enrichment preserves corrections, notes, folder, identifiers and timestamps', () async {
      final category = await store.saveCategory('Папка');
      await store.saveBook(
        RecommendedBook(
          id: 'one',
          catalog: seed.withData({
            'title': 'Моё название',
            'authors': ['Мой автор'],
            'description': '',
            'coverUrl': 'https://example.com/local.jpg',
          }),
          notes: 'Личная заметка',
          categories: {category: null},
          createdAt: 'original',
        ),
      );
      await store.fillMissing(
        'one',
        seed.withData({
          'title': 'Онлайн название',
          'authors': ['Онлайн автор'],
          'description': 'Описание',
          'coverUrl': 'https://example.com/remote.jpg',
          'pages': 300,
        }),
      );
      final book = (await store.load()).books.single;
      expect(book.catalog.title, 'Моё название');
      expect(book.catalog.authors, ['Мой автор']);
      expect(book.catalog.data['description'], 'Описание');
      expect(book.catalog.coverUrl, 'https://example.com/local.jpg');
      expect(book.notes, 'Личная заметка');
      expect(book.categories, {category: null});
      expect(book.createdAt, 'original');
    });
    test('duplicates use source identifiers, not ambiguous titles', () async {
      await store.saveBook(
        const RecommendedBook(
          id: 'one',
          catalog: seed,
          notes: '',
          categories: {},
          createdAt: '',
        ),
      );
      await expectLater(
        store.saveBook(
          const RecommendedBook(
            id: 'two',
            catalog: seed,
            notes: '',
            categories: {},
            createdAt: '',
          ),
        ),
        throwsStateError,
      );
      await store.saveBook(
        RecommendedBook(
          id: 'two',
          catalog: CatalogBook(
            source: seed.source,
            sourceId: 'wd:Q124',
            sourceUrl: seed.sourceUrl,
            data: seed.data,
          ),
          notes: '',
          categories: {},
          createdAt: '',
        ),
      );
      expect((await store.load()).books.length, 2);
    });
    test(
      'a missing folder, blank title and duplicate folder fail atomically',
      () async {
        await store.saveCategory('Папка');
        final category = (await store.load()).categories.first;
        await expectLater(
          store.saveCategory('  ${category.name.toUpperCase()} '),
          throwsStateError,
        );
        for (final categories in [
          {category.id: null, 'unknown': null},
          {'unknown': null},
        ]) {
          await expectLater(
            store.saveBook(
              RecommendedBook(
                id: 'one',
                catalog: seed,
                notes: '',
                categories: categories,
                createdAt: '',
              ),
            ),
            throwsA(isA<Error>()),
          );
        }
        await expectLater(
          store.saveBook(
            RecommendedBook(
              id: 'one',
              catalog: seed.withData({'title': ' '}),
              notes: '',
              categories: {},
              createdAt: '',
            ),
          ),
          throwsArgumentError,
        );
        expect((await store.load()).books, isEmpty);
      },
    );
    test(
      'malformed saved data is reported without silently replacing the shelf',
      () async {
        await repo.setMeta(RecommendationStore.storageKey, '{broken');
        await expectLater(store.load(), throwsFormatException);
        expect(await repo.meta(RecommendationStore.storageKey), '{broken');
      },
    );
    test(
      'independent concurrent saves are serialized without losing a book',
      () async {
        await Future.wait(
          List.generate(
            6,
            (i) => store.saveBook(
              RecommendedBook(
                id: '$i',
                catalog: CatalogBook(
                  source: 'manual',
                  sourceId: '',
                  sourceUrl: '',
                  data: {'title': 'Книга $i'},
                ),
                notes: '',
                categories: {},
                createdAt: '',
              ),
            ),
          ),
        );
        expect((await store.load()).books.length, 6);
      },
    );
  });
  test('books and categories survive a database restart', () async {
    final directory = await Directory.systemTemp.createTemp(
      'pepehub-recommendations-',
    );
    final file = File('${directory.path}/books.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    try {
      final store = RecommendationStore(Repository(db));
      final category = await store.saveCategory('Офлайн');
      await store.saveBook(
        RecommendedBook(
          id: 'offline',
          catalog: seed,
          notes: 'Сохранено',
          categories: {category: null},
          createdAt: '',
        ),
      );
      await db.close();
      db = AppDatabase(NativeDatabase(file));
      final shelf = await RecommendationStore(Repository(db)).load();
      expect(shelf.books.single.notes, 'Сохранено');
      expect(shelf.categories.last.name, 'Офлайн');
    } finally {
      await db.close();
      await directory.delete(recursive: true);
    }
  });

  group('cards', () {
    test(
      'merging different works is rejected even when their titles match',
      () {
        expect(
          () => seed.fillMissing(
            const CatalogBook(
              source: 'inventaire',
              sourceId: 'wd:Q99',
              sourceUrl: '',
              data: {'title': 'Книга'},
            ),
          ),
          throwsArgumentError,
        );
      },
    );
  });
}
