import 'dart:async';
import 'dart:convert';

import '../data/repository.dart';
import '../statistics/activity_streak.dart';
import 'reading_library.dart';

/// Counts interaction-based reading, never claims eye tracking.
class ReadingActivity {
  final Repository repository;
  final String bookId, hash;
  final int length;
  final DateTime Function() clock;
  final void Function(Object)? onError;
  final Future<void> Function(Map<String, dynamic>)? export;
  final String sessionGroup = uuid.v4();
  late String id = sessionGroup;
  late DateTime segmentStarted;
  int segmentNumber = 0;
  int _freshBase = 0,
      _repeatBase = 0,
      _speedCharsBase = 0,
      _speedMsBase = 0,
      _speedMovesBase = 0;
  static const maxSegmentEvents = 256, maxSegmentSpans = 128;
  final List<Map<String, dynamic>> spans = [], events = [];
  List<List<int>> coverage = [];
  Map<String, dynamic>? span;
  late DateTime started, lastTouch, accounted, positionAt;
  DateTime? lastCheckpoint;
  DateTime? lastExport;
  int position = 0, fresh = 0, repeated = 0;
  int sampleActiveMs = 0, speedActiveMs = 0, speedChars = 0, speedMoves = 0;
  bool sampleEligible = true;
  bool reachedEnd = false;

  /// Pages without text were turned: nothing to count, but reading went on.
  bool _pagesRead = false;

  /// The end was reached sooner than its text could be read. The text counts
  /// once the reader has stayed there: no further move will report it.
  bool _endPending = false;
  bool suspended = false, idle = false, closed = false;
  Timer? timer;
  Timer? jumpCheckpoint;
  Future<void> writes = Future.value();
  final _failedParts = <String, Map<String, dynamic>>{};
  static const idleLimit = Duration(minutes: 2);
  static const _minimumReading = Duration(seconds: 2);

  /// Version of the speed sample. Version 1 lost the text of every quick
  /// second flick but kept the time, so its speed is too low to be used.
  static const speedVersion = 2;

  /// Measured characters of one screen; null until the text is laid out.
  final double? Function()? screenChars;

  /// What was in view while the reader stayed in place, with a small margin
  /// for screens fuller than the typical one.
  double get _screenLimit {
    final measured = screenChars?.call();
    return measured != null && measured >= 50 ? measured * 1.1 : 1800;
  }

  /// Text counted since the reader last stayed in place, and whether that
  /// stay gave a speed sample. Null when the last move was not reading.
  int? _burstChars;
  bool _burstSampled = false;
  ReadingActivity(
    this.repository, {
    required this.bookId,
    required this.hash,
    required this.length,
    DateTime Function()? clock,
    this.onError,
    this.export,
    this.screenChars,
  }) : clock = clock ?? DateTime.now;

  /// A reader may become interactive while the first checkpoint is queued.
  /// [writes] and [close] still drain that checkpoint, including journal export.
  Future<void> start(
    int offset, {
    bool runTimer = true,
    bool waitForCheckpoint = true,
  }) async {
    final stored = await ReadingLibrary(repository)
        .value('reading-coverage:$hash');
    coverage = [
      for (final r in stored['ranges'] as List? ?? [])
        [(r[0] as num).toInt(), (r[1] as num).toInt()],
    ];
    started = lastTouch = accounted = positionAt = clock();
    segmentStarted = started;
    position = offset;
    _event('start', started);
    _begin(started);
    final saved = checkpoint();
    if (waitForCheckpoint) await saved;
    if (runTimer) {
      timer = Timer.periodic(const Duration(seconds: 5), (_) {
        tick();
        if (!suspended &&
            !idle &&
            (lastCheckpoint == null ||
                clock().difference(lastCheckpoint!).inSeconds >= 30)) {
          checkpoint();
        }
      });
    }
  }

  void _begin(DateTime at) {
    if (spans.length >= maxSegmentSpans) {
      _rollover(at);
      if (span != null) return;
    }
    span = {
      'start': at.toUtc().toIso8601String(),
      'end': at.toUtc().toIso8601String(),
      'newChars': 0,
      'repeatChars': 0,
      'localDay': readingDay(at),
      'offsetMinutes': at.timeZoneOffset.inMinutes,
    };
    spans.add(span!);
    accounted = at;
  }

