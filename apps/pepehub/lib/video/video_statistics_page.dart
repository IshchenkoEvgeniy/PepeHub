import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../ui/dialogs.dart';

import '../audio/statistics_export.dart' show saveStatisticsFile;
import '../diagnostics/user_message.dart';
import '../statistics/statistics_period.dart';
import '../ui/pepe_widgets.dart';
import '../ui/shelf_components.dart';
import '../ui/statistics_range.dart';
import 'models.dart';
import 'video_activity.dart';
import 'video_progress_widgets.dart';
import 'video_repository.dart';

/// Watching statistics of all videos or of one folder or course. Built from
/// the same panels as the listening statistics: a headline, goals and the
/// streak, days, what was watched, comparisons, rhythm, sessions.
class VideoStatisticsPage extends StatefulWidget {
  final VideoRepository repository;

  /// Opens scoped to this folder or course; the picker changes it.
  final VideoItem? item;

  /// The files of [item] when it is not a folder itself: a playlist.
  final Set<String>? lessonIds;
  final DateTime Function() now;
  const VideoStatisticsPage({
    super.key,
    required this.repository,
    this.item,
    this.lessonIds,
    this.now = DateTime.now,
  });
  @override
  State<VideoStatisticsPage> createState() => _VideoStatisticsPageState();
}

/// A folder (or a file inside the chosen folder) with its time in the period.
typedef _Watched = ({String id, String title, int ms, int done, int total});

class _VideoStatisticsPageState extends State<VideoStatisticsPage> {
  /// Days of [statisticsDayPeriods]; 0 is all time, -1 [customRange].
  int period = 30;
  DateTimeRange? customRange;
  late VideoItem? scope = widget.item;
  VideoStats? stats;
  VideoDashboard? dashboard;
  VideoPreferences preferences = const VideoPreferences();
  Map<String, VideoLearningState> learning = {};
  Map<String, VideoProgress> progress = {};
  List<VideoItem> items = [];

  /// Video files of the scope; all video files without one.
  List<VideoLesson> lessons = [];
  Map<String, VideoLesson> _lessonById = {};
  final Set<String> saving = {};
  DateTime? _historyStart, _historyEnd;
  Set<String>? _historyLessons;
  List<VideoInterval> history = [];
  VideoHistoryCursor? historyNext;
  bool historyLoading = false, allWatched = false;
  int visibleSessions = 10, visibleFiles = 10;
  late DateTime calendarMonth = DateTime(widget.now().year, widget.now().month);
  String? error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  ({DateTime? start, DateTime? end}) get _window {
    final now = widget.now();
    if (period == -1 && customRange != null) {
      return (start: customRange!.start, end: customRange!.end);
    }
    if (period <= 0) return (start: null, end: null);
    return (start: statisticsPeriodStart(now, period), end: now);
  }

  Future<void> _load() async {
    if (!mounted) return;
    final request = ++_request;
    historyLoading = false;
    try {
      final nextItems = await widget.repository.items();
      final all = (await widget.repository.lessons())
          .where((lesson) => !lesson.isAudio)
          .toList();
      final chosen = scope;
      final scoped = chosen == null
          ? all
          : [
              for (final lesson in all)
                if (widget.lessonIds != null && identical(chosen, widget.item)
                    ? widget.lessonIds!.contains(lesson.id)
                    : lesson.itemId == chosen.id)
                  lesson,
            ];
      final ids = chosen == null ? null : scoped.map((l) => l.id).toSet();
      final window = _window;
      final nextPreferences = await widget.repository.preferences();
      final nextLearning = await widget.repository.allLearningStates();
      final nextProgress = await widget.repository.allProgress();
      final next = await compute(
        analyzeVideoDashboard,
        VideoDashboardRequest(
          VideoAnalysisRequest(
            await widget.repository.intervals(music: false),
            lessonIds: ids,
            start: window.start,
            end: window.end,
            // Coverage maps only for the files a folder page shows.
            lessons: chosen == null ? const [] : scoped,
          ),
          widget.now(),
        ),
      );
      final firstPage = await widget.repository.history(
        music: false,
        lessonIds: ids,
        start: window.start,
        end: window.end,
      );
      if (!mounted || request != _request) return;
      setState(() {
        items = nextItems;
        dashboard = next;
        stats = next.selected;
        preferences = nextPreferences;
        learning = nextLearning;
        progress = nextProgress;
        history = firstPage.intervals;
        historyNext = firstPage.next;
        _historyStart = window.start;
        _historyEnd = window.end;
        _historyLessons = ids;
        lessons = scoped;
        _lessonById = {for (final lesson in all) lesson.id: lesson};
        error = null;
      });
    } catch (e) {
      if (mounted && request == _request) {
        setState(
          () => error = 'Не удалось загрузить статистику: ${describeError(e)}',
        );
      }
    }
  }

