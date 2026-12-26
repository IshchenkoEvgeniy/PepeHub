import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/ui/shelf_components.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/video_auto_discovery.dart';
import 'package:pepehub/video/video_discovery.dart';
import 'package:pepehub/video/video_discovery_scan.dart';
import 'package:pepehub/video/video_folder_sync.dart';
import 'package:pepehub/video/video_import.dart';
import 'package:pepehub/video/video_library_page.dart';
import 'package:pepehub/video/video_repository.dart';

VideoCandidate _found(String path, {int size = 5000000}) =>
    VideoCandidate(source: path, path: path, size: size, modifiedMs: 1);

VideoDiscoveryResult _group(
  List<VideoCandidate> files, [
  Map<String, String> keys = const {},
]) => groupVideoCandidates(
  VideoDiscoveryRequest(
    files,
    knownSources: const {},
    knownFileKeys: const {},
    existingKeys: keys,
    existingTitles: const {},
  ),
);

Future<void> _settle(WidgetTester tester) async {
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
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    videos = VideoRepository(Repository(db));
  });
  tearDown(() => db.close());

  test('files of a disconnected drive are not taken for deleted', () async {
    final gone = '${Directory.systemTemp.path}${Platform.pathSeparator}no.mp4';
    Future<Set<String>> missing(bool there) async =>
        (await PlatformVideoSourceChecker.checkFiles([
          gone,
        ], rootExists: (_) async => there)).missing;
    expect(await missing(false), isEmpty);
    expect(await missing(true), {gone});
  });

  test('a closed folder does not end the search', () async {
    final root = await Directory.systemTemp.createTemp('scan-');
    addTearDown(() => root.delete(recursive: true));
    for (final name in ['a', 'b', 'c']) {
      await Directory('${root.path}/$name').create();
      await File('${root.path}/$name/$name.mkv').writeAsString('x');
    }
    await File('${root.path}/c/code.ts').writeAsString('let a = 1');
    final result = await PlatformVideoDiscoveryScanner.scanFolders(
      [(root: root.path, title: 'Видео')],
      null,
      list: (folder) => folder.path.endsWith('b')
          ? Stream.error(const FileSystemException('Отказано в доступе'))
          : folder.list(),
    );
    expect(result.files.map((f) => f.path.split('/').last).toSet(), {
      'a.mkv',
      'c.mkv',
    });
    expect(result.errors.single, contains('Отказано'));
  });

  test('camera and broadcast formats are videos', () {
    expect(videoExtensions, containsAll(['ts', 'm2ts', 'mts', 'wmv', 'flv']));
    expect(looksLikeVideoFile('a.ts', 2000), isFalse);
    expect(looksLikeVideoFile('a.ts', 20000000), isTrue);
    expect(looksLikeVideoFile('a.mkv', 2000), isTrue);
  });

  test('a lone clip does not take in other videos of its folder', () {
    final key = _group([_found('Видео/Отпуск.mp4')]).groups.single.key;
    final next = _group([_found('Видео/Рецепт.mp4')], {key: 'old'});
    expect(next.groups.single.targetItemId, isNull);
    const old = VideoItem(
      id: 'a',
      title: 'Отпуск',
      kind: VideoItemKind.video,
      discoveryKey: 'folder:видео',
    );
    expect(videoGrowingKey(old), isNull);
  });

  test('episodes that come one by one become one series', () {
    final first = _group([_found('Загрузки/Show.S01E01.mkv')]).groups.single;
    expect(first.kind, VideoGroupKind.series);
    final second = _group(
      [_found('Загрузки/Show.S01E02.mkv')],
      {first.key: 'show'},
    ).groups.single;
    expect(second.targetItemId, 'show');
  });

  test('a file taken out is not offered by a refresh of its folder', () async {
    const drafts = [
      VideoSourceDraft('C:/f/1.mp4', '1', relativeName: '1.mp4'),
      VideoSourceDraft('C:/f/2.mp4', '2', relativeName: '2.mp4'),
    ];
    final item = await videos.addSources(
      title: 'F',
      root: 'C:/f',
      sources: drafts,
    );
    final lessons = await videos.lessons(itemId: item.id);
    await videos.removeLessons([lessons.last.id]);
    final preview = await previewVideoFolder(
      videos,
      item,
      const VideoImportSelection('F', [
        ...drafts,
        VideoSourceDraft('C:/f/3.mp4', '3', relativeName: '3.mp4'),
      ], root: 'C:/f'),
    );
    expect(preview.newCount, 1);
    await preview.apply(const {});
    expect((await videos.lessons(itemId: item.id)).map((l) => l.title), [
      '1',
      '3',
    ]);
  });

  test('a merged course keeps cover, skips, cards and new episodes', () async {
    final show = await videos.addSources(
      title: 'Сериал',
      discoveryKey: 'series:show',
      sources: const [
        VideoSourceDraft('C:/s/1.mp4', '1'),
        VideoSourceDraft('C:/s/2.mp4', '2'),
      ],
    );
    final film = await videos.addSources(
      title: 'Фильм',
      single: true,
      sources: const [VideoSourceDraft('C:/m.mp4', 'm')],
    );
    await videos.setCover(show.id, 'cover.png');
    await videos.saveSkipSettings(show.id, introMs: 30000, outroMs: 0);
    final media = MediaLibrary(videos.repository);
    addTearDown(media.dispose);
    await media.setLink('card', MediaLibraryLink(show.id));
    final course = await videos.mergeIntoCourse(
      title: 'Всё',
      itemIds: [show.id, film.id],
    );
    expect(course.discoveryKey, 'series:show');
    final saved = (await videos.repository.record(course.id))!.payload!;
    expect(saved['cover'], 'cover.png');
    expect((await videos.skipSettings(course.id)).introMs, 30000);
    final link = (await media.link('card'))!;
    expect((link.itemId, link.season), (course.id, 'Сериал'));
  });

  Future<void> open(WidgetTester tester, {bool music = false}) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: VideoLibraryPage(
          repository: videos,
          music: music,
          navigation: ShelfNavigation(
            current: music ? PepeSection.music : PepeSection.video,
            onSelect: (_) {},
            onSettings: () {},
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  Future<void> remove(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('selection-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Убрать из медиатеки…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Убрать из медиатеки'));
    await _settle(tester);
  }

  testWidgets('a long press in the plain list chooses one file', (
    tester,
  ) async {
    await tester.runAsync(
      () => videos.addSources(
        title: 'Папка',
        sources: const [
          VideoSourceDraft('C:/f/1.mp4', 'Первый'),
          VideoSourceDraft('C:/f/2.mp4', 'Второй'),
          VideoSourceDraft('C:/f/3.mp4', 'Третий'),
        ],
      ),
    );
    await open(tester);
    await tester.longPress(find.text('Первый'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 1'), findsOneWidget);
    await tester.tap(find.text('Третий'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 2'), findsOneWidget);
    await remove(tester);
    expect((await tester.runAsync(videos.lessons))!.map((l) => l.title), [
      'Второй',
    ]);
  });

  testWidgets('removing a folder from music leaves its videos', (tester) async {
    await tester.runAsync(
      () => videos.addSources(
        title: 'Концерт',
        sources: const [
          VideoSourceDraft('C:/f/1.mp4', 'Видео'),
          VideoSourceDraft('C:/f/2.mp3', 'Песня', audio: true),
        ],
      ),
    );
    await tester.runAsync(
      () => videos.repository.setMeta('music-grouping', 'folders'),
    );
    await open(tester, music: true);
    await tester.longPress(find.text('Концерт').first);
    await tester.pumpAndSettle();
    await remove(tester);
    expect((await tester.runAsync(videos.lessons))!.map((l) => l.title), [
      'Видео',
    ]);
  });
}
