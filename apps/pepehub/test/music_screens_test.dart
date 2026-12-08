import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/music/music_lyrics.dart';
import 'package:pepehub/music/music_lyrics_page.dart';
import 'package:pepehub/music/music_statistics_page.dart';
import 'package:pepehub/music/music_tags.dart';
import 'package:pepehub/ui/shelf_components.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/opensubtitles.dart';
import 'package:pepehub/video/opensubtitles_dialog.dart';
import 'package:pepehub/video/video_controller.dart';
import 'package:pepehub/video/video_library_page.dart';
import 'package:pepehub/video/video_repository.dart';

import 'support/video_engine.dart';

Future<void> settle(WidgetTester tester, [int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void narrow(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  for (final width in [360.0, 1280.0]) {
    testWidgets('music statistics show listening and fit $width', (
      tester,
    ) async {
      narrow(tester, width);
      final db = AppDatabase(NativeDatabase.memory());
      final videos = VideoRepository(Repository(db));
      final item = await videos.addSources(
        title: 'Альбом',
        sources: const [
          VideoSourceDraft('one.mp3', 'Один'),
          VideoSourceDraft('two.mp3', 'Два'),
        ],
      );
      final songs = await videos.lessons(itemId: item.id);
      final now = DateTime(2026, 12, 8, 21);
      for (final (i, song) in songs.indexed) {
        final start = now.subtract(Duration(days: i, hours: 2));
        await videos.checkpoint(
          lesson: song,
          progress: VideoProgress(
            lessonId: song.id,
            mediaVersion: song.mediaVersion,
            positionMs: 60000,
            speed: 1,
            updatedAt: start.toUtc(),
          ),
          intervals: [
            VideoInterval(
              id: 'i$i',
              sessionId: 's',
              lessonId: song.id,
              mediaVersion: song.mediaVersion,
              mode: VideoActivityMode.audio,
              startedAt: start.toUtc(),
              offsetMinutes: start.timeZoneOffset.inMinutes,
              startMs: 0,
              endMs: (i + 1) * 20 * 60000,
              wallMs: (i + 1) * 20 * 60000,
              speed: 1,
              mediaKind: 'music',
            ),
          ],
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          home: MusicStatisticsPage(repository: videos, now: () => now),
        ),
      );
      await settle(tester);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-statistics-hero')),
        findsOneWidget,
      );
      expect(find.text('1 ч'), findsWidgets);
      expect(
        find.byKey(const ValueKey('music-statistics-days')),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('music-statistics-tracks')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('Два · '), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('music-stats-period:365')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-statistics-months')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await db.close();
    });
  }

  testWidgets('synced lyrics follow the song; a tap on a line seeks there', (
    tester,
  ) async {
    narrow(tester, 400);
    final root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('pepehub-lyrics-'),
    );
    addTearDown(() => root!.delete(recursive: true));
    final song = File('${root!.path}/song.mp3');
    await tester.runAsync(() async {
      await song.writeAsBytes(List.filled(64, 0));
      await File('${root.path}/song.lrc').writeAsString(
        '[00:01.00]Первая строка\n[00:10.00]Вторая строка\n[00:20.00]Третья',
      );
    });
    final db = AppDatabase(NativeDatabase.memory());
    final videos = VideoRepository(Repository(db));
    final item = await videos.addSources(
      title: 'Single',
      sources: [VideoSourceDraft(song.path, 'Песня')],
    );
    final engine = TestVideoEngine();
    final player = VideoPlaybackController(
      repository: videos,
      engine: engine,
      lessons: await videos.lessons(itemId: item.id),
      checkpointPeriod: null,
    );
    await tester.runAsync(() => player.load(0));
    await tester.pumpWidget(
      MaterialApp(
        home: MusicLyricsPage(
          player: player,
          store: MusicLyricsStore(videos.repository),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('Вторая строка'), findsOneWidget);
    engine.tick(12000, playing: true);
    await tester.pump();
    final second = tester.widget<Text>(find.text('Вторая строка'));
    final first = tester.widget<Text>(find.text('Первая строка'));
    expect(second.style!.fontWeight, FontWeight.w700);
    expect(first.style!.fontWeight, FontWeight.w500);
    await tester.tap(find.text('Третья'));
    await settle(tester, 2);
    expect(engine.seeks.last, 20000);
    expect(find.textContaining('Файл рядом с песней'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await player.close();
      player.dispose();
      await db.close();
    });
  });

  testWidgets('without lyrics the page offers LRCLIB and keeps what it found', (
    tester,
  ) async {
    narrow(tester, 360);
    final db = AppDatabase(NativeDatabase.memory());
    final videos = VideoRepository(Repository(db));
    final item = await videos.addSources(
      title: 'Stream',
      sources: const [VideoSourceDraft('https://example.org/a.mp3', 'Кукушка')],
    );
    final engine = TestVideoEngine();
    final player = VideoPlaybackController(
      repository: videos,
      engine: engine,
      lessons: await videos.lessons(itemId: item.id),
      checkpointPeriod: null,
    );
    await tester.runAsync(() => player.load(0));
    final asked = <Uri>[];
    await tester.pumpWidget(
      MaterialApp(
        home: MusicLyricsPage(
          player: player,
          store: MusicLyricsStore(videos.repository),
          online: () => LrcLibClient(
            MockClient((request) async {
              asked.add(request.url);
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode([
                    {'plainLyrics': 'Песен ещё ненаписанных'},
                  ]),
                ),
                200,
              );
            }),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('music-lyrics-search')), findsOneWidget);
    expect(asked, isEmpty, reason: 'nothing goes out until asked');
    await tester.tap(find.byKey(const ValueKey('music-lyrics-search')));
    await settle(tester);
    expect(find.text('Песен ещё ненаписанных'), findsOneWidget);
    expect(asked.single.queryParameters['track_name'], 'Кукушка');
    final kept = await tester.runAsync(
      () => MusicLyricsStore(videos.repository).read(player.current!),
    );
    expect(kept!.source, MusicLyricsSource.online);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await player.close();
      player.dispose();
      await db.close();
    });
  });

  testWidgets('OpenSubtitles: asks for the key, searches, returns the file', (
    tester,
  ) async {
    narrow(tester, 360);
    final db = AppDatabase(NativeDatabase.memory());
    final repository = Repository(db);
    const lesson = VideoLesson(
      id: 'l',
      itemId: 'i',
      title: 'Серия 5',
      module: '',
      source: 'https://example.org/The.Expanse.S02E05.mkv',
      mediaVersion: 'v',
      ordinal: 0,
    );
    final keys = <String>[];
    VideoSubtitleFileResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final file = await showOpenSubtitlesSearch(
                context,
                lesson: lesson,
                repository: repository,
                client: (key) {
                  keys.add(key);
                  return OpenSubtitlesClient(
                    MockClient((request) async {
                      if (request.url.path == '/api/v1/subtitles') {
                        return http.Response(
                          jsonEncode({
                            'data': [
                              {
                                'attributes': {
                                  'language': 'ru',
                                  'release': 'The.Expanse.S02E05.RUS',
                                  'files': [
                                    {'file_id': 7, 'file_name': 'ru.srt'},
                                  ],
                                },
                              },
                            ],
                          }),
                          200,
                        );
                      }
                      if (request.url.path == '/api/v1/download') {
                        return http.Response(
                          jsonEncode({'link': 'https://dl.example.org/7'}),
                          200,
                        );
                      }
                      return http.Response.bytes(
                        utf8.encode(
                          '1\n00:00:01,000 --> 00:00:02,000\nПривет\n',
                        ),
                        200,
                      );
                    }),
                    key,
                  );
                },
              );
              result = VideoSubtitleFileResult(file?.name);
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    expect(find.byKey(const ValueKey('opensubtitles-dialog')), findsOneWidget);
    final query = tester.widget<TextField>(
      find.byKey(const ValueKey('opensubtitles-query')),
    );
    expect(query.controller!.text, 'The Expanse');
    // On a phone the title field keeps most of the width.
    expect(
      tester.getSize(find.byKey(const ValueKey('opensubtitles-query'))).width,
      greaterThan(260),
    );
    expect(find.text('2'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('opensubtitles-search')));
    await settle(tester);
    // No key yet: the key dialog opens first.
    await tester.enterText(
      find.byKey(const ValueKey('opensubtitles-key')),
      'my-key',
    );
    await tester.tap(find.byKey(const ValueKey('opensubtitles-key-save')));
    await settle(tester);
    expect(
      await tester.runAsync(() => repository.meta(openSubtitlesKeyKey)),
      'my-key',
    );
    expect(find.byKey(const ValueKey('opensubtitles-hit:7')), findsOneWidget);
    expect(find.textContaining('S02E05'), findsWidgets);
    expect(tester.takeException(), isNull);
    expect(keys.last, 'my-key');
    await tester.tap(find.byKey(const ValueKey('opensubtitles-hit:7')));
    await settle(tester);
    expect(result?.name, 'ru.srt');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await db.close();
  });

  testWidgets(
    'a catalog of 1500 songs: artists are built lazily, tags read once',
    (tester) async {
      narrow(tester, 400);
      final db = AppDatabase(NativeDatabase.memory());
      final videos = VideoRepository(Repository(db));
      for (var folder = 0; folder < 30; folder++) {
        await videos.addSources(
          title: 'Folder $folder',
          sources: [
            for (var i = 0; i < 50; i++)
              VideoSourceDraft('f$folder/s$i.mp3', 'f$folder-s$i'),
          ],
        );
      }
      final reads = <String>{};
      var repeated = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: VideoLibraryPage(
            repository: videos,
            music: true,
            readTags: (lesson) async {
              if (!reads.add(lesson.id)) repeated++;
              final n = int.parse(lesson.title.split('-s').last);
              final folder = lesson.title.split('-').first.substring(1);
              return MusicTags(
                title: 'Song ${lesson.title}',
                artist: 'Artist ${(int.parse(folder) * 50 + n) % 300}',
                album: 'Album $folder',
              );
            },
            navigation: ShelfNavigation(
              current: PepeSection.music,
              onSelect: (_) {},
              onSettings: () {},
            ),
          ),
        ),
      );
      for (var i = 0; i < 80 && reads.length < 1500; i++) {
        await settle(tester, 1);
      }
      await settle(tester);
      expect(reads, hasLength(1500));
      expect(repeated, 0);
      await tester.tap(find.text('Исполнители'));
      await tester.pumpAndSettle();
      final built = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('music-artist:'),
      );
      expect(built, findsWidgets);
      expect(tester.widgetList(built).length, lessThan(40));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await db.close();
    },
  );
}

class VideoSubtitleFileResult {
  final String? name;
  VideoSubtitleFileResult(this.name);
}
