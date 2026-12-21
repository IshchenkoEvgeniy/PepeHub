part of 'recommendations_page.dart';

/// The «Авторы» and «Обложки» views of the recommendations.
const recommendationViews = {
  'authors': 'Авторы',
  'covers': 'Обложки',
  'list': 'Список',
};

/// An author with their series and books on the shelf.
class _AuthorGroup {
  String name;

  /// The author entry itself, when the author was added as such.
  RecommendedBook? entry;
  final Map<String, _SeriesGroup> series = {};
  final List<RecommendedBook> standalone = [];
  _AuthorGroup(this.name, [this.entry]);

  String get sortKey =>
      '${entry?.catalog.data['importedAs'] ?? name}'.toLowerCase();
  int get bookCount =>
      standalone.length + series.values.fold(0, (n, s) => n + s.books.length);
  bool get pending =>
      bookCount == 0 &&
      (entry != null || series.values.any((s) => s.entry != null));
  String get id => entry?.id ?? 'author:$name';
}

class _SeriesGroup {
  final String name;
  RecommendedBook? entry;
  final List<RecommendedBook> books = [];
  _SeriesGroup(this.name);
}

/// Groups the shelf by author, then by series in reading order. Author
/// spellings are joined when one contains the other («Асприн» and «Роберт
/// Линн Асприн»).
List<_AuthorGroup> _groupRecommendations(List<RecommendedBook> items) {
  final groups = <_AuthorGroup>[];
  _AuthorGroup groupFor(String author) {
    if (author.trim().isEmpty) {
      return groups.firstWhere(
        (g) => g.name == '',
        orElse: () {
          final g = _AuthorGroup('');
          groups.add(g);
          return g;
        },
      );
    }
    for (final g in groups) {
      if (g.name.isNotEmpty && sameAuthor(g.name, author)) {
        // The fuller spelling names the group.
        if (g.entry == null &&
            authorWords(author).length > authorWords(g.name).length) {
          g.name = author;
        }
        return g;
      }
    }
    final g = _AuthorGroup(author);
    groups.add(g);
    return g;
  }

  for (final item in items.where((b) => b.kind == 'author')) {
    final existing = groups
        .where((g) => g.entry == null && sameAuthor(g.name, item.catalog.title))
        .firstOrNull;
    if (existing != null) {
      existing
        ..entry = item
        ..name = item.catalog.title;
    } else {
      groups.add(_AuthorGroup(item.catalog.title, item));
    }
  }
  for (final item in items.where((b) => b.kind != 'author')) {
    final group = groupFor(item.catalog.authors.firstOrNull ?? '');
    final seriesName = item.kind == 'series'
        ? item.catalog.title
        : '${item.catalog.data['series'] ?? ''}'.split(' · ').first.trim();
    if (seriesName.isEmpty) {
      group.standalone.add(item);
      continue;
    }
    final key = normalizedTitle(seriesName);
    final series = group.series[key] ??= _SeriesGroup(seriesName);
    if (item.kind == 'series') {
      series.entry = item;
    } else {
      series.books.add(item);
    }
  }
  for (final g in groups) {
    for (final s in g.series.values) {
      s.books.sort(_byReadingOrder);
    }
    g.standalone.sort(_byReadingOrder);
  }
  groups.sort((a, b) {
    if ((a.name == '') != (b.name == '')) return a.name == '' ? 1 : -1;
    return a.sortKey.compareTo(b.sortKey);
  });
  return groups;
}

int _byReadingOrder(RecommendedBook a, RecommendedBook b) {
  final ia = a.catalog.data['seriesIndex'], ib = b.catalog.data['seriesIndex'];
  if (ia is num && ib is num && ia != ib) return ia.compareTo(ib);
  if ((ia is num) != (ib is num)) return ia is num ? -1 : 1;
  final ya = '${a.catalog.data['publicationDate'] ?? '9999'}',
      yb = '${b.catalog.data['publicationDate'] ?? '9999'}';
  if (ya != yb) return ya.compareTo(yb);
  return a.catalog.title.toLowerCase().compareTo(b.catalog.title.toLowerCase());
}

