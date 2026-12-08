import 'dart:async';

import 'package:flutter/material.dart';

import '../library/library_features.dart';
import '../library/models.dart';
import '../ui/shelf_components.dart';
import 'media_library.dart';
import 'media_library_filters.dart';
import 'media_online.dart';

/// The goal of a year: films and seasons watched. Synced with the library
/// folder.
const mediaYearGoalPrefix = 'media-year-goal:';

/// A watched card's date: when it was finished.
DateTime? mediaWatchedDate(LibraryItem item) =>
    DateTime.tryParse('${item.value('endDate') ?? ''}');

/// Minutes a card took to watch: a film's length, or the episodes watched
/// times an episode's length. Null when unknown.
int? mediaWatchedMinutes(LibraryItem item) {
  num? read(Object? value) => num.tryParse('${value ?? ''}');
  if (item.mediaType == 'movie') {
    final minutes = read(item.value('total'));
    return minutes != null && minutes > 0 ? minutes.round() : null;
  }
  final runtime = read(item.values['episodeRuntime']);
  if (runtime == null || runtime <= 0) return null;
  final total = read(item.value('total'));
  final episodes = mediaStatus(item) == 'finished'
      ? (total ?? read(item.value('progress')))
      : read(item.value('progress'));
  if (episodes == null || episodes <= 0) return null;
  return (episodes * runtime).round();
}

/// What the library adds up to in [year] (all years when null).
class MediaYearStats {
  final List<LibraryItem> watched;
  final List<int> months;
  final int films, seasons, courses, episodes, minutes, undated;
  final List<(String, int)> genres, countries, people;

  /// Cards with both ratings: the user's, the sources' mean.
  final List<(LibraryItem, num, double)> rated;
  const MediaYearStats({
    required this.watched,
    required this.months,
    required this.films,
    required this.seasons,
    required this.courses,
    required this.episodes,
    required this.minutes,
    required this.undated,
    required this.genres,
    required this.countries,
    required this.people,
    required this.rated,
  });

  /// The user rates higher than the sources by this much on average.
  double? get ratingGap => rated.isEmpty
      ? null
      : rated.map((r) => r.$2 - r.$3).reduce((a, b) => a + b) / rated.length;

  factory MediaYearStats.of(Iterable<LibraryItem> items, int? year) {
    final watched = <LibraryItem>[];
    final months = List.filled(12, 0);
    var films = 0, seasons = 0, courses = 0;
    var episodes = 0, minutes = 0, undated = 0;
    final genres = <String, int>{},
        countries = <String, int>{},
        people = <String, int>{};
    final spelled = <String, String>{};
    final rated = <(LibraryItem, num, double)>[];
    void count(Map<String, int> into, Iterable<String> values) {
      for (final value in values.toSet()) {
        final key = value.toLowerCase();
        spelled.putIfAbsent(key, () => value);
        into[key] = (into[key] ?? 0) + 1;
      }
    }

    for (final item in items) {
      if (mediaStatus(item) != 'finished') continue;
      // A card without a date counts in «all time» only.
      final date = mediaWatchedDate(item);
      if (date == null) {
        undated++;
        if (year != null) continue;
      } else if (year != null && date.year != year) {
        continue;
      } else {
        months[date.month - 1]++;
      }
      watched.add(item);
      if (item.mediaType == 'movie') {
        films++;
      } else if (item.mediaType == 'course') {
        courses++;
      } else {
        seasons++;
        final total = num.tryParse('${item.value('total') ?? ''}');
        if (total != null && total > 0) episodes += total.round();
      }
      minutes += mediaWatchedMinutes(item) ?? 0;
      final facts = MediaFacts.of(item);
      count(genres, facts.genres);
      count(countries, facts.countries);
      count(people, facts.cast.map(mediaPersonName));
      final mine = libraryRating(item);
      final sources = mediaOnlineRatings(item.values).values;
      if (mine != null && sources.isNotEmpty) {
        rated.add((
          item,
          mine,
          sources.reduce((a, b) => a + b) / sources.length,
        ));
      }
    }
    List<(String, int)> top(Map<String, int> counts) {
      final list = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return [for (final e in list.take(8)) (spelled[e.key]!, e.value)];
    }

    return MediaYearStats(
      watched: watched,
      months: months,
      films: films,
      seasons: seasons,
      courses: courses,
      episodes: episodes,
      minutes: minutes,
      undated: undated,
      genres: top(genres),
      countries: top(countries),
      people: top(people),
      rated: rated,
    );
  }
}

