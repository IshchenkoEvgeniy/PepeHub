import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/main.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/ui/recommendation_ai_panel.dart';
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
        MaterialApp(home: RecommendationsPage(store: store)),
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

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(home: RecommendationsPage(store: store)),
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

  testWidgets('a lone word is a book unless the shelf knows the author', (
    tester,
  ) async {
    mobile(tester);
    await store.addMany([record('Роджер Желязны', kind: 'author')]);
    await show(tester);
    for (final (word, kind) in [('Гиперион', 'book'), ('Желязны', 'author')]) {
      await tester.tap(find.byKey(const ValueKey('recommendation-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('quick-line')), word);
      await tester.pump();
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(ValueKey('quick-kind:$kind')))
            .selected,
        isTrue,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    }
  });

  RecommendedBook volume(String title, String cycle, int number) =>
      RecommendedBook(
        id: title,
        genres: const ['История'],
        catalog: CatalogBook(
          source: aiSource,
          sourceId: title,
          sourceUrl: '',
          data: {
            'title': title,
            'authors': ['Конн Иггульден'],
            'series': cycle,
            'seriesIndex': number,
          },
        ),
        notes: '',
        categories: const {},
        createdAt: '2026-12-25',
      );

  for (final (name, screen) in [
    ('phone', const Size(360, 1600)),
    ('wide', const Size(1300, 1600)),
  ]) {
    testWidgets('books keep their cycles and order on the shelf: $name', (
      tester,
    ) async {
      mobile(tester);
      tester.view.physicalSize = screen;
      await store.addMany([
        volume('Боги войны', 'Император', 4),
        volume('Врата Рима', 'Император', 1),
        volume('Волк равнин', 'Чингисхан', 1),
        volume('Кости холмов', 'Чингисхан', 3),
        volume('Нерон', 'Нерон', 1),
      ]);
      await show(tester);
      double top(String t) => tester.getTopLeft(card(t, 'История')).dy;
      double left(String t) => tester.getTopLeft(card(t, 'История')).dx;
      await tester.tap(
        find.byKey(const ValueKey('recommendation-group:История')),
      );
      await tester.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        expect(find.text('Император · 2'), findsOneWidget);
        expect(find.text('Цикл · Конн Иггульден'), findsNWidgets(2));
        // A lone volume says its cycle itself.
        expect(find.textContaining('Нерон, № 1'), findsOneWidget);
        expect(find.text('Вне циклов · 1'), findsOneWidget);
        expect(
          i == 0
              ? left('Врата Рима') < left('Боги войны')
              : top('Врата Рима') < top('Боги войны'),
          isTrue,
        );
        expect(top('Врата Рима'), lessThan(top('Волк равнин')));
        await tester.tap(find.byKey(const ValueKey('recommendation-view')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Император · 2'));
      await tester.pumpAndSettle();
      expect(card('Врата Рима', 'История'), findsNothing);
      expect(card('Волк равнин', 'История'), findsOneWidget);
      // A whole cycle is ticked at once.
      await tester.tap(find.byKey(const ValueKey('cycle-menu:Чингисхан')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Выбрать все'));
      await tester.pumpAndSettle();
      expect(find.text('Выбрано: 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an answer fills genres and cycles, only gaps and only ticked', (
    tester,
  ) async {
    mobile(tester);
    await store.addMany([
      record('Терри Пратчетт', kind: 'author'),
      record('Врата Рима', genres: ['Проза']),
      record('Неизвестное'),
    ]);
    await tester.pumpWidget(
      MaterialApp(home: RecommendationOrganizePage(store: store)),
    );
    await tester.pumpAndSettle();
    AiInbox.deliver(
      '{"books": ['
      '{"line": 1, "title": "Терри Пратчетт", "genres": ["Фэнтези"]},'
      '{"line": 2, "title": "Неизвестное", "genres": ["Ужасы"]},'
      '{"line": 3, "title": "Врата Рима", "author": "Конн Иггульден", "series": "Император", "number": 1, "genres": ["История"]}'
      '], "complete": true}',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Император, № 1'), findsOneWidget);
    expect((await store.load()).books.first.genres, isNull);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('organize:Неизвестное')),
        matching: find.byType(Checkbox),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Сохранить: 2'));
    await tester.pumpAndSettle();
    final saved = {for (final b in (await store.load()).books) b.id: b};
    expect(saved['Терри Пратчетт']!.genres, ['Фэнтези']);
    expect(saved['Неизвестное']!.genres, isNull);
    final rome = saved['Врата Рима']!;
    expect(rome.genres, ['Проза']);
    expect(rome.catalog.data['series'], 'Император');
    expect(rome.catalog.authors, ['Конн Иггульден']);
    expect(tester.takeException(), isNull);
  });
}
