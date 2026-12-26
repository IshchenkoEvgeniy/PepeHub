import 'dart:async';

import 'package:flutter/material.dart';

import '../diagnostics/user_message.dart';
import '../library/library_dates.dart';
import '../library/library_features.dart';
import '../library/models.dart';
import '../ui/shelf_components.dart';
import 'media_episodes.dart';
import 'media_franchise.dart';
import 'media_library.dart';
import 'media_upcoming.dart';
import 'media_library_filters.dart';
import 'video_media_views.dart' show VideoSelectionBar;
import 'media_work_page.dart';

/// Orders of the media library, as the sort menu names them.
const mediaLibrarySorts = {
  'added': 'Недавно добавленные',
  'watched': 'Недавно досмотренные',
  'title': 'По названию',
  'rating': 'По моей оценке',
  'score': 'По рейтингу источников',
  'year': 'По дате выхода',
  'runtime': 'По длительности',
};

/// The «Библиотека» and «Хочу посмотреть» tabs of the media section: cards
/// of watched works, or the list of works to watch. Seasons of a series are
/// one row of their cycle.
class MediaLibraryView extends StatefulWidget {
  final MediaLibrary library;
  final bool planned;
  final MediaOpenFiles? openFiles;

  /// Opened from a work's page with its genre, actor or channel chosen.
  final MediaLibraryFilter? initialFilter;
  const MediaLibraryView({
    super.key,
    required this.library,
    this.planned = false,
    this.openFiles,
    this.initialFilter,
  });
  @override
  State<MediaLibraryView> createState() => MediaLibraryViewState();
}

/// A franchise of several rows, a cycle of several cards, or a card.
class _MediaRow {
  final LibrarySeriesGroup? cycle;
  final LibraryItem? item;

  /// A franchise's ID and its rows, in list order.
  final String? franchise;
  final List<_MediaRow> members;
  const _MediaRow.cycle(this.cycle)
    : item = null,
      franchise = null,
      members = const [];
  const _MediaRow.item(this.item)
    : cycle = null,
      franchise = null,
      members = const [];
  const _MediaRow.franchise(this.franchise, this.members)
    : cycle = null,
      item = null;

  LibraryItem get first =>
      item ?? cycle?.entries.first.item ?? members.first.first;

  /// The row's cards in this list.
  Iterable<LibraryItem> get cards => franchise != null
      ? members.expand((m) => m.cards)
      : cycle != null
      ? cycle!.entries.map((e) => e.item)
      : [item!];

  /// Pinned rows stand at the top: a series or a franchise with any card
  /// pinned.
  bool get pinned => cards.any(isMediaPinned);

  /// Selection key: a series, a franchise is chosen as a whole.
  String get key => franchise != null
      ? 'franchise:$franchise'
      : cycle != null
      ? 'cycle:${cycle!.key}'
      : 'item:${item!.id}';
}

class MediaLibraryViewState extends State<MediaLibraryView> {
  String query = '', type = 'all', sort = 'added';
  late MediaLibraryFilter filter =
      widget.initialFilter ?? MediaLibraryFilter.none;

  /// The chosen order turned round: oldest, lowest, shortest first.
  bool reversed = false;

  /// Posters in a grid instead of list rows.
  bool grid = false;
  final facts = MediaFactsCache();

  /// Rows chosen for an action on several cards; null outside selection.
  Set<String>? chosen;
  bool working = false;

  @override
  void initState() {
    super.initState();
    widget.library.reload();
    _restore();
    if (!widget.planned) {
      // Off unless the user turned the daily refresh on.
      unawaited(maybeRefreshMediaUpcoming(widget.library).catchError((_) {}));
    }
  }

  /// New episodes of a card, cached until it changes or the day does.
  final _fresh = <String, (int, int)>{};
  String _freshDay = '';
  int fresh(LibraryItem item) {
    final now = DateTime.now();
    final day = '${now.year}-${now.month}-${now.day}';
    if (day != _freshDay) {
      _fresh.clear();
      _freshDay = day;
    }
    final cached = _fresh[item.id];
    if (cached != null && cached.$1 == item.modifiedAt) return cached.$2;
    final count = item.values['episodes'] is List
        ? mediaFreshEpisodes(item).length
        : 0;
    _fresh[item.id] = (item.modifiedAt, count);
    return count;
  }

