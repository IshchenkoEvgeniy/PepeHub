import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/shelf_status.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/pdf_page_step.dart';
import 'package:pepehub/reader/reader_bookmarks.dart';
import 'package:pepehub/reader/reader_layout.dart';
import 'package:pepehub/reader/reader_page.dart';
import 'package:pepehub/reader/reader_viewport.dart';
import 'package:pepehub/reader/reading_activity.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/text_book.dart';
import 'package:pepehub/ui/reading_book_page.dart';

import 'support/reader_controls.dart';

void main() {
  Future<void> withReader(
    WidgetTester tester,
    String mode,
    Future<void> Function(
      Repository repo,
      LocalAsset asset,
      Future<void> Function() settle,
    )
    body, {
    Future<void> Function(Repository repo, LocalAsset asset)? prepare,
    int paragraphs = 20,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.size = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    late Directory temp;
    late AppDatabase db;
    late Repository repo;
    late LocalAsset asset;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('reading-finish-');
      db = AppDatabase(NativeDatabase.memory());
      repo = Repository(db);
      await repo.setMeta('reader:appearance', jsonEncode({'mode': mode}));
      final source = File('${temp.path}/book.txt');
      await source.writeAsString(
        List.generate(
          paragraphs,
          (i) => 'Абзац $i. ${'Море было спокойным, и мы плыли дальше. ' * 6}',
        ).join('\n\n'),
      );
      final store = AssetStore(repo, Directory('${temp.path}/managed'));
      asset = await store.importBook(XFile(source.path));
      await ReadingLibrary(repo).index(store, asset);
      await prepare?.call(repo, asset);
    });
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      MaterialApp(
        home: ReaderPage(repository: repo, asset: asset),
      ),
    );
    await settle();
    try {
      await body(repo, asset, settle);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await settle();
      await tester.runAsync(() async {
        await db.close();
        await temp.delete(recursive: true);
      });
    }
  }

  for (final mode in ['pages', 'scroll']) {
    testWidgets('a book read to the end by swipes is finished ($mode)', (
      tester,
    ) async {
      await withReader(tester, mode, (repo, asset, settle) async {
        final area = tester.getRect(find.byType(ReaderViewport).first);
        for (var i = 0; i < 40; i++) {
          await (mode == 'pages'
              ? tester.dragFrom(
                  Offset(area.right - 20, area.center.dy),
                  Offset(-area.width * .7, 0),
                )
              : tester.dragFrom(area.center, const Offset(0, -350)));
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump(const Duration(milliseconds: 500));
        }
        await settle();
        final fraction = await tester.runAsync(() async {
          final library = ReadingLibrary(repo);
          return readingFraction(
            await library.value('reading-index:${asset.hash}'),
            await library.value('reader:${asset.hash}'),
          );
        });
        expect(fraction, 1);
      });
    });
  }

  testWidgets('a bookmark at the end of the book is on the screen', (
    tester,
  ) async {
    await withReader(tester, 'scroll', (repo, asset, settle) async {
      final area = tester.getRect(find.byType(ReaderViewport).first);
      final dynamic state = tester.state(find.byType(ReaderPage));
      final length = (state.document as ReaderDocument).texts.single.length;
      for (var i = 0; i < 80 && state.offset != length; i++) {
        await tester.dragFrom(area.center, const Offset(0, -350));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 500));
      }
      await settle();
      expect(state.offset, length);
      await tapReaderControl(tester, find.byTooltip('Сохранить закладку'));
      await settle();
      final saved = (await tester.runAsync(
        () => ReaderBookmarkStore(repo, asset.hash).list(),
      ))!.single;
      expect(saved.offset, lessThan(length));
      expect(
        find.byKey(const ValueKey('reader-page-bookmark')),
        findsOneWidget,
      );
    });
  });

  testWidgets('a text that fits the screen is finished by a swipe', (
    tester,
  ) async {
    await withReader(tester, 'scroll', paragraphs: 1, (
      repo,
      asset,
      settle,
    ) async {
      final area = tester.getRect(find.byType(ReaderViewport).first);
      for (var i = 0; i < 2; i++) {
        await tester.dragFrom(area.center, const Offset(0, -300));
        await settle();
      }
      final fraction = await tester.runAsync(() async {
        final library = ReadingLibrary(repo);
        return readingFraction(
          await library.value('reading-index:${asset.hash}'),
          await library.value('reader:${asset.hash}'),
        );
      });
      expect(fraction, 1);
    });
  });

  testWidgets('a quote without a place does not break the reader panel', (
    tester,
  ) async {
    await withReader(
      tester,
      'pages',
      (repo, asset, settle) async {
        await showReaderControls(tester);
        await settle();
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
      },
      prepare: (repo, asset) async {
        await repo.setMeta(
          'reader-layout-version:${asset.hash}',
          '$currentBookLayout',
        );
        await ReadingLibrary(repo).saveNote(
          ReadingNote(
            id: 'n',
            bookId: asset.bookId,
            hash: asset.hash,
            bookTitle: 'Книга',
            chapterTitle: 'Глава',
            quote: 'Цитата',
            comment: '',
            color: 'yellow',
            updated: '2026-01-01T00:00:00Z',
            chapter: -1,
            start: 0,
            end: 0,
          ),
        );
      },
    );
  });

  group('a manual mark', () {
    late AppDatabase db;
    late Repository repo;
    late ReadingLibrary library;
    late LibraryRecord book;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repository(db);
      library = ReadingLibrary(repo);
      await repo.addBook('Книга', 'Автор', 'txt');
      book = (await repo.records('book')).single;
    });
    tearDown(() => db.close());

    Future<void> read(int from, int to, {bool jump = false}) async {
      var now = DateTime(2026, 12, 1, 10);
      final activity = ReadingActivity(
        repo,
        bookId: book.id,
        hash: 'h',
        length: 1000,
        clock: () => now,
      );
      await activity.start(from, runTimer: false);
      now = now.add(const Duration(seconds: 30));
      activity.move(to, jump: jump);
      await activity.close();
    }

    Future<Map> overrides() async =>
        (await library.value('reading-book:${book.id}'))['overrides'] as Map;

    test('«new» gives way once the book is read on', () async {
      await setShelfStatus(repo, book, 'planned');
      await read(0, 500, jump: true);
      expect((await overrides())['status'], 'planned');
      await read(0, 500);
      expect((await overrides()).containsKey('status'), isFalse);
    });

    test('a mark given way leaves no date of the former reading', () async {
      await read(0, 1000);
      await setShelfStatus(repo, book, 'finished');
      book = (await repo.record(book.id))!;
      // The book page writes only its own fields.
      await library.saveDetails(book.id, {
        'status': 'planned',
        'finishedAt': null,
      });
      await read(0, 500);
      expect((await overrides()).containsKey('status'), isFalse);
      expect(
        (await library.value('reading-dates:${book.id}'))['finishedAt'],
        isNull,
      );
      final payload = (await repo.record(book.id))!.payload!;
      expect(payload['status'], 'planned');
      expect(payload['finishedAt'], isNull);
    });

    test('the end reached in haste counts once it is stayed on', () async {
      for (final (seconds, finished) in [(1, false), (30, true)]) {
        var now = DateTime(2026, 12, 1, 10);
        final activity = ReadingActivity(
          repo,
          bookId: book.id,
          hash: 'h$seconds',
          length: 1000,
          clock: () => now,
        );
        await activity.start(0, runTimer: false);
        now = now.add(const Duration(seconds: 30));
        activity.move(900);
        now = now.add(const Duration(seconds: 1));
        activity.move(1000);
        now = now.add(Duration(milliseconds: seconds * 1000 - 500));
        await activity.close();
        expect(activity.reachedEnd, finished, reason: '$seconds s');
      }
    });

    test('pages without text count as reading and can be finished', () async {
      await setShelfStatus(repo, book, 'planned');
      var now = DateTime(2026, 12, 1, 10);
      final activity = ReadingActivity(
        repo,
        bookId: book.id,
        hash: 'scan',
        length: 0,
        clock: () => now,
      );
      await activity.start(0, runTimer: false);
      now = now.add(const Duration(seconds: 30));
      activity.move(0, chapterEnded: true);
      await activity.checkpoint();
      expect((await overrides()).containsKey('status'), isFalse);
      activity.finish();
      await activity.close();
      expect(
        (await library.value('reading-dates:${book.id}'))['finishedAt'],
        isNotNull,
      );
    });

    testWidgets('«finished» in the book page sets the date', (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 100 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(done(), isTrue);
      }

      Future<void> mark(String label) async {
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            home: ReadingBookPage(repository: repo, book: book),
          ),
        );
        final dynamic state = tester.state(find.byType(ReadingBookPage));
        await until(() => !(state.loading as bool));
        await tester.tap(find.byKey(const ValueKey('book-status')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
        // The mark is saved at once, without a separate button.
        await until(
          () => find.text(label).evaluate().length == 1 && state.error == null,
        );
      }

      await mark('Завершена');
      var saved = (await tester.runAsync(overrides))!;
      expect(saved['status'], 'finished');
      expect(saved['finishedAt'], isNotNull);
      expect(
        (await tester.runAsync(() => repo.record(book.id)))!.payload!['status'],
        'finished',
      );
      await mark('В планах');
      saved = (await tester.runAsync(overrides))!;
      expect(saved['finishedAt'], isNull);
      await tester.pumpWidget(const SizedBox());
    });

    test('«started» stays until the end, which sets the date', () async {
      await setShelfStatus(repo, book, 'active');
      await read(0, 500);
      expect((await overrides())['status'], 'active');
      await read(500, 1000);
      expect((await overrides()).containsKey('status'), isFalse);
      expect((await overrides()).containsKey('finishedAt'), isFalse);
      expect(
        (await library.value('reading-dates:${book.id}'))['finishedAt'],
        isNotNull,
      );
    });

    test('«abandoned» is the reader\'s decision and stays', () async {
      await setShelfStatus(repo, book, 'abandoned');
      await read(0, 1000);
      expect((await overrides())['status'], 'abandoned');
    });

    test('«finished» has a date and «new» drops it', () async {
      await setShelfStatus(repo, book, 'finished');
      expect((await overrides())['finishedAt'], isNotNull);
      book = (await repo.record(book.id))!;
      expect(book.payload!['finishedAt'], isNotNull);
      await setShelfStatus(repo, book, 'planned');
      expect((await overrides())['finishedAt'], isNull);
      expect((await repo.record(book.id))!.payload!['finishedAt'], isNull);
    });
  });

  test('a PDF page taller than the screen is read before the next one', () {
    const page = Rect.fromLTWH(10, 100, 500, 1000);
    Rect screen(double top) => Rect.fromLTWH(0, top, 520, 450);
    expect(pdfScreenStep(screen(92), page), closeTo(92 + 405, 1));
    // The last step shows the end of the page, not the next one.
    expect(pdfScreenStep(screen(497), page), closeTo(650, 1));
    expect(pdfScreenStep(screen(650), page), isNull);
    expect(pdfScreenStep(screen(658), page), isNull);
    expect(pdfScreenStep(screen(650), page, back: true), closeTo(245, 1));
    expect(pdfScreenStep(screen(245), page, back: true), closeTo(100, 1));
    expect(pdfScreenStep(screen(100), page, back: true), isNull);
    // A page that fits is turned at once.
    expect(pdfScreenStep(const Rect.fromLTWH(0, 0, 900, 1300), page), isNull);
  });
}
