import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/recommendations/book_catalog.dart';
import 'package:pepehub/recommendations/recommendation_progress.dart';
import 'package:pepehub/recommendations/recommendation_import.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/ui/recommendation_expand_page.dart';
import 'package:pepehub/ui/recommendations_page.dart';

/// The list a reader actually pasted: surnames, «Автор (Серия)», a typo, a
/// person written both ways round, a remark in brackets.
const fantasyList = '''
1. Асприн (Мифическая серия)
2. Буджолд Лоис Макмастер (Трилогия «Шалион»)
3. Бигл Питер Сойер (Последний единорог)
4. Гейман Нил
5. Говард Роберт
6. Громыко Ольга
7. Де Камп Лайон Спрег
8. Деннинг Трой
9. Джордан Роберт (Колесо времени)
10. Диксон Гордон (Дракон и Джордж)
11. Дяченко
12. Желязны
13. Зыков
14. Иванова Вероника
15. Канннингем Элейн
16. Кей Гай
17. Кук
18. Лавкрафт Говард
19. Лейбер Фриц
20. Ле Гуинн Урсула (Волшебник Земноморья)
21. Лукьяненко (Холодные берега)
22. Логинов (Колодезь, Многорукий бог)
23. Льюис Клайв (Нарния)
24. Мартин Джордж (Цикл Льда и Огня)
25. Муркок Майкл
26 Нортон Андре (Колдовской мир)
27. Олди Генри Лайон
28. Парфенова Анастасия
29. Перумов (Гибель богов)
30. Пехов (отечественное)
31. Пик Мервин
32. Пратчетт (Плоский мир)
33. Сальваторе Роберт
34. Сапковский Анджей
35. Семенова (Волкодав)
36. Суэнвик (Дочь железного дракона)
37. Трой Деннинг
38. Уэйс Маргарет
39. Фармер Филип
40. Хаббард Рон
41. Хикмен Трейси
42. Хэмбли Барбара (Драконья погибель)
43. Энде Михаэль
''';

/// What Windows recognised on a phone screenshot of a FantLab series page,
/// misreadings included.
const recognizedScreenshot = '''
МИФология
1 — Еще один великолепный миф // Роберт Асприн
2 — МИФОтолкования // Роберт Асприн
З — Утверждение мифа Н Роберт Асприн
4 — Удача или МИФ Н Роберт Асприн
7 — Корпорация МИФ — связующее звено // Роберт Асприн
16 — НеМИФический класс // Роберт Асприн
8.7/102 9/48 8.8/40
''';

http.Response json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// Inventaire as it answers for Robert Asprin: two series, out of order,
/// and one book outside any series.
http.Client inventaire() => MockClient((request) async {
  final q = request.url.queryParameters;
  if (request.url.path == '/api/search' && q['types'] == 'humans') {
    return json({
      'results': [
        {
          'uri': 'wd:Q976059',
          'label': 'Роберт Линн Асприн',
          'description': 'американский писатель-фантаст',
        },
      ],
    });
  }
  if (request.url.path == '/api/entities' && q['action'] == 'author-works') {
    return json({
      'series': [
        {'uri': 'wd:Q17065971'},
        {'uri': 'wd:Q6949110'},
      ],
      'works': [
        {'uri': 'wd:Q4273418', 'date': '1982', 'serie': 'wd:Q6949110'},
        {'uri': 'wd:Q4177635', 'date': '1978', 'serie': 'wd:Q6949110'},
        {'uri': 'wd:Q7188315', 'date': '1990-07', 'serie': 'wd:Q17065971'},
        {'uri': 'wd:Q5000001', 'date': '1980'},
      ],
      'articles': [],
    });
  }
  if (request.url.path == '/api/entities/by-uris') {
    final labels = {
      'wd:Q6949110': 'МИФические приключения',
      'wd:Q17065971': 'Шуттовская рота',
      'wd:Q4177635': 'Ещё один великолепный МИФ',
      'wd:Q4273418': 'МИФОуказания',
      'wd:Q7188315': 'Шуттовская рота',
      'wd:Q5000001': 'Холодная война',
    };
    final order = {'wd:Q4177635': '1', 'wd:Q4273418': '3'};
    return json({
      'entities': {
        for (final uri in q['uris']!.split('|'))
          if (labels.containsKey(uri))
            uri: {
              'uri': uri,
              'labels': {'ru': labels[uri]},
              'claims': {
                if (order.containsKey(uri)) 'wdt:P1545': [order[uri]],
              },
              'image': uri == 'wd:Q4177635'
                  ? {'url': '/img/entities/abc'}
                  : <String, dynamic>{},
            },
      },
    });
  }
  return http.Response('not found', 404);
});

