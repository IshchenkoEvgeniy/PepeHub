import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/ui/shelf_components.dart';
import 'package:pepehub/video/media_franchise.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/media_work_page.dart';
import 'package:pepehub/video/media_upcoming.dart';
import 'package:pepehub/video/video_library_page.dart';
import 'package:pepehub/video/video_playlists.dart';
import 'package:pepehub/video/video_repository.dart';

void main() {
  late AppDatabase db;
  late Repository local;
  late MediaLibrary media;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    local = Repository(db);
    media = MediaLibrary(local);
  });
  tearDown(() async {
    media.dispose();
    await db.close();
  });

  Future<void> show(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(MaterialApp(home: page));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> films(WidgetTester tester, Map<String, Object?> values) =>
      tester.runAsync(
        () => media.saveAll([
          for (var i = 0; i < 300; i++)
            mediaLibraryItem('movie', {
              ...mediaDraftValues('movie'),
              'title': 'Фильм $i',
              ...values,
            }),
        ]),
      );

  testWidgets('a large franchise builds only the rows in sight', (
    tester,
  ) async {
    await films(tester, {
      'pepehub_franchise': {'id': 'f', 'name': 'Большая'},
    });
    await show(tester, MediaFranchisePage(library: media, franchiseId: 'f'));
    expect(find.byType(MediaLibraryRow), findsWidgets);
    expect(
      find.byType(MediaLibraryRow, skipOffstage: false).evaluate().length,
      lessThan(60),
    );
  });

  testWidgets('the franchise editor lists a whole library lazily', (
    tester,
  ) async {
    await films(tester, const {});
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => editMediaFranchise(
            context,
            media,
            mediaFranchiseMembers(media).first,
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (find.textContaining('Показать всю').evaluate().isNotEmpty) {
      await tester.ensureVisible(find.textContaining('Показать всю'));
      await tester.tap(find.textContaining('Показать всю'));
      await tester.pumpAndSettle();
    }
    expect(find.byType(CheckboxListTile), findsWidgets);
    expect(
      find.byType(CheckboxListTile, skipOffstage: false).evaluate().length,
      lessThan(60),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long release schedule is built lazily', (tester) async {
    await films(tester, {'releaseDate': '2099-01-01', 'status': 'planned'});
    await show(tester, MediaUpcomingPage(library: media));
    final rows = find.byType(ListTile, skipOffstage: false);
    expect(find.textContaining('Фильм '), findsWidgets);
    expect(rows.evaluate().length, lessThan(60));
  });

  testWidgets('many playlists open in a lazy picker', (tester) async {
    final videos = VideoRepository(local);
    await tester.runAsync(() async {
      await videos.addSources(
        title: 'Видео',
        sources: const [VideoSourceDraft('C:/1.mp4', '1')],
      );
      for (var i = 0; i < 200; i++) {
        await videos.createPlaylist('Список $i', section: 'video');
      }
    });
    final lessons = (await tester.runAsync(videos.lessons))!;
    await show(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => addLessonsToPlaylist(context, videos, lessons),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Новый плейлист…'), findsOneWidget);
    expect(
      find.byType(ListTile, skipOffstage: false).evaluate().length,
      lessThan(60),
    );
  });

  testWidgets('a large list waits for a pause in typing', (tester) async {
    final videos = VideoRepository(local);
    await tester.runAsync(() async {
      await videos.addSources(
        title: 'Папка',
        sources: [
          for (var i = 0; i < 1200; i++)
            VideoSourceDraft('C:/f/$i.mp4', 'Ролик $i'),
        ],
      );
      await videos.addSources(
        title: 'Закат',
        single: true,
        sources: const [VideoSourceDraft('C:/sunset.mp4', 'Закат')],
      );
    });
    await show(
      tester,
      VideoLibraryPage(
        repository: videos,
        navigation: ShelfNavigation(
          current: PepeSection.video,
          onSelect: (_) {},
          onSettings: () {},
        ),
      ),
    );
    expect(find.text('Ролик 0'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Закат');
    await tester.pump();
    expect(find.text('Ролик 0'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Ролик 0'), findsNothing);
    expect(find.text('Закат'), findsWidgets);
  });
}