typedef _TreeRow = ({
  _AuthorGroup group,
  _SeriesGroup? series,
  RecommendedBook? book,
});

extension _RecommendationViews on _RecommendationsPageState {
  String? _inLibrary(RecommendedBook book) => book.isBook
      ? widget.library?.call(book.catalog.title, book.catalog.authors)
      : null;

  Future<void> _expand(RecommendedBook entry) async {
    final added = await Navigator.push<int>(
      context,
      MaterialPageRoute(
        builder: (_) => RecommendationExpandPage(
          store: widget.store,
          catalog: widget.catalog,
          entry: entry,
          library: widget.library,
        ),
      ),
    );
    if (!mounted) return;
    await _load();
    if (added != null && added > 0) {
      _update(() => expandedAuthors.add(entry.id));
      _message('Добавлено книг: $added');
    }
  }

  /// Books for an author seen only through their books: a temporary author
  /// entry that is not saved.
  RecommendedBook _authorEntry(_AuthorGroup group) =>
      group.entry ??
      RecommendedBook(
        id: 'author:${group.name}',
        kind: 'author',
        catalog: CatalogBook(
          source: 'manual',
          sourceId: '',
          sourceUrl: '',
          data: {'title': group.name},
        ),
        notes: '',
        categories: const {},
        createdAt: '',
      );

  Future<void> _import() async {
    final added = await Navigator.push<int>(
      context,
      MaterialPageRoute(
        builder: (_) => RecommendationImportPage(
          store: widget.store,
          initialCategory: hasCategory ? category : null,
        ),
      ),
    );
    if (!mounted) return;
    await _load();
    if (added != null) {
      _message(
        added == 0
            ? 'Ничего не добавлено: всё уже есть в подборках'
            : 'Добавлено: $added. Авторам и сериям можно подобрать книги.',
      );
    }
  }

  Future<void> _setView(String value) async {
    _update(() => view = value);
    await widget.store.repository.setMeta(
      _RecommendationsPageState.viewKey,
      value,
    );
  }