/// The window waits for a choice between the assistant and the catalog.
Future<void> fromCatalog(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('expand-catalog')));
  await tester.pumpAndSettle();
}

void main() {
  group('reading a pasted list', () {
    test('a real list becomes authors and series, nothing lost', () {
      final entries = parseRecommendationList(fantasyList);
      // 43 lines, «Логинов (Колодезь, Многорукий бог)» names two works.
      expect(entries, hasLength(44));
      expect(entries.where((e) => e.kind == 'series'), hasLength(17));
      expect(entries.where((e) => e.kind == 'author'), hasLength(27));
      expect(entries.where((e) => e.kind == 'book'), isEmpty);

      final asprin = entries.first;
      expect(asprin.kind, 'series');
      expect(asprin.author, 'Асприн');
      expect(asprin.title, 'Мифическая серия');

      final loginov = entries.where((e) => e.author == 'Логинов').toList();
      expect(loginov.map((e) => e.title), ['Колодезь', 'Многорукий бог']);

      final pekhov = entries.singleWhere((e) => e.author == 'Пехов');
      expect(pekhov.kind, 'author');
      expect(pekhov.note, 'отечественное');

      // «26 Нортон…» has no dot after the number.
      expect(
        entries.singleWhere((e) => e.title == 'Колдовской мир').author,
        'Нортон Андре',
      );
      expect(
        entries.singleWhere((e) => e.author.startsWith('Де Камп')).kind,
        'author',
      );
    });

    test('the same person written both ways round is a repeat', () {
      final entries = parseRecommendationList(fantasyList);
      final duplicates = importDuplicates(entries, const []);
      final repeats = [
        for (var i = 0; i < entries.length; i++)
          if (duplicates[i] != null) entries[i].author,
      ];
      expect(repeats, ['Трой Деннинг']);
    });

    test('a recognised screenshot is read as books by their author', () {
      final entries = parseRecommendationList(recognizedScreenshot);
      final books = entries.where((e) => e.author.isNotEmpty).toList();
      expect(books.map((e) => e.title), [
        'Еще один великолепный миф',
        'МИФОтолкования',
        'Утверждение мифа',
        'Удача или МИФ',
        'Корпорация МИФ — связующее звено',
        'НеМИФический класс',
      ]);
      expect(books.every((e) => e.kind == 'book'), isTrue);
      expect(books.every((e) => e.author == 'Роберт Асприн'), isTrue);
      // The heading stays, as a book without author, for the reader to drop.
      expect(entries.first.title, 'МИФология');
      expect(entries, hasLength(7));
    });

    test('other usual ways to write a book', () {
      final entries = parseRecommendationList(
        'Желязны — Девять принцев Амбера\n'
        'Девять принцев Амбера — Роджер Желязны\n'
        'Желязны «Хроники Амбера»\n'
        '• Плоский мир\n'
        '451 градус по Фаренгейту',
      );
      expect(entries.map((e) => '${e.kind}|${e.author}|${e.title}'), [
        'book|Желязны|Девять принцев Амбера',
        'book|Роджер Желязны|Девять принцев Амбера',
        'book|Желязны|Хроники Амбера',
        'book||Плоский мир',
        'book||451 градус по Фаренгейту',
      ]);
    });

    test('authors match across spellings; series titles across wording', () {
      expect(sameAuthor('Асприн', 'Роберт Линн Асприн'), isTrue);
      expect(sameAuthor('Деннинг Трой', 'Трой Деннинг'), isTrue);
      expect(sameAuthor('Дяченко', 'Марина и Сергей Дяченко'), isTrue);
      expect(sameAuthor('Кук', 'Гай Кей'), isFalse);
      expect(titleMatch('Цикл Льда и Огня', 'Песнь льда и огня'), 1);
      expect(titleMatch('Нарния', 'Хроники Нарнии'), 1);
      expect(titleMatch('Мифическая серия', 'Шуттовская рота'), 0);
    });

    test('switching a line between author and book keeps its words', () {
      final author = parseRecommendationList('Кук').single;
      final book = author.copyWith(kind: 'book');
      expect(book.title, 'Кук');
      expect(book.author, '');
      expect(book.copyWith(kind: 'author').author, 'Кук');
    });
  });

  group('the shelf', () {
    late AppDatabase db;
    late RecommendationStore store;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      store = RecommendationStore(Repository(db));
    });
    tearDown(() => db.close());

    test(
      'an imported list is added once and keeps what each line is',
      () async {
        final category = await store.saveCategory('Папка');
        final shelf = await store.load();
        final entries = parseRecommendationList(fantasyList);
        final duplicates = importDuplicates(entries, shelf.books);
        final picked = [
          for (var i = 0; i < entries.length; i++)
            if (duplicates[i] == null)
              importedToRecommendation(
                entries[i],
                id: 'r$i',
                categories: {category: null, 'deleted-category': null},
                createdAt: '2026-12-21T00:00:00Z',
              ),
        ];
        expect(await store.addMany(picked), 43);

        final saved = await store.load();
        expect(saved.books, hasLength(43));
        final asprin = saved.books.firstWhere((b) => b.id == 'r0');
        expect(asprin.kind, 'series');
        expect(asprin.catalog.authors, ['Асприн']);
        expect(asprin.categories.keys, [category]);
        // Reading the stored JSON back keeps the kind; books do not store one.
        expect(jsonEncode(asprin.toJson()), contains('"kind":"series"'));

        // Pasting the same list again finds everything already there.
        expect(
          importDuplicates(entries, saved.books).every((d) => d != null),
          isTrue,
        );
      },
    );

    test('books from the catalog are not added twice', () async {
      final book = RecommendedBook(
        id: 'a',
        catalog: const CatalogBook(
          source: 'inventaire',
          sourceId: 'wd:Q1',
          sourceUrl: '',
          data: {'title': 'Ещё один великолепный МИФ'},
        ),
        notes: '',
        categories: const {},
        createdAt: '2026-12-21T00:00:00Z',
      );
      expect(await store.addMany([book]), 1);
      expect(
        await store.addMany([
          RecommendedBook(
            id: 'b',
            catalog: book.catalog,
            notes: '',
            categories: const {},
            createdAt: '2026-12-21T00:00:00Z',
          ),
        ]),
        0,
      );
      expect((await store.load()).books, hasLength(1));
    });
  });

  test('an author\'s books come by series in reading order', () async {
    final catalog = BookCatalog(inventaire(), interval: Duration.zero);
    final author = (await catalog.findAuthors('Асприн')).single;
    expect(author.name, 'Роберт Линн Асприн');
    final works = await catalog.authorBibliography(author);
    expect(works.count, 4);
    final myth = works.series.firstWhere(
      (s) => s.name == 'МИФические приключения',
    );
    expect(myth.books.map((b) => b.title), [
      'Ещё один великолепный МИФ',
      'МИФОуказания',
    ]);
    expect(myth.books.first.data['seriesIndex'], 1);
    expect(myth.books.first.data['publicationDate'], '1978');
    expect(myth.books.first.coverUrl, 'https://inventaire.io/img/entities/abc');
    expect(myth.books.first.authors, ['Роберт Линн Асприн']);
    expect(myth.books.first.data['series'], 'МИФические приключения');
    expect(works.standalone.single.title, 'Холодная война');
    // The older series first.
    expect(works.series.first.name, 'МИФические приключения');
  });

  group('screens', () {
    late AppDatabase db;
    late RecommendationStore store;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      store = RecommendationStore(Repository(db));
    });
    tearDown(() => db.close());

    void phone(WidgetTester tester) {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('a pasted list is checked, then added to a folder', (
      tester,
    ) async {
      phone(tester);
      final folder = await store.saveCategory('Советы');
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendationsPage(
            store: store,
            catalog: BookCatalog(inventaire(), interval: Duration.zero),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('recommendation-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('recommendation-import')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('import-text')),
        '1. Асприн (Мифическая серия)\n2. Гейман Нил\n3. Трой Деннинг\n'
        '4. Деннинг Трой',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('import-parse')));
      await tester.pumpAndSettle();
      expect(find.text('Мифическая серия'), findsOneWidget);
      expect(find.text('повтор в списке'), findsOneWidget);

      // «Гейман Нил» is meant as a book here.
      await tester.tap(find.byKey(const ValueKey('import-kind-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Книга').last);
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('recommendation-field:folder')),
          matching: find.text('Выбрать'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('recommendation-folder:Советы')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-add')));
      await tester.pumpAndSettle();

      final saved = await store.load();
      expect(saved.books.map((b) => '${b.kind}:${b.catalog.title}'), [
        'series:Мифическая серия',
        'book:Гейман Нил',
        'author:Трой Деннинг',
      ]);
      expect(saved.books.every((b) => b.folder == folder), isTrue);
      // They stand in the list as they are, nothing waits to be chosen.
      expect(find.text('3 записи'), findsWidgets);
    });

    testWidgets('a series entry turns into its books in reading order', (
      tester,
    ) async {
      phone(tester);
      await store.load();
      final entry = importedToRecommendation(
        parseRecommendationList('Асприн (Мифическая серия)').single,
        id: 'myth',
        categories: const {},
        createdAt: '2026-12-21T00:00:00Z',
      );
      // «Мифическая серия» is close enough to «МИФические приключения»:
      // that series comes first; nothing is ticked without asking.
      await store.addMany([entry]);
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendationExpandPage(
            store: store,
            catalog: BookCatalog(inventaire(), interval: Duration.zero),
            entry: entry,
            library: libraryLookup([
              (
                title: 'Ещё один великолепный миф',
                authors: 'Роберт Асприн',
                status: 'Завершённая',
              ),
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await fromCatalog(tester);
      expect(find.text('Роберт Линн Асприн'), findsNothing);
      expect(find.textContaining('МИФические приключения'), findsOneWidget);
      expect(find.textContaining('в библиотеке: Завершённая'), findsOneWidget);
      expect(find.text('Добавить 0'), findsOneWidget);
      final seriesBox = find.descendant(
        of: find.byKey(const ValueKey('expand-section-wd:Q6949110')),
        matching: find.byType(Checkbox),
      );
      await tester.tap(seriesBox);
      await tester.pump();
      expect(find.text('Добавить 2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('expand-add')));
      await tester.pumpAndSettle();

      final saved = await store.load();
      final books = saved.books.where((b) => b.isBook).toList();
      expect(books.map((b) => b.catalog.title), [
        'Ещё один великолепный МИФ',
        'МИФОуказания',
      ]);
      final updated = saved.books.singleWhere((b) => b.id == 'myth');
      expect(updated.catalog.title, 'МИФические приключения');
      expect(updated.catalog.data['importedAs'], 'Мифическая серия');
      expect(updated.catalog.authors, ['Роберт Линн Асприн']);
    });

    testWidgets(
      'the series window shows its series and what is read; the chip opens all the author\'s books',
      (tester) async {
        phone(tester);
        await store.load();
        final entry = importedToRecommendation(
          parseRecommendationList('Асприн (Мифическая серия)').single,
          id: 'myth',
          categories: const {},
          createdAt: '2026-12-21T00:00:00Z',
        );
        await store.addMany([entry]);
        await tester.pumpWidget(
          MaterialApp(
            home: RecommendationExpandPage(
              store: store,
              catalog: BookCatalog(inventaire(), interval: Duration.zero),
              entry: entry,
              progress: progressLookup([
                (
                  title: 'МИФОуказания',
                  authors: 'Роберт Асприн',
                  status: 'finished',
                ),
              ]),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await fromCatalog(tester);
        expect(find.textContaining('Серия · Асприн'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('expand-section-wd:Q6949110')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('expand-section-wd:Q17065971')),
          findsNothing,
        );
        expect(find.text('прочитано · 1982'), findsOneWidget);
        expect(find.textContaining('прочитано 1'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('expand-all-books')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('expand-section-wd:Q17065971')),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.textContaining('Вне серий'),
          200,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('an author is a record; the books are one tap further', (
      tester,
    ) async {
      phone(tester);
      await store.addMany([
        importedToRecommendation(
          parseRecommendationList('Асприн').single,
          id: 'asprin',
          categories: const {},
          createdAt: '2026-12-21T00:00:00Z',
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendationsPage(
            store: store,
            catalog: BookCatalog(inventaire(), interval: Duration.zero),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('recommendation-grouping:all')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Асприн'));
      await tester.pumpAndSettle();
      expect(find.byType(RecommendationDetailPage), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('recommendation-works')));
      await tester.pumpAndSettle();
      expect(find.byType(RecommendationExpandPage), findsOneWidget);
      await fromCatalog(tester);
      expect(
        find.byKey(const ValueKey('expand-section-wd:Q17065971')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a book page opens its series and its author', (tester) async {
      phone(tester);
      final cat = await store.saveCategory('Папка');
      final book = RecommendedBook(
        id: 'b1',
        catalog: CatalogBook(
          source: 'inventaire',
          sourceId: 'wd:Q4177635',
          sourceUrl: '',
          data: {
            'title': 'Ещё один великолепный МИФ',
            'authors': ['Роберт Линн Асприн'],
            'series': 'МИФические приключения',
            'seriesIndex': 1,
          },
        ),
        notes: '',
        categories: {cat: null},
        createdAt: '2026-12-21T00:00:00Z',
      );
      await store.addMany([book]);
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendationDetailPage(
            store: store,
            catalog: BookCatalog(inventaire(), interval: Duration.zero),
            book: book,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('recommendation-open-series')),
      );
      await tester.tap(
        find.byKey(const ValueKey('recommendation-open-series')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(RecommendationExpandPage), findsOneWidget);
      await fromCatalog(tester);
      // The book itself is on the shelf already: shown as written down.
      expect(find.text('записана · 1978'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('expand-section-wd:Q17065971')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('expand-tick-wd:Q4273418')));
      await tester.pump();
      expect(find.text('Добавить 1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('expand-add')));
      await tester.pumpAndSettle();
      final saved = await store.load();
      // Only the new book is added, into the book's folder; no stray
      // series record appears.
      expect(saved.books.map((b) => b.catalog.title), [
        'Ещё один великолепный МИФ',
        'МИФОуказания',
      ]);
      expect(saved.books.last.categories.keys, [cat]);
      expect(saved.books.every((b) => b.id.isNotEmpty && b.isBook), isTrue);

      await tester.ensureVisible(
        find.byKey(const ValueKey('recommendation-open-author')),
      );
      await tester.tap(
        find.byKey(const ValueKey('recommendation-open-author')),
      );
      await tester.pumpAndSettle();
      await fromCatalog(tester);
      expect(
        find.byKey(const ValueKey('expand-section-wd:Q17065971')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
