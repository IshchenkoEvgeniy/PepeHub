import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Variable;

import '../audio/audio_daily_totals.dart';
import '../audio/audio_library_repository.dart';
import '../audio/statistics_export.dart' show ListeningGoals;
import '../data/database_schema.dart';
import '../data/repository.dart';
import '../library/models.dart';
import '../media/asset_store.dart';
import '../media/audio_artwork.dart';
import '../media/audio_controller.dart';
import '../reader/reading_daily_totals.dart';
import '../reader/reading_library.dart';
import '../statistics/activity_streak.dart';
import '../ui/app_theme.dart';
import '../ui/pepe_widgets.dart' show pepeTime;
import '../video/media_library.dart';
import '../video/media_upcoming.dart';
import '../video/models.dart';
import '../video/video_covers.dart';
import '../video/video_media_status.dart';
import '../video/video_repository.dart';
import '../video/video_session.dart';
import '../video/video_thumbnails.dart';

/// What the Android home screen widgets show: small ready-made sections,
/// drawn by `HomeWidgets.kt` while the app is closed. Nothing here writes to
/// the library: widgets only show files, statistics and release dates.

String homeWidgetDay(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

/// Steps of the sleep button, in minutes; after them the end of the chapter.
const homeWidgetSleepSteps = [15, 30, 45, 60];

/// The next sleep timer after a tap on the widget: 15 → 30 → 45 → 60 → end
/// of the chapter → off. [remaining] is null when no timed sleep is set.
({int? minutes, String mode}) nextHomeWidgetSleep(
  String mode,
  Duration? remaining,
) {
  if (mode != 'off' && mode != 'duration') {
    return (minutes: null, mode: 'duration');
  }
  final left = mode == 'off' || remaining == null
      ? 0
      : (remaining.inSeconds / 60).ceil();
  for (final step in homeWidgetSleepSteps) {
    if (step > left) return (minutes: step, mode: 'duration');
  }
  return (minutes: null, mode: 'chapter');
}

Map<String, Object?> _palette(AppStyle style) => {
  'fill': style.surface,
  'line': style.strongLine,
  'text': style.text,
  'muted': style.muted,
  'accent': style.accent,
  'onAccent': style.onAccent,
};

/// The audiobook heard last and where it stopped.
typedef HomeWidgetAudio = ({
  String bookId,
  String title,
  String track,
  int? positionMs,
  int? totalMs,
  double speed,
  String at,
});

/// The song heard last and the queue it played in: a folder, an album, an
/// artist or a playlist.
typedef HomeWidgetSong = ({
  String queue,
  String queueTitle,
  VideoLesson lesson,
});

class HomeWidgetData {
  final Repository repository;
  final AssetStore? assets;
  final MediaLibrary Function() mediaLibrary;
  final VideoRepository videos;
  final Future<File?> Function(VideoLesson lesson) videoFrame;
  final DateTime Function() now;
  HomeWidgetData(
    this.repository, {
    required this.mediaLibrary,
    required this.videos,
    this.assets,
    Future<File?> Function(VideoLesson lesson)? videoFrame,
    DateTime Function()? now,
  }) : videoFrame = videoFrame ?? VideoThumbnails.instance.file,
       now = now ?? DateTime.now;

  Future<Map<String, Object?>> theme() async {
    final theme = AppTheme(repository);
    try {
      await theme.load();
      return {
        'light': _palette(theme.followSystem ? theme.lightStyle : theme.style),
        'dark': _palette(theme.followSystem ? theme.darkStyle : theme.style),
      };
    } finally {
      theme.dispose();
    }
  }

  /// The book, audiobook and video last left unfinished; the widget picks by
  /// its own setting. Kinds with nothing to continue are absent.
  Future<Map<String, Object?>> continueItems() async => {
    'book': ?(await _books(1)).firstOrNull,
    'audio': ?(await _audios(1)).firstOrNull,
    'video': ?await _video(),
  };

  static const _closedStatuses = {'finished', 'paused', 'abandoned'};

  /// Unfinished books and audiobooks opened last, the newest first.
  Future<Map<String, Object?>> recent({int limit = 6}) async {
    final rows = [
      for (final (kind, items) in [
        ('book', await _books(limit)),
        ('audio', await _audios(limit)),
      ])
        for (final item in items) {...item, 'kind': kind},
    ]..sort((a, b) => '${b['at']}'.compareTo('${a['at']}'));
    return {'rows': rows.take(limit).toList()};
  }

  Future<List<Map<String, Object?>>> _books(int limit) async {
    final found = <Map<String, Object?>>[];
    // Newest positions only: the shelf itself is never loaded.
    final rows = await repository.db
        .customSelect(
          "SELECT a.book_id AS book,a.sha256 AS hash,a.filename AS filename,"
          "m.value AS position,json_extract(m.value,'\$.updatedAt') AS at "
          "FROM metadata m JOIN local_assets a ON a.sha256=substr(m.key,8) "
          "JOIN records b ON b.id=a.book_id AND b.type='book' AND b.deleted=0 "
          "WHERE m.key>='reader:' AND m.key<'reader;' "
          "AND CASE WHEN json_valid(m.value) "
          "THEN json_extract(m.value,'\$.updatedAt') END IS NOT NULL "
          "ORDER BY at DESC LIMIT 20",
        )
        .get();
    final library = ReadingLibrary(repository);
    for (final row in rows) {
      final id = row.read<String>('book'), hash = row.read<String>('hash');
      if (await repository.meta('${Repository.removedShelfBookPrefix}$id') ==
              '1' ||
          await repository.meta('reading-library-hidden:$id') == '1' ||
          await repository.meta('reading-deleted:$id') == '1') {
        continue;
      }
      final record = await repository.record(id);
      if (record == null) continue;
      final info = await library.bookInfo(record, hash);
      if (_closedStatuses.contains(info['status'])) continue;
      final position = jsonDecode(row.read<String>('position'));
      if (position is! Map<String, dynamic>) continue;
      final fraction = readingFraction(info, position);
      if (fraction >= 1) continue;
      found.add({
        'target': {'open': 'book', 'id': id, 'hash': hash},
        'title': '${info['title'] ?? record.title}',
        'detail': await _chapter(hash, info, position),
        'fraction': fraction,
        'label': '${(fraction * 100).floor()}%',
        'cover': info['cover'],
        'at': row.read<String>('at'),
      });
      if (found.length >= limit) break;
    }
    return found;
  }

  Future<String> _chapter(
    String hash,
    Map<String, dynamic> info,
    Map<String, dynamic> position,
  ) async {
    final chapter = (position['chapter'] as num?)?.toInt() ?? 0;
    final pages = (info['pdfPages'] as num?)?.toInt() ?? 0;
    if (pages > 0) return 'Страница ${math.min(chapter + 1, pages)} из $pages';
    final row = await repository.db
        .customSelect(
          "SELECT json_extract(value,'\$.chapters['||?||']') AS title "
          'FROM metadata WHERE key=? AND json_valid(value)',
          variables: [Variable(chapter), Variable('reading-index:$hash')],
        )
        .getSingleOrNull();
    final title = row?.readNullable<String>('title')?.trim() ?? '';
    if (title.isNotEmpty) return title;
    return (info['authors'] as List? ?? const []).join(', ');
  }

  /// The audiobook played last that is not finished or hidden.
  Future<HomeWidgetAudio?> lastAudio() async =>
      (await _lastAudios(1)).firstOrNull;

  Future<List<HomeWidgetAudio>> _lastAudios(int limit) async {
    final found = <HomeWidgetAudio>[];
    final rows = await repository.db
        .customSelect(
          'SELECT e.book_id AS book,p.updated_at AS at,t.title AS track '
          'FROM audio_progress p JOIN audio_editions e ON e.id=p.edition_id '
          "JOIN records b ON b.id=e.book_id AND b.type='book' AND b.deleted=0 "
          'LEFT JOIN audio_tracks t ON t.id=p.track_id '
          'ORDER BY p.updated_at DESC LIMIT 20',
        )
        .get();
    for (final row in rows) {
      final id = row.read<String>('book');
      final flags = [
        for (final prefix in [
          Repository.removedShelfBookPrefix,
          'audio-library-superseded:',
          'audio-user-hidden:',
          'audio-library-hidden:',
        ])
          await repository.meta('$prefix$id'),
      ];
      if (flags.contains('1')) continue;
      final record = await repository.record(id);
      if (record == null) continue;
      final status =
          await repository.meta('audio-status-override:$id') ??
          record.payload?['status'];
      if (_closedStatuses.contains(status)) continue;
      final summary = (await AudioLibraryRepository(repository.db)
          .bookSummaries(bookId: id))[id];
      final total = summary?.total, position = summary?.position;
      if (total != null && position != null && position >= total) continue;
      found.add((
        bookId: id,
        title: record.title,
        track: row.readNullable<String>('track') ?? '',
        positionMs: position,
        totalMs: total,
        speed: summary?.speed ?? 1.0,
        at: row.read<String>('at'),
      ));
      if (found.length >= limit) break;
    }
    return found;
  }

  Future<String?> _audioCover(String bookId) async {
    if (assets == null) return null;
    final uri = await ArtworkStore(assets!).load(bookId);
    return uri == null ? null : homeWidgetCover(uri);
  }

  Future<List<Map<String, Object?>>> _audios(int limit) async => [
    for (final audio in await _lastAudios(limit)) await _audioItem(audio),
  ];

  Future<Map<String, Object?>> _audioItem(HomeWidgetAudio audio) async {
    final total = audio.totalMs, position = audio.positionMs;
    final fraction = total == null || position == null || total <= 0
        ? null
        : (position / total).clamp(0.0, 1.0);
    return {
      'target': {'open': 'audio', 'id': audio.bookId},
      'title': audio.title,
      'detail': audio.track,
      'fraction': fraction,
      'label': fraction == null ? '' : '${(fraction * 100).floor()}%',
      'cover': await _audioCover(audio.bookId),
      'at': audio.at,
    };
  }

  /// The first entry of «Продолжить просмотр». Only the items watched
  /// lately are read, not the whole media list.
  Future<Map<String, Object?>?> _video() async {
    final progress = await videos.allProgress();
    if (progress.isEmpty) return null;
    final recent = progress.entries.toList()
      ..sort((a, b) => b.value.updatedAt.compareTo(a.value.updatedAt));
    final itemIds = <String>{};
    for (final entry in recent.take(60)) {
      final lesson = await repository.record(entry.key);
      final id = lesson == null || lesson.deleted
          ? null
          : lesson.payload?['itemId'];
      if (id is String) itemIds.add(id);
      if (itemIds.length >= 8) break;
    }
    if (itemIds.isEmpty) return null;
    final items = [
      for (final item in await videos.items())
        if (itemIds.contains(item.id)) item,
    ];
    final byItem = <String, List<VideoLesson>>{};
    for (final item in items) {
      final own = await videos.lessons(itemId: item.id, hideMissing: true);
      final broken = await videos.unplayable(own);
      byItem[item.id] = [
        for (final lesson in own)
          if (!broken.contains(lesson.id)) lesson,
      ];
    }
    var hidden = const <String>{};
    try {
      hidden = {
        ...(jsonDecode(
          await repository.meta('continue-hidden') ?? '[]',
        ) as List).whereType<String>(),
      };
    } catch (_) {
      // A damaged list hides nothing.
    }
    final entry = videoContinueEntries(
      items: items,
      lessonsByItem: byItem,
      progress: progress,
      learning: await videos.allLearningStates(),
      hidden: hidden,
      limit: 1,
    ).firstOrNull;
    if (entry == null) return null;
    final duration = entry.lesson.durationMs;
    final position = entry.progress?.positionMs ?? 0;
    final known = duration != null && duration > 0;
    return {
      'target': {
        'open': 'video',
        'id': entry.item.id,
        'lesson': entry.lesson.id,
      },
      'title': entry.item.title,
      'detail': entry.item.kind == VideoItemKind.course
          ? entry.lesson.title
          : '',
      'fraction': known ? (position / duration).clamp(0.0, 1.0) : null,
      'label': known && duration > position
          ? 'ещё ${pepeTime(duration - position)}'
          : '',
      'cover': (await _videoCover(entry))?.path,
      'at': entry.watchedAt.toUtc().toIso8601String(),
    };
  }

  Future<File?> _videoCover(VideoContinueEntry entry) async {
    try {
      if (entry.item.cover != null) {
        await VideoCovers.instance.ready();
        final own = VideoCovers.instance.file(entry.item.cover);
        if (own != null && await own.exists()) return own;
      }
      return await videoFrame(entry.lesson);
    } catch (_) {
      return null;
    }
  }

  /// The loaded audiobook as it plays, otherwise the one heard last.
  Future<Map<String, Object?>> player(AudioController? audio) async {
    final track = audio?.current;
    final saved = track == null ? await lastAudio() : null;
    if (track == null && saved == null) return const {};
    final String id, title, chapter;
    final int? totalMs, positionMs;
    final double speed;
    if (track != null) {
      id = track.bookId;
      title = audio!.title;
      chapter =
          audio.chapters
              .where((c) => c.startMs <= audio.position.inMilliseconds)
              .lastOrNull
              ?.title ??
          track.filename;
      totalMs = audio.bookDuration?.inMilliseconds;
      positionMs = audio.bookPosition?.inMilliseconds;
      speed = audio.speed;
    } else {
      id = saved!.bookId;
      title = saved.title;
      chapter = saved.track;
      totalMs = saved.totalMs;
      positionMs = saved.positionMs;
      speed = saved.speed;
    }
    final known = totalMs != null && positionMs != null && totalMs > 0;
    final until = audio?.sleepUntil;
    return {
      'target': {'open': 'audio', 'id': id},
      'title': title,
      'chapter': chapter,
      'remaining': known
          ? 'Осталось ${pepeTime(math.max(0, totalMs - positionMs) ~/ (speed > 0 ? speed : 1))}'
          : '',
      'fraction': known ? (positionMs / totalMs).clamp(0.0, 1.0) : null,
      'cover': await _audioCover(id),
      'playing': audio?.playing ?? false,
      'back': audio?.seekStepSeconds ?? 10,
      'forward': audio?.seekForwardSeconds ?? 10,
      'sleep': switch (audio?.sleepMode ?? 'off') {
        'off' => 'Таймер сна',
        'duration' when until != null =>
          'Сон в ${until.toLocal().hour}:'
              '${until.toLocal().minute.toString().padLeft(2, '0')}',
        'track' => 'До конца трека',
        _ => 'До конца главы',
      },
      'sleeping': (audio?.sleepMode ?? 'off') != 'off',
    };
  }

  static const _musicKey = 'home-widget-music';

  /// Remembered while music plays: an album or a playlist is not a folder,
  /// so the song alone does not tell what to go on with.
  Future<void> rememberSong(VideoItem queue, VideoLesson lesson) =>
      repository.setMeta(
        _musicKey,
        jsonEncode({
          'queue': queue.id,
          'title': queue.title,
          'lesson': lesson.id,
        }),
      );

  Future<VideoLesson?> _song(String id) async {
    final record = await repository.record(id);
    final payload = record?.payload;
    if (record == null || record.deleted || payload == null) return null;
    final lesson = VideoLesson.fromJson(id, payload);
    return lesson.isAudio && lesson.available && !lesson.missing
        ? lesson
        : null;
  }

  Future<HomeWidgetSong?> lastSong() async {
    try {
      final saved = jsonDecode(await repository.meta(_musicKey) ?? 'null');
      if (saved is Map) {
        final lesson = await _song('${saved['lesson']}');
        if (lesson != null) {
          return (
            queue: '${saved['queue']}',
            queueTitle: '${saved['title']}',
            lesson: lesson,
          );
        }
      }
    } on FormatException {
      // A damaged entry: the progress below still knows the last song.
    }
    final recent = (await videos.allProgress()).entries.toList()
      ..sort((a, b) => b.value.updatedAt.compareTo(a.value.updatedAt));
    for (final entry in recent.take(60)) {
      final lesson = await _song(entry.key);
      if (lesson == null) continue;
      final folder = await repository.record(lesson.itemId);
      if (folder == null || folder.deleted) continue;
      return (
        queue: lesson.itemId,
        queueTitle: '${folder.payload?['title'] ?? ''}',
        lesson: lesson,
      );
    }
    return null;
  }

  /// The last song with its whole queue, ready to play.
  Future<({VideoItem item, List<VideoLesson> lessons, int index})?>
  lastMusic() async {
    final song = await lastSong();
    if (song == null) return null;
    final folder = (await videos.items())
        .where((item) => item.id == song.queue)
        .firstOrNull;
    final List<VideoLesson> all;
    if (folder != null) {
      all = await videos.lessons(itemId: folder.id, hideMissing: true);
    } else {
      final ids = (await videos.musicQueue(song.queue))?['known'];
      all = await _lessons(ids is List ? ids.whereType<String>() : const []);
    }
    var lessons = [
      for (final lesson in all)
        if (lesson.isAudio) lesson,
    ];
    if (!lessons.any((lesson) => lesson.id == song.lesson.id)) {
      lessons = [song.lesson];
    }
    return (
      item:
          folder ??
          VideoItem(
            id: song.queue,
            title: song.queueTitle,
            kind: VideoItemKind.course,
          ),
      lessons: lessons,
      index: lessons.indexWhere((lesson) => lesson.id == song.lesson.id),
    );
  }

  /// Lessons by ID, in the order of [ids]; the missing ones are left out.
  Future<List<VideoLesson>> _lessons(Iterable<String> ids) async {
    final wanted = ids.toList();
    final rows = await repository.db
        .customSelect(
          'SELECT id,payload FROM records WHERE ${SchemaSql.videoLessonRows} '
          'AND id IN (SELECT value FROM json_each(?))',
          variables: [Variable(jsonEncode(wanted))],
        )
        .get();
    final byId = {
      for (final row in rows)
        row.read<String>('id'): VideoLesson.fromJson(
          row.read<String>('id'),
          jsonDecode(row.read<String>('payload')) as Map<String, dynamic>,
        ),
    };
    return [
      for (final id in wanted)
        if (byId[id] case final lesson? when !lesson.missing) lesson,
    ];
  }

  /// The song loaded in the player, otherwise the one heard last.
  Future<Map<String, Object?>> music(VideoPlaybackSession? session) async {
    final loaded = session?.controller?.current;
    final playing = loaded != null && loaded.isAudio;
    final song = playing ? null : await lastSong();
    final lesson = playing ? loaded : song?.lesson;
    if (lesson == null) return const {};
    final artist = lesson.music?.artist ?? '';
    return {
      'target': {'open': 'music'},
      'title': lesson.title,
      'artist': artist.isNotEmpty
          ? artist
          : (playing ? session!.item?.title : song!.queueTitle) ?? '',
      'cover': lesson.music?.coverPath,
      'playing': playing && session!.controller!.state.playing,
    };
  }

  /// Minutes of the last seven days, today included, reading and listening
  /// together. The widget moves the days on by itself.
  Future<Map<String, Object?>> week() async {
    final at = now();
    DateTime day(int back) => DateTime(at.year, at.month, at.day - back);
    final audio = await AudioDailyStore(repository).period(day(6), day(-1));
    final reading = ReadingDailyTotals(repository);
    return {
      'days': {
        for (var back = 6; back >= 0; back--)
          homeWidgetDay(day(back)):
              await reading.day(day(back)) +
              (audio.days[homeWidgetDay(day(back))] ?? 0),
      },
    };
  }

  /// Time read and heard today against both daily goals, and the streak of
  /// days with a book. The widget itself starts a new day from zero.
  Future<Map<String, Object?>> goal() async {
    final at = now();
    final day = homeWidgetDay(at);
    final start = DateTime(at.year, at.month, at.day);
    final reading = ReadingDailyTotals(repository);
    final readingMs = await reading.day(at);
    final audio = await AudioDailyStore(repository)
        .period(start, DateTime(at.year, at.month, at.day + 1));
    final audioMs = audio.days[day] ?? 0;
    final days = Map<String, int>.of(
      (await AudioDailyStore(repository).lifetime()).days,
    );
    // Days are the device's local days, like the rest of the statistics.
    final spans = await repository.db
        .customSelect(
          "SELECT strftime('%Y-%m-%d',start_us/1000000,'unixepoch',"
          "'localtime') AS day,SUM(active_ms) AS ms "
          'FROM reading_span_index_v1 GROUP BY 1',
        )
        .get();
    for (final row in spans) {
      final key = row.read<String>('day');
      days[key] = (days[key] ?? 0) + row.read<int>('ms');
    }
    days[day] = readingMs + audioMs;
    var audioGoal = 30;
    try {
      audioGoal = (await ListeningGoals.load(repository)).dailyMinutes;
    } catch (_) {
      // A damaged setting falls back to the default goal.
    }
    return {
      'day': day,
      'readingMs': readingMs,
      'audioMs': audioMs,
      'readingGoal':
          int.tryParse(await repository.meta('reading-daily-goal') ?? '') ?? 30,
      'audioGoal': audioGoal,
      'streak': activityStreak(days, at).current,
      'activeToday': days[day]! >= activityStreakMinimumMs,
    };
  }

  /// Episodes and films coming out from today on, the soonest first.
  Future<Map<String, Object?>> upcoming({int limit = 24}) async {
    final library = mediaLibrary();
    if (library.entries.isEmpty) await library.loadCached();
    return {
      'rows': homeWidgetUpcoming(
        [
          for (final e in [...library.archive, ...library.planned]) e.item,
        ],
        now: now(),
        cover: library.coverPath,
        limit: limit,
      ),
    };
  }
}

/// A local file path of [uri]; a cover behind any other scheme is not shown.
String? homeWidgetCover(Uri uri) => uri.isScheme('file')
    ? uri.toFilePath()
    : uri.isScheme('content')
    ? uri.toString()
    : null;

/// Rows of «Скоро выйдет»: episodes of one card on one day share a row.
List<Map<String, Object?>> homeWidgetUpcoming(
  Iterable<LibraryItem> items, {
  required DateTime now,
  String? Function(LibraryItem item)? cover,
  int limit = 24,
}) {
  final today = homeWidgetDay(now);
  final upcoming = MediaUpcoming.of(items, now: now);
  final rows = <(String, LibraryItem, List<int>)>[];
  final byDay = <(String, String), List<int>>{};
  for (final event in [...upcoming.fresh, ...upcoming.coming]) {
    final day = homeWidgetDay(event.date);
    if (day.compareTo(today) < 0) continue;
    final known = byDay[(event.item.id, day)];
    if (known != null) {
      known.add(event.episode.number);
      continue;
    }
    final numbers = byDay[(event.item.id, day)] = [event.episode.number];
    rows.add((day, event.item, numbers));
  }
  for (final (item, date) in upcoming.films) {
    rows.add((homeWidgetDay(date), item, const []));
  }
  rows.sort((a, b) => a.$1.compareTo(b.$1));
  return [
    for (final (day, item, numbers) in rows.take(limit))
      {
        'target': {'open': 'upcoming', 'id': item.id},
        'date': day,
        'title': _seriesTitle(item),
        'detail': _episodes(item, numbers),
        'cover': cover?.call(item),
      },
  ];
}

String _seriesTitle(LibraryItem item) {
  final series = '${item.value('series') ?? ''}'.trim();
  return series.isNotEmpty && item.mediaType != 'movie'
      ? series
      : mediaDisplayTitle(item);
}

String _episodes(LibraryItem item, List<int> numbers) {
  if (numbers.isEmpty) return 'Фильм';
  final sorted = [...numbers]..sort();
  final range = sorted.length == 1
      ? '${sorted.first}'
      : '${sorted.first}–${sorted.last}';
  final season = num.tryParse('${item.value('seriesIndex') ?? ''}');
  if (season != null) return 'S${season.round()}E$range';
  return sorted.length == 1 ? 'Серия $range' : 'Серии $range';
}
