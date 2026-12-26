import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/audio/audio_catalog.dart';
import 'package:pepehub/audio/audio_folder.dart';
import 'package:pepehub/audio/audio_roots.dart';
import 'package:pepehub/audio/audio_sidecar.dart';
import 'package:pepehub/audio/m4b_chapters.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/music/music_catalog.dart';
import 'package:pepehub/music/music_tags.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/video_controller.dart';
import 'package:pepehub/video/video_repository.dart';

import 'support/video_engine.dart';

List<int> _u32(int v) =>
    (ByteData(4)..setUint32(0, v)).buffer.asUint8List().toList();
List<int> _u64(int v) =>
    (ByteData(8)..setUint64(0, v)).buffer.asUint8List().toList();
List<int> _box(String type, List<int> data) => [
  ..._u32(8 + data.length),
  ...type.codeUnits,
  ...data,
];

/// A movie with [nero] chapters in `chpl` and [track] in a chapter track, and
/// the text samples of that track, which start at 0.
({Uint8List movie, Uint8List samples}) _movie(int nero, int track) {
  final samples = <int>[], sizes = <int>[];
  for (var i = 0; i < track; i++) {
    final name = 'Т$i'.codeUnits.length;
    final text = utf8.encode('Т$i');
    expect(name, greaterThan(0));
    samples.addAll([0, text.length, ...text]);
    sizes.add(text.length + 2);
  }
  return (
    samples: Uint8List.fromList(samples),
    movie: Uint8List.fromList([
      ..._box(
        'udta',
        _box('chpl', [
          1, 0, 0, 0, 0, 0, 0, 0, nero, //
          for (var i = 0; i < nero; i++) ...[..._u64(i * 10000000), 1, 78],
        ]),
      ),
      ..._box('trak', _box('tref', _box('chap', _u32(2)))),
      ..._box('trak', [
        ..._box('tkhd', [
          ...List.filled(12, 0),
          ..._u32(2),
          ...List.filled(8, 0),
        ]),
        ..._box('mdia', [
          ..._box('mdhd', [
            ...List.filled(12, 0),
            ..._u32(1000),
            ...List.filled(8, 0),
          ]),
          ..._box(
            'minf',
            _box('stbl', [
              ..._box('stsz', [
                ..._u32(0),
                ..._u32(0),
                ..._u32(track),
                for (final size in sizes) ..._u32(size),
              ]),
              ..._box('stts', [
                ..._u32(0),
                ..._u32(1),
                ..._u32(track),
                ..._u32(1000),
              ]),
              ..._box('stsc', [
                ..._u32(0),
                ..._u32(1),
                ..._u32(1),
                ..._u32(track),
                ..._u32(1),
              ]),
              ..._box('stco', [..._u32(0), ..._u32(1), ..._u32(0)]),
            ]),
          ),
        ]),
      ]),
    ]),
  );
}