  void _event(
    String kind,
    DateTime at, [
    Map<String, dynamic> data = const {},
  ]) {
    if (events.length >= maxSegmentEvents) _rollover(at);
    events.add({
      'kind': kind,
      'at': at.toUtc().toIso8601String(),
      'position': position,
      ...data,
    });
  }

  // Finalized parts use the existing session storage/export/sync protocol.
  // Only the current bounded part is rewritten; exact events remain available.
  void _rollover(DateTime at) {
    final running = span != null && !suspended && !idle && !closed;
    _persist(
      {...snapshot(), 'closed': true, 'endedAt': at.toUtc().toIso8601String()},
      significant: true,
      finalized: true,
    );
    id = uuid.v4();
    segmentNumber++;
    segmentStarted = at;
    _freshBase = fresh;
    _repeatBase = repeated;
    _speedCharsBase = speedChars;
    _speedMsBase = speedActiveMs;
    _speedMovesBase = speedMoves;
    events.clear();
    spans.clear();
    span = null;
    if (running) _begin(at);
  }

  void tick() {
    if (closed || suspended || idle) return;
    final now = clock();
    if (_endPending && now.difference(positionAt) >= _minimumReading) {
      _endPending = false;
      final eligible = sampleEligible;
      sampleEligible = false;
      move(length, chapterEnded: true);
      sampleEligible = eligible;
      return;
    }
    final deadline = lastTouch.add(idleLimit);
    final until = now.isAfter(deadline) ? deadline : now;
    if (until.isAfter(accounted)) {
      if (sampleEligible) {
        sampleActiveMs += until.difference(accounted).inMilliseconds;
      }
      // Split at local midnight so daily totals stay exact across DST.
      while (!DateTime(
        accounted.year,
        accounted.month,
        accounted.day + 1,
      ).isAfter(until)) {
        final midnight = DateTime(
          accounted.year,
          accounted.month,
          accounted.day + 1,
        );
        span!['end'] = midnight.toUtc().toIso8601String();
        _begin(midnight);
      }
      span!['end'] = until.toUtc().toIso8601String();
      accounted = until;
    }
    if (!now.isBefore(deadline)) {
      sampleEligible = false;
      sampleActiveMs = 0;
      idle = true;
      span = null;
      _event('idle', deadline);
      checkpoint(significant: true);
    }
  }

  void touch() {
    if (closed || suspended) return;
    tick();
    final now = clock();
    if (idle) {
      idle = false;
      positionAt = now;
      _begin(now);
      _event('resume', now);
    }
    lastTouch = now;
  }

