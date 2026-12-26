import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/diagnostics/error_log.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/video_controller.dart';
import 'package:pepehub/video/video_engine.dart';
import 'package:pepehub/video/video_repository.dart';
import 'package:pepehub/video/video_session.dart';

import 'support/video_engine.dart';

/// An engine that can report a decoder error.
class _FailingEngine extends TestVideoEngine {
  String? failure;
  int? duration;
  @override
  VideoEngineState get state {
    final s = super.state;
    return VideoEngineState(
      positionMs: s.positionMs,
      durationMs: duration ?? s.durationMs,
      playing: s.playing,
      buffering: s.buffering,
      completed: s.completed,
      speed: s.speed,
      volume: s.volume,
      error: failure,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late VideoRepository videos;
  late VideoItem item;
  late List<VideoLesson> lessons;
  var at = DateTime.utc(2026, 12, 25);

  setUp(() async {
    at = DateTime.utc(2026, 12, 25);
    db = AppDatabase(NativeDatabase.memory());
    videos = VideoRepository(Repository(db))..fileReadable = (_) async => true;
    item = await videos.addSources(
      title: 'Course',
      sources: const [
        VideoSourceDraft('one.mp4', 'One'),
        VideoSourceDraft('two.mp4', 'Two'),
      ],
    );
    lessons = await videos.lessons(itemId: item.id);
  });
  tearDown(() => db.close());

  VideoPlaybackController controller(TestVideoEngine engine) =>
      VideoPlaybackController(
        repository: videos,
        engine: engine,
        lessons: List.of(lessons),
        checkpointPeriod: null,
        nowMonotonic: () =>
            at.difference(DateTime.utc(2026, 12, 25)).inMilliseconds,
        now: () => at,
      );
  Future<void> deleteLesson(String id) => db.customUpdate(
    'UPDATE records SET deleted=1 WHERE id=?',
    variables: [Variable(id)],
  );

  test('a video standing on pause is not saved again and again', () async {
    final player = controller(TestVideoEngine());
    await player.load(0);
    await player.pause();
    await player.flush();
    final saved = (await videos.progress(lessons.first))!.updatedAt;
    at = at.add(const Duration(hours: 3));
    await player.flush();
    expect((await videos.progress(lessons.first))!.updatedAt, saved);
    await player.seek(5000);
    expect(
      (await videos.progress(lessons.first))!.updatedAt.isAfter(saved),
      isTrue,
    );
    await player.close();
    player.dispose();
  });

  test('a file deleted while it plays does not lock the player', () async {
    final engine = TestVideoEngine(), player = controller(engine);
    await player.load(0);
    at = at.add(const Duration(seconds: 2));
    engine.tick(2000);
    await deleteLesson(lessons.first.id);
    await player.next();
    expect(player.current!.id, lessons.last.id);
    at = at.add(const Duration(seconds: 2));
    engine.tick(2000);
    await deleteLesson(lessons.last.id);
    await player.close();
    expect(engine.closed, isTrue);
    player.dispose();
  });

  test('a file that plays after an early error is offered again', () async {
    final engine = _FailingEngine(), player = controller(engine);
    await player.load(0);
    engine
      ..failure = 'vd'
      ..duration = 0
      ..tick(0);
    await pumpEventQueue();
    expect(await videos.unplayable(lessons), {lessons.first.id});
    engine
      ..failure = null
      ..duration = null
      ..tick(1500);
    await pumpEventQueue();
    expect(await videos.unplayable(lessons), isEmpty);
    await player.close();
    player.dispose();
  });

  test('only an error that playback got past is taken back', () {
    bool at(PlaybackErrorRecovery r, int ms, {bool decoding = true}) =>
        r.recovered(ms, playing: true, decoding: decoding);
    final passing = PlaybackErrorRecovery()..failed(5000);
    expect(at(passing, 5500), isFalse);
    expect(at(passing, 6000), isTrue);
    final blind = PlaybackErrorRecovery()..failed(5000);
    expect(at(blind, 9000, decoding: false), isFalse);
    final back = PlaybackErrorRecovery()..failed(5000);
    expect(at(back, 1000), isFalse);
    expect(at(back, 1500), isFalse);
    expect(at(back, 2000), isTrue);
  });

  Future<VideoPlaybackSession> session(TestVideoEngine engine) async {
    final session = VideoPlaybackSession(videos, engineFactory: () => engine);
    session.attachPage();
    await session.open(item, lessons, 0);
    return session;
  }

  test('frames do not each redraw the page and the system player', () async {
    final engine = TestVideoEngine(), s = await session(engine);
    engine.tick(100);
    var shown = 0, published = 0, heard = 0;
    final states = s.playbackState.skip(1).listen((_) => published++);
    s.addListener(() => shown++);
    s.controller!.addListener(() => heard++);
    final watch = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      engine.tick(140 + i * 40);
    }
    await pumpEventQueue();
    // Subtitles and repeats hear every frame.
    expect(heard, 100);
    expect(shown, lessThanOrEqualTo(1 + watch.elapsedMilliseconds ~/ 200));
    expect(published, lessThanOrEqualTo(1 + watch.elapsed.inSeconds ~/ 5));
    // Anything but the position is shown at once.
    final before = shown;
    engine.tick(4140, buffering: true);
    expect(shown, greaterThan(before));
    await pumpEventQueue();
    expect(published, greaterThan(0));
    await states.cancel();
    await s.close();
    s.dispose();
  });

  test(
    'losing focus keeps the video going, hiding the app pauses it',
    () async {
      final engine = TestVideoEngine(), s = await session(engine);
      expect(engine.state.playing, isTrue);
      s.didChangeAppLifecycleState(AppLifecycleState.inactive);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(engine.state.playing, isTrue);
      s.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(engine.state.playing, isFalse);
      await s.close();
      s.dispose();
    },
  );

  test('a missing library folder is written to the log once', () async {
    final root = await Directory.systemTemp.createTemp('pepehub-log-');
    addTearDown(() => root.delete(recursive: true));
    ErrorLog.attach(root);
    final media = MediaLibrary(Repository(db));
    addTearDown(media.dispose);
    await db.customStatement(
      'INSERT OR REPLACE INTO metadata(key,value) VALUES(?,?)',
      ['library-storage-folder-v1', '${root.path}/gone'],
    );
    for (var i = 0; i < 3; i++) {
      await expectLater(media.folderStorage.synchronize(), throwsA(anything));
    }
    expect(media.folderStorage.error, isNotNull);
    expect('shown to user'.allMatches(await ErrorLog.read()).length, 1);
  });

  test(
    'the lists of the media library stay the same until it changes',
    () async {
      final media = MediaLibrary(Repository(db));
      addTearDown(media.dispose);
      await media.save(mediaLibraryItem('movie', {'title': 'Дюна'}, id: 'a'));
      await media.setStatus(['a'], 'finished');
      final before = media.archive;
      expect(before.single.item.id, 'a');
      expect(identical(media.archive, before), isTrue);
      await media.setStatus(['a'], mediaPlannedStatus);
      expect(media.archive, isEmpty);
      expect(media.planned.single.item.id, 'a');
      await media.delete(['a']);
      expect(media.planned, isEmpty);
      expect(media.trash.single.item.id, 'a');
    },
  );
}
