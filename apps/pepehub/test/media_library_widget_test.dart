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
    // Folder rows carry the folder actions these tests use.
    await tester.runAsync(
      () => videos.repository.setMeta('media-grouping', 'folders'),
    );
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
    await tester.ensureVisible(find.byKey(const ValueKey('media-rating:9')));
    await tester.pumpAndSettle();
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
    await tester.ensureVisible(find.byKey(const ValueKey('media-rating:8')));
    await tester.pumpAndSettle();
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
  testWidgets('a folder of one season fills the series already in the '
      'library and keeps what the user wrote', (tester) async {
    await media.saveAll([
      for (final season in [1, 2, 3])
        mediaLibraryItem('series', {
          ...mediaDraftValues(
            'series',
            status: season == 1 ? 'finished' : mediaUnwatchedStatus,
          ),
          'title': 'Сезон $season',
          'series': 'Тьма',
          'seriesIndex': season,
          'pepehub_series_id': 'dark',
          'author': ['Баран бо Одар'],
          'genre': ['фантастика'],
          'notes': season == 2 ? 'Ждал продолжения' : '',
        }),
    ]);
    final item = await videos.addSources(
      title: 'Тьма. Сезон 2',
      root: 'D:/dark-2',
      sources: const [
        VideoSourceDraft('D:/dark-2/1.mkv', 'E1'),
        VideoSourceDraft('D:/dark-2/2.mkv', 'E2'),
      ],
    );
    for (final lesson in await videos.lessons(itemId: item.id)) {
      await videos.setLearningState(lesson, manualComplete: true);
    }
    await open(tester);
    await tester.tap(find.byKey(ValueKey('media-item-menu:${item.id}')));
    await settle(tester);
    await tester.tap(find.text('В библиотеку…'));
    await settle(tester);
    // The series is found by name, the season by the folder's title.
    expect(find.text('Тьма'), findsOneWidget);
    expect(find.textContaining('обновит сезон в библиотеке'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('media-series-season')))
          .controller!
          .text,
      '2',
    );
    await tester.tap(find.byKey(const ValueKey('media-series-add')));
    await settle(tester);
    expect(media.entries, hasLength(3), reason: 'no duplicate season');
    final second = media.cycleByKey('series-id:dark')!.part(2)!.item;
    expect(second.value('status'), 'finished');
    expect(second.value('progress'), 2);
    expect(second.value('notes'), 'Ждал продолжения');
    expect(second.value('author'), ['Баран бо Одар']);
    expect((await media.link(second.id))?.itemId, item.id);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('new seasons of a series take its details from the library', (
    tester,
  ) async {
    await media.save(
      mediaLibraryItem('anime', {
        ...mediaDraftValues('anime'),
        'title': 'Сезон 1',
        'series': 'Атака титанов',
        'seriesIndex': 1,
        'pepehub_series_id': 'aot',
        'author': ['Wit Studio'],
        'genre': ['экшен'],
        'originalTitle': 'Shingeki no Kyojin',
      }),
    );
    final item = await videos.addSources(
      title: 'Атака титанов',
      root: 'D:/aot',
      sources: const [
        VideoSourceDraft('D:/aot/1.mkv', 'E1', module: 'Сезон 1'),
        VideoSourceDraft('D:/aot/2.mkv', 'E1', module: 'Сезон 2'),
      ],
    );
    await open(tester);
    await tester.tap(find.byKey(ValueKey('media-item-menu:${item.id}')));
    await settle(tester);
    await tester.tap(find.text('В библиотеку…'));
    await settle(tester);
    expect(find.textContaining('новый сезон'), findsOneWidget);
    await tester.tap(find.text('Добавить (2)'));
    await settle(tester);
    final cycle = media.cycleByKey('series-id:aot')!;
    expect(cycle.entries, hasLength(2));
    final second = cycle.part(2)!.item;
    expect(second.mediaType, 'anime');
    expect(second.value('author'), ['Wit Studio']);
    expect(second.value('genre'), ['экшен']);
    expect(second.values['originalTitle'], 'Shingeki no Kyojin');
    expect(second.value('title'), 'Сезон 2');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a series is created in the library once, with its seasons', (
    tester,
  ) async {
    await media.local.setMeta('media-tab', 'library');
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('media-library-add')));
    await settle(tester);
    // «+» opens the card editor; a series with seasons is one button away.
    await tester.tap(find.byKey(const ValueKey('media-type:series')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('media-editor-whole-series')));
    await settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('media-series-title')),
      'Тьма',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Создатели'),
      'Баран бо Одар, Янтье Фризе',
    );
    await tester.enterText(
      find.byKey(const ValueKey('media-series-count')),
      '3',
    );
    await tester.enterText(
      find.byKey(const ValueKey('media-series-watched')),
      '1',
    );
    await tester.tap(find.byKey(const ValueKey('media-series-save')));
    await settle(tester);
    final cycle = media.cycles.single;
    expect(cycle.name, 'Тьма');
    expect(cycle.entries.map((e) => e.item.value('status')).toList()..sort(), [
      'finished',
      'unread',
      'unread',
    ]);
    expect(cycle.entries.first.item.value('author'), [
      'Баран бо Одар',
      'Янтье Фризе',
    ]);
    expect(find.textContaining('3 сезона'), findsOneWidget);

    // Shared details change for every season at once.
    await tester.tap(find.text('Тьма'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('media-cycle-edit')));
    await settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Жанры'),
      'фантастика, триллер',
    );
    await tester.tap(find.byKey(const ValueKey('media-series-save')));
    await settle(tester);
    for (final entry in media.cycles.single.entries) {
      expect(entry.item.value('genre'), ['фантастика', 'триллер']);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