  Future<void> _restore() async {
    final saved = await widget.library.local.meta(_sortKey);
    final turned = await widget.library.local.meta('$_sortKey-reversed');
    final layout = await widget.library.local.meta(_layoutKey);
    if (!mounted) return;
    setState(() {
      if (mediaLibrarySorts.containsKey(saved)) sort = saved!;
      reversed = turned == '1';
      grid = layout == 'grid';
    });
  }

  String get _sortKey =>
      widget.planned ? 'media-planned-sort' : 'media-library-sort';
  String get _layoutKey =>
      widget.planned ? 'media-planned-layout' : 'media-library-layout';

  /// A new card of this tab, straight in the editor: a whole series with
  /// its seasons is one button away there.
  Future<void> add() => _single();

  Future<void> _single() => openMediaEditor(
    context,
    widget.library,
    mediaLibraryItem(type == 'all' ? 'movie' : type, {
      ...mediaDraftValues(
        type == 'all' ? 'movie' : type,
        status: widget.planned ? mediaPlannedStatus : 'finished',
      ),
      if (!widget.planned) 'endDate': _today(),
    }),
    isNew: true,
  );

  static String _today() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  /// Type, outcome, the filter sheet and the search box: every word of the
  /// query is found somewhere in the card — title, people, genres,
  /// channel, country or description.
  bool _matches(LibraryItem item) {
    if (type != 'all' && item.mediaType != type) return false;
    if (!filter.isEmpty && !filter.matches(item, facts.facts(item))) {
      return false;
    }
    if (query.isEmpty) return true;
    final haystack = facts.haystack(item);
    return query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .every(haystack.contains);
  }

  int _compare(LibraryItem a, LibraryItem b) {
    int date(DateTime? x, DateTime? y) => x == null || y == null
        ? (x == y
              ? 0
              : x == null
              ? 1
              : -1)
        : y.compareTo(x);
    final order = switch (sort) {
      'watched' => date(
        libraryDate(a.value('endDate')),
        libraryDate(b.value('endDate')),
      ),
      'title' => facts.title(a).compareTo(facts.title(b)),
      'rating' => (libraryRating(b) ?? -1).compareTo(libraryRating(a) ?? -1),
      'score' => (facts.facts(b).score ?? -1).compareTo(
        facts.facts(a).score ?? -1,
      ),
      'year' => _released(b).compareTo(_released(a)),
      'runtime' => (facts.facts(b).runtime ?? -1).compareTo(
        facts.facts(a).runtime ?? -1,
      ),
      _ => date(libraryAddedAt(a), libraryAddedAt(b)),
    };
    return order != 0
        ? (reversed ? -order : order)
        : facts.title(a).compareTo(facts.title(b));
  }

  /// «2021-09-15», or the year alone: a sortable release date.
  String _released(LibraryItem item) {
    final known = facts.facts(item);
    return known.release ?? (known.year == null ? '' : '${known.year}');
  }

  List<LibraryEntry>? _optionsSource;
  MediaFilterOptions _options = const MediaFilterOptions();

  /// What the cards offer to filter by, kept until they change.
  MediaFilterOptions _optionsOf(List<LibraryEntry> source) {
    if (!identical(source, _optionsSource)) {
      _options = MediaFilterOptions.of(source.map((e) => e.item), facts);
      _optionsSource = source;
    }
    return _options;
  }

  Future<void> _filters(List<LibraryEntry> source) async {
    final chosen = await showMediaLibraryFilters(
      context,
      filter: filter,
      options: _optionsOf(source),
      statuses: !widget.planned,
    );
    if (chosen != null && mounted) setState(() => filter = chosen);
  }

  List<LibraryEntry>? _rowsSource, _countsSource;
  Object? _rowsKey;
  List<_MediaRow> _madeRows = const [];
  Map<String, int> _counts = const {};
  int _all = 0;

  /// Rows of [source], kept until the cards or the choice above them change:
  /// ticking a row must not filter and sort thousands of cards again.
  List<_MediaRow> _rows(List<LibraryEntry> source) {
    final key = (type, filter, query, sort, reversed);
    if (!identical(source, _rowsSource) || key != _rowsKey) {
      _madeRows = _makeRows(source);
      _rowsSource = source;
      _rowsKey = key;
    }
    return _madeRows;
  }

