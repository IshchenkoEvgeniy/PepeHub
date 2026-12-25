// Opt-in documentation renderer. Uses real product widgets, a memory database,
// synthetic books and a fixed player state. Never opens a user's library.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:pepehub/audio/audio_journal.dart';
import 'package:pepehub/audio/audio_resume.dart';
import 'package:pepehub/audio/m4b_chapters.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/library_service.dart';
import 'package:pepehub/main.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/media/audio_controller.dart';
import 'package:pepehub/reader/epub.dart';
import 'package:pepehub/reader/reader_layout.dart';
import 'package:pepehub/reader/reader_page.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_notes_page.dart';
import 'package:pepehub/recommendations/book_catalog.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/ui/audio_page.dart';
import 'package:pepehub/ui/library_archive_page.dart';
import 'package:pepehub/ui/recommendations_page.dart';
import 'package:pepehub/ui/settings_page.dart';
import 'package:pepehub/ui/shelf_components.dart';
import 'package:pepehub/ui/statistics_hub_page.dart';
import 'package:pepehub/ui/library_work_page.dart';
import 'package:pepehub/ui/reading_statistics_page.dart';
import 'package:pepehub/ui/audio_statistics_page.dart';
import 'package:pepehub/video/video_statistics_page.dart';
import 'package:pepehub/video/video_library_page.dart';
import 'package:pepehub/ui/statistics_management_page.dart';
import 'package:pepehub/ui/goal_settings_page.dart';
import 'package:pepehub/ui/reading_plan_page.dart';
import 'package:pepehub/ui/library_data_page.dart';
import 'package:pepehub/ui/storage_settings_page.dart';
import 'package:pepehub/ui/playback_settings_page.dart';
import 'package:pepehub/ui/reading_roots_page.dart';
import 'package:pepehub/ui/audio_roots_page.dart';
import 'package:pepehub/ui/hidden_deleted_page.dart';
import 'package:pepehub/ui/library_trash_page.dart';
import 'package:pepehub/ui/activity_page.dart';
import 'package:pepehub/ui/library_series_editor_page.dart';
import 'package:pepehub/ui/library_notes_page.dart';
import 'package:pepehub/vocabulary/vocabulary_page.dart';
import 'package:pepehub/ui/statistics_exchange_page.dart';
import 'package:pepehub/diagnostics/error_log_page.dart';
import 'package:pepehub/ui/import_folder_page.dart';
import 'package:pepehub/video/video_repository.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/video_thumbnails.dart';
import 'package:pepehub/vocabulary/vocabulary_repository.dart';

class DocumentationPlayer extends ChangeNotifier implements AudioController {
  @override
  final bookFinished = ValueNotifier<String?>(null);
  @override
  late final playbackPosition = ValueNotifier(position);
  @override
  void dispose() {
    playbackPosition.dispose();
    super.dispose();
  }

