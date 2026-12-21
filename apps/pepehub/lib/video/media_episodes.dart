import '../library/models.dart';
import '../library/personal_library.dart';
import 'media_library.dart';
import 'media_online.dart';

/// Episode numbers ticked one by one, when they are not simply the first
/// «Просмотрено серий». Valid only while its size equals `progress`: an
/// edit of that number by hand falls back to the first episodes.
const mediaWatchedEpisodesKey = 'pepehub_watched_episodes';

/// A season's rating of the whole series, kept in every card of its cycle.
const mediaSeriesRatingKey = 'pepehub_series_rating';

DateTime _day(DateTime at) => DateTime(at.year, at.month, at.day);

bool _aired(MediaOnlineEpisode episode, DateTime today) {
  final date = DateTime.tryParse(episode.date ?? '');
  return date == null || !_day(date).isAfter(today);
}

int? _count(Object? value) {
  final number = num.tryParse('${value ?? ''}');
  return number == null || number < 0 ? null : number.floor();
}

/// Episodes of a season or lessons of a course the card counts as
/// watched. A season marked watched has every aired episode; otherwise
/// the ticked ones, or the first «Просмотрено серий».
Set<int> mediaWatchedEpisodeSet(LibraryItem item, {DateTime? now}) {
  if (item.mediaType == 'movie') return {};
  final today = _day(now ?? DateTime.now());
  final total = _count(item.value('total')) ?? 0;
  if (mediaStatus(item) == 'finished') {
    final aired = {
      for (final e in mediaEpisodes(item.values))
        if (_aired(e, today)) e.number,
    };
    if (aired.isNotEmpty) return aired;
    final progress = _count(item.value('progress')) ?? 0;
    final count = total > 0 ? total : progress;
    return {for (var n = 1; n <= count; n++) n};
  }
  final progress = _count(item.value('progress')) ?? 0;
  final stored = item.values[mediaWatchedEpisodesKey];
  if (stored is List) {
    final ticked = {
      for (final value in stored)
        if (value is num && value >= 1) value.toInt(),
    };
    if (ticked.length == progress) return ticked;
  }
  return {for (var n = 1; n <= progress; n++) n};
}

/// The last episode a season can have: its total, else the last one
/// known online. Null when neither is known.
int? mediaEpisodeLimit(LibraryItem item) {
  final total = _count(item.value('total'));
  if (total != null && total > 0) return total;
  final episodes = mediaEpisodes(item.values);
  if (episodes.isEmpty) return null;
  return episodes.map((e) => e.number).reduce((a, b) => a > b ? a : b);
}

/// The next episode «+1 серия» ticks: the first not watched yet. Null when
/// the card is not a season or a course, is watched or abandoned, or every
/// episode is ticked.
int? mediaNextEpisode(LibraryItem item, {DateTime? now}) {
  if (item.mediaType == 'movie') return null;
  final status = mediaStatus(item);
  if (status == 'finished' ||
      status == 'abandoned' ||
      status == mediaPlannedStatus ||
      isLibraryDeleted(item)) {
    return null;
  }
  final watched = mediaWatchedEpisodeSet(item, now: now);
  var next = 1;
  while (watched.contains(next)) {
    next++;
  }
  final limit = mediaEpisodeLimit(item);
  return limit != null && next > limit ? null : next;
}