  void move(
    int to, {
    bool jump = false,
    bool chapterEnded = false,
    bool deferCheckpoint = false,
  }) {
    if (closed) return;
    tick();
    to = to.clamp(0, length);
    _endPending = false;
    final now = clock(),
        seconds = clock().difference(positionAt).inMilliseconds / 1000;
    final delta = to - position;
    if (!jump && !suspended && !idle && to == length && delta > 0) {
      if (seconds < 2) {
        _endPending = true;
        touch();
        return;
      }
    }
    if (length == 0 && chapterEnded && !jump && !suspended && seconds >= 2) {
      _pagesRead = true;
    }
    // One screen is often moved on by several flicks. The quick ones belong to
    // the same read screen: without them its time counts but its text does not.
    final burst = _burstChars;
    final continues =
        seconds < 2 &&
        delta > 0 &&
        burst != null &&
        burst + delta <= _screenLimit;
    final reading =
        !jump &&
        !suspended &&
        !idle &&
        delta > 0 &&
        (continues ||
            (seconds >= 2 && delta <= (seconds * 100).clamp(3000, 20000)));
    // Fast page flipping and deliberate jumps do not imply reading skipped text.
    if (reading) {
      var overlap = 0;
      for (final r in coverage) {
        overlap += (r[1].clamp(position, to) - r[0].clamp(position, to));
      }
      fresh += delta - overlap;
      repeated += overlap;
      // Pair text only with its own uninterrupted active interval. Never use
      // time spent before a jump, in panels, or in a partial page after resume.
      if (continues) {
        if (_burstSampled) {
          speedChars += delta;
          speedActiveMs += sampleActiveMs;
        }
      } else {
        _burstSampled = sampleEligible && sampleActiveMs >= 2000;
        if (_burstSampled) {
          speedChars += delta;
          speedActiveMs += sampleActiveMs;
          speedMoves++;
        }
      }
      span?['newChars'] = (span?['newChars'] as int? ?? 0) + delta - overlap;
      span?['repeatChars'] = (span?['repeatChars'] as int? ?? 0) + overlap;
      coverage = mergeReadingRanges([
        ...coverage,
        [position, to],
      ]);
      if (to == length) reachedEnd = true;
      if (chapterEnded) _event('chapter_end', now);
    }
    _burstChars = !reading
        ? null
        : continues
        ? burst + delta
        : delta;
    if (jump) _event('jump', now, {'to': to});
    position = to;
    positionAt = now;
    sampleActiveMs = 0;
    sampleEligible = !suspended;
    touch();
    if (jump || chapterEnded) {
      if (deferCheckpoint) {
        jumpCheckpoint?.cancel();
        jumpCheckpoint = Timer(
          const Duration(milliseconds: 350),
          () => checkpoint(significant: true),
        );
      } else {
        checkpoint(significant: true);
      }
    }
  }

  /// The reader says the book is read, whatever was counted.
  void finish() {
    if (closed) return;
    tick();
    reachedEnd = true;
    _event('finish', clock());
    checkpoint(significant: true);
  }

  Future<void> pause(String reason) async {
    if (closed || suspended) return;
    tick();
    suspended = true;
    _burstChars = null;
    sampleEligible = false;
    sampleActiveMs = 0;
    span = null;
    _event('pause', clock(), {'reason': reason});
    await checkpoint(significant: true);
  }

  void resume() {
    if (closed || !suspended) return;
    suspended = false;
    idle = false;
    sampleEligible = false;
    sampleActiveMs = 0;
    lastTouch = accounted = positionAt = clock();
    _begin(accounted);
    _event('resume', accounted);
  }

  Future<void> close() async {
    if (closed) return writes;
    tick();
    closed = true;
    timer?.cancel();
    span = null;
    _event('end', clock());
    await checkpoint(significant: true);
  }

  Map<String, dynamic> snapshot() => {
    'id': id,
    'bookId': bookId,
    'hash': hash,
    'sessionGroup': sessionGroup,
    'segmentNumber': segmentNumber,
    'startedAt': segmentStarted.toUtc().toIso8601String(),
    'endedAt': accounted.toUtc().toIso8601String(),
    'closed': closed,
    'position': position,
    'length': length,
    'newChars': fresh - _freshBase,
    'repeatChars': repeated - _repeatBase,
    'speedVersion': speedVersion,
    'speedActiveMs': speedActiveMs - _speedMsBase,
    'speedChars': speedChars - _speedCharsBase,
    'speedMoves': speedMoves - _speedMovesBase,
    'spans': spans,
    'events': events,
  };
  Future<void> checkpoint({bool significant = false}) {
    jumpCheckpoint?.cancel();
    jumpCheckpoint = null;
    lastCheckpoint = clock();
    for (final part in List.of(_failedParts.values)) {
      _persist(part, significant: true, finalized: true);
    }
    return _persist(snapshot(), significant: significant);
  }