  void _reload() {
    setState(() {
      stats = null;
      visibleSessions = 10;
      visibleFiles = 10;
      allWatched = false;
    });
    _load();
  }

  Future<void> _moreHistory() async {
    final cursor = historyNext, request = _request;
    if (cursor == null || historyLoading) return;
    setState(() => historyLoading = true);
    try {
      final next = await widget.repository.history(
        music: false,
        lessonIds: _historyLessons,
        start: _historyStart,
        end: _historyEnd,
        before: cursor,
      );
      if (!mounted || request != _request) return;
      setState(() {
        history.addAll(next.intervals);
        historyNext = next.next;
      });
    } catch (e) {
      if (mounted && request == _request) {
        setState(
          () => error = 'Не удалось загрузить историю: ${describeError(e)}',
        );
      }
    } finally {
      if (mounted && request == _request) {
        setState(() => historyLoading = false);
      }
    }
  }

  Future<void> _settings() async {
    final picked = await showDialog<VideoPreferences>(
      context: context,
      builder: (_) => _VideoPreferencesDialog(value: preferences),
    );
    if (picked == null) return;
    try {
      await widget.repository.savePreferences(picked);
      await _load();
    } catch (e) {
      if (mounted) {
        setState(
          () => error = 'Не удалось сохранить цели: ${describeError(e)}',
        );
      }
    }
  }

  Future<void> _setLearning(
    VideoLesson lesson, {
    bool? manualComplete,
    bool? understood,
  }) async {
    if (!saving.add(lesson.id)) return;
    setState(() {});
    try {
      await widget.repository.setLearningState(
        lesson,
        manualComplete: manualComplete,
        understood: understood,
      );
      await _load();
    } catch (e) {
      if (mounted) {
        setState(
          () => error = 'Не удалось сохранить отметку: ${describeError(e)}',
        );
      }
    } finally {
      saving.remove(lesson.id);
      if (mounted) setState(() {});
    }
  }

  /// A searchable list: the library may hold thousands of folders.
  Future<void> _pickScope() async {
    final recent = stats?.lessonLast ?? const <String, DateTime>{};
    final latest = <String, DateTime>{};
    for (final entry in recent.entries) {
      final item = _lessonById[entry.key]?.itemId;
      if (item == null) continue;
      final known = latest[item];
      if (known == null || entry.value.isAfter(known)) {
        latest[item] = entry.value;
      }
    }
    final withVideo = {for (final lesson in _lessonById.values) lesson.itemId};
    final choices =
        [
          for (final item in items)
            if (withVideo.contains(item.id)) item,
        ]..sort((a, b) {
          final x = latest[a.id], y = latest[b.id];
          if (x != null && y != null) return y.compareTo(x);
          if (x != null) return -1;
          if (y != null) return 1;
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
        });
    final picked = await showDialog<Object>(
      context: context,
      builder: (_) => _ScopeDialog(items: choices, current: scope),
    );
    if (picked == null || !mounted) return;
    scope = picked is VideoItem ? picked : null;
    _reload();
  }

