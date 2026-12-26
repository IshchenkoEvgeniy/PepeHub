import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/music/music_metadata.dart';
import 'package:pepehub/music/music_tags.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/opensubtitles_dialog.dart';
import 'package:pepehub/video/video_controller.dart';
import 'package:pepehub/video/video_engine.dart';
import 'package:pepehub/video/video_repository.dart';
import 'package:pepehub/video/video_statistics_page.dart';

import 'support/video_engine.dart';

/// Does not open [broken] files: at once, or as mpv does, by an error that
/// comes after the file was accepted.
class _Engine extends TestVideoEngine {
  final broken = <String>{};
  bool late = false;
  bool _failed = false;
  (String, MusicMetadata) tags = ('', const MusicMetadata());
  @override
  VideoEngineState get state {
    final s = super.state;
    return VideoEngineState(
      positionMs: s.positionMs,
      durationMs: _failed ? 0 : s.durationMs,
      playing: s.playing,
      buffering: s.buffering,
      completed: s.completed,
      speed: s.speed,
      volume: s.volume,
      error: _failed ? 'Failed to open' : null,
    );
  }

  @override
  Future<void> open(
    VideoLesson lesson, {
    required int positionMs,
    required double speed,
  }) async {
    _failed = false;
    if (broken.contains(lesson.title)) {
      if (!late) throw StateError('Failed to open');
      Future.delayed(const Duration(milliseconds: 5), () {
        _failed = true;
        tick(0);
      });
    }
    await super.open(lesson, positionMs: positionMs, speed: speed);
  }

  @override
  Future<(String, MusicMetadata)?> readMusicMetadata(
    VideoLesson lesson,
  ) async => tags;
}

List<int> _mp3(List<int> artist) => [
  ...'ID3'.codeUnits, 3, 0, 0, 0, 0, 0, artist.length + 11, //
  ...'TPE1'.codeUnits, 0, 0, 0, artist.length + 1, 0, 0, 0, ...artist,
  ...List.filled(200, 0),
];

