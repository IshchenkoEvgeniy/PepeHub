import 'package:flutter/material.dart';

import '../library/library_features.dart';
import '../library/metadata_values.dart';
import '../library/models.dart';
import '../ui/shelf_components.dart';
import 'media_library.dart';
import 'media_online.dart';

/// What the online search filled, read from a card for search, filters
/// and sorting. Lists come split: «США, Великобритания» is two countries.
class MediaFacts {
  final List<String> genres, countries, networks, cast;

  /// Names of the cast (without their roles) and of the creators.
  final List<String> people;
  final String ageRating;
  final int? year;
  final String? release;

  /// The mean of the sources' scores, out of ten.
  final double? score;

  /// A film's minutes, or a series' minutes per episode.
  final int? runtime;
  final bool online;
  const MediaFacts({
    this.genres = const [],
    this.countries = const [],
    this.networks = const [],
    this.cast = const [],
    this.people = const [],
    this.ageRating = '',
    this.year,
    this.release,
    this.score,
    this.runtime,
    this.online = false,
  });

  factory MediaFacts.of(LibraryItem item) {
    List<String> split(Object? value) => [
      for (final part in '${value ?? ''}'.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
    final ratings = mediaOnlineRatings(item.values).values;
    final minutes = item.mediaType == 'movie'
        ? num.tryParse('${item.value('total') ?? ''}')
        : num.tryParse('${item.values['episodeRuntime'] ?? ''}');
    final release = '${item.values['releaseDate'] ?? ''}'.trim();
    return MediaFacts(
      genres: metadataStrings(item.value('genre')),
      countries: split(item.values['country']),
      networks: split(item.values['network']),
      cast: metadataStrings(item.values['cast']),
      people: [
        for (final person in metadataStrings(item.values['cast']))
          mediaPersonName(person),
        ...metadataStrings(item.value('author')),
      ],
      ageRating: '${item.values['ageRating'] ?? ''}'.trim(),
      year: mediaYear(item),
      release: release.isEmpty ? null : release,
      score: ratings.isEmpty
          ? null
          : ratings.reduce((a, b) => a + b) / ratings.length,
      runtime: minutes != null && minutes > 0 ? minutes.round() : null,
      online: item.values['pepehub_online'] is Map,
    );
  }
}

/// Facts of each card, read once per card version: lists of thousands of
/// works filter and sort on every keystroke.
class MediaFactsCache {
  final _cache = <String, (int, MediaFacts, String, String)>{};

  MediaFacts facts(LibraryItem item) => _entry(item).$2;

  /// Everything the search box looks in, lower-cased.
  String haystack(LibraryItem item) => _entry(item).$3;

  /// The name rows are ordered by, lower-cased.
  String title(LibraryItem item) => _entry(item).$4;

  (int, MediaFacts, String, String) _entry(LibraryItem item) {
    final cached = _cache[item.id];
    if (cached != null && cached.$1 == item.modifiedAt) return cached;
    final facts = MediaFacts.of(item);
    final text = [
      item.title,
      mediaOriginalTitle(item),
      '${item.value('series') ?? ''}',
      ...metadataStrings(item.value('author')),
      ...facts.genres,
      ...facts.cast,
      ...facts.networks,
      ...facts.countries,
      facts.ageRating,
      '${facts.year ?? ''}',
      '${item.values['description'] ?? ''}',
    ].join('\n').toLowerCase();
    return _cache[item.id] = (
      item.modifiedAt,
      facts,
      text,
      mediaDisplayTitle(item).toLowerCase(),
    );
  }
}

/// The filters of the media library beyond type and outcome.
class MediaLibraryFilter {
  /// Outcomes: `finished`, `paused`, `abandoned`, `unread`.
  final Set<String> statuses;
  final Set<String> genres, countries, networks, ages;

  /// Actors and creators, as the cards spell them.
  final Set<String> people;
  final int? yearFrom, yearTo;

  /// Lowest score of the sources, and of the user's own rating.
  final double minScore, minRating;

  /// `with`: filled from the internet; `without`: not yet.
  final String online;
  const MediaLibraryFilter({
    this.statuses = const {},
    this.genres = const {},
    this.countries = const {},
    this.networks = const {},
    this.ages = const {},
    this.people = const {},
    this.yearFrom,
    this.yearTo,
    this.minScore = 0,
    this.minRating = 0,
    this.online = 'all',
  });

  static const none = MediaLibraryFilter();

  /// How many conditions are set: the badge of the filter button.
  int get count => [
    statuses.isNotEmpty,
    genres.isNotEmpty,
    countries.isNotEmpty,
    networks.isNotEmpty,
    ages.isNotEmpty,
    people.isNotEmpty,
    yearFrom != null || yearTo != null,
    minScore > 0,
    minRating > 0,
    online != 'all',
  ].where((set) => set).length;

  bool get isEmpty => count == 0;

  /// A genre, a country, a channel: any of the chosen ones matches.
  bool matches(LibraryItem item, MediaFacts facts) {
    bool any(Set<String> chosen, List<String> values) =>
        chosen.isEmpty || values.any((v) => chosen.contains(v.toLowerCase()));
    if (statuses.isNotEmpty && !statuses.contains(mediaStatus(item))) {
      return false;
    }
    if (!any(genres, facts.genres)) return false;
    if (!any(countries, facts.countries)) return false;
    if (!any(networks, facts.networks)) return false;
    if (people.isNotEmpty) {
      final wanted = {for (final p in people) p.toLowerCase()};
      if (!facts.people.any((p) => wanted.contains(p.toLowerCase()))) {
        return false;
      }
    }
    if (ages.isNotEmpty && !ages.contains(facts.ageRating.toLowerCase())) {
      return false;
    }
    if (yearFrom != null && (facts.year == null || facts.year! < yearFrom!)) {
      return false;
    }
    if (yearTo != null && (facts.year == null || facts.year! > yearTo!)) {
      return false;
    }
    if (minScore > 0 && (facts.score ?? 0) < minScore) return false;
    if (minRating > 0 && (libraryRating(item) ?? 0) < minRating) return false;
    if (online == 'with' && !facts.online) return false;
    if (online == 'without' && facts.online) return false;
    return true;
  }

  MediaLibraryFilter copyWith({
    Set<String>? statuses,
    Set<String>? genres,
    Set<String>? countries,
    Set<String>? networks,
    Set<String>? ages,
    Set<String>? people,
    (int?, int?)? years,
    double? minScore,
    double? minRating,
    String? online,
  }) => MediaLibraryFilter(
    statuses: statuses ?? this.statuses,
    genres: genres ?? this.genres,
    countries: countries ?? this.countries,
    networks: networks ?? this.networks,
    ages: ages ?? this.ages,
    people: people ?? this.people,
    yearFrom: years == null ? yearFrom : years.$1,
    yearTo: years == null ? yearTo : years.$2,
    minScore: minScore ?? this.minScore,
    minRating: minRating ?? this.minRating,
    online: online ?? this.online,
  );

  /// The set conditions as removable chips: label and the filter without it.
  List<(String, MediaLibraryFilter)> describe(MediaFilterOptions options) {
    String names(Set<String> chosen, Map<String, String> labels) =>
        chosen.map((key) => labels[key] ?? key).join(', ');
    return [
      if (statuses.isNotEmpty)
        (
          statuses.map(mediaStatusLabel).join(', '),
          copyWith(statuses: const {}),
        ),
      if (genres.isNotEmpty)
        (names(genres, options.genres), copyWith(genres: const {})),
      if (countries.isNotEmpty)
        (names(countries, options.countries), copyWith(countries: const {})),
      if (networks.isNotEmpty)
        (names(networks, options.networks), copyWith(networks: const {})),
      if (ages.isNotEmpty)
        (names(ages, options.ages), copyWith(ages: const {})),
      if (people.isNotEmpty) (people.join(', '), copyWith(people: const {})),
      if (yearFrom != null || yearTo != null)
        (
          yearFrom == yearTo
              ? '$yearFrom год'
              : '${yearFrom ?? '…'}–${yearTo ?? '…'}',
          copyWith(years: (null, null)),
        ),
      if (minScore > 0)
        ('Рейтинг от ${minScore.toStringAsFixed(1)}', copyWith(minScore: 0)),
      if (minRating > 0)
        ('Моя оценка от ${minRating.round()}', copyWith(minRating: 0)),
      if (online != 'all')
        (
          online == 'with'
              ? 'С данными из интернета'
              : 'Без данных из интернета',
          copyWith(online: 'all'),
        ),
    ];
  }
}

/// Values the cards of a tab have, most common first: what the filters
/// offer. Keys are lower-cased, labels as the cards spell them.
class MediaFilterOptions {
  final Map<String, String> genres, countries, networks, ages;
  final int? minYear, maxYear;
  final int online, total;
  const MediaFilterOptions({
    this.genres = const {},
    this.countries = const {},
    this.networks = const {},
    this.ages = const {},
    this.minYear,
    this.maxYear,
    this.online = 0,
    this.total = 0,
  });

  factory MediaFilterOptions.of(
    Iterable<LibraryItem> items,
    MediaFactsCache cache,
  ) {
    final counts = <String, Map<String, (String, int)>>{
      'genre': {},
      'country': {},
      'network': {},
      'age': {},
    };
    void add(String group, String value) {
      final key = value.toLowerCase();
      final seen = counts[group]![key];
      counts[group]![key] = (seen?.$1 ?? value, (seen?.$2 ?? 0) + 1);
    }

    int? low, high;
    var online = 0, total = 0;
    for (final item in items) {
      final facts = cache.facts(item);
      total++;
      if (facts.online) online++;
      for (final v in facts.genres) {
        add('genre', v);
      }
      for (final v in facts.countries) {
        add('country', v);
      }
      for (final v in facts.networks) {
        add('network', v);
      }
      if (facts.ageRating.isNotEmpty) add('age', facts.ageRating);
      final year = facts.year;
      if (year != null) {
        low = low == null || year < low ? year : low;
        high = high == null || year > high ? year : high;
      }
    }
    Map<String, String> ordered(String group) {
      final entries = counts[group]!.entries.toList()
        ..sort((a, b) {
          final byCount = b.value.$2.compareTo(a.value.$2);
          return byCount != 0
              ? byCount
              : a.value.$1.toLowerCase().compareTo(b.value.$1.toLowerCase());
        });
      return {for (final e in entries) e.key: e.value.$1};
    }

    return MediaFilterOptions(
      genres: ordered('genre'),
      countries: ordered('country'),
      networks: ordered('network'),
      ages: ordered('age'),
      minYear: low,
      maxYear: high,
      online: online,
      total: total,
    );
  }
}

/// The filter sheet; returns the new filter, or null when dismissed.
/// [statuses]: the library's outcomes are offered; «Хочу посмотреть» has
/// none.
Future<MediaLibraryFilter?> showMediaLibraryFilters(
  BuildContext context, {
  required MediaLibraryFilter filter,
  required MediaFilterOptions options,
  bool statuses = true,
}) => showModalBottomSheet<MediaLibraryFilter>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) =>
      _FilterSheet(filter: filter, options: options, statuses: statuses),
);

