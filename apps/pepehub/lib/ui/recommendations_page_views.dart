part of 'recommendations_page.dart';

/// The recommendations board: a category tab, the stage chips, and the five
/// columns from «Ждут выбора» to «Прочитано». Cards move by dragging or by
/// «Переместить в…» in their menu.
extension _RecommendationBoardViews on _RecommendationsPageState {
  static const gap = 12.0;

  double _columnWidth(double width) =>
      width < 600 ? math.min(320, width - 72) : 300;

  void _scrollToStage(BoardStage target, double columnWidth) {
    _update(() => stage = target);
    if (!boardScroll.hasClients) return;
    final max = boardScroll.position.maxScrollExtent;
    unawaited(
      boardScroll.animateTo(
        math.min(max, target.index * (columnWidth + gap)),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      ),
    );
  }

  /// Keeps the chip of the column in view lit while the board scrolls.
  void _followScroll(double columnWidth) {
    if (!boardScroll.hasClients) return;
    final index = ((boardScroll.offset + columnWidth / 2) / (columnWidth + gap))
        .floor()
        .clamp(0, BoardStage.values.length - 1);
    final next = BoardStage.values[index];
    if (next != stage) _update(() => stage = next);
  }

  /// A card dragged near the edge of the board pulls the next column in.
  void _dragScroll(DragUpdateDetails details) {
    if (!boardScroll.hasClients) return;
    final box = boardKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final x = box.globalToLocal(details.globalPosition).dx;
    const edge = 48.0;
    final step = x < edge
        ? -14.0
        : x > box.size.width - edge
        ? 14.0
        : 0.0;
    if (step == 0) return;
    final position = boardScroll.position;
    boardScroll.jumpTo(
      (boardScroll.offset + step).clamp(0, position.maxScrollExtent),
    );
  }

