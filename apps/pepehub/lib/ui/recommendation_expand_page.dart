import 'package:flutter/material.dart';

import '../data/repository.dart';
import '../diagnostics/user_message.dart';
import '../recommendations/book_catalog.dart';
import '../recommendations/recommendation_board.dart';
import '../recommendations/recommendation_import.dart';
import '../recommendations/recommendation_store.dart';
import 'pepe_widgets.dart';
import 'recommendations_page.dart' show CatalogCover, RecommendationDetailPage;
import 'shelf_components.dart';

/// The window of an author or a series: the author's bibliography from the
/// catalog, by series in reading order, each book with where it stands
/// (read, started, queued, picked, in the library). Books not on the shelf
/// can be ticked and added.
class RecommendationExpandPage extends StatefulWidget {
  final RecommendationStore store;
  final BookCatalog catalog;
  final RecommendedBook entry;
  final LibraryLookup? library;
  final ProgressLookup? progress;
  const RecommendationExpandPage({
    super.key,
    required this.store,
    required this.catalog,
    required this.entry,
    this.library,
    this.progress,
  });

  @override
  State<RecommendationExpandPage> createState() =>
      _RecommendationExpandPageState();
}

class _RecommendationExpandPageState extends State<RecommendationExpandPage> {
  late final name = TextEditingController(text: _authorName);
  List<CatalogAuthor> authors = [];
  CatalogAuthor? author;
  AuthorBibliography? works;
  String? error;
  bool loading = true, saving = false;
  final selected = <String>{};
  final collapsed = <String>{};
  Set<String> onShelf = {};

  /// The shelf's books by catalog card, to show where each one stands.
  Map<String, RecommendedBook> shelved = {};
  RecommendationShelf? shelf;
  String? focusSeries;

  /// A series window shows its series; the chip opens all the author's books.
  bool onlySeries = true;

  String get _authorName => widget.entry.kind == 'author'
      ? widget.entry.catalog.title
      : widget.entry.catalog.authors.firstOrNull ?? '';

  /// The series or book the entry names, to find among the author's works.
  String get _focus =>
      widget.entry.kind == 'series' ? widget.entry.catalog.title : '';