class _FilterSheet extends StatefulWidget {
  final MediaLibraryFilter filter;
  final MediaFilterOptions options;
  final bool statuses;
  const _FilterSheet({
    required this.filter,
    required this.options,
    required this.statuses,
  });
  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late MediaLibraryFilter filter = widget.filter;

  /// Long lists show their first values until «Ещё» is pressed.
  final expanded = <String>{};

  Widget _chips(
    String group,
    String title,
    Map<String, String> values,
    Set<String> chosen,
    MediaLibraryFilter Function(Set<String>) update,
  ) {
    if (values.isEmpty) return const SizedBox.shrink();
    const limit = 12;
    final keys = values.keys.toList();
    final shown = expanded.contains(group) || keys.length <= limit
        ? keys
        : [
            ...keys.take(limit),
            ...chosen.where((k) => keys.indexOf(k) >= limit),
          ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final key in shown)
                FilterChip(
                  key: ValueKey('media-filter:$group:$key'),
                  label: Text(values[key]!),
                  selected: chosen.contains(key),
                  onSelected: (on) => setState(() {
                    final next = {...chosen};
                    on ? next.add(key) : next.remove(key);
                    filter = update(next);
                  }),
                ),
              if (shown.length < keys.length)
                ActionChip(
                  label: Text('Ещё ${keys.length - shown.length}'),
                  onPressed: () => setState(() => expanded.add(group)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final options = widget.options;
    final low = options.minYear, high = options.maxYear;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .75,
      maxChildSize: .95,
      builder: (context, scroll) => Column(
        children: [
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                Text('Фильтры', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 12),
                if (widget.statuses)
                  _chips(
                    'status',
                    'Результат',
                    {
                      ...mediaArchiveStatuses,
                      mediaUnwatchedStatus: mediaStatusLabel(
                        mediaUnwatchedStatus,
                      ),
                    },
                    filter.statuses,
                    (v) => filter.copyWith(statuses: v),
                  ),
                if (options.total > 0) ...[
                  Text(
                    'Данные из интернета',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    key: const ValueKey('media-filter-online'),
                    segments: [
                      const ButtonSegment(value: 'all', label: Text('Все')),
                      ButtonSegment(
                        value: 'with',
                        label: Text('Есть · ${options.online}'),
                      ),
                      ButtonSegment(
                        value: 'without',
                        label: Text('Нет · ${options.total - options.online}'),
                      ),
                    ],
                    selected: {filter.online},
                    onSelectionChanged: (value) => setState(
                      () => filter = filter.copyWith(online: value.single),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                _chips(
                  'genre',
                  'Жанры',
                  options.genres,
                  filter.genres,
                  (v) => filter.copyWith(genres: v),
                ),
                _chips(
                  'country',
                  'Страны',
                  options.countries,
                  filter.countries,
                  (v) => filter.copyWith(countries: v),
                ),
                _chips(
                  'network',
                  'Канал, платформа, студия',
                  options.networks,
                  filter.networks,
                  (v) => filter.copyWith(networks: v),
                ),
                _chips(
                  'age',
                  'Возраст',
                  options.ages,
                  filter.ages,
                  (v) => filter.copyWith(ages: v),
                ),
                if (low != null && high != null && low < high) ...[
                  Text(
                    'Год выхода: ${filter.yearFrom ?? low}–${filter.yearTo ?? high}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  RangeSlider(
                    key: const ValueKey('media-filter-years'),
                    min: low.toDouble(),
                    max: high.toDouble(),
                    divisions: high - low,
                    values: RangeValues(
                      (filter.yearFrom ?? low).clamp(low, high).toDouble(),
                      (filter.yearTo ?? high).clamp(low, high).toDouble(),
                    ),
                    labels: RangeLabels(
                      '${filter.yearFrom ?? low}',
                      '${filter.yearTo ?? high}',
                    ),
                    onChanged: (range) => setState(() {
                      final from = range.start.round(), to = range.end.round();
                      filter = filter.copyWith(
                        years: (
                          from == low ? null : from,
                          to == high ? null : to,
                        ),
                      );
                    }),
                  ),
                ],
                Text(
                  filter.minScore == 0
                      ? 'Рейтинг источников: любой'
                      : 'Рейтинг источников: от ${filter.minScore.toStringAsFixed(1)}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Slider(
                  key: const ValueKey('media-filter-score'),
                  max: 9.5,
                  divisions: 19,
                  value: filter.minScore,
                  label: filter.minScore.toStringAsFixed(1),
                  onChanged: (value) =>
                      setState(() => filter = filter.copyWith(minScore: value)),
                ),
                Text(
                  filter.minRating == 0
                      ? 'Моя оценка: любая'
                      : 'Моя оценка: от ${filter.minRating.round()}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Slider(
                  key: const ValueKey('media-filter-rating'),
                  max: 10,
                  divisions: 10,
                  value: filter.minRating,
                  label: '${filter.minRating.round()}',
                  onChanged: (value) => setState(
                    () => filter = filter.copyWith(minRating: value),
                  ),
                ),
                if (options.genres.isEmpty && options.online == 0)
                  Text(
                    'Жанры, страны, каналы и рейтинги появятся у карточек, '
                    'заполненных кнопкой «Найти в интернете».',
                    style: TextStyle(color: palette.muted),
                  ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  TextButton(
                    key: const ValueKey('media-filter-reset'),
                    onPressed: filter.isEmpty
                        ? null
                        : () =>
                              setState(() => filter = MediaLibraryFilter.none),
                    child: const Text('Сбросить'),
                  ),
                  const Spacer(),
                  FilledButton(
                    key: const ValueKey('media-filter-apply'),
                    onPressed: () => Navigator.pop(context, filter),
                    child: const Text('Показать'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// «Брайан Крэнстон — Уолтер Уайт»: the person, without the role.
String mediaPersonName(String castLine) => castLine.split(' — ').first.trim();