  /// Labels only on a phone; scaled down rather than cut with large text.
  Widget _viewSwitch({bool icons = true}) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    child: SegmentedButton<String>(
      key: const ValueKey('recommendation-view'),
      showSelectedIcon: false,
      segments: [
        for (final e in recommendationViews.entries)
          ButtonSegment(
            value: e.key,
            label: Text(e.value),
            icon: icons
                ? Icon(switch (e.key) {
                    'authors' => Icons.account_tree_outlined,
                    'covers' => Icons.grid_view,
                    _ => Icons.view_list,
                  })
                : null,
          ),
      ],
      selected: {view},
      onSelectionChanged: (value) => _setView(value.first),
    ),
  );

  List<_TreeRow> _treeRows(List<_AuthorGroup> groups) {
    final open = query.isNotEmpty;
    return [
      for (final g in groups) ...[
        (group: g, series: null, book: null),
        if (open || expandedAuthors.contains(g.id)) ...[
          for (final s in g.series.values) ...[
            (group: g, series: s, book: null),
            for (final b in s.books) (group: g, series: s, book: b),
          ],
          for (final b in g.standalone) (group: g, series: null, book: b),
        ],
      ],
    ];
  }

  Widget _authorsView(
    ShelfPalette palette,
    List<RecommendedBook> visible,
    bool detail, {
    required Widget header,
    required EdgeInsets padding,
  }) {
    final rows = _treeRows(_groupRecommendations(visible));
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: padding.copyWith(bottom: 0),
          sliver: SliverToBoxAdapter(child: header),
        ),
        SliverPadding(
          padding: padding.copyWith(top: 0),
          sliver: SliverList.builder(
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              if (row.book != null) {
                return _treeBook(
                  palette,
                  row.book!,
                  detail,
                  row.series != null,
                );
              }
              if (row.series != null) return _treeSeries(palette, row.series!);
              return _treeAuthor(palette, row.group);
            },
          ),
        ),
      ],
    );
  }

  Widget _treeAuthor(ShelfPalette palette, _AuthorGroup group) {
    final open = query.isNotEmpty || expandedAuthors.contains(group.id);
    final books = [
      for (final s in group.series.values) ...s.books,
      ...group.standalone,
    ];
    final read = books.where((b) => _inLibrary(b) != null).length;
    final entry = group.entry;
    return Padding(
      key: ValueKey('recommendation-author-${group.id}'),
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: palette.panel,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _update(
            () => open
                ? expandedAuthors.remove(group.id)
                : expandedAuthors.add(group.id),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
            child: Row(
              children: [
                Icon(
                  open ? Icons.expand_more : Icons.chevron_right,
                  color: palette.muted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        group.name.isEmpty ? 'Автор не указан' : group.name,
                        style: AppFonts.book(palette.text, size: 17),
                      ),
                      Text(
                        [
                          if (group.pending)
                            'книги ещё не выбраны'
                          else
                            '${books.length} ${_books(books.length)}',
                          if (group.series.isNotEmpty)
                            'серий: ${group.series.length}',
                          if (read > 0) 'в библиотеке: $read',
                          if (entry != null && entry.notes.isNotEmpty)
                            entry.notes,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: group.pending ? palette.accent : palette.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                if (group.name.isNotEmpty)
                  TextButton(
                    key: ValueKey('recommendation-expand-${group.id}'),
                    onPressed: () => _expand(_authorEntry(group)),
                    child: Text(
                      group.pending ? 'Подобрать книги' : 'Ещё книги',
                    ),
                  ),
                if (entry != null)
                  _entryMenu(entry)
                else
                  const SizedBox(width: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _treeSeries(ShelfPalette palette, _SeriesGroup series) {
    final read = series.books.where((b) => _inLibrary(b) != null).length;
    final entry = series.entry;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 10, 0, 2),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: series.name,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: palette.text,
                    ),
                  ),
                  TextSpan(
                    text: series.books.isEmpty
                        ? ' · книги ещё не выбраны'
                        : ' · ${series.books.length}'
                              '${read > 0 ? ' · прочитано $read' : ''}',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: series.books.isEmpty
                          ? palette.accent
                          : palette.muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (entry != null && series.books.isEmpty)
            TextButton(
              onPressed: () => _expand(entry),
              child: const Text('Подобрать книги'),
            ),
          if (entry != null) _entryMenu(entry),
        ],
      ),
    );
  }

  Widget _treeBook(
    ShelfPalette palette,
    RecommendedBook book,
    bool detail,
    bool inSeries,
  ) {
    final library = _inLibrary(book);
    final index = book.catalog.data['seriesIndex'];
    final year = book.catalog.data['publicationDate'];
    final active = detail && selectedId == book.id;
    return Padding(
      key: ValueKey('recommendation-tree-${book.id}'),
      padding: EdgeInsets.only(left: inSeries ? 28 : 20, top: 4),
      child: Material(
        color: active ? palette.selected : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(book, detail),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 0, 4),
            child: Row(
              children: [
                CatalogCover(book.catalog, width: 30),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        [
                          if (index is num) '$index.',
                          book.catalog.title,
                        ].join(' '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14.5, color: palette.text),
                      ),
                      if (year != null || library != null)
                        Text(
                          [
                            if (year != null) '$year',
                            if (library != null) 'в библиотеке: $library',
                          ].join(' · '),
                          style: TextStyle(
                            fontSize: 12,
                            color: library != null
                                ? palette.accent
                                : palette.muted,
                          ),
                        ),
                    ],
                  ),
                ),
                _bookMenuButton(book, 0, 1),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Actions for an author or a series entry.
  Widget _entryMenu(RecommendedBook entry) => PopupMenuButton<String>(
    key: ValueKey('recommendation-menu-${entry.id}'),
    tooltip: 'Действия',
    onSelected: (value) async {
      if (value == 'expand') {
        await _expand(entry);
      } else if (value == 'rename') {
        await _renameEntry(entry);
      } else if (value == 'categories') {
        await _chooseCategories(entry);
      } else if (value == 'delete' &&
          await _confirm(
            entry.kind == 'author' ? 'Убрать автора?' : 'Убрать серию?',
            'Запись «${entry.catalog.title}» будет удалена из подборок. '
            'Уже выбранные книги останутся.',
          )) {
        await _action(() => widget.store.deleteBook(entry.id));
      }
    },
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'expand', child: Text('Подобрать книги')),
      const PopupMenuItem(value: 'rename', child: Text('Исправить')),
      const PopupMenuItem(value: 'categories', child: Text('В подборки')),
      PopupMenuItem(
        value: 'delete',
        child: Text(entry.kind == 'author' ? 'Убрать автора' : 'Убрать серию'),
      ),
    ],
  );

  Future<void> _renameEntry(RecommendedBook entry) async {
    final title = TextEditingController(text: entry.catalog.title);
    final author = TextEditingController(
      text: entry.catalog.authors.firstOrNull ?? '',
    );
    final notes = TextEditingController(text: entry.notes);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(entry.kind == 'author' ? 'Автор' : 'Серия'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: title,
              autofocus: true,
              decoration: InputDecoration(
                labelText: entry.kind == 'author' ? 'Имя' : 'Серия',
              ),
            ),
            if (entry.kind == 'series')
              TextField(
                controller: author,
                decoration: const InputDecoration(labelText: 'Автор'),
              ),
            TextField(
              controller: notes,
              decoration: const InputDecoration(labelText: 'Заметка'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    if (ok == true && title.text.trim().isNotEmpty) {
      await _action(
        () => widget.store.saveBook(
          entry.copyWith(
            notes: notes.text.trim(),
            catalog: entry.catalog.withData({
              ...entry.catalog.data,
              'title': title.text.trim(),
              if (entry.kind == 'series') 'series': title.text.trim(),
              if (entry.kind == 'series')
                'authors': [
                  if (author.text.trim().isNotEmpty) author.text.trim(),
                ],
            }),
          ),
        ),
      );
    }
    title.dispose();
    author.dispose();
    notes.dispose();
  }

  Widget _coversView(
    ShelfPalette palette,
    List<RecommendedBook> visible,
    bool wide,
    bool detail, {
    required Widget header,
    required EdgeInsets padding,
  }) {
    final books = visible.where((b) => b.isBook).toList();
    final waiting = visible.length - books.length;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: padding.copyWith(bottom: 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                if (waiting > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      'Ещё авторов и серий без выбранных книг: $waiting. '
                      'Они видны в режиме «Авторы».',
                      style: TextStyle(fontSize: 12.5, color: palette.muted),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: padding.copyWith(top: 0),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: wide ? 170 : 128,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: .48,
            ),
            itemCount: books.length,
            itemBuilder: (context, index) =>
                _coverTile(palette, books[index], detail),
          ),
        ),
      ],
    );
  }

  Widget _coverTile(ShelfPalette palette, RecommendedBook book, bool detail) {
    final library = _inLibrary(book);
    final active = detail && selectedId == book.id;
    return Material(
      key: ValueKey('recommendation-cover-${book.id}'),
      color: active ? palette.selected : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(book, detail),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: LayoutBuilder(
            builder: (context, c) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Stack(
                  children: [
                    CatalogCover(book.catalog, width: c.maxWidth),
                    if (library != null)
                      Positioned(
                        left: 6,
                        top: 6,
                        child: Tooltip(
                          message: 'В библиотеке: $library',
                          child: CircleAvatar(
                            radius: 12,
                            backgroundColor: palette.accent,
                            child: Icon(
                              Icons.check,
                              size: 16,
                              color: palette.onAccent,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  book.catalog.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.25,
                    color: palette.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  book.catalog.authors.join(', '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _books(int n) {
  final last = n % 10, lastTwo = n % 100;
  if (last == 1 && lastTwo != 11) return 'книга';
  if (last >= 2 && last <= 4 && (lastTwo < 12 || lastTwo > 14)) return 'книги';
  return 'книг';
}