  /// A series counts once, however many seasons it has: as many as rows the
  /// list shows.
  void _count(List<LibraryEntry> source) {
    if (identical(source, _countsSource)) return;
    _countsSource = source;
    final counts = <String, int>{};
    var all = 0;
    void add(LibraryItem item, int size) {
      counts[item.mediaType] = (counts[item.mediaType] ?? 0) + size;
      all += size;
    }

    if (widget.planned) {
      for (final e in source) {
        add(e.item, 1);
      }
    } else {
      for (final group in groupLibrarySeries(source)) {
        add(
          group.entries.first.item,
          group.isSeries ? 1 : group.entries.length,
        );
      }
    }
    _counts = counts;
    _all = all;
  }

  List<_MediaRow> _makeRows(List<LibraryEntry> source) {
    final sorted = [
      for (final entry in source)
        if (_matches(entry.item)) entry,
    ]..sort((a, b) => _compare(a.item, b.item));
    if (widget.planned) {
      return [for (final entry in sorted) _MediaRow.item(entry.item)];
    }
    final rows = [
      for (final group in groupLibrarySeries(sorted))
        if (group.isSeries)
          _MediaRow.cycle(group)
        else
          for (final entry in group.entries) _MediaRow.item(entry.item),
    ];
    // Rows of one franchise become one, where its first row stood.
    final members = <String, List<_MediaRow>>{};
    for (final row in rows) {
      final id = mediaFranchiseId(row.first);
      if (id != null) (members[id] ??= []).add(row);
    }
    final placed = <String>{};
    final grouped = [
      for (final row in rows)
        if (mediaFranchiseId(row.first) case final id?)
          if (members[id]!.length < 2)
            row
          else if (placed.add(id))
            _MediaRow.franchise(id, members[id]!)
          else
            ...[]
        else
          row,
    ];
    // Pinned rows first, each part in the chosen order.
    return [
      for (final row in grouped)
        if (row.pinned) row,
      for (final row in grouped)
        if (!row.pinned) row,
    ];
  }

  void _open(Widget page) =>
      Navigator.push<void>(context, MaterialPageRoute(builder: (_) => page));

  void _toggle(_MediaRow row) => setState(() {
    final set = chosen ??= {};
    if (!set.remove(row.key)) set.add(row.key);
  });

  /// Cards behind the chosen rows: the seasons of a chosen series that this
  /// list shows. Those kept in the other tab or filtered away are not acted
  /// on; [whole] takes every card of the row, as pinning does.
  List<LibraryItem> _chosenCards({bool whole = false}) {
    if (!whole) {
      return [
        for (final row in _madeRows)
          if (chosen?.contains(row.key) ?? false) ...row.cards,
      ];
    }
    final set = chosen ?? const {};
    final result = <String, LibraryItem>{};
    for (final key in set) {
      if (key.startsWith('franchise:')) {
        // Only the franchise's cards of this tab: not its planned ones.
        final tab = widget.planned
            ? isMediaPlanned
            : (LibraryItem item) =>
                  isMediaArchived(item) || isMediaUnwatchedPart(item);
        for (final e in widget.library.franchise(key.substring(10))) {
          if (tab(e.item)) result[e.item.id] = e.item;
        }
      } else if (key.startsWith('cycle:')) {
        for (final e in widget.library.cycle(key.substring(6))) {
          result[e.item.id] = e.item;
        }
      } else {
        final id = key.substring(5);
        if (widget.library.byId(id) case final entry?) {
          result[id] = entry.item;
        }
      }
    }
    return result.values.toList();
  }

  Future<void> _batch(
    String done,
    Future<void> Function(List<String> ids) action, {
    Future<void> Function(List<String> ids)? undo,
    bool whole = false,
  }) async {
    final ids = [for (final item in _chosenCards(whole: whole)) item.id];
    if (ids.isEmpty || working) return;
    setState(() => working = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action(ids);
      if (!mounted) return;
      setState(() => chosen = null);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            persist: false,
            content: Text(done),
            action: undo == null
                ? null
                : SnackBarAction(label: 'Вернуть', onPressed: () => undo(ids)),
          ),
        );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  static String _cards(int n) =>
      '$n ${_plural(n, 'карточка', 'карточки', 'карточек')}';