  Future<void> _persist(
    Map<String, dynamic> data, {
    required bool significant,
    bool finalized = false,
  }) {
    final sessionId = data['id'] as String;
    final json = jsonEncode(data), ranges = jsonEncode({'ranges': coverage});
    final activityStart = spans
        .where(
          (s) =>
              DateTime.parse(s['end'] as String)
                  .isAfter(DateTime.parse(s['start'] as String)),
        )
        .firstOrNull?['start'];
    final finished = reachedEnd;
    final readOn = finished || _pagesRead || fresh + repeated > 0;
    final finishedAt = accounted.toUtc().toIso8601String();
    final next = writes.then((_) async {
      await repository.db.transaction(() async {
        await repository.setMeta('reading-session:$sessionId', json);
        await repository.setMeta('reading-coverage:$hash', ranges);
        final library = ReadingLibrary(repository);
        if (readOn) {
          await library.releaseShelfMark(bookId, finished: finished);
        }
        final dates = await library.value('reading-dates:$bookId');
        await library.update('reading-dates:$bookId', {
          if (activityStart != null && dates['startedAt'] == null)
            'startedAt': activityStart,
          if (finished && dates['finishedAt'] == null) 'finishedAt': finishedAt,
        });
      });
      if (export != null &&
          (significant ||
              lastExport == null ||
              clock().difference(lastExport!) >= const Duration(seconds: 30))) {
        await export!(jsonDecode(json) as Map<String, dynamic>);
        lastExport = clock();
      }
      if (finalized) _failedParts.remove(sessionId);
    });
    writes = next.catchError((Object e) {
      if (finalized) {
        _failedParts[sessionId] = jsonDecode(json) as Map<String, dynamic>;
      }
      onError?.call(e);
    });
    return writes;
  }
}

/// Coalesces rapid position reports (scroll updates, page animations) into
/// one move once the text has been still for [delay]. Without this, every
/// 250 ms update inside a gesture resets [ReadingActivity.move]'s two-second
/// reading window and most of the scrolled text is never counted.
class SettledReadingMoves {
  final void Function(int position) onMove;
  final Duration delay;
  Timer? _timer;
  int? _pending;
  SettledReadingMoves(
    this.onMove, {
    this.delay = const Duration(milliseconds: 400),
  });

  void add(int position) {
    _pending = position;
    _timer?.cancel();
    _timer = Timer(delay, flush);
  }

  /// Reports a pending position now, e.g. before a jump, a panel or closing.
  void flush() {
    _timer?.cancel();
    _timer = null;
    final pending = _pending;
    _pending = null;
    if (pending != null) onMove(pending);
  }
}

List<List<int>> mergeReadingRanges(List<List<int>> ranges) {
  final sorted = [
    for (final r in ranges) [...r],
  ]..sort((a, b) => a[0].compareTo(b[0]));
  final result = <List<int>>[];
  for (final r in sorted) {
    if (r[1] <= r[0]) continue;
    if (result.isEmpty || result.last[1] < r[0]) {
      result.add(r);
    } else if (r[1] > result.last[1]) {
      result.last[1] = r[1];
    }
  }
  return result;
}