  Widget _categoryTabs(ShelfPalette palette) {
    final books = shelf!.books;
    Widget tab(String? id, String label, {bool top = false}) {
      final selected = category == id;
      return InkWell(
        key: ValueKey('recommendation-tab-${id ?? 'all'}'),
        onTap: () => _setCategory(id),
        child: Container(
          padding: const EdgeInsets.fromLTRB(2, 8, 2, 9),
          margin: const EdgeInsets.only(right: 18),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                width: 2,
                color: selected ? palette.accent : Colors.transparent,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? palette.text : palette.muted,
                ),
              ),
              if (top) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF3A3020),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Text(
                    'ТОП',
                    style: TextStyle(
                      fontFamily: AppFonts.display,
                      fontSize: 9,
                      letterSpacing: .5,
                      color: Color(0xFFD9A441),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.line)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            tab(null, 'Все'),
            for (final c in shelf!.categories)
              tab(
                c.id,
                c.name,
                top: books.any((b) => b.categories[c.id] != null),
              ),
            if (books.any((b) => b.categories.isEmpty)) tab('', 'Без подборки'),
            IconButton(
              tooltip: 'Новая подборка',
              visualDensity: VisualDensity.compact,
              onPressed: _category,
              icon: const Icon(Icons.add, size: 20),
            ),
            if (hasCategory) _categoryMenuButton(),
          ],
        ),
      ),
    );
  }

  Widget _stageChips(
    ShelfPalette palette,
    RecommendationBoard board,
    double columnWidth,
  ) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(
      children: [
        for (final s in BoardStage.values) ...[
          if (s != BoardStage.waiting)
            Icon(Icons.chevron_right, size: 16, color: palette.strongLine),
          InkWell(
            key: ValueKey('board-chip-${s.name}'),
            borderRadius: BorderRadius.circular(16),
            onTap: () => _scrollToStage(s, columnWidth),
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: stage == s ? palette.accent : palette.panel,
                borderRadius: BorderRadius.circular(16),
              ),
              alignment: Alignment.center,
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: '${boardStageNames[s]} '),
                    TextSpan(
                      text: '${board.count(s)}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
                style: TextStyle(
                  fontSize: 13,
                  color: stage == s ? palette.onAccent : palette.muted,
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );

  Widget _columnHeader(ShelfPalette palette, BoardStage s, int count) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${boardStageNames[s]!.toUpperCase()} · $count',
                style: TextStyle(
                  fontFamily: AppFonts.display,
                  fontSize: 15,
                  letterSpacing: .8,
                  color: palette.text,
                ),
              ),
            ),
            if (hasCategory && s != BoardStage.waiting && count > 1)
              Text(
                'по месту',
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
          ],
        ),
      );

  Widget _board(ShelfPalette palette, double width) {
    final board = buildBoard(
      shelf!.books,
      category: category,
      progress: widget.progress,
      query: query,
    );
    final columnWidth = _columnWidth(width);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (searching)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              key: const ValueKey('recommendation-search'),
              controller: queryController,
              autofocus: true,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                labelText: 'Поиск в рекомендациях',
                suffixIcon: IconButton(
                  tooltip: 'Закрыть поиск',
                  onPressed: () => _update(() {
                    queryController.clear();
                    searching = false;
                  }),
                  icon: const Icon(Icons.close),
                ),
              ),
              onChanged: (_) => _update(() {}),
            ),
          ),
        _categoryTabs(palette),
        const SizedBox(height: 10),
        _stageChips(palette, board, columnWidth),
        const SizedBox(height: 10),
        Expanded(
          child: Stack(
            children: [
              NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (n.metrics.axis == Axis.horizontal && n.depth == 0) {
                    _followScroll(columnWidth);
                  }
                  return false;
                },
                child: ListView.separated(
                  key: boardKey,
                  controller: boardScroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: BoardStage.values.length,
                  separatorBuilder: (_, _) => const SizedBox(width: gap),
                  itemBuilder: (_, i) => SizedBox(
                    width: columnWidth,
                    child: BoardStage.values[i] == BoardStage.waiting
                        ? _waitingColumn(palette, board)
                        : _bookColumn(
                            palette,
                            board,
                            BoardStage.values[i],
                            columnWidth,
                          ),
                  ),
                ),
              ),
              Positioned(
                right: 16,
                bottom: 16,
                child: FloatingActionButton(
                  key: const ValueKey('recommendation-add'),
                  tooltip: 'Добавить',
                  onPressed: _addSheet,
                  child: const Icon(Icons.add),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  BoxDecoration _columnBox(ShelfPalette palette, bool highlighted) =>
      BoxDecoration(
        color: palette.panel,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          width: 1.5,
          color: highlighted ? palette.accent : Colors.transparent,
        ),
      );

  // ---- «Ждут выбора» ----

  Widget _waitingColumn(ShelfPalette palette, RecommendationBoard board) {
    final authors = allAuthors ? board.authors : board.authors.take(5);
    final rows = <Widget Function()>[
      () => _columnHeader(palette, BoardStage.waiting, board.waiting.length),
      if (board.waiting.isEmpty)
        () => Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
            shelf!.books.isEmpty
                ? 'Нажмите «+», чтобы вставить список, скриншот или найти книгу.'
                : 'Все авторы и серии разобраны.',
            style: TextStyle(color: palette.muted, fontSize: 13),
          ),
        ),
      if (board.authors.isNotEmpty) ...[
        () => _groupHeader(palette, 'authors', 'Авторы', board.authors),
        if (openGroups.contains('authors')) ...[
          for (final e in authors) () => _entryRow(palette, e),
          if (board.authors.length > 5 && !allAuthors)
            () => TextButton(
              onPressed: () => _update(() => allAuthors = true),
              child: Text('ещё ${board.authors.length - 5} авторов'),
            ),
        ],
      ],
      if (board.series.isNotEmpty) ...[
        () => _groupHeader(palette, 'series', 'Серии', board.series),
        if (openGroups.contains('series'))
          for (final e in board.series) () => _entryRow(palette, e),
      ],
      if (board.notFound.isNotEmpty) ...[
        () => _groupHeader(palette, 'missing', 'Не найдены', board.notFound),
        if (openGroups.contains('missing'))
          for (final e in board.notFound) () => _entryRow(palette, e),
      ],
      if (board.authors.isNotEmpty || board.series.isNotEmpty)
        () => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: OutlinedButton(
            key: const ValueKey('recommendation-pick-all'),
            onPressed: picking != null
                ? null
                : () => _pickAll([...board.authors, ...board.series]),
            child: Text(
              picking ?? 'Подобрать всем по 3 первые книги',
              textAlign: TextAlign.center,
            ),
          ),
        ),
    ];
    return Container(
      decoration: _columnBox(palette, false),
      padding: const EdgeInsets.all(10),
      child: ListView.builder(
        key: const ValueKey('board-column-waiting'),
        padding: EdgeInsets.zero,
        itemCount: rows.length,
        itemBuilder: (_, i) => rows[i](),
      ),
    );
  }

  Widget _groupHeader(
    ShelfPalette palette,
    String id,
    String label,
    List<RecommendedBook> entries,
  ) {
    final open = openGroups.contains(id);
    return InkWell(
      key: ValueKey('board-group-$id'),
      onTap: () =>
          _update(() => open ? openGroups.remove(id) : openGroups.add(id)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Row(
          children: [
            Icon(
              open ? Icons.expand_more : Icons.chevron_right,
              size: 18,
              color: palette.muted,
            ),
            const SizedBox(width: 4),
            Text(
              '$label · ${entries.length}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            if (!open) ...[
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  entries.map((e) => e.catalog.title).join(', '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _initials(String name) {
    final words = name
        .split(RegExp(r'\s+'))
        .where(
          (w) => w.isNotEmpty && RegExp(r'[\p{L}]', unicode: true).hasMatch(w),
        )
        .toList();
    if (words.isEmpty) return '?';
    return words.take(2).map((w) => w.characters.first.toUpperCase()).join();
  }

  Color _avatarColor(String name) {
    const colors = [
      Color(0xFF3D3A6B),
      Color(0xFF6B2E3A),
      Color(0xFF2E5A5A),
      Color(0xFF4A3A5A),
      Color(0xFF2D4A6B),
      Color(0xFF6B4A2E),
      Color(0xFF3A5A3A),
    ];
    return colors[name.codeUnits.fold(0, (a, b) => a + b) % colors.length];
  }

  Widget _entryRow(ShelfPalette palette, RecommendedBook entry) {
    final title = entry.catalog.title;
    final subtitle = [
      if (entry.kind == 'series')
        entry.catalog.authors.isEmpty
            ? 'серия'
            : 'серия · ${entry.catalog.authors.join(', ')}',
      if (entry.notFound) 'нет в каталоге',
      if (entry.notes.isNotEmpty) entry.notes,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: entry.notFound ? Colors.transparent : palette.raised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: entry.notFound
              ? BorderSide(color: palette.strongLine)
              : BorderSide.none,
        ),
        child: InkWell(
          key: ValueKey('recommendation-entry-${entry.id}'),
          borderRadius: BorderRadius.circular(12),
          // The row opens the author's or the series' window; the menu holds
          // the rest. A name the catalog does not know opens the menu.
          onTap: () => entry.notFound ? _entryActions(entry) : _expand(entry),
          onLongPress: () => _entryActions(entry),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 6, 6),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: entry.notFound
                      ? palette.raised
                      : _avatarColor(title),
                  child: Text(
                    entry.notFound ? '?' : _initials(title),
                    style: const TextStyle(
                      fontFamily: AppFonts.display,
                      fontSize: 12,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: palette.muted),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                if (entry.notFound)
                  TextButton(
                    onPressed: () => _renameEntry(entry),
                    child: const Text('Исправить'),
                  )
                else
                  IconButton(
                    key: ValueKey('recommendation-entry-menu-${entry.id}'),
                    tooltip: 'Ещё',
                    visualDensity: VisualDensity.compact,
                    color: palette.muted,
                    onPressed: () => _entryActions(entry),
                    icon: const Icon(Icons.more_vert, size: 20),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _entryActions(RecommendedBook entry) async {
    final value = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(entry.catalog.title),
              subtitle: Text(entry.kind == 'author' ? 'Автор' : 'Серия'),
            ),
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: Text(
                entry.kind == 'author' ? 'Книги автора' : 'Книги серии',
              ),
              onTap: () => Navigator.pop(context, 'expand'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Исправить'),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.bookmarks_outlined),
              title: const Text('В подборки'),
              onTap: () => Navigator.pop(context, 'categories'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(
                entry.kind == 'author' ? 'Убрать автора' : 'Убрать серию',
              ),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || value == null) return;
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
  }

  // ---- Book columns ----

  /// Only «Подобраны» and «В очереди» are set by hand; «Читаю» and
  /// «Прочитано» follow the files and the library.
  bool _canDrop(String id, BoardStage target) {
    final book = shelf?.books.where((b) => b.id == id).firstOrNull;
    if (book == null || !book.isBook) return false;
    final from = stageOf(book, widget.progress);
    if (from == target) return hasCategory;
    return (target == BoardStage.picked || target == BoardStage.queue) &&
        (from == BoardStage.picked || from == BoardStage.queue);
  }

  Future<void> _drop(
    String id,
    BoardStage target,
    List<RecommendedBook> column, {
    String? beforeId,
  }) async {
    final book = shelf?.books.where((b) => b.id == id).firstOrNull;
    if (book == null) return;
    final from = stageOf(book, widget.progress);
    await _action(() async {
      if (from != target) {
        await widget.store.setStage(
          id,
          target == BoardStage.queue ? recommendationQueue : null,
        );
      }
      // In a top the drop place is the new place: before the card it fell
      // on, or after the last card of the column.
      if (hasCategory && book.categories.containsKey(category)) {
        final categoryId = category!;
        await widget.store.reorderTop(
          categoryId,
          reorderedTop(
            topOrder(shelf!.books, categoryId),
            column.map((b) => b.id).toList(),
            id,
            beforeId: beforeId,
          ),
        );
      }
    });
  }

  Widget _bookColumn(
    ShelfPalette palette,
    RecommendationBoard board,
    BoardStage s,
    double width,
  ) {
    final books = board.books[s]!;
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) =>
          _canDrop(d.data, s) && !(books.isNotEmpty && books.last.id == d.data),
      onAcceptWithDetails: (d) => _drop(d.data, s, books),
      builder: (context, candidates, _) => Container(
        key: ValueKey('board-column-${s.name}'),
        decoration: _columnBox(palette, candidates.isNotEmpty),
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _columnHeader(palette, s, books.length),
            Expanded(
              child: books.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(switch (s) {
                        BoardStage.picked =>
                          'Подберите книги авторам из «Ждут выбора».',
                        BoardStage.queue =>
                          'Перетащите сюда книги, которые возьмёте следующими.',
                        BoardStage.reading =>
                          'Книги, начатые во вкладках «Книги» и «Аудиокниги».',
                        _ => 'Книги, завершённые в Библиотеке.',
                      }, style: TextStyle(color: palette.muted, fontSize: 13)),
                    )
                  : ListView.builder(
                      padding: EdgeInsets.zero,
                      itemCount: books.length,
                      itemBuilder: (_, i) =>
                          _bookCard(palette, books, s, i, width - 20),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bookCardBody(
    ShelfPalette palette,
    RecommendedBook book, {
    Widget? trailing,
  }) {
    final rank = hasCategory ? book.categories[category] : null;
    final series = '${book.catalog.data['series'] ?? ''}'.split(' · ').first;
    final index = book.catalog.data['seriesIndex'];
    final subtitle = [
      book.catalog.authors.join(', '),
      if (series.trim().isNotEmpty)
        index is num ? '$series, ${_number(index)}' : series,
    ].where((s) => s.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 2, 8),
      child: Row(
        children: [
          if (rank != null)
            SizedBox(
              width: 26,
              child: Text(
                '$rank',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: AppFonts.display,
                  fontSize: 20,
                  color: rank <= 3 ? palette.accent : palette.muted,
                ),
              ),
            ),
          if (rank != null) const SizedBox(width: 4),
          CatalogCover(book.catalog, width: 36),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  book.catalog.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: palette.muted),
                  ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }

  String _number(num value) =>
      value == value.roundToDouble() ? '${value.toInt()}' : '$value';

  Widget _bookCard(
    ShelfPalette palette,
    List<RecommendedBook> column,
    BoardStage s,
    int index,
    double width,
  ) {
    final book = column[index];
    final card = Material(
      color: palette.raised,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _view(book),
        child: _bookCardBody(palette, book, trailing: _bookMenuButton(book, s)),
      ),
    );
    final feedback = Material(
      color: palette.raised,
      elevation: 8,
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(width: width, child: _bookCardBody(palette, book)),
    );
    final key = ValueKey('recommendation-card-${book.id}');
    void started() => _update(() => dragging = book.id);
    void ended() => _update(() => dragging = null);
    // A mouse drags at once, as on any desktop board; a finger holds
    // first, so that a swipe still scrolls the column.
    final draggable = _mouseDrag
        ? Draggable<String>(
            key: key,
            data: book.id,
            onDragStarted: started,
            onDragUpdate: _dragScroll,
            onDragEnd: (_) => ended(),
            onDraggableCanceled: (_, _) => ended(),
            feedback: feedback,
            childWhenDragging: Opacity(opacity: .35, child: card),
            child: MouseRegion(cursor: SystemMouseCursors.grab, child: card),
          )
        : LongPressDraggable<String>(
            key: key,
            data: book.id,
            onDragStarted: started,
            onDragUpdate: _dragScroll,
            onDragEnd: (_) => ended(),
            onDraggableCanceled: (_, _) => ended(),
            feedback: feedback,
            childWhenDragging: Opacity(opacity: .35, child: card),
            child: card,
          );
    // Dropped on a card: the book goes before it (a new place in the top,
    // or a new column at that place).
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => d.data != book.id && _canDrop(d.data, s),
      onAcceptWithDetails: (d) => _drop(d.data, s, column, beforeId: book.id),
      builder: (context, candidates, _) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (candidates.isNotEmpty)
              Container(
                height: 3,
                margin: const EdgeInsets.only(bottom: 5),
                decoration: BoxDecoration(
                  color: palette.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            draggable,
          ],
        ),
      ),
    );
  }

  // ---- Adding ----

  Future<void> _addSheet() async {
    final value = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const ValueKey('recommendation-import'),
              leading: const Icon(Icons.playlist_add),
              title: const Text('Список или скриншот'),
              subtitle: const Text(
                'Вставить авторов и книги, распознать снимок',
              ),
              onTap: () => Navigator.pop(context, 'import'),
            ),
            ListTile(
              leading: const Icon(Icons.travel_explore),
              title: const Text('Найти книгу в интернете'),
              onTap: () => Navigator.pop(context, 'search'),
            ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('Добавить вручную'),
              onTap: () => Navigator.pop(context, 'manual'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (value) {
      case 'import':
        await _import();
      case 'search':
        await _search();
      case 'manual':
        await _edit();
    }
  }

  Future<void> _expand(RecommendedBook entry) async {
    final added = await Navigator.push<int>(
      context,
      MaterialPageRoute(
        builder: (_) => RecommendationExpandPage(
          store: widget.store,
          catalog: widget.catalog,
          entry: entry,
          library: widget.library,
          progress: widget.progress,
        ),
      ),
    );
    if (!mounted) return;
    await _load();
    if (added != null && added > 0) _message('Добавлено книг: $added');
  }

  /// «Подобрать всем»: the first books of every waiting author and series,
  /// one after another. An author the catalog does not know goes to
  /// «Не найдены».
  Future<void> _pickAll(List<RecommendedBook> entries) async {
    if (picking != null || entries.isEmpty) return;
    var added = 0, missing = 0, failed = 0;
    for (var i = 0; i < entries.length; i++) {
      if (!mounted) return;
      _update(() => picking = 'Подбираю ${i + 1} из ${entries.length}…');
      final entry = entries[i];
      final name = entry.kind == 'author'
          ? entry.catalog.title
          : entry.catalog.authors.firstOrNull ?? '';
      try {
        if (name.trim().length < 2) {
          await widget.store.setNotFound(entry.id, true);
          missing++;
          continue;
        }
        final found = await widget.catalog.findAuthors(name);
        if (found.isEmpty) {
          await widget.store.setNotFound(entry.id, true);
          missing++;
          continue;
        }
        found.sort(
          (a, b) => (sameAuthor(b.name, name) ? 1 : 0).compareTo(
            sameAuthor(a.name, name) ? 1 : 0,
          ),
        );
        final works = await widget.catalog.authorBibliography(found.first);
        final current = await widget.store.load();
        final onShelf = {
          for (final b in current.books)
            if (b.catalog.sourceId.isNotEmpty)
              '${b.catalog.source}:${b.catalog.sourceId}',
        };
        final picked = firstBooks(entry, works, onShelf: onShelf);
        if (picked.isEmpty) {
          await widget.store.setNotFound(entry.id, true);
          missing++;
          continue;
        }
        final live =
            current.books.where((b) => b.id == entry.id).firstOrNull ?? entry;
        final now = DateTime.now().toUtc().toIso8601String();
        added += await widget.store.addMany(
          [
            for (final b in picked)
              RecommendedBook(
                id: uuid.v4(),
                catalog: b,
                notes: '',
                categories: {for (final c in live.categories.keys) c: null},
                createdAt: now,
              ),
          ],
          replace: {
            entry.id: chosenEntry(live, found.first, {
              for (final s in works.series)
                if (s.books.any(picked.contains)) s.name,
            }),
          },
        );
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    _update(() => picking = null);
    await _load();
    _message(
      [
        'Добавлено книг: $added',
        if (missing > 0) 'не найдены в каталоге: $missing',
        if (failed > 0) 'не удалось загрузить: $failed, попробуйте ещё раз',
      ].join(' · '),
    );
  }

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
      // A corrected name is worth another look in the catalog.
      final data = {
        ...entry.catalog.data,
        'title': title.text.trim(),
        if (entry.kind == 'series') 'series': title.text.trim(),
        if (entry.kind == 'series')
          'authors': [if (author.text.trim().isNotEmpty) author.text.trim()],
      }..remove('catalogNotFound');
      await _action(
        () => widget.store.saveBook(
          entry.copyWith(
            notes: notes.text.trim(),
            catalog: entry.catalog.withData(data),
          ),
        ),
      );
    }
    title.dispose();
    author.dispose();
    notes.dispose();
  }
}