  @override
  final AssetStore assets;
  @override
  final List<LocalAsset> tracks;
  DocumentationPlayer(this.assets, this.tracks, this.artwork);
  @override
  Uri? artwork;
  @override
  int seekStepSeconds = 10, seekForwardSeconds = 10;
  @override
  double defaultSpeed = 1;
  @override
  String title = 'Северный ветер',
      error = '',
      sidecarError = '',
      chapterError = '',
      durationError = '',
      sleepMode = 'time';
  @override
  bool loading = false,
      scanningDurations = false,
      sleepFade = true,
      sleepRewind = true;
  @override
  int sleepRewindSeconds = 10;
  @override
  bool resumeAfterInterruption = false;
  @override
  AudioRewindSettings rewindSettings = const AudioRewindSettings();
  @override
  List<BookChapter> chapters = [];
  @override
  DateTime? sleepUntil = DateTime(2026, 10, 13, 23);
  @override
  LocalAsset get current => tracks[1];
  @override
  int get trackIndex => 1;
  @override
  int get knownDurations => tracks.length;
  @override
  bool get canPlay => true;
  @override
  bool get playing => true;
  @override
  double get speed => 1.25;
  @override
  Duration get position => const Duration(minutes: 18, seconds: 24);
  @override
  Duration get duration => const Duration(minutes: 45);
  @override
  Duration get bookPosition =>
      const Duration(hours: 1, minutes: 3, seconds: 24);
  @override
  Duration get bookDuration => const Duration(hours: 6);
  @override
  double get bookFraction => bookPosition.inSeconds / bookDuration.inSeconds;
  @override
  Duration get remainingAtSpeed => Duration(
    seconds: ((bookDuration - bookPosition).inSeconds / speed).round(),
  );
  @override
  Duration trackDuration(String id) => const Duration(minutes: 45);
  @override
  AudioJournal get journal => AudioJournal(assets.repository);
  @override
  Future<void> flushJournal() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const demoTitles = [
  'Северный ветер',
  'Атлас тишины',
  'Архитектура привычек',
  'Город у моря',
  'Завтра начинается сегодня',
  'Дорога к маяку',
];
const demoAuthors = [
  'Анна Волкова',
  'Михаил Лесной',
  'Елена Соколова',
  'Илья Северин',
  'Мария Орлова',
  'Алексей Мирный',
];
const demoParagraphs = [
  'В тот вечер северный ветер принёс в город запах моря. Анна остановилась на пустой набережной и впервые за долгое время никуда не спешила.',
  'Она достала из кармана маленький блокнот. На первой странице было всего три слова: «Замечать. Запоминать. Возвращаться». За этими словами начиналась история, которую она собиралась написать.',
  'За рекой зажглись окна старой библиотеки. Между полками там всегда находилось место для неожиданной встречи — с человеком, с мыслью, с книгой, которую раньше не замечаешь.',
  'Чтение не требовало от неё закончить всё сегодня. Достаточно было одной главы, одной отмеченной строки, одного вопроса, который хотелось унести с собой.',
  'Город медленно стихал. Вдали прозвучал корабельный гудок, и Анна улыбнулась: иногда путь начинается с разрешения остановиться.',
];

Future<File> demoCover(Directory directory, int index) async {
  const colors = [
    Color(0xff315263),
    Color(0xff6d463f),
    Color(0xff38594e),
    Color(0xff5b486d),
    Color(0xff78603b),
    Color(0xff374574),
  ];
  final recorder = ui.PictureRecorder();
  final painter = Canvas(recorder);
  painter.drawRect(
    const Rect.fromLTWH(0, 0, 360, 520),
    Paint()..color = colors[index],
  );
  painter.drawCircle(
    const Offset(290, 90),
    150,
    Paint()..color = const Color(0xffefe4cb).withValues(alpha: .1),
  );
  painter.drawCircle(
    const Offset(45, 500),
    220,
    Paint()..color = const Color(0xff0d1a25).withValues(alpha: .23),
  );
  painter.drawLine(
    const Offset(30, 155),
    const Offset(330, 155),
    Paint()
      ..color = const Color(0xffefdab1)
      ..strokeWidth = 1,
  );
  void text(String value, double y, double size, String family, Color color) {
    final paragraph = TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontFamily: family,
          fontSize: size,
          color: color,
          height: 1.12,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 295);
    paragraph.paint(painter, Offset(32, y));
  }

  text(
    demoAuthors[index].toUpperCase(),
    56,
    16,
    'Onest',
    const Color(0xffefe4cb),
  );
  text(
    demoTitles[index],
    187,
    47,
    'CormorantGaramond',
    const Color(0xfffbefda),
  );
  text('ДЕМОНСТРАЦИОННАЯ КНИГА', 465, 11, 'Onest', const Color(0xffefe4cb));
  final picture = recorder.endRecording(),
      image = await picture.toImage(360, 520);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  final file = await File('${directory.path}/cover-$index.png')
      .writeAsBytes(bytes!.buffer.asUint8List());
  image.dispose();
  picture.dispose();
  return file;
}

const demoPalette = [
  Color(0xff315263),
  Color(0xff6d463f),
  Color(0xff38594e),
  Color(0xff5b486d),
  Color(0xff78603b),
  Color(0xff374574),
  Color(0xff6a3550),
  Color(0xff2f5d62),
];

/// A 2:3 poster of a demo film or series: a colour field and its title.
Future<Uint8List> demoPoster(String title, String top, int index) async {
  final recorder = ui.PictureRecorder();
  final painter = Canvas(recorder);
  final color = demoPalette[index % demoPalette.length];
  painter.drawRect(const Rect.fromLTWH(0, 0, 360, 540), Paint()..color = color);
  painter.drawCircle(
    Offset(80.0 + index * 37 % 200, 150),
    170,
    Paint()..color = const Color(0xfff3e3c3).withValues(alpha: .12),
  );
  painter.drawRect(
    const Rect.fromLTWH(0, 380, 360, 160),
    Paint()..color = const Color(0xff0b1219).withValues(alpha: .45),
  );
  void text(String value, double y, double size, String family) {
    (TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontFamily: family,
          fontSize: size,
          color: const Color(0xfffbefda),
          height: 1.1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 300)).paint(painter, Offset(30, y));
  }

  text(top.toUpperCase(), 40, 15, 'Onest');
  text(title, 400, 40, 'CormorantGaramond');
  final picture = recorder.endRecording(),
      image = await picture.toImage(360, 540);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return bytes!.buffer.asUint8List();
}