/// What the card becomes when [watched] are its watched episodes: the
/// count, the ticked numbers when they are not the first ones, and the
/// outcome. Every episode watched finishes the season; a watched season
/// with an episode unticked is in progress again.
Map<String, dynamic> mediaEpisodeChanges(
  LibraryItem item,
  Set<int> watched, {
  DateTime? now,
}) {
  final today = _day(now ?? DateTime.now());
  final date =
      '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
  final numbers = {
    for (final n in watched)
      if (n >= 1) n,
  };
  final sorted = numbers.toList()..sort();
  final contiguous = sorted.isEmpty || sorted.last == sorted.length;
  final episodes = mediaEpisodes(item.values);
  final total = _count(item.value('total')) ?? 0;
  final bool complete;
  if (episodes.isNotEmpty) {
    complete =
        episodes.every((e) => _aired(e, today)) &&
        episodes.every((e) => numbers.contains(e.number)) &&
        (total == 0 || numbers.length >= total);
  } else {
    complete = total > 0 && numbers.length >= total;
  }
  final status = mediaStatus(item);
  final String next;
  if (complete) {
    next = 'finished';
  } else if (numbers.isEmpty) {
    next = status == 'finished' ? 'paused' : status;
  } else if (status == 'abandoned') {
    next = status;
  } else if (status == 'paused') {
    // A new episode ticked: watching again. Unticking keeps it paused.
    final before = mediaWatchedEpisodeSet(item, now: now);
    next = numbers.difference(before).isNotEmpty ? mediaWatchingStatus : status;
  } else {
    next = mediaWatchingStatus;
  }
  final started = '${item.value('startDate') ?? ''}'.trim().isNotEmpty;
  final ended = '${item.value('endDate') ?? ''}'.trim().isNotEmpty;
  return {
    'progress': numbers.length,
    mediaWatchedEpisodesKey: contiguous ? null : sorted,
    'status': next,
    if (numbers.isNotEmpty && !started) 'startDate': date,
    if (next == 'finished' && (status != 'finished' || !ended)) 'endDate': date,
  };
}

/// The season of a cycle that «+1 серия» on the cycle's row ticks: the one
/// being watched, else the first not started. Null for films and when
/// every season is watched or abandoned.
LibraryEntry? mediaCurrentPart(List<LibraryEntry> parts, {DateTime? now}) {
  LibraryEntry? paused, unwatched;
  for (final entry in parts) {
    if (mediaNextEpisode(entry.item, now: now) == null) continue;
    final status = mediaStatus(entry.item);
    if (status == mediaWatchingStatus) return entry;
    if (status == 'paused') {
      paused ??= entry;
    } else {
      unwatched ??= entry;
    }
  }
  return paused ?? unwatched;
}

/// The rating of the whole series given on its row, if any: the newest card
/// of the cycle that has one.
num? mediaSeriesRating(List<LibraryEntry> parts) {
  final newest = [...parts]
    ..sort((a, b) => b.item.modifiedAt.compareTo(a.item.modifiedAt));
  for (final entry in newest) {
    final value = num.tryParse('${entry.item.values[mediaSeriesRatingKey]}');
    if (value != null && value.isFinite && value > 0) return value;
  }
  return null;
}

/// A score a little above or below a whole one: «7+» is kept as 7.25,
/// «9−» as 8.75, so averages and sorting still work on numbers.
const mediaScoreShade = .25;

/// [score] as a whole score and its shade: 7.25 is (7, +1), 8.75 is
/// (9, −1), anything else (its rounding, 0).
(int, int) mediaScoreParts(num score) {
  final whole = score.floor();
  final rest = score - whole;
  if ((rest - mediaScoreShade).abs() < .001) return (whole, 1);
  if ((rest - (1 - mediaScoreShade)).abs() < .001) return (whole + 1, -1);
  return (score.round(), 0);
}

/// The score [whole] with [shade]: −1, 0 or +1. Ten has no plus.
num mediaScoreOf(int whole, int shade) {
  if (shade == 0 || (whole >= 10 && shade > 0)) return whole;
  return whole + shade.sign * mediaScoreShade;
}

/// «9», «7+», «9−», or «8.5» for an average.
String mediaScoreText(num score) {
  if (score == score.roundToDouble()) return '${score.toInt()}';
  final (whole, shade) = mediaScoreParts(score);
  if (shade != 0) return '$whole${shade > 0 ? '+' : '−'}';
  return score.toStringAsFixed(1);
}