  @override
  void initState() {
    super.initState();
    _find();
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    if (shelf == null) {
      try {
        await _loadShelf();
      } catch (_) {}
    }
    final query = name.text.trim();
    setState(() {
      loading = true;
      error = null;
      works = null;
    });
    if (query.length < 2) {
      setState(() {
        loading = false;
        error = 'Введите имя автора';
      });
      return;
    }
    try {
      await _loadShelf();
      final found = await widget.catalog.findAuthors(query);
      if (!mounted) return;
      if (found.isEmpty) {
        setState(() {
          loading = false;
          authors = [];
          error =
              'Каталог не знает автора «$query». Проверьте написание или '
              'введите имя полностью.';
        });
        return;
      }
      // The spelling from the list first: «Асприн» is «Роберт Линн Асприн».
      found.sort(
        (a, b) => (sameAuthor(b.name, query) ? 1 : 0).compareTo(
          sameAuthor(a.name, query) ? 1 : 0,
        ),
      );
      authors = found;
      await _load(found.first);
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = describeError(e);
        });
      }
    }
  }

  Future<void> _load(CatalogAuthor next) async {
    setState(() {
      author = next;
      loading = true;
      error = null;
      selected.clear();
    });
    try {
      final result = await widget.catalog.authorBibliography(next);
      if (!mounted || author != next) return;
      final focus = _focus;
      final match = matchSeries(focus, result);
      setState(() {
        works = result;
        loading = false;
        focusSeries = match?.id;
        collapsed
          ..clear()
          ..addAll([
            if (result.series.length + 1 > 3)
              for (final s in result.series)
                if (s.id != match?.id) s.id,
          ]);
        if (match != null) {
          selected.addAll([
            for (final b in match.books)
              if (!_isOnShelf(b)) b.sourceId,
          ]);
        } else if (focus.isNotEmpty) {
          // Not a series after all: maybe a single book («Последний единорог»).
          for (final b in [
            ...result.standalone,
            for (final s in result.series) ...s.books,
          ]) {
            if (titleMatch(focus, b.title) >= .6 && !_isOnShelf(b)) {
              selected.add(b.sourceId);
            }
          }
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = describeError(e);
        });
      }
    }
  }

  Future<void> _loadShelf() async {
    final current = await widget.store.load();
    shelf = current;
    shelved = {
      for (final b in current.books)
        if (b.isBook && b.catalog.sourceId.isNotEmpty)
          '${b.catalog.source}:${b.catalog.sourceId}': b,
    };
    onShelf = shelved.keys.toSet();
  }

  /// Where a book stands: its board column if it is on the shelf, else what
  /// the library knows about it.
  ({String label, bool strong}) _status(CatalogBook book) {
    final mine = shelved['${book.source}:${book.sourceId}'];
    if (mine != null) {
      final stage = stageOf(mine, widget.progress);
      return (
        label: switch (stage) {
          BoardStage.picked => 'подобрана',
          BoardStage.queue => 'в очереди',
          BoardStage.reading => 'читаю',
          BoardStage.done => 'прочитано',
          BoardStage.waiting => '',
        },
        strong: stage == BoardStage.done || stage == BoardStage.reading,
      );
    }
    switch (widget.progress?.call(book.title, book.authors)) {
      case ReadingProgress.done:
        return (label: 'прочитано', strong: true);
      case ReadingProgress.reading:
        return (label: 'читаю', strong: true);
      case null:
        final library = widget.library?.call(book.title, book.authors);
        return library == null
            ? (label: '', strong: false)
            : (label: 'в библиотеке: $library', strong: true);
    }
  }

  Future<void> _open(RecommendedBook book) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => RecommendationDetailPage(
          store: widget.store,
          catalog: widget.catalog,
          book: book,
          categories: shelf?.categories ?? const [],
        ),
      ),
    );
    if (!mounted) return;
    await _loadShelf();
    if (mounted) setState(() {});
  }

  bool _isOnShelf(CatalogBook b) =>
      onShelf.contains('${b.source}:${b.sourceId}');

  Future<void> _add() async {
    final result = works, who = author;
    if (result == null || who == null || selected.isEmpty || saving) return;
    setState(() => saving = true);
    final now = DateTime.now().toUtc().toIso8601String();
    final all = [
      for (final s in result.series) ...s.books,
      ...result.standalone,
    ];
    final books = [
      for (final b in all)
        if (selected.contains(b.sourceId))
          RecommendedBook(
            id: uuid.v4(),
            catalog: b,
            notes: '',
            categories: {for (final c in widget.entry.categories.keys) c: null},
            createdAt: now,
          ),
    ];
    final entry = widget.entry;
    final updated = chosenEntry(entry, who, {
      for (final s in result.series)
        if (s.books.any((b) => selected.contains(b.sourceId))) s.name,
    });
    try {
      // Opened from a book (no entry of its own): only the books are added.
      final added = await widget.store.addMany(
        books,
        replace: entry.id.isEmpty ? const {} : {entry.id: updated},
      );
      if (mounted) Navigator.pop(context, added);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = describeError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final result = works;
    return PepeSubpage(
      title: widget.entry.catalog.title,
      subtitle: widget.entry.kind == 'series'
          ? 'Серия · ${_authorName.isEmpty ? 'автор не указан' : _authorName}'
          : 'Автор',
      section: PepeSection.recommendations,
      maxWidth: 900,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('expand-author'),
                    controller: name,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _find(),
                    decoration: const InputDecoration(
                      labelText: 'Автор',
                      prefixIcon: Icon(Icons.person_search_outlined),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: 'Найти',
                  onPressed: loading ? null : _find,
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
          ),
          if (authors.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: DropdownButtonFormField<String>(
                key: ValueKey('expand-candidates-${author?.id}'),
                initialValue: author?.id,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Найдено'),
                items: [
                  for (final a in authors)
                    DropdownMenuItem(
                      value: a.id,
                      child: Text(
                        a.description.isEmpty
                            ? a.name
                            : '${a.name} — ${a.description}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: loading
                    ? null
                    : (id) => _load(authors.firstWhere((a) => a.id == id)),
              ),
            ),
          Expanded(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : result == null
                ? _offline(palette)
                : _works(palette, result),
          ),
          if (result != null)
            Material(
              color: palette.panel,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          error ??
                              'Отмечено: ${selected.length} из ${result.count}'
                                  '${result.truncated ? ' (показаны первые 400)' : ''}',
                          style: TextStyle(
                            fontSize: 13,
                            color: error == null
                                ? palette.muted
                                : Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                      FilledButton(
                        key: const ValueKey('expand-add'),
                        onPressed: selected.isEmpty || saving ? null : _add,
                        child: Text('Добавить ${selected.length}'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Without the catalog (offline, or an unknown name) the window still
  /// shows the author's books already on the shelf.
  Widget _offline(ShelfPalette palette) {
    final name = _authorName, focus = _focus;
    final mine = [
      for (final b in shelf?.books ?? const <RecommendedBook>[])
        if (b.isBook &&
            name.isNotEmpty &&
            b.catalog.authors.any((a) => sameAuthor(a, name)) &&
            (focus.isEmpty ||
                titleMatch(focus, '${b.catalog.data['series'] ?? ''}') >= .5))
          b,
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      children: [
        Text(
          error ?? '',
          textAlign: TextAlign.center,
          style: TextStyle(color: palette.muted),
        ),
        if (mine.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            'Уже в подборках · ${mine.length}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          for (final b in mine)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CatalogCover(b.catalog, width: 34),
              title: Text(b.catalog.title),
              subtitle: Text(
                boardStageNames[stageOf(b, widget.progress)]!.toLowerCase(),
              ),
              onTap: () => _open(b),
            ),
        ],
      ],
    );
  }

  Widget _works(ShelfPalette palette, AuthorBibliography result) {
    final narrow = focusSeries != null && onlySeries;
    final sections = <(String, String, List<CatalogBook>)>[
      for (final s in result.series)
        if (s.id == focusSeries) (s.id, s.name, s.books),
      if (!narrow) ...[
        for (final s in result.series)
          if (s.id != focusSeries) (s.id, s.name, s.books),
        if (result.standalone.isNotEmpty)
          ('standalone', 'Вне серий', result.standalone),
      ],
    ];
    final shown = [for (final (_, _, books) in sections) ...books];
    final labels = [for (final b in shown) _status(b).label];
    final done = labels.where((l) => l == 'прочитано').length;
    final reading = labels.where((l) => l == 'читаю').length;
    final mine = shown.where(_isOnShelf).length;
    final summary = Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            [
              '${shown.length} книг',
              if (done > 0) 'прочитано $done',
              if (reading > 0) 'читаю $reading',
              if (mine > 0) 'в подборках $mine',
            ].join(' · '),
            style: TextStyle(fontSize: 13, color: palette.muted),
          ),
          if (focusSeries != null)
            FilterChip(
              key: const ValueKey('expand-all-books'),
              label: const Text('Все книги автора'),
              selected: !onlySeries,
              onSelected: (on) => setState(() => onlySeries = !on),
            ),
        ],
      ),
    );
    if (sections.isEmpty) {
      return Center(
        child: Text(
          'У автора в каталоге нет книг',
          style: TextStyle(color: palette.muted),
        ),
      );
    }
    // Rows are built lazily: a prolific author has hundreds of works.
    final rows = <(String, CatalogBook?)>[
      ('summary', null),
      for (final (id, _, books) in sections) ...[
        (id, null),
        if (!collapsed.contains(id))
          for (final b in books) (id, b),
      ],
    ];
    final byId = {for (final s in sections) s.$1: s};
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final (id, book) = rows[index];
        if (id == 'summary') return summary;
        final section = byId[id]!;
        return book == null
            ? _sectionHeader(palette, section)
            : _bookRow(palette, book);
      },
    );
  }

  Widget _sectionHeader(
    ShelfPalette palette,
    (String, String, List<CatalogBook>) section,
  ) {
    final (id, title, books) = section;
    final free = books.where((b) => !_isOnShelf(b)).toList();
    final picked = free.where((b) => selected.contains(b.sourceId)).length;
    final open = !collapsed.contains(id);
    return Padding(
      key: ValueKey('expand-section-$id'),
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Row(
        children: [
          Checkbox(
            tristate: true,
            value: picked == 0
                ? false
                : picked == free.length
                ? true
                : null,
            onChanged: free.isEmpty
                ? null
                : (_) => setState(() {
                    if (picked == free.length) {
                      selected.removeAll(free.map((b) => b.sourceId));
                    } else {
                      selected.addAll(free.map((b) => b.sourceId));
                    }
                  }),
          ),
          Expanded(
            child: InkWell(
              onTap: () => setState(
                () => open ? collapsed.add(id) : collapsed.remove(id),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '$title · ${books.length}',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: id == focusSeries
                              ? palette.accent
                              : palette.text,
                        ),
                      ),
                    ),
                    Icon(
                      open ? Icons.expand_less : Icons.expand_more,
                      color: palette.muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bookRow(ShelfPalette palette, CatalogBook book) {
    final shelved = _isOnShelf(book);
    final status = _status(book);
    final mine = shelved
        ? this.shelved['${book.source}:${book.sourceId}']
        : null;
    final index = book.data['seriesIndex'];
    final year = book.data['publicationDate'];
    final picked = selected.contains(book.sourceId);
    return InkWell(
      key: ValueKey('expand-book-${book.sourceId}'),
      onTap: mine != null
          ? () => _open(mine)
          : () => setState(
              () => picked
                  ? selected.remove(book.sourceId)
                  : selected.add(book.sourceId),
            ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Checkbox(
              value: shelved ? true : picked,
              onChanged: shelved
                  ? null
                  : (on) => setState(
                      () => on!
                          ? selected.add(book.sourceId)
                          : selected.remove(book.sourceId),
                    ),
            ),
            CatalogCover(book, width: 34),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    [
                      if (index is num)
                        '${index is int ? index : index.toString()}.',
                      book.title,
                    ].join(' '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, color: palette.text),
                  ),
                  Text(
                    [
                      if (year != null) '$year',
                      if (status.label.isNotEmpty) status.label,
                    ].join(' · '),
                    style: TextStyle(
                      fontSize: 12,
                      color: status.strong ? palette.accent : palette.muted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