/// A 16:9 «frame» of a demo video: sky, sun and hills in [seed]'s colours.
Future<Uint8List> demoFrame(int seed) async {
  const skies = [
    (Color(0xff1d3557), Color(0xffe9a66b)),
    (Color(0xff0f2a3d), Color(0xff6fa8c8)),
    (Color(0xff3a2348), Color(0xffd98479)),
    (Color(0xff16302b), Color(0xff9cc49a)),
    (Color(0xff2b2d42), Color(0xffef8354)),
    (Color(0xff22344a), Color(0xffc9d6df)),
  ];
  final sky = skies[seed % skies.length];
  final recorder = ui.PictureRecorder();
  final painter = Canvas(recorder);
  painter.drawRect(
    const Rect.fromLTWH(0, 0, 640, 360),
    Paint()
      ..shader = ui.Gradient.linear(Offset.zero, const Offset(0, 360), [
        sky.$1,
        sky.$2,
      ]),
  );
  painter.drawCircle(
    Offset(120.0 + seed * 53 % 400, 120.0 + seed * 17 % 60),
    46,
    Paint()..color = const Color(0xfffff1d6).withValues(alpha: .9),
  );
  for (var layer = 0; layer < 2; layer++) {
    final path = Path()..moveTo(0, 360);
    for (var x = 0; x <= 640; x += 80) {
      path.lineTo(
        x.toDouble(),
        230.0 + layer * 50 + ((x + seed * 31 + layer * 90) % 160 - 80) * .5,
      );
    }
    path
      ..lineTo(640, 360)
      ..close();
    painter.drawPath(
      path,
      Paint()..color = Color.lerp(sky.$1, Colors.black, .35 + layer * .25)!,
    );
  }
  final picture = recorder.endRecording(),
      image = await picture.toImage(640, 360);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return bytes!.buffer.asUint8List();
}

/// Frames painted while seeding; the gallery never decodes a real file.
class DemoFrames implements VideoFrameSource {
  final Map<String, Uint8List> frames;
  DemoFrames(this.frames);
  @override
  int get concurrency => 4;
  @override
  Future<Uint8List?> frame(VideoLesson lesson) =>
      Future.value(frames[lesson.id]);
}

