import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/audio/models.dart';
import 'package:pepehub/media/audio_artwork.dart';

import 'audio_resume_controller_test.dart' show Harness, TestAudioPlayer;
import 'support/audio_shelf.dart';

Future<List<int>> picture(int color) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 4, 4),
    ui.Paint()..color = ui.Color(color),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(4, 4);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  tearDownAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false);

  group('player', () {
    late Harness h;
    setUp(() async {
      h = Harness()..backendTimeout = const Duration(milliseconds: 60);
      await h.open();
    });
    tearDown(() => h.close());

    test('a sleep timer set before Play stays', () async {
      await h.controller.stop();
      h.controller.setSleepTimer(1);
      await h.controller.play();
      expect(h.controller.sleepMode, 'duration');
      await h.expire();
      expect(h.controller.playing, isFalse);
    });

    test('Play works after seeking while the file is away', () async {
      await h.controller.stop();
      final file = File('${h.root.path}/1.mp3');
      await file.rename('${file.path}.away');
      await h.controller.seek(const Duration(seconds: 9));
      expect(h.controller.canPlay, isTrue);
      await h.controller.fastForward();
      expect(h.controller.canPlay, isTrue);
      await File('${file.path}.away').rename(file.path);
      await h.controller.play();
      expect(h.controller.playing, isTrue);
      expect(h.controller.position.inMilliseconds, 3000);
    });

    test('a speed chosen after Stop is used', () async {
      await h.controller.stop();
      await h.controller.setSpeed(1.5);
      expect(h.controller.speed, 1.5);
      expect((await h.progress()).speed, 1.5);
      await h.controller.play();
      expect(h.player.speed, 1.5);
    });

    test(
      'the sleep timer works after a decoder that did not come back',
      () async {
        await h.controller.skipToPrevious();
        await h.controller.play();
        h.controller.setSleepTimer(1);
        h.player.pauseGate = Completer<void>();
        h.replacementPlayerFactory = () => TestAudioPlayer()..failSeek = true;
        await h.controller.pause();
        h.now = h.now.add(const Duration(minutes: 2));
        h.timers.last.fire();
        await pumpEventQueue(times: 200);
        h.replacementPlayerFactory = null;
        await h.controller.play();
        expect(h.controller.playing, isTrue);
        h.controller.setSleepTimer(1);
        await h.expire();
        expect(h.controller.playing, isFalse);
      },
    );

    test('seeking back out of the fade brings the volume back', () async {
      await h.controller.seek(const Duration(seconds: 80));
      await h.controller.play();
      h.controller.setSleepTimer(null, mode: 'track');
      h.player.at(1, 95000);
      h.timers.last.fire();
      await pumpEventQueue();
      expect(h.player.volume, lessThan(.5));
      await h.controller.seek(const Duration(seconds: 10));
      h.timers.last.fire();
      await pumpEventQueue();
      expect(h.player.volume, 1);
    });
  });

  group('open book', () {
    late Harness h;
    setUp(() async {
      h = Harness();
      await h.open();
    });
    tearDown(() => h.close());

    test('a deleted book leaves the player with its place saved', () async {
      await h.controller.play();
      h.player.at(1, 42000);
      await h.controller.unload();
      expect(h.controller.current, isNull);
      expect(h.controller.canPlay, isFalse);
      expect(h.controller.position, Duration.zero);
      expect((await h.progress()).locator.positionMs, 42000);
      await h.controller.play();
      expect(h.controller.playing, isFalse);
      await h.controller.open(
        (await h.assets.audioTracks('book')).first,
        'Book',
      );
      expect(h.controller.position.inMilliseconds, 42000);
    });

    test('a new path and a new chapter reach the open book', () async {
      await h.controller.play();
      h.player.at(1, 42000);
      final opens = h.player.opens;
      await h.controller.reloadTracks();
      expect(h.player.opens, opens, reason: 'nothing changed');
      final moved = await File('${h.root.path}/1.mp3')
          .rename('${h.root.path}/moved.mp3');
      await h.db.customStatement(
        "UPDATE audio_resources SET path=? WHERE sha256='hash1'",
        [moved.path],
      );
      await h.db.customStatement(
        "INSERT INTO audio_resources VALUES('hash2',?,4)",
        ['${h.root.path}/0.mp3'],
      );
      await h.db.customStatement(
        "INSERT INTO audio_tracks VALUES('track2','edition','hash2',2,'New',NULL)",
      );
      await h.controller.reloadTracks();
      expect(h.controller.error, isEmpty);
      expect(h.controller.current!.path, moved.path);
      expect(h.controller.tracks, hasLength(3));
      expect(h.controller.playing, isTrue);
      expect(
        h.controller.position.inMilliseconds,
        inInclusiveRange(30000, 42000),
      );
    });

    test('a bookmark keeps the place where the button was pressed', () async {
      await h.controller.play();
      h.player.at(0, 50000);
      final at = h.controller.current;
      h.player.at(1, 7000);
      await h.controller.addBookmark('Тут', at: at, positionMs: 50000);
      final note = (await h.repo.records('audio_bookmark')).single;
      expect(
        (note.payload!['trackId'], note.payload!['positionMs']),
        ('track0', 50000),
      );
    });

    test('every speed of the settings is in the lists', () {
      expect(audioSpeedChoices(1.1), contains(1.1));
      expect(audioSpeedChoices(1.33), contains(1.33));
      expect(audioSpeedChoices(1), audioSpeedChoices(2));
    });
  });

  test('each file as a book has its own cover', () async {
    final shelf = AudioShelf(
      await audioFolder({'A.mp3': 16, 'B.mp3': 17, 'C.mp3': 18}),
    );
    await File('${shelf.root.path}/A.png')
        .writeAsBytes(await picture(0xffff0000));
    await File('${shelf.root.path}/B.png')
        .writeAsBytes(await picture(0xff0000ff));
    await shelf.connect(mode: 'files');
    final books = await shelf.books();
    final store = ArtworkStore(shelf.assets);
    final a = await store.load(books['A.mp3']!);
    final b = await store.load(books['B.mp3']!);
    expect(
      await File.fromUri(a!).readAsBytes(),
      isNot(await File.fromUri(b!).readAsBytes()),
    );
    // Neither picture is C's.
    expect(await store.load(books['C.mp3']!), isNull);
  });
}
