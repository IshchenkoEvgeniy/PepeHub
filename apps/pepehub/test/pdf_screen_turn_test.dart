import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/pdf_reader_page.dart';

import 'support/pdf_fixture.dart';
import 'video_player_tools_widget_test.dart' show ready;

void main() {
  final pdfium = Platform.environment['PEPEHUB_PDFIUM'];
  setUpAll(() {
    if (pdfium != null) {
      Pdfrx.pdfiumModulePath = pdfium;
      Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    }
  });

  testWidgets(
    'Page Down shows the rest of a tall PDF page before the next page',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late AppDatabase db;
      late Repository repo;
      late Directory root;
      late LocalAsset asset;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('pepe-pdf-turn-');
        db = AppDatabase(NativeDatabase.memory());
        repo = Repository(db);
        final file = File('${root.path}/tall.pdf');
        await file.writeAsBytes(manyPagePdf(3));
        asset = LocalAsset(
          id: 'pdf',
          bookId: 'pdf',
          filename: 'tall.pdf',
          path: file.path,
          hash: 'turn',
          bytes: await file.length(),
        );
      });
      dynamic state;
      Future<void> settle() async {
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: PdfReaderPage(repository: repo, asset: asset),
          ),
        );
        state = tester.state(find.byType(PdfReaderPage));
        await ready(tester, () => state.ready as bool);
        await settle();
        final controller = state.controller as PdfViewerController;
        // The page must not fit, or there is nothing to test.
        await controller.setZoom(
          Offset.zero,
          1000 / 420,
          duration: Duration.zero,
        );
        await controller.goToPage(pageNumber: 1, duration: Duration.zero);
        await settle();
        final sheet = controller.layout.pageLayouts.first;
        expect(controller.visibleRect.height, lessThan(sheet.height * .8));
        final top = controller.visibleRect.top;

        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await settle();
        expect(state.page, 1);
        expect(controller.visibleRect.top, greaterThan(top + 20));

        var presses = 1;
        while (state.page == 1 && presses < 10) {
          await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
          await settle();
          presses++;
        }
        expect(state.page, 2);
        expect(presses, lessThan(6));

        // Back again: the end of the first page.
        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
        await settle();
        expect(state.page, 1);
        expect(controller.visibleRect.bottom, closeTo(sheet.bottom, 4));

        // With the margins cut off, the text is the page: one press back.
        state.setState(() => state.cropMargins = true);
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await settle();
        expect(state.page, 2);
        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
        await settle();
        expect(state.page, 1);
        state.setState(() => state.cropMargins = false);

        // Forward from the end of the last page finishes the book, though
        // its text is not known.
        for (var i = 0; i < 20 && !(state.finished as bool); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
          await settle();
        }
        expect(state.page, 3);
        expect(state.finished, isTrue);
        expect(
          await tester.runAsync(() => repo.meta('reading-dates:pdf')),
          contains('finishedAt":"2'),
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        if (state != null) {
          var drained = false;
          Future.wait<void>([
            state.activityStart as Future<void>,
            state.writes as Future<void>,
          ]).then((_) async {
            await state.activity?.writes;
            drained = true;
          });
          await ready(tester, () => drained);
        }
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          await db.close();
          await root.delete(recursive: true);
        });
      }
    },
    skip: pdfium == null,
  );
}