  Future<void> _export() async {
    final window = _window;
    try {
      final rows = <String>[
        'started_at,item,file,from_ms,to_ms,active_ms,material_ms,speed,mode',
      ];
      final ids = _historyLessons;
      for (final interval in await widget.repository.intervals(music: false)) {
        if (ids != null && !ids.contains(interval.lessonId)) continue;
        if (window.start != null && interval.endedAt.isBefore(window.start!)) {
          continue;
        }
        if (window.end != null && interval.startedAt.isAfter(window.end!)) {
          continue;
        }
        final lesson = _lessonById[interval.lessonId];
        final item = items
            .where((item) => item.id == lesson?.itemId)
            .firstOrNull;
        rows.add(
          [
            interval.startedAt.toUtc().toIso8601String(),
            _csv(item?.title ?? ''),
            _csv(lesson?.title ?? ''),
            interval.startMs,
            interval.endMs,
            interval.wallMs,
            interval.mediaMs,
            interval.speed,
            interval.mode.name,
          ].join(','),
        );
      }
      final saved = await saveStatisticsFile(rows.join('\n'), 'csv');
      if (mounted && saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('История просмотра сохранена в CSV')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(e))));
      }
    }
  }

  static String _csv(String value) => '"${value.replaceAll('"', '""')}"';

  void _info() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('О статистике видео'),
      content: const SingleChildScrollView(
        child: Text(
          'Время за просмотром — сколько видео реально шло на экране, без пауз '
          'и перемоток.\n\n'
          'Материал — сколько видео прошло с учётом скорости: час на 2× — это '
          'два часа материала.\n\n'
          'Впервые и повторы — новые для вас участки и пересмотренные.\n\n'
          'Досмотрено — видео, просмотренное до порога покрытия или до конца '
          '(титров) при большей части увиденного, либо отмеченное вручную.\n\n'
          'Сессия — просмотр без перерывов дольше пяти минут. День серии — '
          'любой день с просмотром.\n\n'
          'Просмотр и аудиорежим учитываются раздельно; покрытие относится '
          'к просмотру.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Понятно'),
        ),
      ],
    ),
  );

  String get _periodLabel => switch (period) {
    1 => 'за сегодня',
    7 => 'за 7 дней',
    30 => 'за 30 дней',
    365 => 'за 365 дней',
    0 => 'за всё время',
    _ => customRange == null ? 'за период' : rangeLabel(customRange!),
  };

  bool _done(VideoLesson lesson, VideoStats result) => videoLessonDone(
    lesson,
    result,
    preferences.completionPercent,
    state: learning['${lesson.id}:${lesson.mediaVersion}'],
    progress: progress[lesson.id],
  );

  /// Files finished whose latest viewing falls in the period.
  int _finishedInPeriod(VideoStats result) {
    final window = _window;
    var count = 0;
    for (final lesson in lessons) {
      if (!_done(lesson, result)) continue;
      final last = result.lessonLast[lesson.id];
      if (window.start == null && window.end == null) {
        count++;
      } else if (last != null &&
          !last.isBefore(window.start ?? last) &&
          !last.isAfter(window.end ?? last)) {
        count++;
      }
    }
    return count;
  }

  int _between(Map<String, int> days, DateTime from, DateTime to) {
    var total = 0;
    for (
      var day = from;
      day.isBefore(to);
      day = DateTime(day.year, day.month, day.day + 1)
    ) {
      total += days[videoDay(day)] ?? 0;
    }
    return total;
  }

  /// The same number of days just before the period, or null for all time.
  ({int current, int previous})? _change(VideoStats result) {
    final now = widget.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime? from, to;
    if (period > 0) {
      from = DateTime(today.year, today.month, today.day - period + 1);
      to = DateTime(today.year, today.month, today.day + 1);
    } else if (period == -1 && customRange != null) {
      final start = customRange!.start, end = customRange!.end;
      from = DateTime(start.year, start.month, start.day);
      to = DateTime(end.year, end.month, end.day + 1);
    }
    if (from == null || to == null) return null;
    final length = to.difference(from).inDays;
    final before = DateTime(from.year, from.month, from.day - length);
    return (
      current: _between(result.lifetimeDays, from, to),
      previous: _between(result.lifetimeDays, before, from),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context), result = stats;
    final stacked = MediaQuery.sizeOf(context).width < 1100;
    final picker = Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        PepeChoices<int>(
          keyPrefix: 'video-period',
          options: const [...statisticsDayPeriods, (-1, 'Произвольный')],
          selected: period,
          onSelect: (value) async {
            if (value != -1) {
              period = value;
              _reload();
              return;
            }
            final picked = await pickStatisticsRange(context, customRange);
            if (picked == null || !mounted) return;
            customRange = picked;
            period = -1;
            calendarMonth = DateTime(picked.start.year, picked.start.month);
            _reload();
          },
        ),
        OutlinedButton.icon(
          key: const ValueKey('video-statistics-scope'),
          onPressed: _pickScope,
          icon: Icon(
            scope == null
                ? Icons.video_library_outlined
                : scope!.isCourse
                ? Icons.school_outlined
                : Icons.folder_outlined,
            size: 18,
          ),
          label: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Text(
              scope?.title ?? 'Все видео',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
    );
    return PepeSubpage(
      title: 'Статистика видео',
      subtitle: scope?.title,
      back: 'Медиа',
      section: PepeSection.video,
      onRefresh: _load,
      actions: [
        IconButton(
          tooltip: 'О статистике',
          onPressed: _info,
          icon: const Icon(Icons.info_outline),
        ),
        IconButton(
          tooltip: 'Цели и порог просмотра',
          onPressed: _settings,
          icon: const Icon(Icons.tune),
        ),
        IconButton(
          tooltip: 'Экспорт CSV',
          onPressed: result == null ? null : _export,
          icon: const Icon(Icons.file_download_outlined),
        ),
        IconButton(
          tooltip: 'Обновить',
          onPressed: _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
      children: [
        picker,
        if (period == -1 && customRange != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              rangeLabel(customRange!),
              style: TextStyle(fontSize: 12, color: palette.muted),
            ),
          ),
        const SizedBox(height: 18),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: PepePanel(
              outlined: true,
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        if (result == null || dashboard == null) ...[
          _hero(palette, null),
          const SizedBox(height: 12),
          if (error == null) const LinearProgressIndicator(),
        ] else if (stacked) ...[
          if (scope != null && lessons.length > 1) ...[
            _progressPanel(result),
            const SizedBox(height: 16),
          ],
          _hero(palette, result),
          const SizedBox(height: 16),
          _goalPanel(palette),
          const SizedBox(height: 16),
          _streakPanel(palette, result),
          const SizedBox(height: 16),
          _barsPanel(palette, result),
          const SizedBox(height: 16),
          _watchedPanel(palette, result),
          const SizedBox(height: 16),
          _calendarPanel(palette, result),
          const SizedBox(height: 16),
          _comparisons(palette, result),
          const SizedBox(height: 16),
          _figures(result),
          const SizedBox(height: 16),
          _rhythm(palette, result),
          const SizedBox(height: 16),
          _sessionsPanel(palette, result),
          if (scope != null) ...[
            const SizedBox(height: 16),
            _filesPanel(palette, result),
          ],
          const SizedBox(height: 16),
          _historyPanel(palette),
        ] else ...[
          if (scope != null && lessons.length > 1) ...[
            _progressPanel(result),
            const SizedBox(height: 16),
          ],
          PepeRow(
            breakpoint: 0,
            children: [
              (4, _goalPanel(palette)),
              (4, _streakPanel(palette, result)),
              (6, _hero(palette, result)),
            ],
          ),
          const SizedBox(height: 18),
          PepeRow(
            children: [
              (7, _barsPanel(palette, result)),
              (4, _calendarPanel(palette, result)),
            ],
          ),
          const SizedBox(height: 16),
          PepeRow(
            children: [
              (7, _watchedPanel(palette, result)),
              (4, _comparisons(palette, result)),
            ],
          ),
          const SizedBox(height: 18),
          _figures(result),
          const SizedBox(height: 16),
          PepeRow(
            children: [
              (7, _sessionsPanel(palette, result)),
              (4, _rhythm(palette, result)),
            ],
          ),
          if (scope != null) ...[
            const SizedBox(height: 16),
            _filesPanel(palette, result),
          ],
          const SizedBox(height: 16),
          _historyPanel(palette),
        ],
      ],
    );
  }

  Widget _hero(ShelfPalette palette, VideoStats? s) {
    final ink = palette.onAccent;
    final soft = ink.withValues(alpha: .72);
    Widget figure(String value, String label) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: AppFonts.title(ink, size: 20)),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 12, color: soft)),
      ],
    );
    final change = s == null ? null : _change(s);
    final active = s?.days.values.where((ms) => ms > 0).length ?? 0;
    return Material(
      key: const ValueKey('video-statistics-hero'),
      color: palette.accent,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'ВРЕМЯ ЗА ПРОСМОТРОМ · ${_periodLabel.toUpperCase()}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: .8,
                color: soft,
              ),
            ),
            const SizedBox(height: 6),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                s == null ? 'Собираем историю…' : pepeTime(s.wallMs),
                style: AppFonts.title(ink, size: s == null ? 24 : 34),
              ),
            ),
            if (change != null && (change.current > 0 || change.previous > 0))
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  change.previous == 0
                      ? 'В предыдущем таком же периоде просмотров не было'
                      : '${change.current >= change.previous ? '↑' : '↓'} '
                            '${((change.current / change.previous - 1) * 100).abs().round()}% '
                            'к предыдущему такому же периоду',
                  style: TextStyle(fontSize: 12.5, color: soft),
                ),
              ),
            if (s != null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 24,
                runSpacing: 12,
                children: [
                  figure('${_finishedInPeriod(s)}', 'Досмотрено видео'),
                  figure('$active', 'Активных дней'),
                  figure('${s.sessions.length}', 'Сессий'),
                  figure(
                    s.wallMs == 0
                        ? '—'
                        : '${(s.mediaMs / s.wallMs).toStringAsFixed(2)}×',
                    'Средняя скорость',
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _goalPanel(ShelfPalette palette) {
    final value = dashboard!;
    Widget line(String title, int ms, int target) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '${pepeTime(ms)} / $target мин',
                style: TextStyle(fontSize: 13, color: palette.muted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: (ms / (target * 60000)).clamp(0, 1),
              minHeight: 10,
              color: palette.accent,
              backgroundColor: palette.raised,
            ),
          ),
          if (ms >= target * 60000)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Цель достигнута ✓',
                style: TextStyle(fontSize: 12, color: palette.accent),
              ),
            ),
        ],
      ),
    );
    return PepePanel(
      title: 'Цели · все видео',
      trailing: IconButton(
        tooltip: 'Настроить цели',
        onPressed: _settings,
        icon: const Icon(Icons.tune, size: 20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (preferences.dailyMinutes > 0)
            line('Сегодня', value.todayMs, preferences.dailyMinutes),
          if (preferences.weeklyMinutes > 0)
            line(
              'Неделя с понедельника',
              value.globalWeekMs,
              preferences.weeklyMinutes,
            ),
          if (preferences.dailyMinutes == 0 && preferences.weeklyMinutes == 0)
            Text(
              'Цели не заданы. Нажмите ⚙, чтобы поставить минуты в день или в неделю.',
              style: TextStyle(color: palette.muted),
            ),
        ],
      ),
    );
  }

  Widget _streakPanel(ShelfPalette palette, VideoStats result) {
    final streak = dashboard!.streak;
    final now = widget.now();
    final cells = [
      for (var i = 29; i >= 0; i--)
        result.lifetimeDays[videoDay(
              DateTime(now.year, now.month, now.day - i),
            )] ??
            0,
    ];
    return PepePanel(
      title: 'Текущая серия',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '${streak.current}',
                  style: AppFonts.title(palette.text, size: 44),
                ),
                TextSpan(
                  text: '  лучшая серия дней: ${streak.best}',
                  style: TextStyle(fontSize: 13, color: palette.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          PepeStreak(values: cells, goalMinutes: preferences.dailyMinutes),
          const SizedBox(height: 6),
          Text(
            'последние 30 дней · день серии: любой просмотр, включая вчера',
            style: TextStyle(fontSize: 11, color: palette.muted),
          ),
        ],
      ),
    );
  }

  Widget _barsPanel(ShelfPalette palette, VideoStats result) {
    final now = widget.now();
    final today = DateTime(now.year, now.month, now.day);
    final chart = statisticsChartWindow(
      now,
      period: period,
      start: customRange?.start,
      end: customRange?.end,
    );
    final days = chart.days;
    // All time shows the latest days of the whole history.
    final source = period == 0 ? result.lifetimeDays : result.days;
    return PepePanel(
      title: chart.limited
          ? 'По дням · последние ${days.length} дней'
          : 'По дням',
      trailing: preferences.dailyMinutes > 0
          ? Text(
              '- - цель ${preferences.dailyMinutes} мин',
              style: TextStyle(fontSize: 12, color: palette.muted),
            )
          : null,
      child: PepeBars(
        key: const ValueKey('video-statistics-days'),
        values: [for (final day in days) source[videoDay(day)] ?? 0],
        tooltips: [
          for (final day in days)
            '${pepeDate(day)} · ${pepeTime(source[videoDay(day)] ?? 0)}',
        ],
        goalMinutes: preferences.dailyMinutes,
        startLabel: pepeDate(days.first),
        endLabel: days.last == today ? 'сегодня' : pepeDate(days.last),
      ),
    );
  }

  /// Folders by time (or files of the chosen folder), with how many are
  /// finished. A folder row narrows the page to it.
  Widget _watchedPanel(ShelfPalette palette, VideoStats result) {
    final rows = <_Watched>[];
    if (scope == null) {
      final time = <String, int>{};
      for (final entry in result.lessonWall.entries) {
        final item = _lessonById[entry.key]?.itemId;
        if (item != null) time[item] = (time[item] ?? 0) + entry.value;
      }
      final byItem = <String, List<VideoLesson>>{};
      for (final lesson in _lessonById.values) {
        if (time.containsKey(lesson.itemId)) {
          (byItem[lesson.itemId] ??= []).add(lesson);
        }
      }
      for (final item in items) {
        final ms = time[item.id];
        if (ms == null || ms <= 0) continue;
        final own = byItem[item.id] ?? const <VideoLesson>[];
        rows.add((
          id: item.id,
          title: item.title,
          ms: ms,
          done: own.where((l) => _done(l, result)).length,
          total: own.length,
        ));
      }
    } else {
      for (final lesson in lessons) {
        final ms = result.lessonWall[lesson.id];
        if (ms == null || ms <= 0) continue;
        rows.add((
          id: lesson.id,
          title: lesson.title,
          ms: ms,
          done: _done(lesson, result) ? 1 : 0,
          total: 1,
        ));
      }
    }
    rows.sort((a, b) => b.ms.compareTo(a.ms));
    final top = rows.isEmpty ? 1 : rows.first.ms;
    final shown = allWatched ? rows : rows.take(8).toList();
    return PepePanel(
      title: scope == null ? 'Что смотрели' : 'Файлы за период',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (rows.isEmpty)
            Text(
              'За этот период просмотров нет.',
              style: TextStyle(color: palette.muted),
            ),
          for (final row in shown)
            PepeShareRow(
              key: ValueKey('video-watched:${row.id}'),
              title: row.title,
              value: pepeTime(row.ms),
              share: row.ms / top,
              note: scope == null
                  ? 'досмотрено ${row.done} из ${row.total}'
                  : row.done > 0
                  ? 'досмотрено'
                  : null,
              onTap: scope == null
                  ? () {
                      scope = items.firstWhere((item) => item.id == row.id);
                      _reload();
                    }
                  : null,
            ),
          if (rows.length > shown.length)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => allWatched = true),
                child: Text('Показать все (${rows.length})'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _calendarPanel(ShelfPalette palette, VideoStats result) {
    final activity = result.lifetimeDays;
    return PepePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PepeMonthCalendar(
            month: calendarMonth,
            title:
                'Календарь · ${pepeMonthNames[calendarMonth.month - 1]} ${calendarMonth.year}',
            dayValue: (day) => activity[videoDay(day)] ?? 0,
            goalMinutes: preferences.dailyMinutes,
            describe: pepeTime,
            onPrevious: () => setState(
              () => calendarMonth = DateTime(
                calendarMonth.year,
                calendarMonth.month - 1,
              ),
            ),
            onNext: () => setState(
              () => calendarMonth = DateTime(
                calendarMonth.year,
                calendarMonth.month + 1,
              ),
            ),
            onDay: (date) => showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text('${pepeDate(date)} ${date.year}'),
                content: Text(
                  'Просмотр: ${pepeTime(activity[videoDay(date)] ?? 0)}',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Закрыть'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Вся история ${scope == null ? 'видео' : 'выбранной папки'} · '
            'нажмите день для деталей',
            style: TextStyle(fontSize: 11.5, color: palette.muted),
          ),
        ],
      ),
    );
  }

  Widget _comparisons(ShelfPalette palette, VideoStats result) {
    final now = widget.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    final week = DateTime(today.year, today.month, today.day - 6);
    final month = DateTime(now.year, now.month);
    final previousMonth = DateTime(now.year, now.month - 1);
    final priorMonthEnd = DateTime(
      previousMonth.year,
      previousMonth.month,
      math.min(now.day, DateTime(now.year, now.month, 0).day) + 1,
    );
    final days = result.lifetimeDays;
    Widget row(String title, int value, int previous) {
      final change = previous == 0
          ? '—'
          : '${value >= previous ? '+' : ''}${((value / previous - 1) * 100).toStringAsFixed(0)}%';
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: palette.line)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 13.5)),
                  const SizedBox(height: 3),
                  Text(
                    'Сейчас ${pepeTime(value)} · раньше ${pepeTime(previous)}',
                    style: TextStyle(fontSize: 12, color: palette.muted),
                  ),
                ],
              ),
            ),
            Text(
              change,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: previous != 0 && value >= previous
                    ? palette.accent
                    : palette.text,
              ),
            ),
          ],
        ),
      );
    }

    return PepePanel(
      title: 'Сравнение периодов',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'По календарным дням до сегодня включительно; сегодняшний день ещё не завершён.',
            style: TextStyle(fontSize: 11.5, color: palette.muted),
          ),
          const SizedBox(height: 8),
          row(
            '7 дней / предыдущие 7 дней',
            _between(days, week, tomorrow),
            _between(days, DateTime(week.year, week.month, week.day - 7), week),
          ),
          row(
            'Этот месяц / те же даты прошлого',
            _between(days, month, tomorrow),
            _between(days, previousMonth, priorMonthEnd),
          ),
        ],
      ),
    );
  }

  Widget _figures(VideoStats result) {
    final sessions = result.sessionDetails;
    final audio = result.modeTime[VideoActivityMode.audio] ?? 0;
    return PepeFigureStrip([
      (pepeTime(result.mediaMs), 'Пройдено материала'),
      (pepeTime(result.firstMs), 'Впервые'),
      (pepeTime(result.repeatedMs), 'Повторы'),
      (pepeTime(result.uniqueMs), 'Уникальные участки'),
      (
        pepeTime(sessions.isEmpty ? 0 : result.wallMs ~/ sessions.length),
        'Средняя сессия',
      ),
      (
        pepeTime(
          sessions.fold<int>(0, (value, s) => math.max(value, s.wallMs)),
        ),
        'Самая длинная сессия',
      ),
      if (audio > 0) (pepeTime(audio), 'В аудиорежиме'),
    ]);
  }

  Widget _rhythm(ShelfPalette palette, VideoStats s) {
    final speedTotal = s.speeds.values.fold<int>(0, (a, b) => a + b);
    final speeds = s.speeds.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final hourMax = math.max(1, s.hours.values.fold<int>(0, math.max));
    var peak = -1;
    for (final entry in s.hours.entries) {
      if (peak < 0 || entry.value > (s.hours[peak] ?? 0)) peak = entry.key;
    }
    return PepePanel(
      title: 'Скорость и время суток',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (speeds.isEmpty)
            Text('Пока нет данных.', style: TextStyle(color: palette.muted)),
          for (final e in speeds.take(5))
            PepeShareRow(
              title: '${e.key}×',
              value: pepeTime(e.value),
              share: e.value / math.max(1, speedTotal),
            ),
          const SizedBox(height: 16),
          Row(
            key: const ValueKey('video-statistics-hours'),
            children: [
              for (var hour = 0; hour < 24; hour++)
                Expanded(
                  child: Tooltip(
                    message: '$hour:00 · ${pepeTime(s.hours[hour] ?? 0)}',
                    child: Container(
                      height: 30,
                      margin: const EdgeInsets.only(right: 2),
                      decoration: BoxDecoration(
                        color: (s.hours[hour] ?? 0) == 0
                            ? palette.raised
                            : Color.lerp(
                                palette.muted,
                                palette.accent,
                                (s.hours[hour]! / hourMax).clamp(0.0, 1.0),
                              ),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              for (final label in ['0', '6', '12', '18', '23'])
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 10.5, color: palette.muted),
                  ),
                ),
            ],
          ),
          if (peak >= 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Чаще всего смотрите с $peak:00 до ${(peak + 1) % 24}:00',
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            ),
        ],
      ),
    );
  }

  Widget _sessionsPanel(ShelfPalette palette, VideoStats result) {
    final sessions = result.sessionDetails;
    return PepePanel(
      title: 'Сессии',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Перерыв дольше пяти минут начинает новую сессию.',
            style: TextStyle(fontSize: 11.5, color: palette.muted),
          ),
          if (sessions.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'За этот период сессий нет.',
                style: TextStyle(color: palette.muted),
              ),
            ),
          for (final session in sessions.take(visibleSessions))
            Theme(
              data: Theme.of(context)
                  .copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(videoMomentLabel(session.start)),
                subtitle: Text(
                  [
                    '${pepeTime(session.wallMs)} просмотра',
                    _sessionFiles(session),
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Длительность: ${pepeTime(session.elapsedMs)} · '
                        'перерывы ${pepeTime(session.breakMs)}\n'
                        'Материал: ${pepeTime(session.mediaMs)} · впервые '
                        '${pepeTime(session.firstMs)} · повтор '
                        '${pepeTime(session.repeatedMs)}',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (sessions.length > visibleSessions)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => visibleSessions += 20),
                child: const Text('Ещё сессии'),
              ),
            ),
        ],
      ),
    );
  }

  String _sessionFiles(VideoSessionStats session) {
    final titles = [
      for (final id in session.lessonIds)
        _lessonById[id]?.title ?? 'удалённый файл',
    ];
    return titles.length <= 2
        ? titles.join(', ')
        : '${titles.take(2).join(', ')} и ещё ${titles.length - 2}';
  }

  Widget _progressPanel(VideoStats result) => VideoCourseProgressPanel(
    course: scope!.isCourse,
    coverage: videoCourseCoverage(
      lessons,
      result,
      preferences.completionPercent,
      learning,
      progress: progress,
    ),
  );

  /// Coverage maps and marks of the chosen folder's files, a page at a time.
  Widget _filesPanel(ShelfPalette palette, VideoStats result) => PepePanel(
    title: 'Покрытие по файлам',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Учитываются воспроизведённые участки; перемотки не добавляют '
          'просмотр. Нажмите на полосу, чтобы увидеть участки и повторы.',
          style: TextStyle(fontSize: 11.5, color: palette.muted),
        ),
        const SizedBox(height: 12),
        for (final lesson in lessons.take(visibleFiles)) ...[
          VideoLessonProgressPanel(
            lesson: lesson,
            stats: result,
            threshold: preferences.completionPercent,
            learning: learning['${lesson.id}:${lesson.mediaVersion}'],
            progress: progress[lesson.id],
            saving: saving.contains(lesson.id),
            onLearningChanged: ({bool? manualComplete, bool? understood}) =>
                _setLearning(
                  lesson,
                  manualComplete: manualComplete,
                  understood: understood,
                ),
          ),
          const SizedBox(height: 8),
        ],
        if (lessons.isEmpty)
          Text(
            'В этой папке нет видеофайлов.',
            style: TextStyle(color: palette.muted),
          ),
        if (lessons.length > visibleFiles)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => visibleFiles += 20),
              child: Text('Ещё файлы (${lessons.length - visibleFiles})'),
            ),
          ),
      ],
    ),
  );

  Widget _historyPanel(ShelfPalette palette) => PepePanel(
    child: Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: const ValueKey('video-statistics-history'),
        tilePadding: EdgeInsets.zero,
        title: const Text('Подробная история'),
        subtitle: Text(
          'Каждый отрезок просмотра: время, участок файла, скорость',
          style: TextStyle(fontSize: 12, color: palette.muted),
        ),
        children: [
          for (final interval in history) _historyTile(interval),
          if (history.isEmpty)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text('Отрезков просмотра за этот период нет.'),
            ),
          if (historyNext != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: historyLoading ? null : _moreHistory,
                child: Text(historyLoading ? 'Загрузка…' : 'Ещё история'),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _historyTile(VideoInterval interval) {
    final from = _historyStart == null
        ? 0
        : _historyStart!
              .difference(interval.startedAt)
              .inMilliseconds
              .clamp(0, interval.wallMs);
    final to = _historyEnd == null
        ? interval.wallMs
        : _historyEnd!
              .difference(interval.startedAt)
              .inMilliseconds
              .clamp(0, interval.wallMs);
    if (to <= from) return const SizedBox.shrink();
    final start =
        interval.startMs + (interval.mediaMs * from / interval.wallMs).round();
    final end =
        interval.startMs + (interval.mediaMs * to / interval.wallMs).round();
    final title =
        _lessonById[interval.lessonId]?.title ??
        'Удалённый или недоступный файл';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(
        '${videoMomentLabel(interval.startedAt.add(Duration(milliseconds: from)))}\n'
        '${videoPositionLabel(start)} — ${videoPositionLabel(end)} · ${pepeTime(to - from)} просмотра · ${interval.speed}×',
      ),
    );
  }
}

