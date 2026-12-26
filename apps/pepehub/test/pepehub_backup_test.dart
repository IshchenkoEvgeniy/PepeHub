import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:pepehub/backup/pepehub_backup.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/library_backup.dart';
import 'package:pepehub/library/library_service.dart';
import 'package:pepehub/library/personal_library.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/reader_bookmarks.dart';
import 'package:pepehub/recommendations/recommendation_library.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/statistics/statistics_exchange.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/video_covers.dart';
import 'package:pepehub/video/video_repository.dart';
import 'package:pepehub/vocabulary/vocabulary_repository.dart';

/// One device's PepeHub: its database, both catalogs and the full backup.
class _Device {
  final AppDatabase db = AppDatabase(NativeDatabase.memory());
  late final Repository local = Repository(db);
  final client = MockClient((_) => throw StateError('No network'));
  late final AssetStore assets;
  late final LibraryService library;
  late final MediaLibrary media;
  late final RecommendationLibrary recommendations;
  late final PepeHubBackup backup;
  _Device(Directory root) {
    assets = AssetStore(local, root);
    library = LibraryService(local, client, assets: assets);
    media = MediaLibrary(local, assets: assets);
    recommendations = RecommendationLibrary(local, assets: assets);
    backup = PepeHubBackup(
      local,
      library: LibraryBackup(library),
      media: mediaLibraryBackup(media),
      recommendations: recommendationBackup(recommendations),
      assets: assets,
    );
  }

