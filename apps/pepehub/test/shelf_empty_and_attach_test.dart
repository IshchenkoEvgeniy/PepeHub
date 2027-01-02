import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/ui/library_page.dart';

import 'video_player_tools_widget_test.dart' show ready;

void main() {
  test('a file joins the card that had none, and only that one', () async {
    final temp = await Directory.systemTemp.createTemp('attach');
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      await temp.delete(recursive: true);
    });
    final repo = Repository(db);
    final assets = AssetStore(repo, Directory(p.join(temp.path, 'app')));
    await repo.addBook('Бумажная', 'Автор', 'epub');
    await repo.addBook('Другая', '', 'epub');
    final cards = {for (final b in await repo.records('book')) b.title: b.id};
    final file = XFile(
      (await File(p.join(temp.path, 'x.txt')).writeAsString('Текст')).path,
    );
    final asset = await assets.addBook(file, card: cards['Бумажная']);
    expect(asset.bookId, cards['Бумажная']);
    final card = (await repo.record(asset.bookId))!.payload!;
    expect(card['title'], 'Бумажная');
    expect(card['format'], 'txt');
    expect(await repo.records('book'), hasLength(2));
    await expectLater(
      assets.addBook(file, card: cards['Другая']),
      throwsStateError,
    );
    final second = XFile(
      (await File(p.join(temp.path, 'y.txt')).writeAsString('Иной')).path,
    );
    await expectLater(
      assets.addBook(second, card: cards['Бумажная']),
      throwsStateError,
    );
    expect(await assets.list(), hasLength(1));
  });

  testWidgets('an empty phone shelf offers a folder and a file; tools fit one '
      'row', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    final temp = Directory.systemTemp.createTempSync('empty-shelf');
    final key = GlobalKey();
    await tester.runAsync(() async {
      for (final font in {
        'Manrope': 'assets/fonts/Manrope.ttf',
        'Oswald': 'assets/fonts/Oswald.ttf',
        'Onest': 'assets/fonts/Onest.ttf',
      }.entries) {
        await (FontLoader(font.key)..addFont(
              File(font.value).readAsBytes().then(ByteData.sublistView),
            ))
            .load();
      }
      await repo.setMeta('library-section', 'reading');
    });
    Future<void> open() async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: LibraryPage(
              key: UniqueKey(),
              repository: repo,
              assets: AssetStore(repo, temp),
            ),
          ),
        ),
      );
    }

    Future<void> shot(String name) => tester.runAsync(() async {
      final image =
          await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory('build/ui-review').create(recursive: true);
      await File('build/ui-review/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await open();
    await ready(
      tester,
      () => find.byKey(const ValueKey('empty-folder')).evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('empty-file')), findsOneWidget);
    expect(find.byKey(const ValueKey('shelf-filters')), findsNothing);
    await shot('shelf-empty-phone');

    await tester.runAsync(() => repo.addBook('Бумажная', 'Автор', 'epub'));
    await open();
    await ready(tester, () => find.text('Бумажная').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    double y(String id) => tester.getCenter(find.byKey(ValueKey(id))).dy;
    expect((y('shelf-filters') - y('shelf-refresh')).abs(), lessThan(4));
    expect(find.textContaining('0.0%'), findsNothing);
    await shot('shelf-phone-tools');
    await tester.tap(find.text('Бумажная'));
    await ready(
      tester,
      () => find.text('Подключить файл').evaluate().isNotEmpty,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await db.close();
    temp.deleteSync(recursive: true);
  });
}