String readingDay(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

/// Opening a book and closing it right away is not a reading session. Its
/// time still counts; only the number and the list of sessions leave it out.
const minimumSessionMs = 60000;

class ReadingTotals {
  int milliseconds = 0, newChars = 0, repeatChars = 0, sessions = 0;
  final Map<String, int> days = {}, books = {};
  void add(String id, DateTime from, DateTime to, int ms) {
    if (!to.isAfter(from) || ms <= 0) return;
    milliseconds += ms;
    books[id] = (books[id] ?? 0) + ms;
    var at = from.toLocal();
    final end = to.toLocal();
    var assigned = 0;
    while (at.isBefore(end)) {
      final midnight = DateTime(at.year, at.month, at.day + 1);
      final until = midnight.isBefore(end) ? midnight : end;
      final cumulative =
          (ms *
                  until.difference(from).inMicroseconds /
                  to.difference(from).inMicroseconds)
              .round();
      final key = readingDay(at);
      days[key] = (days[key] ?? 0) + cumulative - assigned;
      assigned = cumulative;
      at = until;
    }
  }
}

ReadingTotals readingTotals(
  List<Map<String, dynamic>> sessions, {
  DateTime? start,
  DateTime? end,
  String? bookId,
  String? startDay,
  String? endDay,
}) {
  final totals = ReadingTotals();
  final sessionMs = <String, int>{};
  for (final session in sessions) {
    final id = session['bookId'] as String;
    if (bookId != null && id != bookId) continue;
    var included = 0;
    for (final s in session['spans'] as List? ?? []) {
      if (s['pepehubDeleted'] == true) continue;
      final a = s['start'] is DateTime
              ? s['start'] as DateTime
              : DateTime.parse(s['start'] as String),
          b = s['end'] is DateTime
              ? s['end'] as DateTime
              : DateTime.parse(s['end'] as String);
      final from = start != null && start.isAfter(a) ? start : a;
      final to = end != null && end.isBefore(b) ? end : b;
      if (!b.isAfter(a)) continue;
      final dayOnly = session['timeKnown'] == false;
      if (!dayOnly && !to.isAfter(from)) continue;
      var fraction = dayOnly
          ? 1.0
          : to.difference(from).inMicroseconds / b.difference(a).inMicroseconds;
      final ms = s['activeMs'] as int? ?? b.difference(a).inMilliseconds;
      final part = ReadingTotals();
      if (s['localDay'] is String) {
        final key = s['localDay'] as String;
        if (dayOnly &&
            ((start != null &&
                    key.compareTo(readingDay(start.toLocal())) < 0) ||
                (end != null &&
                    key.compareTo(
                          readingDay(
                            end
                                .subtract(const Duration(microseconds: 1))
                                .toLocal(),
                          ),
                        ) >
                        0))) {
          continue;
        }
        part.days[key] = (ms * fraction).round();
      } else {
        part.add(id, from, to, (ms * fraction).round());
      }
      var accepted = 0;
      for (final e in part.days.entries) {
        if ((startDay != null && e.key.compareTo(startDay) < 0) ||
            (endDay != null && e.key.compareTo(endDay) >= 0)) {
          continue;
        }
        accepted += e.value;
        totals.days[e.key] = (totals.days[e.key] ?? 0) + e.value;
      }
      if (accepted <= 0) continue;
      fraction = ms > 0 ? accepted / ms : 0;
      totals.milliseconds += accepted;
      totals.books[id] = (totals.books[id] ?? 0) + accepted;
      totals.newChars += ((s['newChars'] as num? ?? 0) * fraction).round();
      totals.repeatChars += ((s['repeatChars'] as num? ?? 0) * fraction)
          .round();
      included += accepted;
    }
    if (included <= 0) continue;
    final group = session['sessionGroup'];
    if (group is String) {
      final key = '$id:$group';
      sessionMs[key] = (sessionMs[key] ?? 0) + included;
    } else if (included >= minimumSessionMs || session['source'] == 'manual') {
      totals.sessions++;
    }
  }
  // Long sessions are stored in parts: measure them together.
  totals.sessions += sessionMs.values
      .where((ms) => ms >= minimumSessionMs)
      .length;
  return totals;
}

/// Read-only grouping for the session list; original parts stay independent
/// for synchronization, recovery and journal export. Event payloads aren't
/// needed to render the list and are never concatenated here.
List<Map<String, dynamic>> groupReadingSessionsForDisplay(
  List<Map<String, dynamic>> sessions,
) {
  final groups = <String, Map<String, dynamic>>{};
  final result = <Map<String, dynamic>>[];
  for (final session in sessions) {
    final group = session['sessionGroup'];
    if (group is! String) {
      result.add(session);
      continue;
    }
    final key = '${session['bookId']}:$group';
    final existing = groups[key];
    if (existing == null) {
      final row = {
        ...session,
        'events': const [],
        'spans': [...session['spans'] as List? ?? []],
      };
      groups[key] = row;
      result.add(row);
    } else {
      (existing['spans'] as List).addAll(session['spans'] as List? ?? []);
      existing['closed'] =
          existing['closed'] == true && session['closed'] == true;
      if ((session['startedAt'] as String).compareTo(
            existing['startedAt'] as String,
          ) <
          0) {
        existing['startedAt'] = session['startedAt'];
      }
      if ((session['endedAt'] as String).compareTo(
            existing['endedAt'] as String,
          ) >
          0) {
        existing['endedAt'] = session['endedAt'];
      }
    }
  }
  return result;
}

({int current, int best}) readingStreak(Map<String, int> days, DateTime now) {
  return activityStreak(days, now);
}