  Widget _selectionBar(List<_MediaRow> rows) {
    final set = chosen!;
    final cards = _chosenCards();
    final none = cards.isEmpty || working;
    final whole = _chosenCards(whole: true);
    final pinned = whole.isNotEmpty && whole.every(isMediaPinned);
    final allInCycles =
        cards.isNotEmpty &&
        cards.every(
          (item) => '${item.value('series') ?? ''}'.trim().isNotEmpty,
        );
    return VideoSelectionBar(
      key: const ValueKey('media-library-selection'),
      count: set.length,
      total: rows.length,
      onClose: () => setState(() => chosen = null),
      onSelectAll: () => setState(() {
        if (set.length == rows.length) {
          set.clear();
        } else {
          set.addAll(rows.map((row) => row.key));
        }
      }),
      actions: [
        if (widget.planned)
          IconButton(
            key: const ValueKey('media-batch-watched'),
            tooltip: 'Просмотрено — в библиотеку',
            onPressed: none
                ? null
                : () {
                    var before = const <String, Map<String, dynamic>>{};
                    _batch(
                      'В библиотеку: ${_cards(cards.length)}',
                      (ids) async => before = await widget.library.setStatus(
                        ids,
                        'finished',
                      ),
                      undo: (_) => widget.library.undoStatus(before),
                    );
                  },
            icon: const Icon(Icons.check_circle_outline),
          )
        else ...[
          PopupMenuButton<String>(
            key: const ValueKey('media-batch-status'),
            tooltip: 'Изменить результат',
            enabled: !none,
            icon: const Icon(Icons.flag_outlined),
            onSelected: (value) {
              var before = const <String, Map<String, dynamic>>{};
              _batch(
                '${mediaStatusLabel(value)}: ${_cards(cards.length)}',
                (ids) async =>
                    before = await widget.library.setStatus(ids, value),
                undo: (_) => widget.library.undoStatus(before),
              );
            },
            itemBuilder: (_) => [
              for (final entry in mediaArchiveStatuses.entries)
                PopupMenuItem(value: entry.key, child: Text(entry.value)),
              if (allInCycles)
                PopupMenuItem(
                  value: mediaUnwatchedStatus,
                  child: Text(mediaStatusLabel(mediaUnwatchedStatus)),
                ),
            ],
          ),
        ],
        IconButton(
          key: const ValueKey('media-batch-pin'),
          tooltip: pinned ? 'Открепить' : 'Закрепить вверху',
          onPressed: none
              ? null
              : () => _batch(
                  pinned
                      ? 'Откреплено: ${_cards(whole.length)}'
                      : 'Закреплено: ${_cards(whole.length)}',
                  (ids) => widget.library.setPinned(ids, !pinned),
                  whole: true,
                ),
          icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined),
        ),
        IconButton(
          key: const ValueKey('media-batch-delete'),
          tooltip: 'Удалить в корзину',
          onPressed: none
              ? null
              : () => _batch(
                  'В корзине: ${_cards(cards.length)}',
                  widget.library.delete,
                  undo: widget.library.restore,
                ),
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, _MediaRow row) {
    final item = row.item;
    final set = chosen;
    final selected = set?.contains(row.key);
    if (item != null) {
      final add = set == null
          ? mediaAddEpisodeAction(context, widget.library, item)
          : null;
      return MediaLibraryRow(
        library: widget.library,
        item: item,
        pinned: row.pinned,
        tile: grid,
        fresh: fresh(item),
        selected: selected,
        onAddEpisode: add?.run,
        addEpisodeLabel: add?.label,
        onRate: set == null && mediaCanRate(item)
            ? () => rateMediaCards(
                context,
                widget.library,
                [item.id],
                title: mediaDisplayTitle(item),
                current: libraryRating(item),
              )
            : null,
        onLongPress: set == null ? () => _toggle(row) : null,
        onTap: set != null
            ? () => _toggle(row)
            : () => _open(
                MediaWorkPage(
                  library: widget.library,
                  id: item.id,
                  openFiles: widget.openFiles,
                ),
              ),
      );
    }
    if (row.franchise case final franchise?) {
      final cycles = row.members.where((m) => m.cycle != null).length;
      final singles = row.members.length - cycles;
      final name = mediaFranchiseName(row.first);
      return MediaLibraryRow(
        key: ValueKey('media-franchise-row:$franchise'),
        library: widget.library,
        pinned: row.pinned,
        item: row.first,
        title: name.isEmpty ? mediaDisplayTitle(row.first) : name,
        subtitle: [
          'Франшиза',
          if (cycles > 0)
            '$cycles ${_plural(cycles, 'сериал', 'сериала', 'сериалов')}',
          if (singles > 0)
            '$singles ${_plural(singles, 'фильм', 'фильма', 'фильмов')}',
        ].join(' · '),
        showRating: false,
        tile: grid,
        badge: 'Франшиза · ${row.members.length}',
        selected: selected,
        onLongPress: set == null ? () => _toggle(row) : null,
        trailing: set == null ? const Icon(Icons.chevron_right) : null,
        onTap: set != null
            ? () => _toggle(row)
            : () => _open(
                MediaFranchisePage(
                  library: widget.library,
                  franchiseId: franchise,
                  openFiles: widget.openFiles,
                ),
              ),
      );
    }
    final cycle = row.cycle!;
    final first = cycle.entries.first.item;
    final parts = widget.library.cycle(cycle.key);
    final watched = parts
        .where((e) => mediaStatus(e.item) == 'finished')
        .length;
    final ratings = [for (final e in parts) ?libraryRating(e.item)];
    final average = ratings.isEmpty
        ? null
        : ratings.reduce((a, b) => a + b) / ratings.length;
    final seasons = first.mediaType == 'series' || first.mediaType == 'anime';
    final whole = mediaSeriesRating(parts);
    final current = set == null ? mediaCurrentPart(parts) : null;
    final add = current == null
        ? null
        : mediaAddEpisodeAction(
            context,
            widget.library,
            current.item,
            namePart: true,
          );
    return MediaLibraryRow(
      key: ValueKey('media-cycle:${cycle.key}'),
      library: widget.library,
      pinned: row.pinned,
      item: first,
      title: cycle.name,
      subtitle: [
        mediaLibraryTypes[first.mediaType] ?? '',
        '${parts.length} ${seasons ? _seasons(parts.length) : _parts(parts.length)}',
        'просмотрено $watched',
        if (current != null) _partProgress(current.item),
        if (average != null)
          whole == null
              ? 'оценка ${average.toStringAsFixed(1)}'
              : 'сезоны ${average.toStringAsFixed(1)}',
      ].join(' · '),
      showRating: false,
      ratingText: whole == null ? null : mediaScoreText(whole),
      onAddEpisode: add?.run,
      addEpisodeLabel: add?.label,
      onRate: set == null && parts.any((e) => mediaCanRate(e.item))
          ? () => rateMediaCards(
              context,
              widget.library,
              const [],
              title: cycle.name,
              current: whole,
              cycleKey: cycle.key,
            )
          : null,
      tile: grid,
      fresh: parts.fold<int>(0, (sum, e) => sum + fresh(e.item)),
      badge:
          '${parts.length} ${seasons ? _seasons(parts.length) : _parts(parts.length)}',
      selected: selected,
      onLongPress: set == null ? () => _toggle(row) : null,
      trailing: set == null ? const Icon(Icons.chevron_right) : null,
      onTap: set != null
          ? () => _toggle(row)
          : () => _open(
              MediaCyclePage(
                library: widget.library,
                cycleKey: cycle.key,
                openFiles: widget.openFiles,
              ),
            ),
    );
  }

  static String _plural(int n, String one, String few, String many) {
    final ten = n % 100, unit = n % 10;
    return ten >= 11 && ten <= 14
        ? many
        : unit == 1
        ? one
        : unit >= 2 && unit <= 4
        ? few
        : many;
  }

  /// «Сезон 2: 4/10 серий» — the season a cycle's «+1» ticks.
  static String _partProgress(LibraryItem item) {
    final watched = mediaWatchedEpisodeSet(item).length;
    final limit = mediaEpisodeLimit(item);
    return '${mediaPartTitle(item)}: $watched'
        '${limit == null ? '' : '/$limit'} ${mediaUnitLabel(item.mediaType)}';
  }

  static String _seasons(int n) => _plural(n, 'сезон', 'сезона', 'сезонов');
  static String _parts(int n) => _plural(n, 'часть', 'части', 'частей');

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.library,
    builder: (context, _) {
      final palette = ShelfPalette.of(context);
      final source = widget.planned
          ? widget.library.planned
          : widget.library.archive;
      _count(source);
      final counts = _counts, all = _all;
      final rows = _rows(source);
      final trash = widget.library.trash.length;
      final list = CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            sliver: SliverList.list(
              children: [
                TextField(
                  key: ValueKey(
                    widget.planned
                        ? 'media-planned-search'
                        : 'media-library-search',
                  ),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: widget.planned
                        ? 'Поиск в «Хочу посмотреть»'
                        : 'Название, актёр, жанр, канал, страна…',
                  ),
                  onChanged: (value) => setState(() => query = value.trim()),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: Text('Все · $all'),
                      selected: type == 'all',
                      onSelected: (_) => setState(() => type = 'all'),
                    ),
                    for (final entry in mediaLibraryTypeTitles.entries)
                      if ((counts[entry.key] ?? 0) > 0 || type == entry.key)
                        ChoiceChip(
                          key: ValueKey('media-filter-type:${entry.key}'),
                          label: Text(
                            '${entry.value} · ${counts[entry.key] ?? 0}',
                          ),
                          selected: type == entry.key,
                          onSelected: (_) => setState(() => type = entry.key),
                        ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        [
                          '${rows.length} в списке',
                          mediaLibrarySorts[sort]!.toLowerCase(),
                          if (reversed) 'обратный порядок',
                          ?widget.library.error,
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.muted, fontSize: 12),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('media-library-filters'),
                      tooltip: filter.isEmpty
                          ? 'Фильтры'
                          : 'Фильтры · ${filter.count}',
                      onPressed: source.isEmpty ? null : () => _filters(source),
                      icon: Badge(
                        isLabelVisible: !filter.isEmpty,
                        label: Text('${filter.count}'),
                        child: Icon(
                          Icons.filter_list,
                          color: filter.isEmpty ? null : palette.accent,
                        ),
                      ),
                    ),
                    if (!widget.planned)
                      Builder(
                        builder: (context) {
                          final count = source.fold<int>(
                            0,
                            (sum, e) => sum + fresh(e.item),
                          );
                          return IconButton(
                            key: const ValueKey('media-library-upcoming'),
                            tooltip: count > 0
                                ? 'Скоро выйдет: новых серий $count'
                                : 'Скоро выйдет',
                            onPressed: () => _open(
                              MediaUpcomingPage(
                                library: widget.library,
                                openFiles: widget.openFiles,
                              ),
                            ),
                            icon: Badge(
                              isLabelVisible: count > 0,
                              label: Text('$count'),
                              child: const Icon(Icons.event_outlined),
                            ),
                          );
                        },
                      ),
                    PopupMenuButton<String>(
                      key: const ValueKey('media-library-sort'),
                      tooltip: 'Сортировка и вид: ${mediaLibrarySorts[sort]}',
                      icon: const Icon(Icons.sort),
                      onSelected: (value) {
                        if (value == 'list' || value == 'grid') {
                          setState(() => grid = value == 'grid');
                          widget.library.local.setMeta(_layoutKey, value);
                          return;
                        }
                        if (value == 'reverse') {
                          setState(() => reversed = !reversed);
                          widget.library.local.setMeta(
                            '$_sortKey-reversed',
                            reversed ? '1' : '0',
                          );
                          return;
                        }
                        setState(() => sort = value);
                        widget.library.local.setMeta(_sortKey, value);
                      },
                      itemBuilder: (_) => [
                        for (final entry in mediaLibrarySorts.entries)
                          if (!widget.planned || entry.key != 'watched')
                            CheckedPopupMenuItem(
                              value: entry.key,
                              checked: sort == entry.key,
                              child: Text(entry.value),
                            ),
                        const PopupMenuDivider(),
                        CheckedPopupMenuItem(
                          key: const ValueKey('media-library-sort-reverse'),
                          value: 'reverse',
                          checked: reversed,
                          child: const Text('Обратный порядок'),
                        ),
                        const PopupMenuDivider(),
                        CheckedPopupMenuItem(
                          key: const ValueKey('media-library-layout:list'),
                          value: 'list',
                          checked: !grid,
                          child: const Text('Списком'),
                        ),
                        CheckedPopupMenuItem(
                          key: const ValueKey('media-library-layout:grid'),
                          value: 'grid',
                          checked: grid,
                          child: const Text('Плиткой с постерами'),
                        ),
                      ],
                    ),
                    IconButton(
                      key: const ValueKey('media-select'),
                      tooltip: 'Выбрать несколько',
                      isSelected: chosen != null,
                      onPressed: rows.isEmpty
                          ? null
                          : () => setState(
                              () => chosen = chosen == null ? {} : null,
                            ),
                      icon: const Icon(Icons.checklist_rounded),
                    ),
                    if (!widget.planned)
                      IconButton(
                        tooltip: trash == 0
                            ? 'Корзина медиатеки'
                            : 'Корзина медиатеки · $trash',
                        onPressed: () =>
                            _open(MediaTrashPage(library: widget.library)),
                        icon: Badge(
                          isLabelVisible: trash > 0,
                          label: Text('$trash'),
                          child: const Icon(Icons.delete_outline),
                        ),
                      ),
                  ],
                ),
                if (!filter.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final (label, without) in filter.describe(
                          _optionsOf(source),
                        ))
                          InputChip(
                            label: Text(label),
                            onPressed: () => _filters(source),
                            onDeleted: () => setState(() => filter = without),
                          ),
                        ActionChip(
                          key: const ValueKey('media-filter-clear'),
                          label: const Text('Сбросить всё'),
                          onPressed: () =>
                              setState(() => filter = MediaLibraryFilter.none),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 4),
                if (source.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 32),
                    child: Column(
                      children: [
                        Icon(
                          widget.planned
                              ? Icons.bookmark_add_outlined
                              : Icons.video_library_outlined,
                          size: 48,
                          color: palette.accent,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          widget.planned ? 'Список пуст' : 'Здесь будут просмотренные фильмы, сериалы, аниме и курсы',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          widget.planned
                              ? 'Добавьте то, что хотите посмотреть, кнопкой «Добавить» или из вкладки «Файлы»: меню ⋮ у видео → «Хочу посмотреть».'
                              : 'Добавьте вручную кнопкой «Добавить» или из вкладки «Файлы»: меню ⋮ у видео или папки → «В библиотеку». Сезоны сериала объединяются в один цикл.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: palette.muted),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: add,
                          icon: const Icon(Icons.add),
                          label: const Text('Добавить'),
                        ),
                      ],
                    ),
                  )
                else if (rows.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('По выбранным условиям ничего не найдено.'),
                  ),
              ],
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
            sliver: grid
                ? SliverLayoutBuilder(
                    builder: (context, constraints) {
                      // A tile's height follows its width: a 2:3 poster
                      // and two lines of title, one of detail.
                      final width = constraints.crossAxisExtent;
                      final columns = ((width + 8) / 158).ceil().clamp(2, 12);
                      final tile = (width - 8 * (columns - 1)) / columns;
                      final scale = MediaQuery.textScalerOf(context);
                      final text =
                          scale.scale(13) * 1.45 * 2 + scale.scale(11) * 1.45;
                      return SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisExtent: (tile - 8) * 1.5 + 8 + 6 + text + 4,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                        itemCount: rows.length,
                        itemBuilder: (context, i) => _row(context, rows[i]),
                      );
                    },
                  )
                : SliverList.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, i) => _row(context, rows[i]),
                  ),
          ),
        ],
      );
      if (chosen == null) return list;
      // Rows filtered away are not acted on.
      chosen!.retainAll(rows.map((row) => row.key));
      return Column(
        children: [
          _selectionBar(rows),
          Expanded(child: list),
        ],
      );
    },
  );
}

/// The library narrowed to one genre, actor, channel or country: what a
/// work's page links to.
class MediaFilteredLibraryPage extends StatelessWidget {
  final MediaLibrary library;
  final MediaLibraryFilter filter;
  final String title;
  final MediaOpenFiles? openFiles;
  const MediaFilteredLibraryPage({
    super.key,
    required this.library,
    required this.filter,
    required this.title,
    this.openFiles,
  });
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: MediaLibraryView(
      library: library,
      initialFilter: filter,
      openFiles: openFiles,
    ),
  );
}