/// Statistics of the media library: what was watched in a year, how long
/// it took, favourite genres, countries and actors, the user's ratings
/// against the sources', and the year's goal.
class MediaStatisticsPage extends StatefulWidget {
  final MediaLibrary library;

  /// Statistics of watching files, a page of its own.
  final WidgetBuilder? fileStatistics;
  final DateTime Function()? clock;
  const MediaStatisticsPage({
    super.key,
    required this.library,
    this.fileStatistics,
    this.clock,
  });
  @override
  State<MediaStatisticsPage> createState() => _MediaStatisticsPageState();
}

class _MediaStatisticsPageState extends State<MediaStatisticsPage> {
  late int? year = (widget.clock?.call() ?? DateTime.now()).year;
  int? goal;

  String get _goalKey => '$mediaYearGoalPrefix$year';

  @override
  void initState() {
    super.initState();
    unawaited(_loadGoal());
  }

  Future<void> _loadGoal() async {
    if (year == null) {
      setState(() => goal = null);
      return;
    }
    final key = _goalKey;
    final value = int.tryParse(await widget.library.local.meta(key) ?? '');
    if (mounted && key == _goalKey) {
      setState(() => goal = value != null && value > 0 ? value : null);
    }
  }

  Future<void> _setGoal() async {
    final key = _goalKey;
    var value = '${goal ?? 50}';
    final result = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text('Цель на $year год'),
          content: TextFormField(
            key: const ValueKey('media-goal-input'),
            initialValue: value,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Фильмов и сезонов',
              helperMaxLines: 3,
              helperText: 'От 1 до 10000. 0 — без цели',
            ),
            onChanged: (v) => update(() => value = v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              key: const ValueKey('media-goal-save'),
              onPressed:
                  (int.tryParse(value) ?? -1) >= 0 &&
                      (int.tryParse(value) ?? -1) <= 10000
                  ? () => Navigator.pop(context, int.parse(value))
                  : null,
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;
    await widget.library.local.setMeta(key, result > 0 ? '$result' : '');
    if (mounted && key == _goalKey) {
      setState(() => goal = result > 0 ? result : null);
    }
  }

  static String _hours(int minutes) {
    final h = minutes ~/ 60, m = minutes % 60;
    if (h == 0) return '$m мин';
    return m == 0 ? '$h ч' : '$h ч $m мин';
  }

  static const _months = [
    'янв',
    'фев',
    'мар',
    'апр',
    'май',
    'июн',
    'июл',
    'авг',
    'сен',
    'окт',
    'ноя',
    'дек',
  ];

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: widget.library,
      builder: (context, _) {
        final items = [for (final e in widget.library.archive) e.item];
        final now = widget.clock?.call() ?? DateTime.now();
        final years = {
          now.year,
          for (final item in items)
            if (mediaStatus(item) == 'finished') ?mediaWatchedDate(item)?.year,
        }.toList()..sort((a, b) => b.compareTo(a));
        final stats = MediaYearStats.of(items, year);
        Widget panel(List<Widget> children) => Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: palette.panel,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children,
          ),
        );
        Widget tile(String value, String label) => SizedBox(
          width: 140,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(label, style: TextStyle(color: palette.muted)),
            ],
          ),
        );
        Widget ranking(String title, List<(String, int)> rows) {
          final most = rows.isEmpty ? 1 : rows.first.$2;
          return panel([
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final (name, count) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    SizedBox(
                      width: 150,
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: count / most,
                          minHeight: 6,
                          backgroundColor: palette.selected,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 36,
                      child: Text('$count', textAlign: TextAlign.right),
                    ),
                  ],
                ),
              ),
          ]);
        }

        final maxMonth = stats.months.fold<int>(1, (a, b) => a > b ? a : b);
        final gap = stats.ratingGap;
        final disputed = [...stats.rated]
          ..sort((a, b) => (b.$2 - b.$3).abs().compareTo((a.$2 - a.$3).abs()));
        final done = stats.films + stats.seasons + stats.courses;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Статистика библиотеки'),
            actions: [
              if (widget.fileStatistics case final files?)
                TextButton.icon(
                  key: const ValueKey('media-statistics-files'),
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(builder: files),
                  ),
                  icon: const Icon(Icons.play_circle_outline),
                  label: const Text('Просмотр файлов'),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final y in [...years, null])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          key: ValueKey('media-statistics-year:${y ?? 'all'}'),
                          label: Text(y == null ? 'Всё время' : '$y'),
                          selected: year == y,
                          onSelected: (_) {
                            setState(() => year = y);
                            _loadGoal();
                          },
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (year != null)
                panel([
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          goal == null
                              ? 'Цель на $year год не задана'
                              : 'Цель на $year год: $done из $goal',
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('media-goal-edit'),
                        onPressed: _setGoal,
                        child: Text(goal == null ? 'Задать' : 'Изменить'),
                      ),
                    ],
                  ),
                  if (goal case final goal?) ...[
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: (done / goal).clamp(0, 1).toDouble(),
                      minHeight: 8,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    if (year == now.year && done < goal)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(() {
                          final start = DateTime(now.year);
                          final passed = now.difference(start).inDays + 1;
                          final days = DateTime(now.year + 1)
                              .difference(start)
                              .inDays;
                          final expected = goal * passed / days;
                          return done >= expected
                              ? 'Идёте с опережением графика'
                              : 'Отставание от графика: '
                                    '${(expected - done).ceil()}';
                        }(), style: TextStyle(color: palette.muted)),
                      ),
                  ],
                ]),
              panel([
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    tile('$done', 'просмотрено'),
                    tile('${stats.films}', 'фильмов'),
                    tile('${stats.seasons}', 'сезонов'),
                    tile('${stats.episodes}', 'серий'),
                    if (stats.courses > 0) tile('${stats.courses}', 'курсов'),
                    tile(_hours(stats.minutes), 'на просмотр'),
                  ],
                ),
                if (stats.undated > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      year == null
                          ? 'Без даты просмотра: ${stats.undated}'
                          : 'Ещё ${stats.undated} без даты просмотра '
                                'в этот год не попали',
                      style: TextStyle(color: palette.muted, fontSize: 12),
                    ),
                  ),
                if (stats.minutes == 0 && done > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Время считается по длительности из интернета: '
                      'заполните карточки кнопкой «Найти в интернете»',
                      style: TextStyle(color: palette.muted, fontSize: 12),
                    ),
                  ),
              ]),
              if (year != null)
                panel([
                  Text('По месяцам', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 120,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (final (i, count) in stats.months.indexed)
                          Expanded(
                            child: Tooltip(
                              message: '${_months[i]}: $count',
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (count > 0)
                                    Text(
                                      '$count',
                                      style: const TextStyle(fontSize: 10),
                                    ),
                                  Container(
                                    height: 80 * count / maxMonth,
                                    margin: const EdgeInsets.symmetric(
                                      horizontal: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.accent,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _months[i],
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: palette.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ]),
              if (stats.genres.isNotEmpty)
                ranking('Любимые жанры', stats.genres),
              if (stats.countries.isNotEmpty)
                ranking('Страны', stats.countries),
              if (stats.people.isNotEmpty)
                ranking('Чаще всего в ролях', stats.people),
              if (gap != null)
                panel([
                  Text(
                    'Ваши оценки и рейтинги',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    gap.abs() < .25
                        ? 'Вы оцениваете почти как источники '
                              '(${stats.rated.length} с оценками)'
                        : 'Вы оцениваете в среднем на '
                              '${gap.abs().toStringAsFixed(1)} '
                              '${gap > 0 ? 'выше' : 'ниже'} источников '
                              '(${stats.rated.length} с оценками)',
                  ),
                  const SizedBox(height: 8),
                  for (final (item, mine, theirs) in disputed.take(5))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              mediaDisplayTitle(item),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            'вы ${mine.toStringAsFixed(1)} · '
                            'источники ${theirs.toStringAsFixed(1)}',
                            style: TextStyle(color: palette.muted),
                          ),
                        ],
                      ),
                    ),
                ]),
              if (done == 0)
                Padding(
                  padding: const EdgeInsets.only(top: 24),
                  child: Text(
                    'Просмотренных за этот период нет',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: palette.muted),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
