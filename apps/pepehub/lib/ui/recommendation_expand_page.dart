import 'package:flutter/material.dart';

import '../data/repository.dart';
import '../diagnostics/user_message.dart';
import '../recommendations/book_catalog.dart';
import '../recommendations/recommendation_import.dart';
import '../recommendations/recommendation_store.dart';
import 'pepe_widgets.dart';
import 'recommendations_page.dart' show CatalogCover;
import 'shelf_components.dart';

/// Turns an author or a series on the shelf into books: the author's
/// bibliography from the catalog, by series in reading order, to tick.
class RecommendationExpandPage extends StatefulWidget {
  final RecommendationStore store;
  final BookCatalog catalog;
  final RecommendedBook entry;
  final LibraryLookup? library;
  const RecommendationExpandPage({
    super.key,
    required this.store,
    required this.catalog,
    required this.entry,
    this.library,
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
  String? focusSeries;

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
      final shelf = await widget.store.load();
      onShelf = {
        for (final b in shelf.books)
          if (b.catalog.sourceId.isNotEmpty)
            '${b.catalog.source}:${b.catalog.sourceId}',
      };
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
      CatalogSeries? match;
      if (focus.isNotEmpty) {
        var best = 0.0;
        for (final s in result.series) {
          final score = titleMatch(focus, s.name);
          if (score > best && score >= .5) {
            best = score;
            match = s;
          }
        }
      }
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
    // The entry takes the catalog's spelling, so the author's books group
    // under it; what the list said stays in importedAs.
    final entry = widget.entry;
    final chosenSeries = {
      for (final s in result.series)
        if (s.books.any((b) => selected.contains(b.sourceId))) s.name,
    };
    final newTitle = entry.kind == 'author'
        ? who.name
        : chosenSeries.length == 1
        ? chosenSeries.first
        : entry.catalog.title;
    final updated = entry.withCatalog(
      entry.catalog.withData({
        ...entry.catalog.data,
        'title': newTitle,
        if (entry.kind == 'series') 'series': newTitle,
        if (entry.kind == 'series') 'authors': [who.name],
        'catalogAuthor': who.id,
        if (newTitle != entry.catalog.title &&
            entry.catalog.data['importedAs'] == null)
          'importedAs': entry.catalog.title,
      }),
    );
    try {
      final added = await widget.store.addMany(
        books,
        replace: {entry.id: updated},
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
      title: 'Подобрать книги',
      subtitle: widget.entry.kind == 'series'
          ? '${widget.entry.catalog.title} · ${_authorName.isEmpty ? 'автор не указан' : _authorName}'
          : widget.entry.catalog.title,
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
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        error ?? '',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: palette.muted),
                      ),
                    ),
                  )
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

  Widget _works(ShelfPalette palette, AuthorBibliography result) {
    final sections = <(String, String, List<CatalogBook>)>[
      for (final s in result.series)
        if (s.id == focusSeries) (s.id, s.name, s.books),
      for (final s in result.series)
        if (s.id != focusSeries) (s.id, s.name, s.books),
      if (result.standalone.isNotEmpty)
        ('standalone', 'Вне серий', result.standalone),
    ];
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
    final library = widget.library?.call(book.title, book.authors);
    final index = book.data['seriesIndex'];
    final year = book.data['publicationDate'];
    final picked = selected.contains(book.sourceId);
    return InkWell(
      key: ValueKey('expand-book-${book.sourceId}'),
      onTap: shelved
          ? null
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
                      if (shelved) 'уже в подборках',
                      if (library != null) 'в библиотеке: $library',
                    ].join(' · '),
                    style: TextStyle(
                      fontSize: 12,
                      color: library != null ? palette.accent : palette.muted,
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
