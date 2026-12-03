import 'package:flutter/material.dart';

import '../diagnostics/user_message.dart';
import '../library/library_dates.dart';
import '../library/library_features.dart';
import '../library/metadata_values.dart';
import '../library/models.dart';
import '../ui/shelf_components.dart';
import 'media_library.dart';
import 'media_series_editor_page.dart';
import 'video_media_views.dart' show VideoSelectionBar;
import 'media_work_page.dart';

/// Orders of the media library, as the sort menu names them.
const mediaLibrarySorts = {
  'added': 'Недавно добавленные',
  'watched': 'Недавно досмотренные',
  'title': 'По названию',
  'rating': 'По оценке',
  'year': 'По году выхода',
};

/// The «Библиотека» and «Хочу посмотреть» tabs of the media section: cards
/// of watched works, or the list of works to watch. Seasons of a series are
/// one row of their cycle.
class MediaLibraryView extends StatefulWidget {
  final MediaLibrary library;
  final bool planned;
  final MediaOpenFiles? openFiles;
  const MediaLibraryView({
    super.key,
    required this.library,
    this.planned = false,
    this.openFiles,
  });
  @override
  State<MediaLibraryView> createState() => MediaLibraryViewState();
}

/// A cycle of several cards or a single card.
class _MediaRow {
  final LibrarySeriesGroup? cycle;
  final LibraryItem? item;
  const _MediaRow.cycle(this.cycle) : item = null;
  const _MediaRow.item(this.item) : cycle = null;

  /// Selection key: a series is chosen as a whole.
  String get key => cycle != null ? 'cycle:${cycle!.key}' : 'item:${item!.id}';
}

class MediaLibraryViewState extends State<MediaLibraryView> {
  String query = '', type = 'all', status = 'all', sort = 'added';

  /// Rows chosen for an action on several cards; null outside selection.
  Set<String>? chosen;
  bool working = false;

  @override
  void initState() {
    super.initState();
    widget.library.reload();
    _restore();
  }

  Future<void> _restore() async {
    final saved = await widget.library.local.meta(_sortKey);
    if (mounted && mediaLibrarySorts.containsKey(saved)) {
      setState(() => sort = saved!);
    }
  }

  String get _sortKey =>
      widget.planned ? 'media-planned-sort' : 'media-library-sort';

