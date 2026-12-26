import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/cover_sync.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/ui/shelf_components.dart';
import 'package:pepehub/video/media_cover_frames.dart';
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

/// A [width]×[height] PNG, left half red and right half blue.
Future<Uint8List> twoColorPng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width / 2, height.toDouble()),
    Paint()..color = const Color(0xFFFF0000),
  );
  canvas.drawRect(
    Rect.fromLTWH(width / 2, 0, width / 2, height.toDouble()),
    Paint()..color = const Color(0xFF0000FF),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

/// Size and middle pixel (RGBA) of a PNG.
Future<(int, int, List<int>)> inspectPng(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final w = image.width, h = image.height;
  final at = ((h ~/ 2) * w + w ~/ 2) * 4;
  final pixel = data!.buffer.asUint8List().sublist(at, at + 4);
  image.dispose();
  codec.dispose();
  return (w, h, pixel);
}

class FakeFrames implements MediaFrameDecoder {
  final Uint8List png;
  final requests = <(String, int)>[];
  bool closed = false;
  FakeFrames(this.png);
  @override
  Future<Uint8List?> frame(VideoLesson lesson, int positionMs) async {
    requests.add((lesson.title, positionMs));
    return png;
  }

  @override
  Future<void> close() async => closed = true;
}

VideoLesson lesson(String id, int? duration) => VideoLesson(
  id: id,
  itemId: 'item',
  title: id,
  module: '',
  source: 'D:/v/$id.mkv',
  mediaVersion: '1',
  ordinal: 0,
  durationMs: duration,
);

void main() {
  group('frames for a cover', () {
    test('one film gives frames spread past its intro and credits', () {
      final spots = mediaFrameSpots([lesson('film', 100000)]);
      expect(spots, hasLength(12));
      final at = [for (final s in spots) s.positionMs];
      expect(at.toSet(), hasLength(12));
      expect(at.every((ms) => ms >= 6000 && ms <= 94000), isTrue);
      expect(at, orderedEquals([...at]..sort()));
      // «Другие кадры» shows other moments.
      final next = [
        for (final s in mediaFrameSpots([lesson('film', 100000)], round: 1))
          s.positionMs,
      ];
      expect(next.toSet().intersection(at.toSet()), isEmpty);
    });

    test('a season gives frames from all of its episodes', () {
      final episodes = [for (var i = 1; i <= 4; i++) lesson('e$i', 60000)];
      final spots = mediaFrameSpots(episodes);
      expect({for (final s in spots) s.lesson.id}, {'e1', 'e2', 'e3', 'e4'});
      final many = [for (var i = 1; i <= 30; i++) lesson('e$i', 60000)];
      final spread = {for (final s in mediaFrameSpots(many)) s.lesson.id};
      expect(spread, hasLength(12));
      expect(spread, containsAll(['e1', 'e28']));
      // A file of unknown length still gives a moment.
      expect(mediaFrameSpots([lesson('x', null)]).first.positionMs, 36000);
    });

    testWidgets('the poster is a 2:3 part of the frame the slider chooses', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final frame = await twoColorPng(160, 90);
        final left = await inspectPng(await mediaPosterCrop(frame, 0));
        expect((left.$1, left.$2), (60, 90));
        expect(left.$3.take(3), [255, 0, 0]);
        final right = await inspectPng(await mediaPosterCrop(frame, 1));
        expect((right.$1, right.$2), (60, 90));
        expect(right.$3.take(3), [0, 0, 255]);
        // A portrait frame keeps its middle.
        final tall = await inspectPng(
          await mediaPosterCrop(await twoColorPng(60, 200), .5),
        );
        expect((tall.$1, tall.$2), (60, 90));
      });
    });
  });

  group('media library', () {
    late AppDatabase db;
    late VideoRepository videos;
    late MediaLibrary media;
    late Directory temp;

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
      temp = Directory.systemTemp.createTempSync('media-frames-');
      media = MediaLibrary(repo, assets: AssetStore(repo, temp));
    });
    tearDown(() async {
      media.dispose();
      await db.close();
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });

    Future<void> seed() async {
      await media.saveAll([
        for (final title in ['Начало', 'Дюна', 'Престиж'])
          mediaLibraryItem('movie', {
            ...mediaDraftValues('movie', status: 'finished'),
            'title': title,
          }),
        for (var season = 1; season <= 2; season++)
          mediaLibraryItem('series', {
            ...mediaDraftValues('series', status: 'finished'),
            'title': 'Сезон $season',
            'series': 'Тьма',
            'seriesIndex': season,
            'pepehub_series_id': 'dark',
          }),
      ]);
    }

    String idOf(String title) =>
        media.entries.firstWhere((e) => e.item.title == title).item.id;

    testWidgets('several cards and a whole series change at once', (
      tester,
    ) async {
      await seed();
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('media-tab:library')));
      await settle(tester);

      // A long press starts the choice, taps add rows to it.
      await tester.longPress(find.text('Начало'));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('media-library-selection')),
        findsOneWidget,
      );
      await tester.tap(find.text('Дюна'));
      await tester.tap(find.text('Тьма'));
      await tester.pump();
      expect(find.text('Выбрано: 3'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('media-batch-pin')));
      await settle(tester);
      bool favorite(String id) =>
          isMediaPinned(media.entries.firstWhere((e) => e.item.id == id).item);
      expect(favorite(idOf('Начало')), isTrue);
      expect(favorite(idOf('Дюна')), isTrue);
      expect(favorite(idOf('Престиж')), isFalse);
      // Both seasons of the chosen series.
      expect(
        media.cycle('series-id:dark').every((e) => favorite(e.item.id)),
        isTrue,
      );
      // Pinned rows are marked and stand above the others.
      expect(
        find.byKey(ValueKey('media-row-pinned:${idOf('Начало')}')),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.text('Престиж')).dy,
        greaterThan(tester.getTopLeft(find.text('Начало')).dy),
      );
      expect(
        find.byKey(const ValueKey('media-library-selection')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('media-select')));
      await tester.pump();
      await tester.tap(find.text('Тьма'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('media-batch-status')));
      await settle(tester);
      await tester.tap(find.text('Брошено').last);
      await settle(tester);
      expect(media.cycle('series-id:dark').map((e) => e.item.value('status')), [
        'abandoned',
        'abandoned',
      ]);

      await tester.tap(find.byKey(const ValueKey('media-select')));
      await tester.pump();
      await tester.tap(find.byTooltip('Выбрать все'));
      await tester.pump();
      expect(find.text('Выбрано: 4'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-batch-delete')));
      await settle(tester);
      expect(media.archive, isEmpty);
      expect(media.trash, hasLength(5));
      expect(find.text('В корзине: 5 карточек'), findsOneWidget);
      await tester.tap(find.text('Вернуть'));
      await settle(tester);
      expect(media.archive, hasLength(5));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('chosen plans move to the library together', (tester) async {
      await media.saveAll([
        for (final title in ['Дюна', 'Чужой'])
          mediaLibraryItem('movie', {
            ...mediaDraftValues('movie', status: mediaPlannedStatus),
            'title': title,
          }),
      ]);
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('media-tab:planned')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-select')));
      await tester.pump();
      await tester.tap(find.byTooltip('Выбрать все'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('media-batch-watched')));
      await settle(tester);
      expect(media.planned, isEmpty);
      expect(
        media.archive.map((e) => e.item.value('status')),
        everyElement('finished'),
      );
      expect(
        media.archive.map((e) => e.item.value('endDate')),
        everyElement(isNotNull),
      );
      // Rated right away: not a part of the mark that is taken back.
      await media.setRating([idOf('Дюна')], 9);
      await tester.tap(find.text('Вернуть'));
      await settle(tester);
      expect(media.planned, hasLength(2));
      for (final field in ['endDate', 'startDate']) {
        expect(
          media.planned.map((e) => e.item.value(field)),
          everyElement(isNull),
        );
      }
      expect(media.byId(idOf('Дюна'))!.item.value('rating'), 9);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a frame of the card\'s files becomes its cover', (
      tester,
    ) async {
      final png = (await tester.runAsync(() => twoColorPng(320, 180)))!;
      final frames = FakeFrames(png);
      media.videoFiles = MediaVideoFiles(videos, decoder: () => frames);
      final item = await videos.addSources(
        title: 'Начало',
        root: 'D:/inception',
        sources: const [
          VideoSourceDraft(
            'D:/inception/film.mkv',
            'Начало',
            durationMs: 8880000,
          ),
        ],
      );
      final card = await media.save(
        mediaLibraryItem('movie', {
          ...mediaDraftValues('movie', status: 'finished'),
          'title': 'Начало',
        }),
      );
      await media.setLink(card.id, MediaLibraryLink(item.id));
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('media-tab:library')));
      await settle(tester);
      await tester.tap(find.text('Начало').last);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-work-edit')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-cover-menu')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-cover-frame')));
      await settle(tester);

      expect(find.text('Кадр для обложки'), findsOneWidget);
      expect(frames.requests, hasLength(12));
      expect(frames.requests.every((r) => r.$2 > 0 && r.$2 < 8880000), isTrue);
      expect(find.byKey(const ValueKey('media-frame-done')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('media-frame:3')));
      await tester.pump();
      await tester.drag(
        find.byKey(const ValueKey('media-frame-shift')),
        const Offset(-400, 0),
      );
      await tester.pump();
      await tester.runAsync(
        () => tester.tap(find.byKey(const ValueKey('media-frame-done'))),
      );
      // Cropping and saving decode real images: wait for them, however
      // busy the machine is.
      for (var i = 0; i < 100 && frames.closed == false; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await settle(tester);
      expect(find.text('Кадр для обложки'), findsNothing);
      expect(frames.closed, isTrue);

      await tester.tap(find.byKey(const ValueKey('media-editor-save')));
      await settle(tester);
      final saved = media.entries.single.item;
      final hash = CoverSync.referenceHash(saved.value('cover'));
      expect(hash, isNotNull);
      final cover = File(media.covers!.path(hash!));
      expect(cover.existsSync(), isTrue);
      final poster = (await tester.runAsync(
        () => inspectPng(cover.readAsBytesSync()),
      ))!;
      // 2:3 cut from the left (red) edge of a 16:9 frame.
      expect((poster.$1, poster.$2), (120, 180));
      expect(poster.$3.take(3), [255, 0, 0]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a card without files finds a folder of its name', (
      tester,
    ) async {
      final frames = FakeFrames(Uint8List(0));
      media.videoFiles = MediaVideoFiles(videos, decoder: () => frames);
      await videos.addSources(
        title: 'Тьма. Сезон 2',
        root: 'D:/dark',
        sources: const [
          VideoSourceDraft('D:/dark/1.mkv', 'E1', durationMs: 3000000),
          VideoSourceDraft('D:/dark/2.mkv', 'E2', durationMs: 3000000),
        ],
      );
      await seed();
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('media-tab:library')));
      await settle(tester);
      await tester.tap(find.text('Тьма'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-cycle-edit')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-cover-menu')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('media-cover-frame')));
      await settle(tester);
      expect(find.text('Тьма. Сезон 2'), findsOneWidget);
      expect(find.text('Кадры из 2 видео'), findsOneWidget);
      expect({for (final r in frames.requests) r.$1}, {'E1', 'E2'});
      await tester.pumpWidget(const SizedBox());
    });
  });
}