VideoLesson _song(String id, {String? source}) => VideoLesson(
  id: id,
  itemId: 'f',
  title: id,
  module: '',
  source: source ?? '$id.mp3',
  mediaVersion: 'v1',
  ordinal: 0,
  audio: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a video replaced on disk can still be paused', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = Repository(db), videos = VideoRepository(repo);
    final item = await videos.addSources(
      title: 'Lesson',
      sources: [const VideoSourceDraft('lesson.mp4', 'Lesson')],
    );
    var ms = 0;
    final engine = TestVideoEngine();
    final controller = VideoPlaybackController(
      repository: videos,
      engine: engine,
      lessons: await videos.lessons(itemId: item.id),
      checkpointPeriod: null,
      nowMonotonic: () => ms,
    );
    addTearDown(controller.dispose);
    await controller.load(0);
    await controller.play();
    ms = 1000;
    engine.tick(1000);
    final id = controller.current!.id;
    final row = (await repo.record(id))!;
    await repo.put('video_lesson', id, {
      ...row.payload!,
      'mediaVersion': 'replaced',
    });
    await controller.pause();
    expect(controller.state.playing, isFalse);
    expect(
      (await repo.records('video_event'))
          .where((e) => e.payload!['kind'] == 'pause'),
      isEmpty,
    );
    await controller.close();
  });

  group('M4B with 255 chapters in the short list', () {
    test('takes the full list of the chapter track', () async {
      final m = _movie(255, 300);
      final chapters = await parseChapterMovie(
        m.movie,
        (offset, count) async => m.samples.sublist(offset, offset + count),
      );
      expect(chapters, hasLength(300));
      expect(chapters.last.title, 'Т299');
      expect(chapters.last.startMs, 299000);
    });

    test('keeps the short list when the track cannot be read', () async {
      final m = _movie(255, 300);
      final chapters = await parseChapterMovie(
        m.movie,
        (_, _) async => Uint8List(0),
      );
      expect(chapters, hasLength(255));
    });
  });

  test('covers over the size of a snapshot do not stop it', () async {
    final dir = await Directory.systemTemp.createTemp('pepehub-covers-');
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    final repo = Repository(db);
    final assets = AssetStore(repo, Directory('${dir.path}/cache'));
    final books = Directory('${dir.path}/books');
    for (var i = 0; i < 8; i++) {
      final file = File('${books.path}/Book $i/01.mp3');
      await file.create(recursive: true);
      await file.writeAsBytes(List.filled(16, i));
    }
    final folder = await scanAudioFolder(books.path);
    await connectAudioCatalog(assets, folder, groupAudioCatalog(folder));
    final root = (await AudioRoots(assets).list()).single;
    expect(root.bookIds, hasLength(8));
    final cover = File('${dir.path}/cover.jpg');
    await cover.writeAsBytes(Uint8List(1900000));
    for (final id in root.bookIds) {
      await repo.setMeta('audio-cover:$id', cover.path);
    }
    await saveAudioSidecar(assets, folder);
    final file = Directory('${books.path}/.pepehub')
        .listSync()
        .whereType<File>()
        .singleWhere((f) => f.uri.pathSegments.last.startsWith('library-'));
    expect(await file.length(), lessThanOrEqualTo(16 * 1024 * 1024));
    final saved =
        parseAudioSnapshot(await file.readAsString())['books'] as List;
    expect(saved, hasLength(8));
    // As many covers as fit.
    expect(saved.where((b) => (b as Map)['cover'] != null), hasLength(6));
  });

  group('tags of a song', () {
    test('that could not be read are asked for again', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final cache = MusicTagCache(Repository(db));
      final songs = [_song('a'), _song('b')];
      var broken = true;
      final reads = <String>[];
      Future<MusicTags?> read(VideoLesson lesson) async {
        reads.add(lesson.id);
        if (lesson.id == 'a' && broken) {
          throw const FileSystemException('busy');
        }
        return const MusicTags(artist: 'Кино');
      }

      final first = MusicTagScanner(cache, read: read);
      addTearDown(first.dispose);
      await first.scan(songs, const {});
      expect((await cache.load(songs)).keys, ['b']);
      // Not over and over while the page is open.
      reads.clear();
      await first.scan(songs, await cache.load(songs));
      expect(reads, isEmpty);
      broken = false;
      final second = MusicTagScanner(cache, read: read);
      addTearDown(second.dispose);
      await second.scan(songs, await cache.load(songs));
      expect((await cache.load(songs))['a']!.artist, 'Кино');
    });

    test('saved as absent by an older version are read once more', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = Repository(db);
      await repo.setMeta(
        '${MusicTagCache.prefix}f',
        jsonEncode({
          'a': {'v': 'v1'},
        }),
      );
      final cache = MusicTagCache(repo), song = _song('a');
      expect(await cache.load([song]), isEmpty);
      await cache.save('f', {song: null});
      expect((await cache.load([song])).containsKey('a'), isTrue);
    });

    test('a missing file is an error, not a song without tags', () {
      expect(
        readLessonTags(_song('a', source: 'Z:/no/such/file.mp3')),
        throwsA(isA<FileSystemException>()),
      );
    });
  });
}
