import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/home_widgets/home_widget_data.dart';
import 'package:pepehub/home_widgets/home_widget_service.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/video_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 22, 9);
  late Directory root;
  late AppDatabase db;
  late Repository repository;
  late AssetStore assets;
  late MediaLibrary media;
  late HomeWidgetData data;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pepehub-widgets-');
    db = AppDatabase(NativeDatabase.memory());
    repository = Repository(db);
    assets = AssetStore(repository, Directory('${root.path}/app'));
    media = MediaLibrary(repository);
    data = HomeWidgetData(
      repository,
      assets: assets,
      mediaLibrary: () => media,
      videos: VideoRepository(repository),
      videoFrame: (_) async => null,
      now: () => now,
    );
  });
  tearDown(() async {
    media.dispose();
    await db.close();
    await root.delete(recursive: true);
  });

  Future<LocalAsset> book(String name, {double? at, String? opened}) async {
    final file = File('${root.path}/$name.txt');
    await file.writeAsString('$name\n\n${'Слово за словом. ' * 200}');
    final asset = await assets.addBook(XFile(file.path));
    final library = ReadingLibrary(repository);
    await library.index(assets, asset);
    if (at != null) {
      final info = await library.shelfInfo(asset.hash);
      await repository.setMeta(
        'reader:${asset.hash}',
        jsonEncode({
          'chapter': 0,
          'textOffset': ((info['length'] as num) * at).round(),
          'updatedAt': opened,
        }),
      );
    }
    return asset;
  }

  test('continue offers the book opened last, not a finished one', () async {
    expect(await data.continueItems(), isEmpty);
    await book('Нечитанная');
    final first = await book(
      'Первая',
      at: .25,
      opened: '2026-12-20T10:00:00.000Z',
    );
    final last = await book(
      'Последняя',
      at: .5,
      opened: '2026-12-21T10:00:00.000Z',
    );
    await repository.setMeta('reader:broken', 'not json');

    Future<Map> shown() async => (await data.continueItems())['book']! as Map;
    var item = await shown();
    expect(item['target'], {
      'open': 'book',
      'id': last.bookId,
      'hash': last.hash,
    });
    expect(item['label'], anyOf('49%', '50%'));

    await repository.setMeta(
      'reading-book:${last.bookId}',
      jsonEncode({
        'overrides': {'status': 'finished'},
      }),
    );
    item = await shown();
    expect((item['target'] as Map)['id'], first.bookId);
    await repository.setMeta('reading-library-hidden:${first.bookId}', '1');
    expect(await data.continueItems(), isEmpty);
  });

  test('the audiobook heard last feeds the player and is not loaded', () async {
    final files = <XFile>[];
    for (final name in ['1', '2']) {
      final file = File('${root.path}/$name.mp3');
      await file.writeAsBytes([
        ...'ID3'.codeUnits,
        ...List.filled(64, name.codeUnitAt(0)),
      ]);
      files.add(XFile(file.path));
    }
    final asset = await assets.importAudioBook(files, title: 'Аудио');
    expect(await data.player(null), isEmpty);
    final tracks = await assets.audioTracks(asset.bookId);
    await db.customStatement('UPDATE audio_tracks SET duration_ms=3600000');
    final edition =
        (await db.customSelect('SELECT id FROM audio_editions').getSingle())
            .read<String>('id');
    await db.customStatement(
      'INSERT INTO audio_progress(edition_id,track_id,position_ms,'
      'manifest_revision,speed,updated_at) VALUES(?,?,?,1,2.0,?)',
      [edition, tracks.last.id, 1800000, '2026-12-21T10:00:00.000Z'],
    );
    final player = await data.player(null);
    expect(player['title'], 'Аудио');
    expect(player['remaining'], 'Осталось 15 мин', reason: 'at double speed');
    expect(player['fraction'], .75);
    expect(player['playing'], false);
    await repository.setMeta(
      'audio-status-override:${asset.bookId}',
      'finished',
    );
    expect(await data.player(null), isEmpty);
  });

  test('goal adds reading and listening and keeps the streak', () async {
    Future<void> read(String key, DateTime start, int minutes) =>
        repository.setMeta(
          'reading-session:$key',
          jsonEncode({
            'bookId': 'b',
            'spans': [
              {
                'start': start.toUtc().toIso8601String(),
                'end': start
                    .add(Duration(minutes: minutes))
                    .toUtc()
                    .toIso8601String(),
                'activeMs': minutes * 60000,
              },
            ],
          }),
        );
    await read('a', DateTime(2026, 12, 20, 12), 10);
    await read('b', DateTime(2026, 12, 21, 12), 10);
    await repository.setMeta('reading-daily-goal', '25');
    var goal = await data.goal();
    expect(
      [goal['day'], goal['readingMs'], goal['streak'], goal['activeToday']],
      ['2026-12-22', 0, 2, false],
    );
    await read('c', DateTime(2026, 12, 22, 8), 15);
    goal = await data.goal();
    expect(
      [goal['readingMs'], goal['streak'], goal['activeToday']],
      [900000, 3, true],
    );
    expect([goal['readingGoal'], goal['audioGoal']], [25, 30]);
  });

  test('upcoming joins a day of one season and skips past dates', () {
    final season = mediaLibraryItem('series', {
      ...mediaDraftValues('series', status: 'paused'),
      'title': 'Сезон 2',
      'series': 'Декстер',
      'seriesIndex': 2,
      'episodes': [
        for (final (n, d) in [
          (7, '2026-12-20'),
          (8, '2026-12-22'),
          (9, '2026-12-25'),
          (10, '2026-12-25'),
        ])
          {'n': n, 'd': d},
      ],
    });
    final film = mediaLibraryItem('movie', {
      ...mediaDraftValues('movie', status: mediaPlannedStatus),
      'title': 'Кино',
      'releaseDate': '2026-12-24',
    });
    final rows = homeWidgetUpcoming([season, film], now: now);
    expect(
      [for (final r in rows) (r['date'], r['title'], r['detail'])],
      [
        ('2026-12-22', 'Декстер', 'S2E8'),
        ('2026-12-24', 'Кино', 'Фильм'),
        ('2026-12-25', 'Декстер', 'S2E9–10'),
      ],
    );
  });

  test('sleep button steps through the times and switches off', () {
    ({int? minutes, String mode}) next(String mode, [int? seconds]) =>
        nextHomeWidgetSleep(
          mode,
          seconds == null ? null : Duration(seconds: seconds),
        );
    expect(next('off'), (minutes: 15, mode: 'duration'));
    expect(next('duration', 899), (minutes: 30, mode: 'duration'));
    expect(next('duration', 500), (minutes: 15, mode: 'duration'));
    expect(next('duration', 3599), (minutes: null, mode: 'chapter'));
    expect(next('chapter'), (minutes: null, mode: 'duration'));
  });

  test('service sends every section and opens a waiting tap once', () async {
    final waiting = ['{"open":"statistics"}'];
    final updates = <Map>[], opened = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(homeWidgetChannel, (call) async {
      switch (call.method) {
        case 'next':
          return waiting.isEmpty ? null : waiting.removeAt(0);
        case 'update':
          updates.add(call.arguments as Map);
          return ['goal'];
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(homeWidgetChannel, null),
    );
    final service = HomeWidgetService(
      data: data,
      onOpen: (target) async => opened.add('${target['open']}'),
    );
    addTearDown(service.dispose);
    await service.start();
    await service.refresh();
    expect(opened, ['statistics']);
    expect(updates.single.keys, {
      'theme',
      'continue',
      'player',
      'goal',
      'upcoming',
    });
    for (final value in updates.single.values) {
      expect(jsonDecode(value as String), isA<Map>());
    }
  });
}