/// «Все видео» or one folder, filtered by name.
class _ScopeDialog extends StatefulWidget {
  final List<VideoItem> items;
  final VideoItem? current;
  const _ScopeDialog({required this.items, this.current});
  @override
  State<_ScopeDialog> createState() => _ScopeDialogState();
}

class _ScopeDialogState extends State<_ScopeDialog> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final needle = query.toLowerCase();
    final shown = [
      for (final item in widget.items)
        if (needle.isEmpty || item.title.toLowerCase().contains(needle)) item,
    ];
    return AlertDialog(
      title: const Text('Чью статистику показать'),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(
        width: 480,
        height: dialogBodyHeight(context, 440),
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Название папки или курса',
              ),
              onChanged: (value) => setState(() => query = value.trim()),
            ),
            const SizedBox(height: 8),
            ListTile(
              leading: const Icon(Icons.video_library_outlined),
              title: const Text('Все видео'),
              selected: widget.current == null,
              onTap: () => Navigator.pop(context, 'all'),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: shown.length,
                itemBuilder: (context, i) {
                  final item = shown[i];
                  return ListTile(
                    key: ValueKey('video-scope:${item.id}'),
                    leading: Icon(
                      item.isCourse
                          ? Icons.school_outlined
                          : item.kind == VideoItemKind.course
                          ? Icons.folder_outlined
                          : Icons.ondemand_video,
                    ),
                    title: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected: widget.current?.id == item.id,
                    onTap: () => Navigator.pop(context, item),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
      ],
    );
  }
}

