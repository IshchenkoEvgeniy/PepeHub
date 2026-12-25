import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show instantiateImageCodec;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/recommendations/book_catalog.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/ui/recommendation_ai_panel.dart';
import 'package:pepehub/ui/recommendation_expand_page.dart';
import 'package:pepehub/ui/recommendations_page.dart';
import 'package:pepehub/ui/web_cover.dart';

void main() {
  late AppDatabase db;
  late RecommendationStore store;
  String? clipboard;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = RecommendationStore(Repository(db));
    clipboard = null;
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') return {'text': clipboard};
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
  });
  tearDown(() => db.close());

  void view(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  // Open Library knows one of the two books.
  BookCatalog catalog() => BookCatalog(
    MockClient((request) async {
      if (request.url.host != 'openlibrary.org') {
        return http.Response('{}', 200);
      }
      return http.Response(
        jsonEncode({
          'docs': [
            {'key': '/works/OL1W', 'title': 'Nine Princes in Amber'},
          ],
        }),
        200,
      );
    }),
    interval: Duration.zero,
  );

  String answer({bool cut = false}) {
    final text = jsonEncode({
      'author': 'Роджер Желязны',
      'author_original': 'Roger Zelazny',
      'books': [
        {
          'title': 'Девять принцев Амбера',
          'original': 'Nine Princes in Amber',
          'series': 'Хроники Амбера',
          'number': 1,
          'year': 1970,
        },
        {'title': 'Выдуманная книга', 'original': 'No Such Book'},
      ],
      'complete': true,
    });
    return cut ? text.substring(0, text.length - 40) : text;
  }

  const zelazny = RecommendedBook(
    id: 'z',
    kind: 'author',
    catalog: CatalogBook(
      source: 'manual',
      sourceId: '',
      sourceUrl: '',
      data: {'title': 'Желязны'},
    ),
    notes: '',
    categories: {},
    createdAt: '2026-12-25',
  );

  testWidgets('an answer from the clipboard becomes the author\'s books', (
    tester,
  ) async {
    view(tester, const Size(360, 740));
    await store.saveBook(zelazny);
    Widget page(Key key) => MaterialApp(
      home: RecommendationExpandPage(
        key: key,
        store: store,
        catalog: catalog(),
        entry: zelazny,
      ),
    );
    await tester.pumpWidget(page(const ValueKey(1)));
    await tester.pumpAndSettle();
    clipboard = 'просто текст';
    await tester.tap(find.byKey(const ValueKey('ai-paste')));
    await tester.pumpAndSettle();
    expect(find.textContaining('нет книг в нужном виде'), findsOneWidget);

    clipboard = answer(cut: true);
    await tester.tap(find.byKey(const ValueKey('ai-paste')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Список неполный'), findsOneWidget);
    clipboard = answer();
    await tester.tap(find.byKey(const ValueKey('ai-paste')));
    await tester.pumpAndSettle();
    expect(find.byType(AiAskPanel), findsNothing);
    expect(find.text('Хроники Амбера · 1'), findsOneWidget);
    // Not in the catalogs: the user is asked to look twice.
    expect(find.textContaining('проверьте'), findsOneWidget);
    // A tap shows the book and closing it leaves the list as it was.
    await tester.tap(find.text('Девять принцев Амбера'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('preview-add')), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Хроники Амбера · 1'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey('expand-tick-nine princes in amber|желязны роджер'),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('expand-add')));
    await tester.pumpAndSettle();
    final saved = (await store.load()).books;
    expect(saved.map((b) => b.catalog.title), [
      'Роджер Желязны',
      'Девять принцев Амбера',
    ]);
    expect(saved.last.catalog.source, aiSource);
    // The entry was renamed: its answer opens again without asking.
    expect(await store.works('Роджер Желязны'), isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a book found by its description is chosen at once', (
    tester,
  ) async {
    view(tester, const Size(360, 640));
    CatalogBook? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => chosen = await Navigator.push<CatalogBook>(
              context,
              MaterialPageRoute(
                builder: (_) => RecommendationSearchPage(
                  store: store,
                  catalog: catalog(),
                  initialQuery: 'принцы и карты',
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // Shared to PepeHub instead of copied: the open panel takes it.
    expect(AiInbox.deliver('привет'), isFalse);
    expect(AiInbox.deliver(answer()), isTrue);
    await tester.pumpAndSettle();
    final row = find.text('Девять принцев Амбера');
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(chosen?.title, 'Девять принцев Амбера');
    expect(AiInbox.deliver(answer()), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a list of an author stays while its books are written down', (
    tester,
  ) async {
    view(tester, const Size(360, 740));
    String list(Iterable<int> numbers, {required bool complete}) => jsonEncode({
      'author': 'Конн Иггульден',
      'books': [
        for (final i in numbers)
          {
            'title': 'Книга $i',
            'original': 'Book $i',
            'series': i <= 5 ? 'Император' : 'Чингисхан',
            if (i == 4 || i == 5) 'subseries': 'Младшие',
            'number': i <= 5 ? i : i - 5,
            'about': 'О книге $i',
          },
      ],
      'complete': complete,
    });
    final opened = <String>[];
    Widget app({String query = '', Key? key}) => MaterialApp(
      key: key,
      home: Builder(
        builder: (context) => RecommendationSearchPage(
          store: store,
          catalog: catalog(),
          initialQuery: query,
          onWrite: (book) async {
            opened.add(book.title);
            await Navigator.push<void>(
              context,
              MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar())),
            );
          },
        ),
      ),
    );
    const question = 'все книги Конна Иггульдена по циклам';
    await tester.pumpWidget(app(query: question));
    await tester.pumpAndSettle();
    clipboard = list([1, 2, 6], complete: false);
    await tester.tap(find.byKey(const ValueKey('ai-paste')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Список неполный'), findsOneWidget);
    // The rest joins the part already here.
    clipboard = list([3, 4, 5, 7], complete: true);
    await tester.tap(find.byKey(const ValueKey('ai-paste')));
    await tester.pumpAndSettle();
    expect(find.text('Конн Иггульден · книг: 7'), findsOneWidget);
    expect(find.text('Император · 5'), findsOneWidget);
    expect(find.text('Цикл'), findsWidgets);

    Future<void> show(Finder what) async {
      await tester.scrollUntilVisible(
        what,
        120,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
    }

    // Looked at and closed, then opened as a card and closed: still here.
    await show(find.text('Книга 2'));
    await tester.tap(find.text('Книга 2'));
    await tester.pumpAndSettle();
    expect(find.text('О книге 2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('preview-edit')));
    await tester.pumpAndSettle();
    expect(opened, ['Книга 2']);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Книга 2'), findsOneWidget);

    // One at once, then a whole cycle.
    await tester.tap(find.text('Книга 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview-add')));
    await tester.pumpAndSettle();
    expect((await store.load()).books.single.catalog.title, 'Книга 2');
    await show(find.text('Младшие · 2'));
    expect(find.text('Подцикл'), findsOneWidget);
    await show(find.text('Чингисхан · 2'));
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('expand-section-ai:чингисхан')),
        matching: find.byType(Checkbox),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('search-add')));
    await tester.pumpAndSettle();
    expect((await store.load()).books, hasLength(3));

    // The page was closed: the answer is not lost, but another question
    // does not bring it back.
    await tester.pumpWidget(app(key: const ValueKey(2)));
    await tester.pumpAndSettle();
    expect(find.text(question), findsOneWidget);
    expect(find.text('Конн Иггульден · книг: 7'), findsOneWidget);
    await tester.pumpWidget(app(key: const ValueKey(3), query: 'Дюна'));
    await tester.pumpAndSettle();
    expect(find.textContaining('книг: 7'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an answer shared after its window was closed opens anew', (
    tester,
  ) async {
    view(tester, const Size(360, 740));
    final shared = ValueNotifier<String?>(answer());
    addTearDown(shared.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RecommendationsPage(
          store: store,
          catalog: catalog(),
          shared: shared,
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(find.text('Роджер Желязны · книг: 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a cover found while the editor is open is not lost', (
    tester,
  ) async {
    view(tester, const Size(1000, 1600));
    const book = RecommendedBook(
      id: 'b',
      catalog: CatalogBook(
        source: 'manual',
        sourceId: '',
        sourceUrl: '',
        data: {'title': 'Дюна'},
      ),
      notes: '',
      categories: {},
      createdAt: '2026-12-25',
    );
    await store.saveBook(book);
    final shelf = await store.load();
    await tester.pumpWidget(
      MaterialApp(
        home: RecommendationEditor(
          store: store,
          catalog: catalog(),
          shelf: shelf,
          book: shelf.books.single,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final cover = 'pepehub-cover:${'a' * 64}';
    await store.attachCovers({'b': (url: 'https://a.com/c.jpg', cover: cover)});
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect((await store.load()).books.single.savedCover, cover);
  });

  testWidgets('shared text opens the quick line already filled', (
    tester,
  ) async {
    view(tester, const Size(360, 740));
    final shared = ValueNotifier<String?>('Гиперион\nhttps://t.me/b/1');
    addTearDown(shared.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RecommendationsPage(
          store: store,
          catalog: catalog(),
          shared: shared,
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(find.text('Гиперион'), findsOneWidget);
    expect(find.text('https://t.me/b/1'), findsOneWidget);
    expect(shared.value, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a picture from the clipboard is shown before it is chosen', (
    tester,
  ) async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
    );
    Uint8List? chosen;
    Uint8List? picture = utf8.encode('<html>');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WebCoverPanel(
            query: () => 'Гиперион',
            client: MockClient((_) async => http.Response('', 404)),
            picture: () async => picture,
            onChosen: (bytes) async => chosen = bytes,
          ),
        ),
      ),
    );
    Future<void> paste() async {
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('web-cover-paste')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
    }

    await paste();
    expect(
      find.textContaining('на страницу, а не на картинку'),
      findsOneWidget,
    );
    picture = png;
    await paste();
    expect(chosen, isNull);
    await tester.tap(find.byKey(const ValueKey('web-cover-choose')));
    await tester.pump();
    expect(chosen, png);
  });

  test('copied links of pictures are understood', () {
    expect(
      copiedPicture(
        'https://www.google.com/imgres?imgurl=http%3A%2F%2Fa.com%2Fc.jpg&w=1',
      )?.uri.toString(),
      'https://a.com/c.jpg',
    );
    expect(
      copiedPicture('https://a.com/c.jpg')?.uri.toString(),
      'https://a.com/c.jpg',
    );
    expect(copiedPicture('data:image/png;base64,AQID')?.bytes, [1, 2, 3]);
    expect(copiedPicture('Гиперион'), isNull);
    expect(copiedPicture('file:///C:/secret.png'), isNull);
    expect(coverSearchUri('Дюна').queryParameters['q'], 'Дюна обложка');
  });

  test('a Windows bitmap becomes a file the decoder reads', () async {
    // 1x1, 32 bits, with the three colour masks browsers add.
    final dib = ByteData(40 + 12 + 4)
      ..setUint32(0, 40, Endian.little)
      ..setInt32(4, 1, Endian.little)
      ..setInt32(8, 1, Endian.little)
      ..setUint16(12, 1, Endian.little)
      ..setUint16(14, 32, Endian.little)
      ..setUint32(16, 3, Endian.little)
      ..setUint32(20, 4, Endian.little)
      ..setUint32(40, 0xff0000, Endian.little)
      ..setUint32(44, 0xff00, Endian.little)
      ..setUint32(48, 0xff, Endian.little)
      ..setUint32(52, 0xff336699, Endian.little);
    final file = bitmapFile(dib.buffer.asUint8List());
    expect(ByteData.sublistView(file).getUint32(10, Endian.little), 66);
    final codec = await instantiateImageCodec(file);
    expect((await codec.getNextFrame()).image.width, 1);
  });
}