/// «Кино» in Windows-1251.
const _kino = [0xCA, 0xE8, 0xED, 0xEE];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late VideoRepository videos;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    videos = VideoRepository(Repository(db));
  });
  tearDown(() => db.close());

  Future<List<VideoLesson>> songs(List<String> titles) async {
    final item = await videos.addSources(
      title: 'Music',
      sources: [for (final t in titles) VideoSourceDraft('$t.mp3', t)],
    );
    return videos.lessons(itemId: item.id);
  }

  VideoPlaybackController controller(
    TestVideoEngine engine,
    List<VideoLesson> lessons,
  ) => VideoPlaybackController(
    repository: videos,
    engine: engine,
    lessons: List.of(lessons),
    checkpointPeriod: null,
    nowMonotonic: () => 0,
    now: () => DateTime.utc(2026, 12, 27),
  );

  for (final late in [false, true]) {
    test('a song that does not open is passed over (late: $late)', () async {
      final engine = _Engine()
        ..late = late
        ..broken.addAll(['2', '3']);
      final player = controller(engine, await songs(['1', '2', '3', '4']));
      await player.load(0);
      engine.tick(120000, playing: false, completed: true);
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await player.flush();
      }
      expect(player.current?.title, '4');
      await player.close();
      player.dispose();
    });
  }

  test('songs that all fail do not go round forever', () async {
    final engine = _Engine()..broken.addAll(['2', '3']);
    final player = controller(engine, await songs(['1', '2', '3']));
    await player.load(0);
    engine.broken.add('1');
    await player.setRepeat(MusicRepeat.all);
    engine.tick(120000, playing: false, completed: true);
    await player.flush().timeout(const Duration(seconds: 5));
    expect(player.storageError, isNotNull);
    await player.close();
    player.dispose();
  });

  test('a song gone for a while comes back to the saved queue', () async {
    final lessons = await songs(['1', '2', '3']);
    final away = VideoLesson.fromJson(lessons[1].id, {
      ...lessons[1].toJson(),
      'available': false,
    });
    for (final list in [
      [lessons[0], away, lessons[2]],
      lessons,
    ]) {
      final player = controller(_Engine(), list);
      await player.load(0);
      if (list == lessons) expect(player.playbackOrder.toSet(), {0, 1, 2});
      await player.close();
      player.dispose();
    }
  });

  group('tags', () {
    late Directory root;
    late File file;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('tags-');
      file = File('${root.path}/a.mp3');
    });
    tearDown(() => root.delete(recursive: true));

    test('accented Latin names are not taken for Russian ones', () async {
      for (final name in ['Beyoncé', 'Björk', 'Déjà à la']) {
        await file.writeAsBytes(_mp3(latin1.encode(name)));
        expect((await readMusicTagsFile(file.path))?.artist, name);
      }
      await file.writeAsBytes(_mp3([..._kino, ...' feat. DJ'.codeUnits]));
      expect((await readMusicTagsFile(file.path))?.artist, 'Кино feat. DJ');
    });

    test('playing keeps the Russian tags the list has read', () async {
      await file.writeAsBytes(_mp3(_kino));
      final item = await videos.addSources(
        title: 'Music',
        sources: [VideoSourceDraft(file.path, 'a')],
      );
      final engine = _Engine()
        ..tags = ('', const MusicMetadata(artist: 'Êèíî'));
      final player = controller(engine, await videos.lessons(itemId: item.id));
      await player.load(0);
      expect(player.current?.music?.artist, 'Кино');
      await player.close();
      player.dispose();
    });
  });

  test('a video on a disconnected drive is not hidden', () async {
    final item = await videos.addSources(
      title: 'V',
      sources: const [VideoSourceDraft('Q:/gone/one.mp4', 'One')],
    );
    final lessons = await videos.lessons(itemId: item.id);
    await videos.markUnplayable(lessons.single);
    expect(await videos.unplayable(lessons), isEmpty);
  });

  test('the order of videos is saved with music beside them', () async {
    final item = await videos.addSources(
      title: 'F',
      sources: const [
        VideoSourceDraft('C:/f/1.mp4', '1'),
        VideoSourceDraft('C:/f/2.mp4', '2'),
        VideoSourceDraft('C:/f/3.mp3', '3', audio: true),
      ],
    );
    List<VideoLesson> only(List<VideoLesson> all) => [
      for (final l in all)
        if (!l.isAudio) l,
    ];
    final video = only(await videos.lessons(itemId: item.id));
    await videos.saveCourseStructure(
      item,
      title: 'F',
      token: VideoRepository.structureToken(item, video),
      ordered: [
        for (final l in video.reversed)
          VideoLessonEdit(l.id, l.title, l.module),
      ],
    );
    final saved = await videos.lessons(itemId: item.id);
    expect(only(saved).map((l) => l.title), ['2', '1']);
    expect(saved, hasLength(3));
  });

  test('a subtitle search takes a name with a percent sign', () {
    expect(
      openSubtitlesFileName(
        const VideoLesson(
          id: 'a',
          itemId: 'i',
          title: 'T',
          module: '',
          source:
              'content://docs/document/primary%3AMovies%2F100%25%20wolf.mkv',
          mediaVersion: 'v',
          ordinal: 0,
        ),
      ),
      '100% wolf.mkv',
    );
  });

  testWidgets('statistics of a playlist count its files', (tester) async {
    late VideoLesson lesson;
    await tester.runAsync(() async {
      final item = await videos.addSources(
        title: 'Folder',
        sources: const [VideoSourceDraft('C:/f/1.mp4', 'Серия')],
      );
      lesson = (await videos.lessons(itemId: item.id)).single;
      final at = DateTime.now().toUtc();
      await videos.checkpoint(
        lesson: lesson,
        progress: VideoProgress(
          lessonId: lesson.id,
          mediaVersion: lesson.mediaVersion,
          positionMs: 1800000,
          speed: 1,
          updatedAt: at,
        ),
        intervals: [
          VideoInterval(
            id: 'x',
            sessionId: 's',
            lessonId: lesson.id,
            mediaVersion: lesson.mediaVersion,
            mode: VideoActivityMode.visual,
            offsetMinutes: 0,
            startedAt: at.subtract(const Duration(minutes: 40)),
            wallMs: 1800000,
            startMs: 0,
            endMs: 1800000,
            speed: 1,
          ),
        ],
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: VideoStatisticsPage(
          repository: videos,
          item: const VideoItem(
            id: 'playlist',
            title: 'Плейлист',
            kind: VideoItemKind.course,
          ),
          lessonIds: {lesson.id},
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('30 мин'), findsWidgets);
  });
}