class _VideoPreferencesDialog extends StatefulWidget {
  final VideoPreferences value;
  const _VideoPreferencesDialog({required this.value});
  @override
  State<_VideoPreferencesDialog> createState() =>
      _VideoPreferencesDialogState();
}

class _VideoPreferencesDialogState extends State<_VideoPreferencesDialog> {
  final form = GlobalKey<FormState>();
  late final daily = TextEditingController(
    text: '${widget.value.dailyMinutes}',
  );
  late final weekly = TextEditingController(
    text: '${widget.value.weeklyMinutes}',
  );
  late final threshold = TextEditingController(
    text: '${widget.value.completionPercent}',
  );
  @override
  void dispose() {
    daily.dispose();
    weekly.dispose();
    threshold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Цели и порог просмотра'),
    content: SizedBox(
      width: 420,
      child: Form(
        key: form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(daily, 'Минут в день · 0 выключает цель', 0, 1440),
              _field(weekly, 'Минут в неделю · 0 выключает цель', 0, 10080),
              _field(threshold, 'Порог завершения по покрытию, %', 1, 100),
              const SizedBox(height: 12),
              const Text(
                'Цели общие для всех видео. Видео считается досмотренным, '
                'когда просмотренная доля достигает порога или когда вы '
                'дошли до титров, посмотрев большую часть.',
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(
              context,
              VideoPreferences(
                dailyMinutes: int.parse(daily.text),
                weeklyMinutes: int.parse(weekly.text),
                completionPercent: int.parse(threshold.text),
              ),
            );
          }
        },
        child: const Text('Сохранить'),
      ),
    ],
  );
  Widget _field(
    TextEditingController controller,
    String label,
    int minimum,
    int maximum,
  ) => TextFormField(
    controller: controller,
    keyboardType: TextInputType.number,
    decoration: InputDecoration(labelText: label),
    validator: (text) {
      final value = int.tryParse(text?.trim() ?? '');
      return value == null || value < minimum || value > maximum
          ? 'Введите число от $minimum до $maximum'
          : null;
    },
  );
}
