import 'dart:typed_data';

import '../data/repository.dart' show uuid;
import '../library/library_features.dart';
import '../library/models.dart';
import '../library/personal_library.dart' show isLibraryDeleted;
import 'media_library.dart';
import 'models.dart';
import 'video_activity.dart';
import 'video_covers.dart';
import 'video_repository.dart';

/// One card proposed from the files of a media item: a film, a course, or
/// one season of a series.
class MediaLibraryProposal {
  final LibraryItem item;
  final MediaLibraryLink link;

  /// Every file of this card was watched through.
  final bool watched;
  final int files, watchedFiles;
  const MediaLibraryProposal(
    this.item,
    this.link, {
    required this.watched,
    required this.files,
    required this.watchedFiles,
  });
}

final _season = RegExp(
  r'(?:сезон|season|s)\s*0*(\d{1,3})',
  caseSensitive: false,
);

/// Season number of a module («Сезон 2», «Season 02»), if it names one.
int? mediaSeasonOf(String module) {
  final match = _season.firstMatch(module.trim());
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// Cards for the files of [item], one per season when its files are split
/// into seasons. Dates, episodes and the outcome come from the watch history;
/// the user confirms them before anything is saved.
Future<List<MediaLibraryProposal>> mediaLibraryProposals(
  VideoRepository videos,
  MediaLibrary library,
  VideoItem item, {
  String? status,
  VideoCovers? covers,
}) async {
  final lessons = (await videos.lessons(itemId: item.id))
      .where((lesson) => !lesson.isAudio)
      .toList();
  if (lessons.isEmpty) return const [];
  final ids = lessons.map((l) => l.id).toSet();
  final stats = analyzeVideo(
    VideoAnalysisRequest(await videos.intervals(lessonIds: ids)),
  );
  final progress = await videos.allProgress();
  final learning = await videos.allLearningStates();
  final threshold = (await videos.preferences()).completionPercent;
  final type = item.kind == VideoItemKind.video || lessons.length == 1
      ? 'movie'
      : item.isCourse
      ? 'course'
      : 'series';

  // Seasons only when every file names one: a lone «Сезон 1» stays a season.
  final seasons = <int, List<VideoLesson>>{};
  final bySeason =
      type == 'series' &&
      lessons.every((lesson) => mediaSeasonOf(lesson.module) != null);
  if (bySeason) {
    for (final lesson in lessons) {
      (seasons[mediaSeasonOf(lesson.module)!] ??= []).add(lesson);
    }
  }
  final groups = bySeason
      ? (seasons.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))
      : [MapEntry<int, List<VideoLesson>>(0, lessons)];

  // A cycle of the same name already in the library receives the seasons.
  final name = seriesTextKey(item.title);
  final cycles = {
    for (final entry in library.entries)
      if (!isLibraryDeleted(entry.item) &&
          seriesTextKey(entry.item.value('series')) == name)
        librarySeriesKey(entry.item),
  };
  final existingId =
      cycles.length == 1 && cycles.single.startsWith('series-id:')
      ? cycles.single.substring('series-id:'.length)
      : null;
  final cycleId = existingId ?? uuid.v4();
  final cover = await _cover(library, covers, item);

  String? day(DateTime? moment) {
    if (moment == null) return null;
    final local = moment.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  // Nothing watched here at all: adding it says it was watched elsewhere.
  final anyHistory = (await videos.intervals(lessonIds: ids)).isNotEmpty;
  final result = <MediaLibraryProposal>[];
  for (final group in groups) {
    final files = group.value;
    final done = [
      for (final lesson in files)
        if (videoLessonDone(
          lesson,
          stats,
          threshold,
          state: learning['${lesson.id}:${lesson.mediaVersion}'],
          progress: progress[lesson.id],
        ))
          lesson,
    ];
    DateTime? first, last;
    for (final lesson in files) {
      final seen = stats.lessonLast[lesson.id];
      if (seen != null && (last == null || seen.isAfter(last))) last = seen;
    }
    for (final interval in await videos.intervals(
      lessonIds: files.map((l) => l.id).toSet(),
    )) {
      if (first == null || interval.startedAt.isBefore(first)) {
        first = interval.startedAt;
      }
    }
    final watched = done.length == files.length;
    final duration = files.fold<int>(0, (sum, l) => sum + (l.durationMs ?? 0));
    final watchedMs = files.fold<int>(
      0,
      (sum, l) => sum + stats.lessonCoverage(l),
    );
    final season = bySeason ? group.key : null;
    final chosen =
        status ??
        (watched || !anyHistory
            ? 'finished'
            : first == null
            ? (season == null ? 'finished' : mediaUnwatchedStatus)
            : 'paused');
    final values = <String, dynamic>{
      ...mediaDraftValues(type, status: chosen),
      'title': season == null ? item.title : mediaPartLabel(type, season),
      if (season != null) ...{
        'series': item.title,
        'seriesIndex': season,
        'pepehub_series_id': cycleId,
      },
      if (type == 'movie') ...{
        if (duration > 0) 'total': (duration / 60000).round(),
        if (duration > 0 && !watched) 'progress': (watchedMs / 60000).round(),
        if (watched && duration > 0) 'progress': (duration / 60000).round(),
      } else ...{
        'total': files.length,
        'progress': done.length,
      },
      if (chosen != mediaPlannedStatus && first != null)
        'startDate': day(first),
      if (chosen == 'finished') 'endDate': day(last),
      'cover': ?cover,
    };
    result.add(
      MediaLibraryProposal(
        mediaLibraryItem(type, values),
        MediaLibraryLink(
          item.id,
          season: season == null ? null : files.first.module,
        ),
        watched: watched,
        files: files.length,
        watchedFiles: done.length,
      ),
    );
  }
  return result;
}

/// The item's own cover, copied into the library's covers.
Future<String?> _cover(
  MediaLibrary library,
  VideoCovers? covers,
  VideoItem item,
) async {
  final store = library.covers;
  if (store == null || covers == null || item.cover == null) return null;
  try {
    final file = covers.file(item.cover);
    if (file == null || !await file.exists()) return null;
    final bytes = Uint8List.fromList(await file.readAsBytes());
    return 'pepehub-cover:${await store.upload(bytes)}';
  } catch (_) {
    // A card without a cover is still worth saving.
    return null;
  }
}
