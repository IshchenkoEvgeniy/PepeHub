import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/ui/shelf_components.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/video_library_page.dart';
import 'package:pepehub/video/video_repository.dart';

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

void main() {
  late AppDatabase db;
  late VideoRepository videos;
  late MediaLibrary media;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.data(Brightness.dark),
        home: VideoLibraryPage(
          repository: videos,
          mediaLibrary: media,
          navigation: ShelfNavigation(
            current: PepeSection.video,
            onSelect: (_) {},
            onSettings: () {},
          ),
        ),
      ),
    );
    await settle(tester);
  }

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    videos = VideoRepository(repo);
    media = MediaLibrary(repo);
  });
  tearDown(() async {
    media.dispose();
    await db.close();
  });

  testWidgets('a film added by hand appears in the library with its rating', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('media-tab:library')));
    await settle(tester);
    expect(
      find.text('Здесь будут просмотренные фильмы, сериалы, аниме и курсы'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('media-library-add')));
    await settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Название'),
      'Начало',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Год выхода'),
      '2010',
    );
    await tester.tap(find.byKey(const ValueKey('media-rating:9')));
    await tester.tap(find.byKey(const ValueKey('media-editor-save')));
    await settle(tester);
    expect(find.text('Начало'), findsOneWidget);
    expect(find.textContaining('Фильм · 2010'), findsOneWidget);
    final card = media.archive.single.item;
    expect(card.value('rating'), 9);
    expect(card.value('status'), 'finished');
    expect(card.values['year'], 2010);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a series folder becomes a cycle of seasons from its history', (
    tester,
  ) async {
    final item = await videos.addSources(
      title: 'Тьма',
      root: 'D:/dark',
      sources: const [
        VideoSourceDraft('D:/dark/1.mkv', 'E1', module: 'Сезон 1'),
        VideoSourceDraft('D:/dark/2.mkv', 'E2', module: 'Сезон 1'),
        VideoSourceDraft('D:/dark/3.mkv', 'E1', module: 'Сезон 2'),
      ],
    );
    final lessons = await videos.lessons(itemId: item.id);
    for (final lesson in lessons.take(2)) {
      await videos.setLearningState(lesson, manualComplete: true);
    }
    // Some history: the unwatched season is part of the cycle, not a plan.
    final at = DateTime.now().toUtc().subtract(const Duration(days: 1));
    await videos.checkpoint(
      lesson: lessons.first,
      progress: VideoProgress(
        lessonId: lessons.first.id,
        mediaVersion: lessons.first.mediaVersion,
        positionMs: 10000,
        speed: 1,
        updatedAt: at,
      ),
      intervals: [
        VideoInterval(
          id: 'watched',
          sessionId: 's',
          lessonId: lessons.first.id,
          mediaVersion: lessons.first.mediaVersion,
          mode: VideoActivityMode.visual,
          startedAt: at,
          offsetMinutes: 0,
          startMs: 0,
          endMs: 10000,
          wallMs: 10000,
          speed: 1,
        ),
      ],
      durationMs: 60000,
    );
    await open(tester);
    await tester.tap(find.byKey(ValueKey('media-item-menu:${item.id}')));
    await settle(tester);
    await tester.tap(find.text('В библиотеку…'));
    await settle(tester);
    expect(find.text('Сезон 1'), findsOneWidget);
    expect(find.text('Сезон 2'), findsOneWidget);
    await tester.tap(find.text('Добавить (2)'));
    await settle(tester);
    final cards = media.archive.map((e) => e.item).toList()
      ..sort(
        (a, b) =>
            '${a.value('seriesIndex')}'.compareTo('${b.value('seriesIndex')}'),
      );
    expect(cards.map((c) => c.value('status')), ['finished', 'unread']);
    expect(cards.map((c) => c.value('series')).toSet(), {'Тьма'});
    expect(
      cards.map((c) => c.values['pepehub_series_id']).toSet(),
      hasLength(1),
    );
    expect(cards.first.value('total'), 2);
    expect(cards.first.value('progress'), 2);
    expect((await media.link(cards.first.id))?.itemId, item.id);

    await tester.tap(find.byKey(const ValueKey('media-tab:library')));
    await settle(tester);
    // One row for the cycle, its seasons inside.
    expect(find.text('Тьма'), findsOneWidget);
    expect(find.textContaining('2 сезона'), findsOneWidget);
    await tester.tap(find.text('Тьма'));
    await settle(tester);
    expect(find.text('Сезон 1'), findsOneWidget);
    expect(find.textContaining('Не просмотрено'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a planned film moves to the library once watched', (
    tester,
  ) async {
    await media.save(
      mediaLibraryItem('movie', {
        ...mediaDraftValues('movie', status: mediaPlannedStatus),
        'title': 'Дюна',
      }),
    );
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('media-tab:planned')));
    await settle(tester);
    await tester.tap(find.text('Дюна'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('media-work-watched')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('media-rating:8')));
    await tester.tap(find.byKey(const ValueKey('media-editor-save')));
    await settle(tester);
    expect(media.planned, isEmpty);
    expect(media.archive.single.item.value('status'), 'finished');
    expect(media.archive.single.item.value('rating'), 8);
    expect(media.archive.single.item.value('endDate'), isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('two thousand cards build only the rows on screen', (
    tester,
  ) async {
    await tester.runAsync(
      () => media.saveAll([
        for (var i = 0; i < 1500; i++)
          mediaLibraryItem('movie', {
            ...mediaDraftValues('movie'),
            'title': 'Фильм $i',
            'rating': i % 10 + 1,
          }),
        for (var s = 0; s < 100; s++)
          for (var season = 1; season <= 5; season++)
            mediaLibraryItem('series', {
              ...mediaDraftValues('series'),
              'title': 'Сезон $season',
              'series': 'Сериал $s',
              'seriesIndex': season,
              'pepehub_series_id': 'series-$s',
            }),
      ]),
    );
    await media.local.setMeta('media-tab', 'library');
    await open(tester);
    expect(find.text('Все · 1600'), findsOneWidget);
    expect(find.text('Сериалы · 100'), findsOneWidget);
    final rows = find.byKey(const ValueKey('media-row-probe'));
    expect(rows, findsNothing);
    expect(
      tester
          .widgetList(
            find.byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  ((w.key as ValueKey<String>).value.startsWith('media-row:')),
            ),
          )
          .length,
      lessThan(40),
    );
    await tester.pumpWidget(const SizedBox());
  });
}
