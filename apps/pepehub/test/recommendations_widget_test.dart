import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/main.dart';
import 'package:pepehub/recommendations/book_catalog.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/ui/recommendations_page.dart';

void main() {
  late AppDatabase db;
  late Repository repo;
  late RecommendationStore store;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repository(db);
    store = RecommendationStore(repo);
  });
  tearDown(() => db.close());

  void mobile(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// «+» opens the add sheet; then one of its actions.
  Future<void> add(WidgetTester tester, String action) async {
    await tester.tap(find.byKey(const ValueKey('recommendation-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pumpAndSettle();
  }

  BookCatalog emptyCatalog() => BookCatalog(
    MockClient((_) async => http.Response('{}', 200)),
    interval: Duration.zero,
  );

  testWidgets(
    'recommendations are a persistent app section and return to books',
    (tester) async {
      mobile(tester);
      await tester.pumpWidget(PepeHubApp(repository: repo));
      await tester.pumpAndSettle();
      // On a phone «Рекомендации» is behind «Ещё».
      await tester.tap(find.byKey(const ValueKey('nav:more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('nav-more:recommendations')));
      await tester.pumpAndSettle();
      expect(find.text('РЕКОМЕНДАЦИИ'), findsOneWidget);
      expect(await repo.meta('library-section'), 'recommendations');
      await tester.tap(find.byTooltip('Книги'));
      await tester.pumpAndSettle();
      expect(await repo.meta('library-section'), 'reading');
      await tester.pumpWidget(const SizedBox());
      await repo.setMeta('library-section', 'recommendations');
      await tester.pumpWidget(PepeHubApp(repository: repo));
      await tester.pumpAndSettle();
      expect(find.text('РЕКОМЕНДАЦИИ'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'manual card keeps note focus while keyboard changes and saves its folder',
    (tester) async {
      mobile(tester);
      final folder = await store.saveCategory('Советы');
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendationsPage(store: store, catalog: emptyCatalog()),
        ),
      );
      await tester.pumpAndSettle();
      await add(tester, 'Вручную');
      await tester.enterText(
        find.byKey(const ValueKey('recommendation-title')),
        'Мой будущий роман',
      );
      await tester.enterText(
        find.byKey(const ValueKey('recommendation-authors')),
        'Первый автор, Второй автор',
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('recommendation-notes')),
        220,
        scrollable: find
            .descendant(
              of: find.byType(RecommendationEditor),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.enterText(
        find.byKey(const ValueKey('recommendation-notes')),
        'Хочу прочитать',
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      await tester.pump();
      final note = tester.widget<TextFormField>(
        find.byKey(const ValueKey('recommendation-notes')),
      );
      expect(note.controller!.text, 'Хочу прочитать');
      expect(tester.binding.focusManager.primaryFocus?.hasFocus, isTrue);
      tester.view.viewInsets = FakeViewPadding.zero;
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final choose = find.descendant(
        of: find.byKey(const ValueKey('recommendation-field:folder')),
        matching: find.text('Выбрать'),
      );
      await tester.ensureVisible(choose);
      await tester.pumpAndSettle();
      await tester.tap(choose);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('recommendation-folder:Советы')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      final saved = (await store.load()).books.single;
      expect(saved.notes, 'Хочу прочитать');
      expect(saved.catalog.authors, ['Первый автор', 'Второй автор']);
      expect(saved.folder, folder);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'search loads metadata into a reviewable card before saving and preserves notes on enrichment',
    (tester) async {
      mobile(tester);
      await store.setSources({'openlibrary'});
      final client = MockClient(
        (request) async => http.Response(
          jsonEncode(
            request.url.path == '/search.json'
                ? {
                    'docs': [
                      {
                        'key': '/works/OL1W',
                        'title': 'Found book',
                        'author_name': ['Author'],
                      },
                    ],
                  }
                : {
                    'title': 'Found book',
                    'description': {'value': '<p>Book summary</p>'},
                    'subjects': ['Fantasy'],
                  },
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendationsPage(
            store: store,
            catalog: BookCatalog(client, interval: Duration.zero),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await add(tester, 'Найти через ИИ');
      await tester.enterText(find.byType(TextField), 'Found book');
      await tester.tap(find.text('Искать'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Found book'));
      await tester.pumpAndSettle();
      expect((await store.load()).books, isEmpty);
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('recommendation-description')),
            )
            .controller!
            .text,
        'Book summary',
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('recommendation-notes')),
        200,
        scrollable: find
            .descendant(
              of: find.byType(RecommendationEditor),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.enterText(
        find.byKey(const ValueKey('recommendation-notes')),
        'Друг посоветовал',
      );
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      // The search stays open with its results.
      expect(find.byType(RecommendationSearchPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      // «Fantasy» of the catalog is the shelf «Фэнтези».
      await tester.tap(
        find.byKey(const ValueKey('recommendation-group:Фэнтези')),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Found book').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Found book').last);
      await tester.pumpAndSettle();
      expect(find.byType(RecommendationDetailPage), findsOneWidget);
      await tester.ensureVisible(find.text('Изменить'));
      await tester.tap(find.text('Изменить'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('recommendation-title')),
        'Моё название',
      );
      await tester.tap(find.text('Заполнить пустые поля из источника'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('recommendation-title')),
            )
            .controller!
            .text,
        'Моё название',
      );
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      final saved = (await store.load()).books.single;
      expect(saved.catalog.title, 'Моё название');
      expect(saved.notes, 'Друг посоветовал');
      expect(tester.takeException(), isNull);
    },
  );

  RecommendedBook record(
    String title, {
    List<String>? genres,
    List<String> tags = const [],
    String kind = 'book',
    bool read = false,
  }) => RecommendedBook(
    id: title,
    kind: kind,
    genres: genres,
    tags: tags,
    read: read,
    catalog: CatalogBook(
      source: 'manual',
      sourceId: '',
      sourceUrl: '',
      data: {'title': title},
    ),
    notes: '',
    categories: const {},
    createdAt: '2026-12-25',
  );

  Finder card(String title, [String group = '*']) =>
      find.byKey(ValueKey('recommendation:$group:$title'));

  Future<void> show(WidgetTester tester, {BookCatalog? catalog}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RecommendationsPage(
          store: store,
          catalog: catalog ?? emptyCatalog(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('stacks open in place; search and filter show the finds', (
    tester,
  ) async {
    mobile(tester);
    tester.view.physicalSize = const Size(390, 1600);
    await store.addMany([
      record('Гиперион', genres: ['Фантастика'], tags: ['короткое']),
      record('Дюна', genres: ['Фантастика']),
      record('Желязны', kind: 'author'),
      record('Давнее', genres: ['Фантастика'], read: true),
    ]);
    await show(tester);
    final stack = find.byKey(const ValueKey('recommendation-group:Фантастика'));
    expect(card('Дюна', 'Фантастика'), findsNothing);
    await tester.tap(stack);
    await tester.pumpAndSettle();
    expect(card('Дюна', 'Фантастика'), findsOneWidget);
    expect(card('Давнее', 'Фантастика'), findsNothing);
    await tester.tap(stack);
    await tester.pumpAndSettle();
    expect(card('Дюна', 'Фантастика'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('recommendation-search')),
      'фант',
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('Найдено: 2'), findsOneWidget);
    expect(card('Желязны'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('recommendation-filter')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('recommendation-filter:tag:короткое')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Показать: 1'));
    await tester.pumpAndSettle();
    expect(card('Гиперион'), findsOneWidget);
    expect(card('Дюна'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a line with a tag is saved at once, a repeat is refused', (
    tester,
  ) async {
    mobile(tester);
    await show(tester);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byKey(const ValueKey('recommendation-add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('quick-line')),
        'Плоский мир #на-отпуск',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('уже есть в списке'), findsOneWidget);
    final saved = (await store.load()).books.single;
    expect(saved.catalog.title, 'Плоский мир');
    expect(saved.kind, 'book');
    expect(saved.tags, ['на-отпуск']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the catalog tells a one-word title from a surname', (
    tester,
  ) async {
    mobile(tester);
    await store.setSources({'openlibrary'});
    final client = MockClient(
      (request) async => http.Response(
        jsonEncode(
          request.url.host == 'inventaire.io'
              ? {'results': <Object>[]}
              : request.url.path == '/search.json'
              ? {
                  'docs': [
                    {
                      'key': '/works/OL1W',
                      'title': 'Гиперион',
                      'author_name': ['Дэн Симмонс'],
                    },
                  ],
                }
              : {
                  'title': 'Гиперион',
                  'subjects': ['Science fiction'],
                },
        ),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      ),
    );
    await show(tester, catalog: BookCatalog(client, interval: Duration.zero));
    await tester.tap(find.byKey(const ValueKey('recommendation-add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('quick-line')),
      'Гиперион',
    );
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(find.textContaining('Похоже, это'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('quick-save')));
    await tester.pumpAndSettle();
    final shelf = await store.load();
    expect(shelf.books.single.kind, 'book');
    expect(shelf.books.single.catalog.authors, ['Дэн Симмонс']);
    // The genre arrives with the full card, after the record is saved.
    expect(shelf.genresOf(shelf.books.single), ['Фантастика']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('many records change together, their own tags stay', (
    tester,
  ) async {
    mobile(tester);
    await store.addMany([
      record('Первая', tags: ['своё']),
      record('Вторая'),
    ]);
    await show(tester);
    await tester.tap(find.byKey(const ValueKey('recommendation-grouping:all')));
    await tester.pumpAndSettle();
    await tester.longPress(card('Первая'));
    await tester.pumpAndSettle();
    await tester.tap(card('Вторая'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Теги'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('recommendation-label-new')),
      'на отпуск',
    );
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();
    final books = {for (final b in (await store.load()).books) b.id: b.tags};
    expect(books, {
      'Первая': ['своё', 'на-отпуск'],
      'Вторая': ['на-отпуск'],
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('a wide window shows the record beside the grid', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await store.addMany([record('Дюна'), record('Желязны', kind: 'author')]);
    await show(tester);
    await tester.tap(find.byKey(const ValueKey('recommendation-grouping:all')));
    await tester.pumpAndSettle();
    await tester.tap(card('Дюна'));
    await tester.pumpAndSettle();
    expect(find.byType(RecommendationDetails), findsOneWidget);
    expect(find.byType(RecommendationDetailPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a list of thousands builds only what is seen', (tester) async {
    mobile(tester);
    // A large catalog is read and written on another isolate.
    await tester.runAsync(
      () => store.addMany([
        for (var i = 0; i < 3000; i++) record('Книга $i', genres: ['Проза']),
      ]),
    );
    await tester.runAsync(() async {
      await show(tester);
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
        if (find.textContaining('Проза').evaluate().isNotEmpty) break;
      }
    });
    await tester.tap(find.byKey(const ValueKey('recommendation-group:Проза')));
    await tester.pumpAndSettle();
    expect(
      find.byType(RecommendationCover, skipOffstage: false).evaluate().length,
      lessThan(40),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('sorting suggests genres and saves only the ticked ones', (
    tester,
  ) async {
    mobile(tester);
    await store.addMany([
      record('Терри Пратчетт', kind: 'author'),
      record('Неизвестный', kind: 'author'),
    ]);
    final client = MockClient((request) async {
      final q = request.url.queryParameters;
      final Object body = switch (request.url.path) {
        '/api/search' => {
          'results': [
            if (q['search'] == 'Терри Пратчетт')
              {'uri': 'wd:Q1', 'label': 'Терри Пратчетт'},
          ],
        },
        '/api/entities' => {
          'works': [
            {'uri': 'wd:Q2'},
          ],
          'series': <Object>[],
        },
        _ => {
          'entities': {
            'wd:Q2': {
              'claims': {
                'wdt:P136': ['wd:Q3'],
              },
            },
            'wd:Q3': {
              'labels': {'ru': 'фэнтези'},
            },
          },
        },
      };
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: RecommendationOrganizePage(
          store: store,
          catalog: BookCatalog(client, interval: Duration.zero),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('organize-suggest')));
    await tester.pumpAndSettle();
    expect(find.text('Фэнтези'), findsOneWidget);
    expect(find.textContaining('Каталог не знает жанр'), findsOneWidget);
    var shelf = await store.load();
    expect(shelf.books.every((b) => b.genres == null), isTrue);
    await tester.tap(find.text('Сохранить: 1'));
    await tester.pumpAndSettle();
    shelf = await store.load();
    expect(shelf.books.map((b) => b.genres), [
      ['Фэнтези'],
      null,
    ]);
    expect(tester.takeException(), isNull);
  });
}