  Future<void> close() async {
    library.dispose();
    media.dispose();
    recommendations.dispose();
    client.close();
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Two devices in one test: two separate in-memory databases.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('a full backup brings back both catalogs, the vocabulary, notes and '
      'settings on a clean device', () async {
    final root = await Directory.systemTemp.createTemp('pepehub-backup-');
    addTearDown(() => root.delete(recursive: true));
    final phone = _Device(Directory('${root.path}/phone'));
    addTearDown(phone.close);

    await phone.library.add(
      personalLibraryItem(uuid.v4(), 'book', {
        'title': 'Дюна',
        'status': 'finished',
      }),
      '',
    );
    // A few hundred works: the copy must not depend on a small catalog.
    await phone.media.saveAll([
      for (var i = 0; i < 300; i++)
        mediaLibraryItem('movie', {
          ...mediaDraftValues('movie'),
          'title': 'Фильм $i',
        }),
    ]);
    await phone.recommendations.store.saveBook(
      const RecommendedBook(
        id: 'r',
        catalog: CatalogBook(
          source: 'manual',
          sourceId: '',
          sourceUrl: '',
          data: {'title': 'Гиперион'},
        ),
        notes: 'совет',
        categories: {},
        createdAt: '2026-12-25',
      ),
    );
    await VocabularyRepository(phone.local)
        .save(front: 'serendipity', back: 'счастливая случайность');
    await phone.local.put('audio_note', uuid.v4(), {
      'bookId': uuid.v4(),
      'kind': 'quote',
      'title': '',
      'text': 'Страх убивает разум',
      'positionMs': 1000,
    });
    await phone.local.setMeta('reading-note:n1', '{"text":"заметка"}');
    await phone.local.setMeta('navigation-layout-v1', '{"order":["books"]}');
    // Device-only values stay out of the copy.
    await phone.local.setMeta('library-storage-folder-v1', 'C:/secret');

    final bytes = await phone.backup.create(device: 'Телефон');
    final preview = phone.backup.inspect(bytes);
    expect(preview.device, 'Телефон');
    expect(preview.sections, PepeHubBackupSection.values.toSet());
    expect(preview.counts[PepeHubBackupSection.library], 1);
    expect(preview.counts[PepeHubBackupSection.media], 300);

    final pc = _Device(Directory('${root.path}/pc'));
    addTearDown(pc.close);
    final incoming = pc.backup.inspect(bytes);
    await pc.backup.restore(
      incoming,
      sections: PepeHubBackupSection.values.toSet(),
    );
    final restored = (await pc.recommendations.store.load()).books.single;
    expect([restored.catalog.title, restored.notes], ['Гиперион', 'совет']);
    await pc.library.loadCached();
    await pc.media.loadCached();
    expect(pc.library.entries.map((e) => e.item.title), ['Дюна']);
    expect(pc.media.entries, hasLength(300));
    final words = await VocabularyRepository(pc.local).list();
    expect(words.single.front, 'serendipity');
    expect(
      (await pc.local.records('audio_note')).single.payload!['text'],
      'Страх убивает разум',
    );
    expect(await pc.local.meta('reading-note:n1'), '{"text":"заметка"}');
    expect(await pc.local.meta('navigation-layout-v1'), '{"order":["books"]}');
    expect(await pc.local.meta('library-storage-folder-v1'), isNull);

    // Restoring twice adds nothing twice.
    await pc.backup.restore(
      incoming,
      sections: PepeHubBackupSection.values.toSet(),
    );
    await pc.media.loadCached();
    expect(pc.media.entries, hasLength(300));
    expect(await VocabularyRepository(pc.local).list(), hasLength(1));
    // The state before each restore was kept on the device.
    final saved = (await pc.backup.directory()).listSync();
    expect(
      saved.whereType<File>().where((f) => f.path.endsWith('.zip')),
      hasLength(2),
    );
  });

  test('bookmarks of the reader and the viewing history come back', () async {
    final root = await Directory.systemTemp.createTemp('pepehub-backup-');
    addTearDown(() => root.delete(recursive: true));
    final phone = _Device(Directory('${root.path}/phone'));
    addTearDown(phone.close);
    final hash = 'a' * 64;
    final mark = await ReaderBookmarkStore(
      phone.local,
      hash,
    ).add(title: 'Место', chapter: 2, offset: 10);
    // Offsets count in the layout the book had on that device.
    await phone.local.setMeta('reader-layout-version:$hash', '5');
    final interval = VideoInterval(
      id: uuid.v4(),
      sessionId: 's',
      lessonId: 'l',
      mediaVersion: 'v1',
      mode: VideoActivityMode.values.first,
      startedAt: DateTime.utc(2026, 12, 20, 10),
      offsetMinutes: 120,
      startMs: 0,
      endMs: 60000,
      wallMs: 60000,
      speed: 1,
      mediaKind: 'music',
    );
    await phone.local.put('video_interval', interval.id, interval.toJson());
    final bytes = await phone.backup.create(device: 'Телефон');
    // One bookmark; the layout is no note of the user's.
    expect(phone.backup.inspect(bytes).counts[PepeHubBackupSection.notes], 1);
    final pc = _Device(Directory('${root.path}/pc'));
    addTearDown(pc.close);
    // Twice: nothing is added twice.
    for (var i = 0; i < 2; i++) {
      await pc.backup.restore(
        pc.backup.inspect(bytes),
        sections: PepeHubBackupSection.values.toSet(),
      );
    }
    expect(
      (await ReaderBookmarkStore(pc.local, hash).list()).single.id,
      mark.id,
    );
    expect(await pc.local.meta('reader-layout-version:$hash'), '5');
    final restored = (await VideoRepository(pc.local).intervals()).single;
    expect(restored.id, interval.id);
    expect(restored.toJson(), interval.toJson());
  });

  test('playlists, watched marks and own folder covers come back', () async {
    final root = await Directory.systemTemp.createTemp('pepehub-backup-');
    addTearDown(() => root.delete(recursive: true));
    final phone = _Device(Directory('${root.path}/phone'));
    addTearDown(phone.close);
    final videos = VideoRepository(phone.local);
    Future<VideoItem> show(VideoRepository to) => to.addSources(
      title: 'Сериал',
      discoveryKey: 'series:show',
      sources: const [
        VideoSourceDraft('C:/s/1.mp4', '1'),
        VideoSourceDraft('C:/s/2.mp4', '2'),
      ],
    );
    final item = await show(videos);
    final lesson = (await videos.lessons()).first;
    await videos.setLearningState(lesson, manualComplete: true);
    await videos.createPlaylist(
      'Вечер',
      section: 'video',
      entries: [lesson.id],
    );
    final png = await File(
      'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png',
    ).readAsBytes();
    final phoneCovers = VideoCovers(directory: Directory('${root.path}/c1'));
    await videos.setCover(item.id, await phoneCovers.saveRaw(png));
    final bytes = await PepeHubBackup(
      phone.local,
      assets: phone.assets,
      videoCovers: phoneCovers,
    ).create(device: 'Телефон');

    final pc = _Device(Directory('${root.path}/pc'));
    addTearDown(pc.close);
    // The same folder, found anew on this device.
    final there = VideoRepository(pc.local);
    await show(there);
    final covers = VideoCovers(directory: Directory('${root.path}/c2'));
    final backup = PepeHubBackup(
      pc.local,
      assets: pc.assets,
      videoCovers: covers,
    );
    await backup.restore(
      backup.inspect(bytes),
      sections: PepeHubBackupSection.values.toSet(),
    );
    expect((await there.playlists()).single.entries, [lesson.id]);
    expect(
      (await there.allLearningStates()).values.single.manualCompletedAt,
      isNotNull,
    );
    final restored = covers.file((await there.items()).single.cover)!;
    expect(await restored.readAsBytes(), png);
  });

  test('a long history does not stop the backup', () async {
    final root = await Directory.systemTemp.createTemp('pepehub-backup-');
    addTearDown(() => root.delete(recursive: true));
    final device = _Device(root);
    addTearDown(device.close);
    await device.db.customStatement(
      'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<200001) '
      "INSERT INTO records(id,type,revision,deleted,payload) SELECT 'e'||i,'audio_event',1,0,"
      "'{\"bookId\":\"b\",\"trackId\":\"t\",\"kind\":\"pause\",\"at\":\"2026-12-01T10:00:00Z\"}' FROM n",
    );
    final preview = device.backup.inspect(
      await device.backup.create(device: 'Телефон'),
    );
    expect(preview.counts[PepeHubBackupSection.statistics], 200001);
    // The copy can be read back as well.
    final data = await StatisticsExchange(
      device.local,
      limited: false,
    ).decode(utf8.decode(preview.parts[PepeHubBackupSection.statistics]!));
    expect(data['records'], hasLength(200001));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('copies made before a restore do not pile up', () async {
    final root = await Directory.systemTemp.createTemp('pepehub-backup-');
    addTearDown(() => root.delete(recursive: true));
    final device = _Device(root);
    addTearDown(device.close);
    final manual = [
      await device.backup.saveLocal(device: 'Телефон'),
      await device.backup.library!.saveLocal(),
    ];
    final preview = device.backup.inspect(
      await device.backup.create(device: 'Телефон'),
    );
    for (var i = 0; i < 5; i++) {
      await device.backup.restore(
        preview,
        sections: {PepeHubBackupSection.library},
      );
    }
    int zips(Directory dir) =>
        dir.listSync().where((f) => f.path.endsWith('.zip')).length;
    expect(zips(await device.backup.directory()), 4);
    expect(zips(await device.backup.library!.directory()), 4);
    // What the user saved stays.
    for (final file in manual) {
      expect(await file.exists(), isTrue);
    }
  });

  test('a file that is not a PepeHub backup is refused', () async {
    final root = await Directory.systemTemp.createTemp('pepehub-backup-');
    addTearDown(() => root.delete(recursive: true));
    final device = _Device(root);
    addTearDown(device.close);
    final library = await device.backup.library!.create();
    expect(
      () => device.backup.inspect(library),
      throwsA(isA<FormatException>()),
    );
  });
}