void main() {
  testWidgets(
    'render README gallery from the current widgets',
    (tester) async {
      debugPrintSynchronously('Loading fonts');
      await tester.runAsync(() async {
        for (final family in {
          'Roboto': 'Onest.ttf',
          'Onest': 'Onest.ttf',
          'Oswald': 'Oswald.ttf',
          'CormorantGaramond': 'CormorantGaramond.ttf',
          'ReaderLora': 'Lora.ttf',
          'Manrope': 'Manrope.ttf',
        }.entries) {
          await (FontLoader(family.key)..addFont(
                File('assets/fonts/${family.value}')
                    .readAsBytes()
                    .then(ByteData.sublistView),
              ))
              .load();
          debugPrintSynchronously('Loaded ${family.key}');
        }
        await (FontLoader('MaterialIcons')..addFont(
              File('build/unit_test_assets/fonts/MaterialIcons-Regular.otf')
                  .readAsBytes()
                  .then(ByteData.sublistView),
            ))
            .load();
      });
      debugPrintSynchronously('Fonts ready');
      final temporary = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('pepehub-readme-'),
      ))!;
      final db = AppDatabase(NativeDatabase.memory()), repo = Repository(db);
      debugPrintSynchronously('Temporary ready');
      final assets = AssetStore(repo, Directory('${temporary.path}/assets'));
      final library = ReadingLibrary(repo),
          books = <LocalAsset>[],
          covers = <File>[];
      final appearance = AppTheme(repo);
      final client = MockClient(
        (_) => throw StateError(
          'Documentation must not contact external services',
        ),
      );
      final service = LibraryService(repo, client, assets: assets);
      final videos = VideoRepository(repo);
      final media = MediaLibrary(repo, assets: assets);
      final frames = <String, Uint8List>{};
      final thumbnails = VideoThumbnails(
        source: DemoFrames(frames),
        directory: () async => null,
      );
      final key = GlobalKey();
      final output = Directory(
        Platform.environment['PEPEHUB_SCREENSHOT_OUT'] ??
            '../../docs/screenshots',
      );
      await tester.runAsync(() => output.create(recursive: true));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        debugPrintSynchronously('Seeding');
        await tester.runAsync(() async {
          for (var i = 0; i < demoTitles.length; i++) {
            covers.add(await demoCover(temporary, i));
            final source = await File('${temporary.path}/${demoTitles[i]}.txt')
                .writeAsString(
                  List.generate(
                    5 + i,
                    (_) => demoParagraphs.join('\n\n'),
                  ).join('\n\n'),
                );
            final asset = await assets.importBook(XFile(source.path));
            books.add(asset);
            await repo.put('book', asset.bookId, {
              'title': demoTitles[i],
              'authors': [demoAuthors[i]],
              'format': 'txt',
              'status': i == 2
                  ? 'finished'
                  : i < 2
                  ? 'active'
                  : 'planned',
            });
            await library.index(assets, asset);
            await library.update('reading-index:${asset.hash}', {
              'title': demoTitles[i],
              'authors': [demoAuthors[i]],
              'cover': covers[i].path,
              'series': i < 2 ? 'Морские истории' : null,
              'metadataVersion': 2,
            });
            await library.update('reader:${asset.hash}', {
              'chapter': 0,
              'paragraph': i == 2
                  ? 999
                  : i < 2
                  ? 6 + i * 3
                  : 0,
            });
            await library.update('reading-book:${asset.bookId}', {
              'favorite': i == 0,
            });
          }
          for (var i = 0; i < 3; i++) {
            await library.saveNote(
              ReadingNote(
                id: uuid.v4(),
                bookId: books[0].bookId,
                hash: books[0].hash,
                bookTitle: demoTitles[0],
                chapterTitle: 'Глава 1. Набережная',
                quote: demoParagraphs[i + 1],
                comment: [
                  'Хочу возвращаться к этой мысли, когда день становится слишком шумным.',
                  'Библиотека как место встречи, а не просто хранения книг.',
                  'Одна глава в день — хороший ритм.',
                ][i],
                color: ['yellow', 'blue', 'green'][i],
                updated: '2026-10-13T12:00:00.000Z',
                chapter: 0,
                start: demoParagraphs
                    .take(i + 1)
                    .fold<int>(0, (total, text) => total + text.length + 2),
                end:
                    demoParagraphs
                        .take(i + 1)
                        .fold<int>(
                          0,
                          (total, text) => total + text.length + 2,
                        ) +
                    demoParagraphs[i + 1].length,
                tags: [
                  ['Идеи', 'Тишина', 'Привычки'][i],
                ],
                characters: ['Анна'],
              ),
            );
          }
          final now = DateTime.now();
          for (var day = 0; day < 28; day++) {
            if (day % 6 == 0) continue;
            final start = DateTime(now.year, now.month, now.day - day, 19, 10),
                minutes = 20 + (day % 5) * 8;
            await repo.put('session', uuid.v4(), {
              'bookId': books[day % books.length].bookId,
              'kind': 'reading',
              'startedAt': start.toUtc().toIso8601String(),
              'endedAt': start
                  .add(Duration(minutes: minutes))
                  .toUtc()
                  .toIso8601String(),
              'activeSeconds': minutes * 60,
              'timezone': 'UTC',
              'offsetMinutes': start.timeZoneOffset.inMinutes,
              'source': 'manual',
            });
            await AudioJournal(repo).put(
              'audio_event',
              uuid.v4(),
              ListeningSegment(
                books[0].bookId,
                'demo-track',
                0,
                minutes * 75000,
                minutes * 60000,
                1.25,
                start,
              ).data,
            );
          }
          final store = RecommendationStore(repo),
              category = await store.saveCategory('Следующие книги');
          await store.saveCategory('Любимые истории');
          for (var i = 0; i < 4; i++) {
            await store.saveBook(
              RecommendedBook(
                id: uuid.v4(),
                catalog: CatalogBook(
                  source: 'manual',
                  sourceId: 'demo-$i',
                  sourceUrl: '',
                  data: {
                    'title': demoTitles[i],
                    'authors': [demoAuthors[i]],
                    'description': demoParagraphs[i],
                    'subjects': ['Современная проза', 'Путешествия'],
                  },
                ),
                notes: [
                  'Для тихого вечера',
                  'Продолжение морских историй',
                  'Обсудить в книжном клубе',
                  'Совет друга',
                ][i],
                categories: {if (i < 3) category: null},
                genres: [
                  ['Проза'],
                  ['Приключения', 'Проза'],
                  ['Проза'],
                  ['Фантастика'],
                ][i],
                tags: [if (i.isEven) 'на-отпуск'],
                createdAt: '2026-10-13T12:00:00.000Z',
              ),
            );
          }
          // Personal library: outcomes of the year with ratings and dates.
          final year = DateTime.now().year;
          String day(int month, int d) =>
              '$year-${month.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
          final store2 = service.covers!;
          const cards = [
            (0, 'book', 'finished', 9, 11, 24, 'Морские истории', 1),
            (1, 'book', 'finished', 8, 10, 30, 'Морские истории', 2),
            (2, 'audiobook', 'finished', 10, 9, 12, null, null),
            (3, 'book', 'finished', 7, 8, 3, null, null),
            (4, 'audiobook', 'paused', null, 0, 0, null, null),
            (5, 'book', 'abandoned', 5, 0, 0, null, null),
          ];
          for (final c in cards) {
            final audio = c.$2 == 'audiobook';
            final draft = service.emptyDraft(audio: audio);
            final finished = c.$3 == 'finished';
            await service.add(
              draft.withValues({
                ...draft.values,
                'title': demoTitles[c.$1],
                'author': [demoAuthors[c.$1]],
                'status': c.$3,
                'rating': c.$4,
                'startDate': finished ? day(c.$5, 1) : day(7, 10),
                if (finished) 'endDate': day(c.$5, c.$6),
                'total': audio ? 540 : 320,
                'progress': finished ? (audio ? 540 : 320) : (audio ? 210 : 96),
                'genre': ['Современная проза'],
                'cover':
                    'pepehub-cover:${await store2.upload(await covers[c.$1].readAsBytes())}',
                if (c.$7 != null) 'series': c.$7,
                if (c.$8 != null) 'seriesIndex': c.$8,
              }),
              '',
            );
          }

          // Media files: a series by seasons, a course, films, a folder.
          final mediaRoot = Directory('${temporary.path}/media');
          await mediaRoot.create();
          var fileNo = 0;
          Future<List<VideoLesson>> folder(
            String title,
            List<(String, String, int)> files, {
            bool course = false,
            bool single = false,
          }) async {
            final sources = <VideoSourceDraft>[];
            for (final file in files) {
              final path = '${mediaRoot.path}/video-${fileNo++}.mp4';
              await File(path).writeAsString('demo');
              sources.add(
                VideoSourceDraft(
                  path,
                  file.$2,
                  module: file.$1,
                  durationMs: file.$3 * 60000,
                  size: file.$3 * 9000000,
                ),
              );
            }
            final item = await videos.addSources(
              title: title,
              root: single ? null : '${mediaRoot.path}/$title',
              single: single,
              course: course,
              sources: sources,
            );
            final lessons = await videos.lessons(itemId: item.id);
            for (final lesson in lessons) {
              frames[lesson.id] = await demoFrame(fileNo * 7 + lesson.ordinal);
            }
            return lessons;
          }

          final harbor = await folder('Тихая гавань', [
            for (var e = 1; e <= 6; e++) ('Сезон 1', 'Серия $e', 45),
            for (var e = 1; e <= 4; e++) ('Сезон 2', 'Серия $e', 48),
          ]);
          final photo = await folder('Основы фотографии', [
            ('Модуль 1. Камера', 'Выдержка и диафрагма', 18),
            ('Модуль 1. Камера', 'Светочувствительность', 14),
            ('Модуль 1. Камера', 'Фокус и резкость', 21),
            ('Модуль 2. Кадр', 'Композиция', 25),
            ('Модуль 2. Кадр', 'Свет у окна', 19),
            ('Модуль 2. Кадр', 'Портрет на улице', 23),
            ('Модуль 3. Обработка', 'Цвет и баланс белого', 27),
          ], course: true);
          final aurora = await folder('Северное сияние', [
            ('', 'Северное сияние', 128),
          ], single: true);
          final city = await folder('Город без сна', [
            ('', 'Город без сна', 112),
          ], single: true);
          await folder('Лето на Байкале', [
            for (var e = 1; e <= 5; e++) ('', 'Байкал $e', 3 + e),
          ]);
          Future<void> watch(
            VideoLesson lesson,
            int daysAgo,
            int hour,
            int from,
            int to, {
            double speed = 1,
          }) {
            final start = DateTime(
              now.year,
              now.month,
              now.day - daysAgo,
              hour,
            );
            final wall = ((to - from) * 60000 / speed).round();
            return videos.checkpoint(
              lesson: lesson,
              durationMs: lesson.durationMs,
              progress: VideoProgress(
                lessonId: lesson.id,
                mediaVersion: lesson.mediaVersion,
                positionMs: to * 60000,
                speed: speed,
                updatedAt: start.add(Duration(milliseconds: wall)),
              ),
              intervals: [
                VideoInterval(
                  id: uuid.v4(),
                  sessionId: uuid.v4(),
                  lessonId: lesson.id,
                  mediaVersion: lesson.mediaVersion,
                  mode: VideoActivityMode.visual,
                  startedAt: start,
                  offsetMinutes: start.timeZoneOffset.inMinutes,
                  startMs: from * 60000,
                  endMs: to * 60000,
                  wallMs: wall,
                  speed: speed,
                ),
              ],
            );
          }

          for (var e = 0; e < 6; e++) {
            await watch(harbor[e], 26 - e * 2, 21, 0, 45);
          }
          await watch(harbor[6], 9, 22, 0, 48);
          await watch(harbor[7], 6, 21, 0, 48);
          await watch(harbor[8], 1, 22, 0, 22);
          for (var l = 0; l < 5; l++) {
            await watch(
              photo[l],
              20 - l * 3,
              8,
              0,
              photo[l].durationMs! ~/ 60000,
              speed: 1.5,
            );
          }
          await watch(photo[5], 2, 8, 0, 9, speed: 1.5);
          await watch(aurora.single, 12, 20, 0, 128);
          await watch(city.single, 3, 19, 0, 41);

          // Media library: what was watched, with posters and ratings.
          Future<String> poster(String title, String top, int i) async =>
              'pepehub-cover:${await media.covers!.upload(await demoPoster(title, top, i))}';
          const harborId = '0d6c3f4e-9a51-4b8e-8f3a-5c1e2b7d9a10';
          await media.saveAll([
            mediaLibraryItem('movie', {
              ...mediaDraftValues('movie'),
              'title': 'Северное сияние',
              'year': 2019,
              'author': ['Ирина Белова'],
              'genre': ['драма'],
              'rating': 9,
              'endDate': day(now.month, now.day > 12 ? now.day - 12 : 1),
              'cover': await poster('Северное сияние', 'Ирина Белова', 0),
            }),
            mediaLibraryItem('movie', {
              ...mediaDraftValues('movie'),
              'title': 'Остров туманов',
              'year': 2015,
              'author': ['Пётр Самойлов'],
              'rating': 8,
              'endDate': day(10, 18),
              'cover': await poster('Остров туманов', 'Пётр Самойлов', 2),
            }),
            for (var season = 1; season <= 3; season++)
              mediaLibraryItem('series', {
                ...mediaDraftValues(
                  'series',
                  status: season == 1
                      ? 'finished'
                      : season == 2
                      ? 'paused'
                      : mediaUnwatchedStatus,
                ),
                'title': 'Сезон $season',
                'series': 'Тихая гавань',
                'seriesIndex': season,
                'pepehub_series_id': harborId,
                'author': ['Анна Ветрова'],
                'year': 2020 + season,
                'total': 6,
                'progress': season == 1 ? 6 : (season == 2 ? 2 : 0),
                if (season == 1) 'rating': 9,
                if (season == 1) 'endDate': day(11, 15),
                'cover': await poster('Тихая гавань', 'Сериал', 5),
              }),
            mediaLibraryItem('anime', {
              ...mediaDraftValues('anime'),
              'title': 'Лунный сад',
              'year': 2021,
              'author': ['Студия Кицунэ'],
              'rating': 10,
              'endDate': day(9, 7),
              'cover': await poster('Лунный сад', 'Студия Кицунэ', 6),
            }),
            mediaLibraryItem('course', {
              ...mediaDraftValues('course', status: 'paused'),
              'title': 'Основы фотографии',
              'author': ['Олег Ясный'],
              'total': 7,
              'progress': 5,
              'cover': await poster('Основы фотографии', 'Курс', 4),
            }),
            mediaLibraryItem('movie', {
              ...mediaDraftValues('movie', status: 'abandoned'),
              'title': 'Белый маяк',
              'year': 2012,
              'rating': 4,
              'cover': await poster('Белый маяк', 'Мария Кедрова', 1),
            }),
            for (final title in ['Последний рейс', 'Ветер перемен'])
              mediaLibraryItem('movie', {
                ...mediaDraftValues('movie', status: mediaPlannedStatus),
                'title': title,
                'cover': await poster(title, 'Хочу посмотреть', 3),
              }),
          ]);
        });
        debugPrintSynchronously('Seed ready');
        ShelfNavigation nav(PepeSection section) => ShelfNavigation(
          current: section,
          onSelect: (_) {},
          onSettings: () {},
        );
        Future<void> capture(
          String name,
          Widget page, {
          Size size = const Size(1440, 1000),
          bool app = false,
          Future<void> Function()? prepare,
        }) async {
          final filter = Platform.environment['PEPEHUB_SCREENSHOT_FILTER'];
          if (filter != null && !filter.split(',').contains(name)) return;
          debugPrintSynchronously('Rendering $name');
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          await tester.pumpWidget(
            RepaintBoundary(
              key: key,
              child: app
                  ? page
                  : ThemeScope(
                      controller: appearance,
                      child: MaterialApp(
                        debugShowCheckedModeBanner: false,
                        theme: AppTheme.data(Brightness.dark),
                        locale: const Locale('ru'),
                        supportedLocales: const [Locale('ru')],
                        localizationsDelegates: const [
                          GlobalMaterialLocalizations.delegate,
                          GlobalWidgetsLocalizations.delegate,
                          GlobalCupertinoLocalizations.delegate,
                        ],
                        home: page,
                      ),
                    ),
            ),
          );
          // Data loads schedule image decodes on later frames. Let real I/O
          // and isolates complete between frames before capturing the widget.
          for (var frame = 0; frame < 5; frame++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 350)),
            );
            await tester.pump(const Duration(milliseconds: 100));
          }
          await tester.pumpAndSettle();
          debugPrintSynchronously('Settled $name');
          expect(tester.takeException(), isNull, reason: name);
          // Predecode local fixture covers in the real async zone. Native file
          // image decoding otherwise remains pending in the fake test clock.
          await tester.runAsync(() async {
            for (final widget in tester.widgetList<Image>(find.byType(Image))) {
              final provider = widget.image;
              final source = provider is ResizeImage
                  ? provider.imageProvider
                  : provider;
              final Uint8List bytes;
              if (source is FileImage) {
                bytes = await source.file.readAsBytes();
              } else if (source is MemoryImage) {
                bytes = source.bytes;
              } else {
                continue;
              }
              final codec = await ui.instantiateImageCodec(bytes);
              final frame = await codec.getNextFrame();
              codec.dispose();
              final cacheKey = await provider.obtainKey(
                createLocalImageConfiguration(key.currentContext!),
              );
              PaintingBinding.instance.imageCache.evict(cacheKey);
              PaintingBinding.instance.imageCache.putIfAbsent(
                cacheKey,
                () => OneFrameImageStreamCompleter(
                  Future.value(ImageInfo(image: frame.image)),
                ),
              );
            }
          });
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(
            RepaintBoundary(
              key: key,
              child: app
                  ? page
                  : ThemeScope(
                      controller: appearance,
                      child: MaterialApp(
                        debugShowCheckedModeBanner: false,
                        theme: AppTheme.data(Brightness.dark),
                        locale: const Locale('ru'),
                        supportedLocales: const [Locale('ru')],
                        localizationsDelegates: const [
                          GlobalMaterialLocalizations.delegate,
                          GlobalWidgetsLocalizations.delegate,
                          GlobalCupertinoLocalizations.delegate,
                        ],
                        home: page,
                      ),
                    ),
            ),
          );
          for (var frame = 0; frame < 5; frame++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 350)),
            );
            await tester.pump(const Duration(milliseconds: 100));
          }
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: name);
          if (name == 'notes' &&
              find.text(demoParagraphs[2]).evaluate().isNotEmpty) {
            await tester.tap(find.text(demoParagraphs[2]).first);
            await tester.pumpAndSettle();
          }
          if (prepare != null) {
            await prepare();
            for (var frame = 0; frame < 4; frame++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 250)),
              );
              await tester.pump(const Duration(milliseconds: 100));
            }
            await tester.pumpAndSettle();
          }
          await tester.runAsync(() async {
            debugPrintSynchronously('Capturing $name');
            final boundary =
                key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 1.5),
                bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            await File('${output.path}/$name.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        await repo.setMeta('library-section', 'reading');
        await capture(
          'books-desktop',
          PepeHubApp(repository: repo, assets: assets),
          app: true,
        );
        await capture(
          'books-mobile',
          PepeHubApp(repository: repo, assets: assets),
          app: true,
          size: const Size(430, 932),
        );
        final document = ReaderDocument(
          EpubBook(
            demoTitles[0],
            [demoAuthors[0]],
            [
              const EpubChapter(
                'chapter-1',
                'Глава 1. Набережная',
                demoParagraphs,
              ),
            ],
          ),
        );
        await library.update('reader:${books[0].hash}', {
          'chapter': 0,
          'paragraph': 0,
          'offset': 0,
        });
        await capture(
          'reader',
          ReaderPage(
            repository: repo,
            asset: books[0],
            suppliedDocument: document,
          ),
          size: const Size(1200, 900),
        );
        await capture(
          'notes',
          ReadingNotesPage(repository: repo),
          size: const Size(1200, 1000),
        );
        await capture(
          'statistics',
          StatisticsHubPage(
            repository: repo,
            library: service,
            navigation: nav(PepeSection.statistics),
          ),
          prepare: () async {
            if (DateTime.now().day < 15) {
              await tester.tap(find.byTooltip('Предыдущий месяц').first);
            }
          },
        );
        await capture(
          'recommendations',
          RecommendationsPage(
            store: RecommendationStore(repo),
            catalog: BookCatalog(client, interval: Duration.zero),
            navigation: nav(PepeSection.recommendations),
          ),
          prepare: () async {
            await tester.tap(
              find.byKey(const ValueKey('recommendation-group:Проза')),
            );
          },
        );
        final tracks = [
          for (var i = 0; i < 8; i++)
            LocalAsset(
              id: 'track-$i',
              bookId: books[0].bookId,
              filename:
                  'Глава ${i + 1}. ${['Набережная', 'Старый маяк', 'Письмо', 'Путь домой'][i % 4]}',
              path: 'demo-$i',
              hash: 'demo-$i',
              bytes: 0,
            ),
        ];
        final player = DocumentationPlayer(
          assets,
          tracks,
          Uri.file(covers[0].path),
        );
        await capture(
          'player',
          AudioPage(controller: player),
          size: const Size(1200, 1000),
        );
        player.dispose();
        await capture(
          'library',
          LibraryArchivePage(
            service: service,
            navigation: nav(PepeSection.library),
            onSettings: () {},
          ),
        );
        await capture(
          'settings',
          SettingsPage(library: service),
          size: const Size(1200, 1000),
        );
        await capture(
          'settings-mobile',
          SettingsPage(library: service),
          size: const Size(430, 932),
        );
        Widget mediaPage() => VideoLibraryPage(
          repository: videos,
          navigation: nav(PepeSection.video),
          thumbnails: thumbnails,
          mediaLibrary: media,
        );
        await repo.setMeta('media-tab', 'files');
        await capture('media-files', mediaPage());
        await capture('media-mobile', mediaPage(), size: const Size(430, 932));
        await repo.setMeta('media-tab', 'library');
        await capture('media-library', mediaPage());
        await capture(
          'media-statistics',
          VideoStatisticsPage(repository: videos),
          size: const Size(1200, 1000),
          prepare: () async {
            if (DateTime.now().day < 15) {
              await tester.tap(find.byTooltip('Предыдущий месяц').first);
            }
          },
        );
        // Extra windows for the FigCraft design file (design/figcraft). Only
        // rendered when named in PEPEHUB_SCREENSHOT_FILTER, so the README
        // gallery stays as it was.
        final extras = <String, (Widget, Size, bool)>{
          'audio-desktop': (
            PepeHubApp(repository: repo, assets: assets),
            const Size(1440, 1000),
            true,
          ),
          'video-desktop': (
            VideoLibraryPage(
              repository: VideoRepository(repo),
              navigation: nav(PepeSection.video),
            ),
            const Size(1440, 1000),
            false,
          ),
          'library-mobile': (
            LibraryArchivePage(
              service: service,
              navigation: nav(PepeSection.library),
              onSettings: () {},
            ),
            const Size(430, 932),
            false,
          ),
          'work': (
            LibraryWorkPage(
              library: service,
              itemId: service.entries.first.item.id,
            ),
            const Size(1200, 1000),
            false,
          ),
          'reading-statistics': (
            ReadingStatisticsPage(repository: repo),
            const Size(1200, 1000),
            false,
          ),
          'audio-statistics': (
            AudioStatisticsPage(repository: repo),
            const Size(1200, 1000),
            false,
          ),
          'video-statistics': (
            VideoStatisticsPage(repository: VideoRepository(repo)),
            const Size(1200, 1000),
            false,
          ),
          'statistics-management': (
            StatisticsManagementPage(repository: repo),
            const Size(1200, 1000),
            false,
          ),
          'goals': (
            GoalSettingsPage(repository: repo),
            const Size(1200, 1000),
            false,
          ),
          'reading-plan': (
            ReadingPlanPage(repository: repo, bookId: books[0].bookId),
            const Size(1200, 1000),
            false,
          ),
          'library-data': (
            LibraryDataPage(library: service),
            const Size(1200, 1000),
            false,
          ),
          'storage': (
            StorageSettingsPage(assets: assets),
            const Size(1200, 1000),
            false,
          ),
          'playback': (
            const PlaybackSettingsPage(),
            const Size(1200, 1000),
            false,
          ),
          'reading-roots': (
            ReadingRootsPage(assets: assets),
            const Size(1200, 1000),
            false,
          ),
          'audio-roots': (
            AudioRootsPage(assets: assets),
            const Size(1200, 1000),
            false,
          ),
          'hidden-deleted': (
            HiddenDeletedPage(library: service),
            const Size(1200, 1000),
            false,
          ),
          'trash': (
            LibraryTrashPage(service: service),
            const Size(1200, 1000),
            false,
          ),
          'activity': (
            ActivityPage(library: service),
            const Size(1200, 1000),
            false,
          ),
          'series-editor': (
            LibrarySeriesEditorPage(library: service),
            const Size(1200, 1000),
            false,
          ),
          'library-notes': (
            LibraryNotesPage(library: service),
            const Size(1200, 1000),
            false,
          ),
          'vocabulary': (
            VocabularyPage(repository: VocabularyRepository(repo)),
            const Size(1200, 1000),
            false,
          ),
          'statistics-exchange': (
            StatisticsExchangePage(repository: repo),
            const Size(1200, 1000),
            false,
          ),
          'error-log': (const ErrorLogPage(), const Size(1200, 1000), false),
          'import-folder': (
            ImportFolderPage(assets: assets),
            const Size(1200, 1000),
            false,
          ),
        };
        final filter = Platform.environment['PEPEHUB_SCREENSHOT_FILTER'];
        for (final entry in extras.entries) {
          if (filter == null || !filter.split(',').contains(entry.key)) {
            continue;
          }
          if (entry.key == 'audio-desktop') {
            await repo.setMeta('library-section', 'audio');
          }
          try {
            await capture(
              entry.key,
              entry.value.$1,
              size: entry.value.$2,
              app: entry.value.$3,
            );
          } catch (error) {
            debugPrintSynchronously('Skipped ${entry.key}: $error');
            await tester.pumpWidget(const SizedBox());
          }
        }
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.runAsync(() async {
          service.dispose();
          media.dispose();
          client.close();
          appearance.dispose();
          await db.close();
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          try {
            await temporary.delete(recursive: true);
          } on FileSystemException {
            // Windows can retain a memory-mapped image until the test process
            // exits. Only synthetic fixtures remain in this system-temp folder.
            debugPrintSynchronously(
              'Synthetic image fixtures retained: ${temporary.path}',
            );
          }
        });
      }
    },
    skip: Platform.environment['PEPEHUB_README_SCREENSHOTS'] != '1',
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
