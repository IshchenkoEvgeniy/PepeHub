import 'dart:typed_data';

import '../data/repository.dart' show uuid;
import '../library/library_features.dart';
import '../library/models.dart';
import '../library/personal_library.dart' show isLibraryDeleted;
import 'media_library.dart';
import 'media_online.dart';
import 'models.dart';
import 'video_activity.dart';
import 'media_episodes.dart';
import 'video_covers.dart';
import 'video_episode_numbers.dart';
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
  r'(?:^|[\s._\-\[(])(?:сезон|season|s)\s*0*(\d{1,3})(?!\d)',
  caseSensitive: false,
);

/// Season number of a module («Сезон 2», «Season 02»), if it names one.
int? mediaSeasonOf(String module) {
  final match = _season.firstMatch(module.trim());
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// Season of a file: its module's, else the one its name gives
/// («Gold Rush S09E14» in a folder of no seasons).
int? _lessonSeason(VideoLesson lesson) =>
    mediaSeasonOf(lesson.module) ?? videoEpisodeNumber(lesson.title)?.season;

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
      lessons.every((lesson) => _lessonSeason(lesson) != null);
  if (bySeason) {
    for (final lesson in lessons) {
      (seasons[_lessonSeason(lesson)!] ??= []).add(lesson);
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
    // Episodes the files name: S09E14 watched is the 14th episode, not
    // the first.
    final numbers = type == 'series'
        ? videoEpisodeNumbers(files.map((l) => l.title))
        : null;
    final episodeOf = numbers == null
        ? null
        : {for (final (i, l) in files.indexed) l.id: numbers[i]};
    final chosen =
        status ??
        (watched || !anyHistory
            ? 'finished'
            : first == null
            ? (season == null ? 'finished' : mediaUnwatchedStatus)
            : mediaWatchingStatus);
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
      } else if (episodeOf != null) ...{
        'total': [
          files.length,
          ...episodeOf.values,
        ].reduce((a, b) => a > b ? a : b),
        'progress': done.length,
        mediaWatchedEpisodesKey: [for (final l in done) episodeOf[l.id]!]
          ..sort(),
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

/// A series of the library the folder [title] most likely belongs to: the
/// same name, or a name the folder's title contains («Dark Season 1» →
/// «Dark»). Only series and anime cycles qualify.
MediaCycle? mediaMatchingCycle(MediaLibrary library, String title) {
  final folder = seriesTextKey(title);
  if (folder.isEmpty) return null;
  MediaCycle? best;
  for (final cycle in library.cycles) {
    if (cycle.type != 'series' && cycle.type != 'anime') continue;
    final name = seriesTextKey(cycle.name);
    if (name.isEmpty) continue;
    if (name == folder) return cycle;
    final related = folder.contains(name) || name.contains(folder);
    if (related && (best == null || name.length > best.name.length)) {
      best = cycle;
    }
  }
  return best;
}

/// One season of a folder as it will be saved: a new card of the series or
/// an update of the season card it already has.
class MediaSeasonPlan {
  final MediaLibraryProposal proposal;
  final LibraryItem item;
  final num season;

  /// The series already had this season: its rating, notes and details
  /// stay, the watch history only moves it forward.
  final bool updates;
  const MediaSeasonPlan(
    this.proposal,
    this.item,
    this.season, {
    required this.updates,
  });
}

int _rank(String status) => switch (status) {
  'finished' => 3,
  'abandoned' => 2,
  'paused' || mediaWatchingStatus => 1,
  _ => 0,
};

/// Seasons of a folder placed into a series: [cycle] of the library, or a
/// new series named [name]. Details shared by the series (creators, genres,
/// cover…) come from it; the files give the season, its status, dates and
/// episodes. [whole] is the season of a folder not split into seasons.
List<MediaSeasonPlan> mediaPlanSeasons(
  MediaLibrary library,
  List<MediaLibraryProposal> proposals, {
  MediaCycle? cycle,
  String? name,
  String type = 'series',
  num whole = 1,
}) {
  final defaults = cycle == null
      ? <String, dynamic>{
          'series': (name ?? '').trim(),
          'pepehub_series_id': uuid.v4(),
        }
      : library.cycleDefaults(cycle.key);
  final kind = cycle?.type ?? type;
  final result = <MediaSeasonPlan>[];
  for (final proposal in proposals) {
    final from = proposal.item;
    final season = num.tryParse('${from.value('seriesIndex') ?? ''}') ?? whole;
    final existing = cycle?.part(season)?.item;
    final status = '${from.value('status')}';
    if (existing != null) {
      final before = mediaStatus(existing);
      num? most(String field) {
        final a = num.tryParse('${existing.value(field) ?? ''}'),
            b = num.tryParse('${from.value(field) ?? ''}');
        return a == null ? b : (b == null || a >= b ? a : b);
      }

      String? date(String field, {required bool earliest}) {
        final a = '${existing.value(field) ?? ''}'.trim(),
            b = '${from.value(field) ?? ''}'.trim();
        if (a.isEmpty) return b.isEmpty ? null : b;
        if (b.isEmpty) return a;
        return (a.compareTo(b) < 0) == earliest ? a : b;
      }

      // Episodes the files name join the ones the card had ticked.
      final ticked = from.values[mediaWatchedEpisodesKey] is List
          ? ({
              ...mediaWatchedEpisodeSet(existing),
              ...mediaWatchedEpisodeSet(from),
            }.toList()..sort())
          : null;
      final progress = ticked?.length ?? most('progress');
      final known = mediaEpisodes(existing.values).length;
      final total = most('total') ?? 0;
      // The files may be only a part of the season.
      final partial =
          status == 'finished' &&
          (progress ?? 0) < (known > total ? known : total);
      final next = _rank(partial ? mediaWatchingStatus : status) > _rank(before)
          ? (partial ? mediaWatchingStatus : status)
          : partial && before == 'paused'
          ? mediaWatchingStatus
          : before;
      result.add(
        MediaSeasonPlan(
          proposal,
          existing.withValues({
            ...existing.values,
            'status': next,
            'total': most('total'),
            if (ticked != null) ...{
              'progress': progress,
              mediaWatchedEpisodesKey: ticked,
            } else
              'progress': progress,
            'startDate': date('startDate', earliest: true),
            'endDate': next == 'finished'
                ? date('endDate', earliest: false)
                : existing.value('endDate'),
            if ('${existing.value('cover') ?? ''}'.isEmpty)
              'cover': from.value('cover'),
          }),
          season,
          updates: true,
        ),
      );
      continue;
    }
    result.add(
      MediaSeasonPlan(
        proposal,
        mediaLibraryItem(kind, {
          ...mediaDraftValues(kind, status: status),
          ...defaults,
          'title': mediaPartLabel(kind, season),
          'seriesIndex': season,
          'status': status,
          'total': from.value('total'),
          'progress': from.value('progress'),
          mediaWatchedEpisodesKey: ?from.values[mediaWatchedEpisodesKey],
          'startDate': from.value('startDate'),
          'endDate': from.value('endDate'),
          'cover': defaults['cover'] ?? from.value('cover'),
        }),
        season,
        updates: false,
      ),
    );
  }
  return result;
}