  /// A new card of this tab. The library asks first: one card (a film, a
  /// course) or a series described once with its seasons.
  Future<void> add() async {
    if (!widget.planned) {
      final choice = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                key: const ValueKey('media-add-single'),
                leading: const Icon(Icons.movie_outlined),
                title: const Text('Фильм, курс или отдельная карточка'),
                onTap: () => Navigator.pop(sheet, 'single'),
              ),
              ListTile(
                key: const ValueKey('media-add-series'),
                leading: const Icon(Icons.live_tv_outlined),
                title: const Text('Сериал или аниме по сезонам'),
                subtitle: const Text(
                  'Данные сериала заполняются один раз — сезоны из «Медиа» '
                  'подхватят их сами',
                ),
                onTap: () => Navigator.pop(sheet, 'series'),
              ),
            ],
          ),
        ),
      );
      if (choice == null || !mounted) return;
      if (choice == 'series') {
        await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => MediaSeriesEditorPage(
              library: widget.library,
              type: type == 'anime' ? 'anime' : 'series',
            ),
          ),
        );
        return;
      }
    }
    await _single();
  }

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

  bool _matches(LibraryItem item) {
    if (type != 'all' && item.mediaType != type) return false;
    if (!widget.planned && status != 'all' && mediaStatus(item) != status) {
      return false;
    }
    if (query.isEmpty) return true;
    final needle = query.toLowerCase();
    return [
      item.title,
      mediaOriginalTitle(item),
      '${item.value('series') ?? ''}',
      ...metadataStrings(item.value('author')),
      ...metadataStrings(item.value('genre')),
      '${mediaYear(item) ?? ''}',
    ].any((text) => text.toLowerCase().contains(needle));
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
      'title' => mediaDisplayTitle(
        a,
      ).toLowerCase().compareTo(mediaDisplayTitle(b).toLowerCase()),
      'rating' => (libraryRating(b) ?? -1).compareTo(libraryRating(a) ?? -1),
      'year' => (mediaYear(b) ?? 0).compareTo(mediaYear(a) ?? 0),
      _ => date(libraryAddedAt(a), libraryAddedAt(b)),
    };
    return order != 0
        ? order
        : mediaDisplayTitle(a)
              .toLowerCase()
              .compareTo(mediaDisplayTitle(b).toLowerCase());
  }

  List<_MediaRow> _rows(List<LibraryEntry> source) {
    final sorted = [
      for (final entry in source)
        if (_matches(entry.item)) entry,
    ]..sort((a, b) => _compare(a.item, b.item));
    if (widget.planned) {
      return [for (final entry in sorted) _MediaRow.item(entry.item)];
    }
    return [
      for (final group in groupLibrarySeries(sorted))
        if (group.isSeries)
          _MediaRow.cycle(group)
        else
          for (final entry in group.entries) _MediaRow.item(entry.item),
    ];
  }

  void _open(Widget page) =>
      Navigator.push<void>(context, MaterialPageRoute(builder: (_) => page));

  void _toggle(_MediaRow row) => setState(() {
    final set = chosen ??= {};
    if (!set.remove(row.key)) set.add(row.key);
  });

  /// Cards behind the chosen rows: every season of a chosen series.
  List<LibraryItem> _chosenCards() {
    final set = chosen ?? const {};
    final result = <String, LibraryItem>{};
    for (final key in set) {
      if (key.startsWith('cycle:')) {
        for (final e in widget.library.cycle(key.substring(6))) {
          result[e.item.id] = e.item;
        }
      } else {
        final id = key.substring(5);
        final entry = widget.library.entries
            .where((e) => e.item.id == id)
            .firstOrNull;
        if (entry != null) result[id] = entry.item;
      }
    }
    return result.values.toList();
  }

  Future<void> _batch(
    String done,
    Future<void> Function(List<String> ids) action, {
    Future<void> Function(List<String> ids)? undo,
  }) async {
    final ids = [for (final item in _chosenCards()) item.id];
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
    final favorite =
        cards.isNotEmpty &&
        cards.every((item) => item.values['pepehub_favorite'] == true);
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
                : () => _batch(
                    'В библиотеку: ${_cards(cards.length)}',
                    (ids) => widget.library.setStatus(ids, 'finished'),
                    undo: (ids) =>
                        widget.library.setStatus(ids, mediaPlannedStatus),
                  ),
            icon: const Icon(Icons.check_circle_outline),
          )
        else ...[
          PopupMenuButton<String>(
            key: const ValueKey('media-batch-status'),
            tooltip: 'Изменить результат',
            enabled: !none,
            icon: const Icon(Icons.flag_outlined),
            onSelected: (value) => _batch(
              '${mediaStatusLabel(value)}: ${_cards(cards.length)}',
              (ids) => widget.library.setStatus(ids, value),
            ),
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
          IconButton(
            key: const ValueKey('media-batch-favorite'),
            tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
            onPressed: none
                ? null
                : () => _batch(
                    favorite
                        ? 'Убрано из избранного: ${_cards(cards.length)}'
                        : 'В избранном: ${_cards(cards.length)}',
                    (ids) => widget.library.setFavorite(ids, !favorite),
                  ),
            icon: Icon(favorite ? Icons.star : Icons.star_outline),
          ),
        ],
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
      return MediaLibraryRow(
        library: widget.library,
        item: item,
        selected: selected,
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
    return MediaLibraryRow(
      key: ValueKey('media-cycle:${cycle.key}'),
      library: widget.library,
      item: first,
      title: cycle.name,
      subtitle: [
        mediaLibraryTypes[first.mediaType] ?? '',
        '${parts.length} ${seasons ? _seasons(parts.length) : _parts(parts.length)}',
        'просмотрено $watched',
        if (average != null) 'оценка ${average.toStringAsFixed(1)}',
      ].join(' · '),
      showRating: false,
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
      // A series counts once, however many seasons it has: as many as
      // rows the list shows.
      final counts = <String, int>{};
      var all = 0;
      for (final group
          in widget.planned
              ? [
                  for (final e in source)
                    LibrarySeriesGroup('', e.item.id, [e]),
                ]
              : groupLibrarySeries(source)) {
        final size = group.isSeries ? 1 : group.entries.length;
        final type = group.entries.first.item.mediaType;
        counts[type] = (counts[type] ?? 0) + size;
        all += size;
      }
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
                        : 'Поиск в библиотеке',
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
                          if (status != 'all')
                            mediaStatusLabel(status).toLowerCase(),
                          ?widget.library.error,
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.muted, fontSize: 12),
                      ),
                    ),
                    if (!widget.planned)
                      PopupMenuButton<String>(
                        key: const ValueKey('media-library-status'),
                        tooltip: 'Результат',
                        icon: Icon(
                          status == 'all'
                              ? Icons.filter_alt_outlined
                              : Icons.filter_alt,
                          color: status == 'all' ? null : palette.accent,
                        ),
                        onSelected: (value) => setState(() => status = value),
                        itemBuilder: (_) => [
                          CheckedPopupMenuItem(
                            value: 'all',
                            checked: status == 'all',
                            child: const Text('Все результаты'),
                          ),
                          for (final entry in mediaArchiveStatuses.entries)
                            CheckedPopupMenuItem(
                              value: entry.key,
                              checked: status == entry.key,
                              child: Text(entry.value),
                            ),
                        ],
                      ),
                    PopupMenuButton<String>(
                      key: const ValueKey('media-library-sort'),
                      tooltip: 'Сортировка: ${mediaLibrarySorts[sort]}',
                      icon: const Icon(Icons.sort),
                      onSelected: (value) {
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
            sliver: SliverList.builder(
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
