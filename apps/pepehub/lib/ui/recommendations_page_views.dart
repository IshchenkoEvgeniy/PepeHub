part of 'recommendations_page.dart';

/// Wide enough for the record's panel beside the grid.
const _panelBreakpoint = 1040.0;

/// The library-like grid of [_RecommendationsPageState].
extension _RecommendationViews on _RecommendationsPageState {
  Widget _content(BuildContext context, double width) {
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('Повторить')),
            ],
          ),
        ),
      );
    }
    final index = this.index;
    if (index == null) return const Center(child: CircularProgressIndicator());
    _find(index);
    final wide = width >= _panelBreakpoint;
    final pad = width >= 700 ? 28.0 : 16.0;
    final selected = wide
        ? index.shelf.books.where((b) => b.id == selectedId).firstOrNull
        : null;
    final list = CustomScrollView(
      key: const PageStorageKey('recommendations-list'),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, 4, pad, 12),
          sliver: SliverToBoxAdapter(child: _controls(context, index)),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, 0, pad, 28),
          sliver: _collection(context, index, wide),
        ),
      ],
    );
    if (selected == null) return list;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: list),
        SizedBox(
          width: 340,
          child: SingleChildScrollView(
            padding: EdgeInsets.only(right: pad, bottom: 24),
            child: RecommendationDetails(
              key: ValueKey('recommendation-panel:${selected.id}'),
              store: widget.store,
              shelf: index.shelf,
              book: selected,
              compact: true,
              file: _file(selected),
              onOpenFile: widget.onOpenFile,
              onChanged: _load,
              onEdit: () => _edit(book: selected),
              onWorks: selected.isBook ? null : () => _expand(selected),
              onCompleted: widget.onCompleted == null || !selected.isBook
                  ? null
                  : () => _complete(selected),
              onClose: () => _update(() => selectedId = null),
            ),
          ),
        ),
      ],
    );
  }

  Widget _controls(BuildContext context, RecommendationIndex index) {
    final palette = ShelfPalette.of(context);
    final pill = OutlineInputBorder(
      borderRadius: BorderRadius.circular(26),
      borderSide: BorderSide(color: palette.line),
    );
    final unsorted = index.shelf.books
        .where((b) => !index.isRead(b) && index.shelf.genresOf(b).isEmpty)
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('recommendation-search'),
          controller: search,
          onChanged: (_) {
            _searchTimer?.cancel();
            _searchTimer = Timer(const Duration(milliseconds: 200), () {
              if (mounted) _update(() => query = search.text);
            });
          },
          decoration: InputDecoration(
            hintText: 'Название, жанр, тег…',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (query.isNotEmpty)
                  IconButton(
                    tooltip: 'Очистить поиск',
                    onPressed: () {
                      _searchTimer?.cancel();
                      _update(() {
                        search.clear();
                        query = '';
                      });
                    },
                    icon: const Icon(Icons.close, size: 17),
                  ),
                IconButton(
                  key: const ValueKey('recommendation-filter'),
                  tooltip: 'Фильтр',
                  onPressed: _openFilter,
                  icon: Badge(
                    isLabelVisible: filter.count > 0,
                    label: Text('${filter.count}'),
                    child: const Icon(Icons.tune_rounded, size: 20),
                  ),
                ),
              ],
            ),
            isDense: true,
            border: pill,
            enabledBorder: pill,
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final e in recommendationGroupingNames.entries)
              ChoiceChip(
                key: ValueKey('recommendation-grouping:${e.key.name}'),
                label: Text(e.value),
                showCheckmark: false,
                selected: grouping == e.key,
                onSelected: (_) => _changeView(() {
                  grouping = e.key;
                  expanded.clear();
                }),
              ),
          ],
        ),
        if (filter.count > 0)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final (label, without) in _activeFilters(index))
                  InputChip(
                    label: Text(label),
                    onDeleted: () => _update(() => filter = without),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: Text(
                flat && grouping != RecommendationGrouping.all
                    ? 'Найдено: ${_found.length}'
                    : recommendationCount(_found.length),
                style: TextStyle(fontSize: 13, color: palette.muted),
              ),
            ),
            PopupMenuButton<RecommendationOrder>(
              key: const ValueKey('recommendation-sort'),
              tooltip: 'Порядок',
              initialValue: order,
              onSelected: (v) => _changeView(() => order = v),
              itemBuilder: (_) => [
                for (final e in recommendationOrderNames.entries)
                  PopupMenuItem(value: e.key, child: Text(e.value)),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      recommendationOrderNames[order]!,
                      style: TextStyle(fontSize: 13, color: palette.text),
                    ),
                    Icon(Icons.expand_more, size: 18, color: palette.muted),
                  ],
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('recommendation-view'),
              tooltip: grid ? 'Показать списком' : 'Показать плиткой',
              onPressed: () => _changeView(() => grid = !grid),
              icon: Icon(
                grid ? Icons.view_list_outlined : Icons.grid_view_outlined,
              ),
            ),
          ],
        ),
        if (grouping == RecommendationGrouping.genre && !flat && unsorted > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('recommendation-organize'),
              onPressed: _organize,
              icon: const Icon(Icons.auto_awesome_outlined, size: 18),
              label: Text('Без жанра: $unsorted. Разложить через ИИ'),
            ),
          ),
      ],
    );
  }

  /// The filter as chips, each with the filter that remains without it.
  List<(String, RecommendationFilter)> _activeFilters(
    RecommendationIndex index,
  ) {
    Set<String> less(Set<String> all, String v) => {...all}..remove(v);
    final folders = {for (final c in index.shelf.categories) c.id: c.name};
    return [
      for (final g in filter.genres)
        (
          g.isEmpty ? 'Без жанра' : g,
          filter.copyWith(genres: less(filter.genres, g)),
        ),
      for (final f in filter.folders)
        (
          folders[f] ?? 'Без папки',
          filter.copyWith(folders: less(filter.folders, f)),
        ),
      for (final t in filter.tags)
        ('#$t', filter.copyWith(tags: less(filter.tags, t))),
      if (filter.kind case final kind?)
        (
          const {'book': 'Книги', 'author': 'Авторы', 'series': 'Серии'}[kind]!,
          filter.copyWith(kind: () => null),
        ),
      if (filter.withFile) ('Есть файл', filter.copyWith(withFile: false)),
      if (filter.showRead) ('С прочитанным', filter.copyWith(showRead: false)),
    ];
  }

  Widget _collection(
    BuildContext context,
    RecommendationIndex index,
    bool wide,
  ) {
    if (_found.isEmpty && _groups.isEmpty) {
      final empty = index.shelf.books.isEmpty;
      final hidden =
          !empty && !filter.narrows && !filter.showRead && query.trim().isEmpty;
      return SliverToBoxAdapter(
        child: ShelfPanel(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Column(
            children: [
              Text(
                empty
                    ? 'Пока ничего не записано'
                    : hidden
                    ? 'Всё записанное прочитано'
                    : 'Ничего не найдено',
              ),
              const SizedBox(height: 12),
              if (empty || hidden)
                FilledButton.icon(
                  onPressed: _add,
                  icon: const Icon(Icons.add),
                  label: const Text('Записать'),
                )
              else
                TextButton(
                  onPressed: () => _update(() {
                    _searchTimer?.cancel();
                    search.clear();
                    query = '';
                    filter = const RecommendationFilter();
                  }),
                  child: const Text('Сбросить поиск и фильтр'),
                ),
            ],
          ),
        ),
      );
    }
    if (flat) {
      return SliverLayoutBuilder(
        builder: (context, constraints) => _lazy(
          _panels(index, null, _found, constraints.crossAxisExtent, wide),
        ),
      );
    }
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        const gap = 16.0;
        final available = constraints.crossAxisExtent;
        final columns = grid ? (available / 200).floor().clamp(2, 8) : 1;
        final width = (available - gap * (columns - 1)) / columns;
        final height = grid ? width * 1.5 + _textExtent(context) : null;
        final rows = <WidgetBuilder>[];
        for (var from = 0; from < _groups.length; from += columns) {
          final line = _groups.skip(from).take(columns).toList();
          rows.add(
            (context) => Padding(
              padding: EdgeInsets.only(bottom: grid ? gap : 6),
              child: height == null
                  ? _groupCard(context, line.single, null)
                  : Row(
                      children: [
                        for (final (i, g) in line.indexed) ...[
                          if (i > 0) const SizedBox(width: gap),
                          SizedBox(
                            width: width,
                            height: height,
                            child: _groupCard(context, g, width),
                          ),
                        ],
                      ],
                    ),
            ),
          );
          // An open stack shows its books under its whole row.
          for (final g in line) {
            if (!expanded.contains(g.key) || g.books.isEmpty) continue;
            if (columns > 1) rows.add((context) => _openTitle(context, g));
            rows.addAll(_panels(index, g, g.books, available, wide));
          }
        }
        return _lazy(rows);
      },
    );
  }

  Widget _lazy(List<WidgetBuilder> rows) => SliverList.builder(
    itemCount: rows.length,
    itemBuilder: (context, i) => rows[i](context),
  );

  Widget _openTitle(BuildContext context, RecommendationGroup group) {
    final palette = ShelfPalette.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            group.label,
            style: AppFonts.book(palette.text, size: 20),
          ),
        ),
        TextButton(
          onPressed: () => _update(() => expanded.remove(group.key)),
          child: const Text('Свернуть'),
        ),
      ],
    );
  }

  /// [books] by cycle in reading order. A lone book of a cycle stands with
  /// those outside of cycles and says its cycle itself.
  List<WidgetBuilder> _panels(
    RecommendationIndex index,
    RecommendationGroup? group,
    List<RecommendedBook> books,
    double extent,
    bool wide,
  ) {
    final sections = _sections[group?.key ?? '*'] ??= bookSections(
      books,
      card: (b) => b.catalog,
      kind: (b) => b.kind,
      least: 2,
      prefix: '${group?.key ?? '*'}/',
    );
    final byAuthor = group?.grouping == RecommendationGrouping.author;
    return cyclePanelRows<RecommendedBook>(
      sections: sections,
      extent: extent,
      grid: grid,
      collapsed: closed,
      onChanged: () => _update(() {}),
      caption: (s) => byAuthor ? '' : s.author,
      leading: (s) {
        final chosen = selection;
        if (chosen == null) return null;
        final ids = s.all.map((b) => b.id).toSet();
        final picked = ids.where(chosen.contains).length;
        return Checkbox(
          tristate: true,
          value: picked == 0
              ? false
              : picked == ids.length
              ? true
              : null,
          onChanged: (_) => _update(
            () => picked == ids.length
                ? chosen.removeAll(ids)
                : chosen.addAll(ids),
          ),
        );
      },
      trailing: (s) => PopupMenuButton<String>(
        key: ValueKey('cycle-menu:${s.title}'),
        tooltip: 'Действия с циклом',
        onSelected: (v) => v == 'select'
            ? _update(() => (selection ??= {}).addAll(s.all.map((b) => b.id)))
            : unawaited(
                _expand(
                  relatedEntry(
                    'series',
                    s.author,
                    s.title,
                    s.all.first.categories,
                  ),
                ),
              ),
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'select', child: Text('Выбрать все')),
          if (s.level == SectionLevel.cycle)
            const PopupMenuItem(value: 'works', child: Text('Все книги цикла')),
        ],
        icon: const Icon(Icons.more_horiz),
      ),
      tile: (section, book, width) => KeyedSubtree(
        // A record with two genres may stand on the screen twice.
        key: ValueKey('recommendation:${group?.key ?? '*'}:${book.id}'),
        child: _bookCard(context, index, section, book, width, wide, byAuthor),
      ),
    );
  }

  /// Height of a card below its cover: two title lines and two small lines
  /// at the current text scale.
  double _textExtent(BuildContext context) {
    final base = DefaultTextStyle.of(context).style;
    double height(TextStyle style, int lines) {
      final painter = TextPainter(
        text: TextSpan(
          text: List.filled(lines, 'Ég').join('\n'),
          style: base.merge(style),
        ),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final result = painter.height;
      painter.dispose();
      return result;
    }

    return 20 +
        3 +
        3 +
        4 +
        height(AppFonts.book(ShelfPalette.of(context).text, size: 15), 2) +
        height(const TextStyle(fontSize: 12), 1) +
        height(const TextStyle(fontSize: 11), 1);
  }

  Widget _badge(BuildContext context, String label) {
    final palette = ShelfPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: palette.background.withValues(alpha: .85),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: .8,
          color: palette.text,
        ),
      ),
    );
  }

  Widget _groupCard(
    BuildContext context,
    RecommendationGroup group,
    double? width,
  ) {
    final palette = ShelfPalette.of(context);
    final open = expanded.contains(group.key);
    void toggle() => _update(() {
      if (!expanded.remove(group.key)) expanded.add(group.key);
    });
    // Real covers go on top of the stack.
    final covers = [
      ...group.books.where((b) => b.hasCover).take(3),
      ...group.books.where((b) => !b.hasCover).take(3),
    ].take(3).toList();
    Widget stack(double w, double h, double shift) {
      final behind = (covers.length.clamp(1, 3) - 1) * shift;
      if (covers.isEmpty) {
        return Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: palette.raised,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Icon(
            Icons.folder_open_outlined,
            size: w * .4,
            color: palette.muted,
          ),
        );
      }
      return SizedBox(
        width: w,
        height: h,
        child: Stack(
          children: [
            for (var i = covers.length - 1; i >= 0; i--)
              Positioned(
                left: i * shift,
                top: i * shift,
                child: RecommendationCover(
                  covers[i],
                  width: w - behind,
                  height: h - behind,
                ),
              ),
          ],
        ),
      );
    }

    final title = Text(
      group.label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppFonts.book(palette.text, size: width == null ? 17 : 15),
    );
    final count = Text(
      recommendationCount(group.books.length),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 12, color: palette.muted),
    );
    final samples = Text(
      group.books.take(3).map((b) => b.catalog.title).join(', '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11, color: palette.muted),
    );
    final arrow = Icon(open ? Icons.expand_less : Icons.expand_more);
    final menu = PopupMenuButton<String>(
      key: ValueKey('recommendation-group-menu:${group.label}'),
      tooltip: 'Действия',
      onSelected: (v) => _groupMenu(group, v),
      itemBuilder: (_) => [
        if (group.books.isNotEmpty)
          const PopupMenuItem(value: 'select', child: Text('Выбрать все')),
        if (group.grouping == RecommendationGrouping.author) ...[
          if (!group.isRest)
            const PopupMenuItem(
              value: 'works',
              child: Text('Все книги автора'),
            ),
        ] else if (!group.isRest) ...const [
          PopupMenuItem(value: 'rename', child: Text('Переименовать')),
          PopupMenuItem(value: 'remove', child: Text('Удалить')),
        ],
      ],
      icon: const Icon(Icons.more_horiz),
    );
    return Semantics(
      key: ValueKey('recommendation-group:${group.label}'),
      expanded: open,
      child: Material(
        color: palette.panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: open ? palette.accent : Colors.transparent,
            width: 2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: toggle,
          child: width == null
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                  child: Row(
                    children: [
                      stack(52, 70, 7),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [title, count, samples],
                        ),
                      ),
                      menu,
                      arrow,
                    ],
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: width * 1.5,
                      child: Stack(
                        children: [
                          Positioned(
                            left: 12,
                            top: 12,
                            child: stack(width - 24, width * 1.5 - 20, 12),
                          ),
                          Positioned(
                            left: 8,
                            top: 8,
                            child: _badge(context, switch (group.grouping) {
                              RecommendationGrouping.author => 'АВТОР',
                              RecommendationGrouping.folder => 'ПАПКА',
                              RecommendationGrouping.tag => 'ТЕГ',
                              _ => 'ЖАНР',
                            }),
                          ),
                          Positioned(
                            right: 4,
                            top: 4,
                            child: Material(
                              color: palette.panel.withValues(alpha: .92),
                              borderRadius: BorderRadius.circular(24),
                              child: menu,
                            ),
                          ),
                          Positioned(
                            right: 8,
                            bottom: 8,
                            child: CircleAvatar(
                              radius: 18,
                              backgroundColor: palette.panel,
                              foregroundColor: palette.text,
                              child: arrow,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            title,
                            const SizedBox(height: 3),
                            count,
                            const SizedBox(height: 3),
                            samples,
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _bookCard(
    BuildContext context,
    RecommendationIndex index,
    BookSection<RecommendedBook> section,
    RecommendedBook book,
    double? width,
    bool wide,
    bool byAuthor,
  ) {
    final palette = ShelfPalette.of(context);
    final ticked = selection?.contains(book.id) ?? false;
    final read = index.isRead(book), filed = index.hasFile(book);
    void tap() {
      if (selection != null) {
        _update(() {
          if (!selection!.remove(book.id)) selection!.add(book.id);
        });
      } else if (wide) {
        _update(() => selectedId = book.id);
      } else {
        unawaited(_open(book));
      }
    }

    void longPress() => _update(() => (selection ??= {}).add(book.id));
    final loose = section.level == SectionLevel.rest;
    final number = loose || !book.isBook ? null : cycleNumber(book.catalog);
    final trailing = selection != null
        ? width == null
              ? Checkbox(value: ticked, onChanged: (_) => tap())
              : cornerCheckbox(value: ticked, onChanged: (_) => tap())
        : _bookMenuButton(book, filed, small: width != null);
    final cycle = loose && book.isBook ? cycleLabel(book.catalog) : '';
    if (width != null) {
      final authors = book.kind == 'author'
          ? ''
          : book.catalog.authors.join(', ');
      return BookTile(
        width: width,
        title: book.catalog.title,
        badge: book.isBook
            ? number?.toString()
            : recommendationKinds[book.kind]!.toUpperCase(),
        line: [
          if (read) 'прочитано' else if (filed) 'есть файл',
          if (loose && !byAuthor && authors.isNotEmpty) authors,
          if (cycle.isNotEmpty) cycle,
          if (loose && byAuthor && cycle.isEmpty) ...index.shelf.genresOf(book),
        ].join(' · '),
        strong: read || filed,
        ticked: ticked || (wide && selectedId == book.id),
        cover: RecommendationCover(book, width: width, height: width * 1.5),
        corner: trailing,
        onTap: tap,
        onLongPress: longPress,
      );
    }

    final title = Text(
      number == null ? book.catalog.title : '$number. ${book.catalog.title}',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppFonts.book(palette.text, size: 17),
    );
    final author = Text(
      book.kind == 'author'
          ? 'Автор'
          : book.catalog.authors.isEmpty
          ? recommendationKinds[book.kind]!
          : book.catalog.authors.join(', '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 12, color: palette.muted),
    );
    final about = Text(
      [
        if (read) 'прочитано' else if (filed) 'есть файл',
        if (cycle.isNotEmpty) cycle,
        ...index.shelf.genresOf(book),
        for (final t in book.tags) '#$t',
        if (book.seen.isNotEmpty) book.seen,
      ].join(' · '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11,
        color: read || filed ? palette.accent : palette.muted,
      ),
    );
    return Material(
      type: MaterialType.transparency,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: ticked || (wide && selectedId == book.id)
              ? palette.accent
              : Colors.transparent,
          width: 2,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: tap,
        onLongPress: longPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              RecommendationCover(book, width: 40, height: 60),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    title,
                    // Under its author's cycle the name is already said.
                    if (loose || !book.isBook) author,
                    about,
                  ],
                ),
              ),
              trailing,
            ],
          ),
        ),
      ),
    );
  }

  Widget _bookMenuButton(
    RecommendedBook book,
    bool filed, {
    bool small = false,
  }) => PopupMenuButton<String>(
    key: ValueKey('recommendation-menu:${book.id}'),
    tooltip: 'Действия',
    onSelected: (v) => _bookMenu(book, v),
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'open', child: Text('Открыть карточку')),
      if (filed && widget.onOpenFile != null)
        const PopupMenuItem(value: 'file', child: Text('Открыть файл')),
      if (!book.isBook)
        PopupMenuItem(
          value: 'works',
          child: Text(book.kind == 'author' ? 'Книги автора' : 'Книги цикла'),
        ),
      const PopupMenuItem(value: 'genres', child: Text('Жанры')),
      const PopupMenuItem(value: 'folder', child: Text('Папка')),
      const PopupMenuItem(value: 'tags', child: Text('Теги')),
      const PopupMenuItem(value: 'edit', child: Text('Изменить')),
      if (book.isBook && widget.onCompleted != null)
        const PopupMenuItem(
          value: 'finished',
          child: Text('Уже прочитал: в Библиотеку'),
        ),
      PopupMenuItem(
        value: 'read',
        child: Text(book.read ? 'Вернуть в список' : 'Скрыть как прочитанное'),
      ),
      const PopupMenuItem(value: 'select', child: Text('Выбрать')),
      const PopupMenuItem(value: 'delete', child: Text('Удалить')),
    ],
    padding: EdgeInsets.zero,
    icon: small ? null : const Icon(Icons.more_horiz),
    child: small
        ? const Padding(
            padding: EdgeInsets.all(6),
            child: Icon(Icons.more_horiz, size: 20),
          )
        : null,
  );

  Widget _selectionBar() {
    final palette = ShelfPalette.of(context);
    final ids = selection!;
    List<RecommendedBook> picked() => [
      for (final b in shelf?.books ?? const <RecommendedBook>[])
        if (ids.contains(b.id)) b,
    ];
    Widget button(String tip, IconData icon, VoidCallback tap) => IconButton(
      tooltip: tip,
      onPressed: ids.isEmpty ? null : tap,
      icon: Icon(icon),
    );
    return Material(
      color: palette.panel,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Отменить выбор',
                onPressed: () => _update(() => selection = null),
                icon: const Icon(Icons.close),
              ),
              Expanded(
                child: Text(
                  'Выбрано: ${ids.length}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              button(
                'Жанры',
                Icons.category_outlined,
                () => _changeGenres(picked()),
              ),
              button(
                'Папка',
                Icons.folder_outlined,
                () => _changeFolder(picked()),
              ),
              button('Теги', Icons.sell_outlined, () => _changeTags(picked())),
              button('Скрыть как прочитанное', Icons.done_all, () async {
                final done = await _action(
                  () => widget.store.editBooks(
                    ids,
                    (b) => b.copyWith(read: true),
                  ),
                );
                if (done && mounted) _update(() => selection = null);
              }),
              button('Удалить', Icons.delete_outline, () => _delete({...ids})),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the saved cover of a record lies on this device, set by the page
/// that owns the covers.
String? Function(RecommendedBook)? recommendationCoverPath;

/// A book's cover, an author's initials, or a series as a small pile.
class RecommendationCover extends StatelessWidget {
  final RecommendedBook book;
  final double width, height;
  const RecommendationCover(
    this.book, {
    super.key,
    required this.width,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    Widget cover(double w, double h) => ShelfBookCover(
      title: book.catalog.title,
      mediaType: 'book',
      cover: book.catalog.coverUrl,
      localPath: recommendationCoverPath?.call(book),
      width: w,
      height: h,
    );
    if (book.kind == 'series') {
      final shift = width * .07;
      return SizedBox(
        width: width,
        height: height,
        child: ColoredBox(
          color: palette.raised,
          child: Stack(
            children: [
              for (var i = 2; i >= 0; i--)
                Positioned(
                  left: shift * (i + .5),
                  top: shift * (i + .5),
                  child: Opacity(
                    opacity: 1 - i * .3,
                    child: cover(width - shift * 3, height - shift * 3),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    if (book.kind != 'author') return cover(width, height);
    const tones = [
      Color(0xff514875),
      Color(0xff35545e),
      Color(0xff66523d),
      Color(0xff405747),
    ];
    final tone =
        tones[book.catalog.title.codeUnits.fold<int>(0, (a, b) => a + b) %
            tones.length];
    final initials = [
      for (final w
          in book.catalog.title
              .split(RegExp(r'[\s.]+'))
              .where((w) => w.isNotEmpty)
              .take(2))
        w.characters.first.toUpperCase(),
    ].join();
    return Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tone, Color.lerp(tone, palette.background, .62)!],
        ),
      ),
      child: Container(
        width: width * .62,
        height: width * .62,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: .12),
        ),
        child: Text(
          initials,
          textScaler: TextScaler.noScaling,
          style: AppFonts.title(
            Colors.white.withValues(alpha: .85),
            size: width * .24,
          ),
        ),
      ),
    );
  }
}
