import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/ui/shelf_components.dart';
import 'package:pepehub/video/video_library_page.dart';
import 'package:pepehub/video/video_repository.dart';

void main() {
  testWidgets(
    'the plain list shows a folder file by file and hides broken ones',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final videos = VideoRepository(Repository(db))
        ..fileReadable = (_) async => true;
      final item = await videos.addSources(
        title: 'Gold Rush',
        sources: const [
          VideoSourceDraft('/v/s09e14.ts', 'Gold Rush S09E14'),
          VideoSourceDraft('/v/s09e15.ts', 'Gold Rush S09E15'),
          VideoSourceDraft('/v/s09e16.mp4', 'Gold Rush S09E16'),
        ],
      );
      final lessons = await videos.lessons(itemId: item.id);
      final broken = lessons.firstWhere((l) => l.title.endsWith('E16'));
      await videos.markUnplayable(broken);
      expect(await videos.unplayable(lessons), {broken.id});

      await tester.pumpWidget(
        MaterialApp(
          home: VideoLibraryPage(
            repository: videos,
            navigation: ShelfNavigation(
              current: PepeSection.video,
              onSelect: (_) {},
              onSettings: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Files, not the folder.
      expect(find.text('Gold Rush S09E14'), findsOneWidget);
      expect(find.text('Gold Rush S09E15'), findsOneWidget);
      expect(find.text('Gold Rush S09E16'), findsNothing);
      expect(find.byKey(ValueKey('media-item:${item.id}')), findsNothing);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('media-broken')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Не открываются: 1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-broken')));
      await tester.pumpAndSettle();
      expect(find.text('Gold Rush S09E16'), findsOneWidget);
      await tester.tap(find.text('Вернуть'));
      await tester.pumpAndSettle();
      expect(await videos.unplayable(lessons), isEmpty);
      expect(find.byKey(const ValueKey('media-broken')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
