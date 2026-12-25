import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/recommendations/recommendation_genres.dart';
import 'package:pepehub/recommendations/recommendation_groups.dart';
import 'package:pepehub/recommendations/recommendation_progress.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';

RecommendedBook entry(
  String id,
  String title, {
  String kind = 'book',
  List<String> authors = const [],
  List<String> source = const [],
  List<String>? genres,
  List<String> tags = const [],
  String? folder,
  String notes = '',
  String seen = '',
  bool read = false,
  String createdAt = '2026-12-21T00:00:00Z',
}) => RecommendedBook(
  id: id,
  kind: kind,
  catalog: CatalogBook(
    source: 'manual',
    sourceId: '',
    sourceUrl: '',
    data: {'title': title, 'authors': authors, 'genres': source},
  ),
  notes: notes,
  seen: seen,
  read: read,
  genres: genres,
  tags: tags,
  categories: {?folder: null},
  createdAt: createdAt,
);

void main() {
  group('genres', () {
    test('catalog subjects become a couple of shelves', () {
      expect(
        genresFromSource([
          'Science fiction',
          'American Science fiction',
          'Fiction, science fiction, general',
          'Jesuits',
          'Hugo Award Winner',
          'award:hugo_award=1990',
          'Fantasy',
        ]),
        ['Фантастика'],
      );
      expect(genresFromSource(['высокое фэнтези', 'фэнтези']), ['Фэнтези']);
      expect(genresFromSource(['юмористическое фэнтези']), ['Фэнтези', 'Юмор']);
      expect(genresFromSource(['научная фантастика']), ['Фантастика']);
      expect(genresFromSource(['sf_fantasy']), ['Фэнтези']);
      expect(genresFromSource(['Jesuits', '']), isEmpty);
    });

    test('names keep one spelling, tags one form', () {
      expect(cleanGenres([' фэнтези ', 'Фэнтези', 'Стимпанк']), [
        'Фэнтези',
        'Стимпанк',
      ]);
      expect(cleanTags(['#На отпуск', 'на-отпуск', ' ', '#']), ['на-отпуск']);
    });
  });

  test('a quick line gives its text and tags', () {
    final note = parseQuickNote('Гиперион #на-отпуск #Короткое');
    expect(note.text, 'Гиперион');
    expect(note.tags, ['на-отпуск', 'короткое']);
    // A number after # belongs to the title, «C#» is no tag.
    expect(parseQuickNote('Том #2').text, 'Том #2');
    expect(parseQuickNote('Язык C# для всех').tags, isEmpty);
    expect(quickEntry('Желязны').kind, 'author');
    expect(quickEntry('Ещё один великолепный миф // Асприн').author, 'Асприн');
  });

  group('finding', () {
    final shelf = RecommendationShelf(
      const [
        RecommendationCategory('f1', 'От друзей'),
        RecommendationCategory('f2', 'Пустая'),
      ],
      [
        entry(
          'hyperion',
          'Гиперион',
          authors: ['Дэн Симмонс'],
          source: ['Science fiction'],
          tags: ['на-отпуск', 'короткое'],
          folder: 'f1',
          createdAt: '2026-12-25',
        ),
        entry(
          'food',
          'Утеха падали',
          authors: ['Дэн Симмонс'],
          genres: ['Ужасы', 'Фантастика'],
          tags: ['на-отпуск'],
          createdAt: '2026-12-24',
        ),
        entry(
          'zel',
          'Желязны',
          kind: 'author',
          notes: 'начать с Амбера',
          createdAt: '2026-12-23',
        ),
        entry('old', 'Прочитанное', genres: ['Фантастика'], read: true),
      ],
    );
    final index = RecommendationIndex(shelf, hasFile: (b) => b.id == 'food');
    List<String> ids(RecommendationFilter filter, [String query = '']) => [
      for (final b in index.find(filter: filter, query: query)) b.id,
    ];

    test('search covers genres, folders, tags and notes', () {
      const all = RecommendationFilter();
      expect(ids(all), ['hyperion', 'food', 'zel']);
      expect(ids(all, 'фант'), ['hyperion', 'food']);
      expect(ids(all, 'симмонс ужас'), ['food']);
      expect(ids(all, 'друзей'), ['hyperion']);
      expect(ids(all, '#короткое'), ['hyperion']);
      expect(ids(all, 'амбера'), ['zel']);
    });

    test('conditions combine; what is read is hidden until asked for', () {
      expect(ids(const RecommendationFilter(genres: {'Фантастика'})), [
        'hyperion',
        'food',
      ]);
      expect(ids(const RecommendationFilter(genres: {''})), ['zel']);
      expect(ids(const RecommendationFilter(tags: {'на-отпуск', 'короткое'})), [
        'hyperion',
      ]);
      expect(
        ids(
          const RecommendationFilter(genres: {'Фантастика'}, folders: {'f1'}),
        ),
        ['hyperion'],
      );
      expect(ids(const RecommendationFilter(withFile: true)), ['food']);
      expect(ids(const RecommendationFilter(kind: 'author')), ['zel']);
      expect(ids(const RecommendationFilter(showRead: true)), hasLength(4));
    });

    test('a record stands in each of its stacks but counts once', () {
      final found = index.find();
      List<String> stacks(RecommendationGrouping by) => [
        for (final g in index.group(found, by, emptyFolders: true))
          '${g.label}:${g.books.length}',
      ];
      expect(found, hasLength(3));
      expect(stacks(RecommendationGrouping.genre), [
        'Фантастика:2',
        'Ужасы:1',
        'Без жанра:1',
      ]);
      expect(stacks(RecommendationGrouping.folder), [
        'От друзей:1',
        'Пустая:0',
        'Без папки:2',
      ]);
      expect(stacks(RecommendationGrouping.tag), [
        '#на-отпуск:2',
        '#короткое:1',
        'Без тегов:1',
      ]);
    });

    test('a surname joins the full name; two people stay apart', () {
      final people = RecommendationIndex(
        RecommendationShelf(const [], [
          entry('1', 'Амбер', authors: ['Роджер Желязны']),
          entry('2', 'Желязны', kind: 'author'),
          entry('3', 'А', authors: ['Аркадий Стругацкий']),
          entry('4', 'Б', authors: ['Борис Стругацкий']),
          entry('5', 'В', authors: ['Стругацкий']),
          entry('6', 'Без имени'),
        ]),
      );
      expect(
        {
          for (final g in people.group(
            people.find(),
            RecommendationGrouping.author,
          ))
            g.label: g.books.map((b) => b.id).toSet(),
        },
        {
          'Роджер Желязны': {'1', '2'},
          'Аркадий Стругацкий': {'3'},
          'Борис Стругацкий': {'4'},
          'Стругацкий': {'5'},
          'Без автора': {'6'},
        },
      );
    });

    test('files are matched by title and author', () {
      final files = fileLookup([
        (
          title: 'Гиперион',
          authors: 'Симмонс Дэн',
          file: (bookId: 'b', audio: false),
        ),
      ]);
      expect(files('гиперион', ['Дэн Симмонс'])?.bookId, 'b');
      expect(files('Гиперион', const [])?.bookId, 'b');
      expect(files('Гиперион', ['Джон Китс']), isNull);
    });

    test('thousands of records are found and stacked quickly', () {
      final big = RecommendationIndex(
        RecommendationShelf(const [], [
          for (var i = 0; i < 5000; i++)
            entry(
              '$i',
              'Книга $i',
              authors: ['Автор $i'],
              genres: [standardGenres[i % standardGenres.length]],
              tags: ['тег-${i % 40}'],
            ),
        ]),
      );
      final watch = Stopwatch()..start();
      final found = big.find(query: 'книга');
      final groups = big.group(found, RecommendationGrouping.genre);
      expect(found, hasLength(5000));
      expect(groups, hasLength(standardGenres.length));
      expect(watch.elapsedMilliseconds, lessThan(1500));
    });
  });

  test('progress: a finished card wins over a started file', () {
    final look = progressLookup([
      (title: 'Дюна', authors: 'Фрэнк Герберт', status: 'active'),
      (title: 'Дюна', authors: 'Герберт', status: 'finished'),
      (title: 'Лабиринт', authors: '', status: 'planned'),
    ]);
    expect(look('Дюна', ['Герберт Фрэнк']), ReadingProgress.done);
    expect(look('Лабиринт', const []), isNull);
  });

  test('an entry takes the catalog spelling after its books are chosen', () {
    final updated = chosenEntry(
      entry('a', 'Асприн', kind: 'author'),
      'Роберт Линн Асприн',
      {'МИФические приключения'},
    );
    expect(updated.catalog.title, 'Роберт Линн Асприн');
    expect(updated.catalog.data['importedAs'], 'Асприн');
  });

  group('store', () {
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
      'an old shelf moves to folders and tags; its copy stays aside',
      () async {
        Map<String, dynamic> old(
          String id,
          Map<String, int?> categories, [
          String? stage,
        ]) => {
          'id': id,
          'catalog': {
            'source': 'manual',
            'sourceId': '',
            'sourceUrl': '',
            'data': {'title': id},
          },
          'notes': 'Заметка $id',
          'categories': categories,
          'createdAt': '2026-10-01',
          'stage': ?stage,
        };
        final raw = jsonEncode({
          'version': 1,
          'categories': [
            {'id': 'c1', 'name': 'Хочу прочитать'},
            {'id': 'c2', 'name': 'Топ фантастики'},
          ],
          'books': [
            old('both', {'c2': 1, 'c1': 7}, 'queue'),
            old('one', {'c2': 3}),
            old('none', {}),
          ],
        });
        await repo.setMeta(RecommendationStore.storageKey, raw);
        final shelf = await store.load();
        final books = {for (final b in shelf.books) b.id: b};
        expect(shelf.books, hasLength(3));
        expect(books['both']!.categories, {'c1': null});
        expect(books['both']!.tags, ['топ-фантастики', 'в-очереди']);
        expect(books['one']!.folder, 'c2');
        expect(books['none']!.folder, isNull);
        expect(books['none']!.notes, 'Заметка none');
        expect(await repo.meta(RecommendationStore.oldShelfKey), raw);
        // The conversion happens once: a removed tag does not come back.
        await store.renameTag('в-очереди', '');
        expect((await store.load()).books.first.tags, ['топ-фантастики']);
        expect(await repo.meta(RecommendationStore.oldShelfKey), raw);
      },
    );

    test('labels, place and read mark survive saving', () async {
      final folder = await store.saveCategory('От друзей');
      await store.saveBook(
        entry(
          'a',
          'Гиперион',
          genres: ['Фантастика'],
          tags: ['короткое'],
          folder: folder,
          seen: 'Telegram',
          read: true,
        ),
      );
      final b = (await store.load()).books.single;
      expect(
        [b.genres, b.tags, b.folder, b.seen, b.read],
        [
          ['Фантастика'],
          ['короткое'],
          folder,
          'Telegram',
          true,
        ],
      );
    });

    test('quick changes touch the live record only', () async {
      await store.saveBook(entry('a', 'Старое'));
      await store.saveBook(entry('a', 'Новое', notes: 'Свежая'));
      await store.editBooks(['a'], (b) => b.copyWith(tags: ['тег']));
      final saved = (await store.load()).books.single;
      expect([saved.catalog.title, saved.notes], ['Новое', 'Свежая']);
      final before = await repo.meta(RecommendationStore.storageKey);
      await expectLater(
        store.editBooks(['a'], (b) => b.copyWith(folder: () => 'missing')),
        throwsStateError,
      );
      await expectLater(store.editBooks(['gone'], (b) => b), throwsStateError);
      expect(await repo.meta(RecommendationStore.storageKey), before);
    });

    test('renaming a genre merges it and holds for the source too', () async {
      await store.addMany([
        entry('auto', 'A', source: ['Science fiction']),
        entry('hand', 'B', genres: ['Фантастика', 'НФ']),
      ]);
      await store.renameGenre('Фантастика', 'НФ');
      var shelf = await store.load();
      expect(shelf.books.map(shelf.genresOf), [
        ['НФ'],
        ['НФ'],
      ]);
      // Still the source's genre: later catalog data may refine it.
      expect(shelf.books.first.genres, isNull);
      await store.renameGenre('НФ', '');
      shelf = await store.load();
      expect(shelf.books.map(shelf.genresOf), [isEmpty, isEmpty]);
    });
  });
}
