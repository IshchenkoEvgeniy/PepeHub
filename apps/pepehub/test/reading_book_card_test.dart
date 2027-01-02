import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/shelf_status.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_plan.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/ui/reading_book_page.dart';

import 'support/flutter_fonts.dart';
import 'video_player_tools_widget_test.dart' show ready;

void main() {
  test('a book left halfway is not offered to the library as finished', () {
    expect(libraryStatusForShelf('active'), 'paused');
    expect(libraryStatusForShelf('paused'), 'paused');
    expect(libraryStatusForShelf('abandoned'), 'abandoned');
    expect(libraryStatusForShelf('finished'), 'finished');
  });

  test('the forecast starts from the place in the book', () {
    final forecast = forecastReading(
      plan: const ReadingPlan(),
      bookId: 'b',
      hash: 'h',
      length: 1000,
      coverage: const [
        [0, 50],
        [600, 900],
      ],
      position: 400,
      sessions: const [],
      now: DateTime(2027),
    );
    expect(forecast.coveredChars, 700);
    expect(forecast.remainingChars, 300);
  });

  test('finished keeps the day the book was read to its end', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = Repository(db), library = ReadingLibrary(Repository(db));
    await repo.addBook('Книга', '', 'fb2');
    Future<LibraryRecord> book() async => (await repo.records('book')).single;
    final id = (await book()).id;
    Future<Object?> end() async =>
        ((await library.value('reading-book:$id'))['overrides']
            as Map)['finishedAt'];
    await library.update('reading-dates:$id', {
      'finishedAt': '2026-02-01T10:00:00.000Z',
    });
    await setShelfStatus(repo, await book(), 'finished');
    expect(await end(), '2026-02-01T10:00:00.000Z');
    // Read again and finished again: a new day.
    await setShelfStatus(repo, await book(), 'active');
    await setShelfStatus(repo, await book(), 'finished');
    expect(await end(), isNot('2026-02-01T10:00:00.000Z'));
  });

  for (final width in [360.0, 1280.0]) {
    testWidgets('book card shows progress, tabs and saves status at $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final repo = Repository(db);
      late LibraryRecord book;
      late LocalAsset asset;
      await tester.runAsync(() async {
        for (final entry in {
          'Manrope': 'assets/fonts/Manrope.ttf',
          'ReaderLora': 'assets/fonts/Lora.ttf',
          'Oswald': 'assets/fonts/Oswald.ttf',
          'CormorantGaramond': 'assets/fonts/CormorantGaramond.ttf',
          'Onest': 'assets/fonts/Onest.ttf',
          'ReaderLiterata': 'assets/fonts/Literata.ttf',
          'ReaderMerriweather': 'assets/fonts/Merriweather.ttf',
          'ReaderNotoSerif': 'assets/fonts/NotoSerif.ttf',
          'ReaderPTSerif': 'assets/fonts/PTSerif.ttf',
          'ReaderPTSans': 'assets/fonts/PTSans.ttf',
          'ReaderRoboto': 'assets/fonts/Roboto.ttf',
          'ReaderOpenSans': 'assets/fonts/OpenSans.ttf',
          'MaterialIcons': materialIconsFont,
        }.entries) {
          await (FontLoader(entry.key)..addFont(
                File(entry.value).readAsBytes().then(ByteData.sublistView),
              ))
              .load();
        }
        await repo.addBook('Лунный скульптор. Книга 38', 'Автор', 'fb2');
        book = (await repo.records('book')).single;
        await db.customStatement(
          'INSERT INTO local_assets(id,sha256,path,filename,bytes,book_id) '
          "VALUES('asset','h','C:/b.fb2','b.fb2',1,?)",
          [book.id],
        );
        asset = (await AssetStore(repo, Directory.systemTemp).list()).single;
        await repo.setMeta(
          'reading-index:h',
          jsonEncode({
            'title': 'Лунный скульптор. Книга 38',
            'length': 240000,
            'starts': [0],
            'lengths': [240000],
          }),
        );
        await repo.setMeta(
          'reader:h',
          jsonEncode({'chapter': 0, 'textOffset': 36000}),
        );
        final start = DateTime.now().subtract(const Duration(hours: 2));
        for (final (id, seconds) in [('long', 900), ('short', 12)]) {
          await repo.setMeta(
            'reading-session:$id',
            jsonEncode({
              'id': id,
              'bookId': book.id,
              'hash': 'h',
              'startedAt': start.toUtc().toIso8601String(),
              'speedVersion': 2,
              'speedActiveMs': seconds == 900 ? 900000 : 0,
              'speedChars': seconds == 900 ? 25500 : 0,
              'speedMoves': seconds == 900 ? 15 : 0,
              'spans': [
                {
                  'start': start.toUtc().toIso8601String(),
                  'end': start
                      .add(Duration(seconds: seconds))
                      .toUtc()
                      .toIso8601String(),
                },
              ],
            }),
          );
        }
      });
      final boundary = GlobalKey();
      var reads = 0;
      final chosen = <String>[];
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.data(Brightness.dark, style: AppStyle.mono),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(width == 360 ? 1.3 : 1)),
              child: child!,
            ),
            home: ReadingBookPage(
              repository: repo,
              book: book,
              asset: asset,
              onRead: (_) async => reads++,
              actions: () => const {
                'source': 'Источник и файл',
                'collections': 'Коллекции книги',
              },
              onAction: (id) async {
                chosen.add(id);
                return true;
              },
            ),
          ),
        ),
      );
      final dynamic state = tester.state(find.byType(ReadingBookPage));
      await ready(tester, () => !(state.loading as bool));
      await tester.pumpAndSettle();
      Future<void> shot(String name) => tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final file = File(
          'build/ui-review/book-card-$name-${width.toInt()}.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
      });

      expect(find.text('Продолжить · 15%'), findsOneWidget);
      // 204 000 characters at 1700 a minute.
      expect(find.text('Осталось ≈ 2 ч'), findsOneWidget);
      expect(find.text('Читаю'), findsOneWidget);
      await shot('overview');
      await tester.tap(find.byKey(const ValueKey('book-read')));
      await tester.pumpAndSettle();
      expect(reads, 1);

      Future<void> open(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        await shot(label);
      }

      await open('Статистика');
      expect(find.text('15 мин'), findsOneWidget);
      expect(find.text('12 с'), findsNothing);
      await open('Заметки');
      expect(find.textContaining('Пока пусто'), findsOneWidget);
      await open('О книге');
      await tester.ensureVisible(find.text('Источник и файл'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Источник и файл'));
      await tester.pumpAndSettle();
      expect(chosen, ['source']);

      await tester.ensureVisible(find.byKey(const ValueKey('book-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('book-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отложена').last);
      await tester.pumpAndSettle();
      await ready(tester, () => state.status == 'paused');
      final saved = await tester.runAsync(
        () => ReadingLibrary(repo).value('reading-book:${book.id}'),
      );
      expect((saved!['overrides'] as Map)['status'], 'paused');

      // A mark removed while the form is open does not come back on saving.
      await tester.runAsync(
        () => ReadingLibrary(repo).update('reading-book:${book.id}', {
          'overrides': {'series': 'Цикл'},
        }),
      );
      await tester.ensureVisible(find.text('Изменить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Изменить'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Название'),
        'Новое имя',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Сохранить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await ready(
        tester,
        () => !(state.saving as bool) && !(state.editing as bool),
      );
      final details = await tester.runAsync(
        () => ReadingLibrary(repo).value('reading-book:${book.id}'),
      );
      expect(details!['overrides'], {'series': 'Цикл', 'title': 'Новое имя'});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(db.close);
    });
  }
}
