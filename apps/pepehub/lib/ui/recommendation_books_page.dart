part of 'recommendations_page.dart';

/// Books an AI assistant named, by author and cycle. Asked in free words, or,
/// with an [entry], about all the books of its author or cycle; then what is
/// already written down is shown even before the assistant is asked.
class RecommendationBooksPage extends StatefulWidget {
  final RecommendationStore store;
  final String query;
  final AiAnswer? answer;
  final RecommendedBook? entry;
  final LibraryLookup? library;
  final ProgressLookup? progress;

  /// One book is chosen and returned, nothing is written down.
  final bool pick;
  const RecommendationBooksPage({
    super.key,
    required this.store,
    this.query = '',
    this.answer,
    this.entry,
    this.library,
    this.progress,
    this.pick = false,
  });
  @override
  State<RecommendationBooksPage> createState() =>
      _RecommendationBooksPageState();
}

class _RecommendationBooksPageState extends State<RecommendationBooksPage> {
  late final query = TextEditingController(text: widget.query);

  /// Takes the author's full name once books were chosen for it.
  late RecommendedBook? entry = widget.entry;
  RecommendationShelf? shelf;
  ShelvedBooks shelved = ShelvedBooks();
  AiAnswer? answer;
  String answeredQuery = '';
  bool loading = true, asking = false, saving = false;
  int written = 0;
  String? error;
  final selected = <String>{}, collapsed = <String>{};

  String get _author => switch (entry) {
    null => '',
    final e when e.kind == 'author' => e.catalog.title,
    final e => e.catalog.authors.firstOrNull ?? '',
  };
  String get _cycle => entry?.kind == 'series' ? entry!.catalog.title : '';

  static String _key(String author, String cycle) =>
      [author, cycle].where((s) => s.isNotEmpty).join(' ');

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      await _loadShelf();
      if (widget.answer case final given?) {
        await _answered(given);
      } else {
        entry == null ? await _restore() : await _restoreEntry();
      }
    } catch (e) {
      error = describeError(e);
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _loadShelf() async {
    final next = await widget.store.load();
    if (!mounted) return;
    setState(() {
      shelf = next;
      shelved = ShelvedBooks(next);
    });
  }

  bool _ofCycle(CatalogBook b) =>
      _cycle.isEmpty || titleMatch(_cycle, cycleOf(b)) >= .5;

  Future<void> _restoreEntry() async {
    final own = await widget.store.works(_key(_author, _cycle));
    // A whole list of the author has the cycle, too.
    final saved =
        own ??
        (_cycle.isEmpty || _author.isEmpty
            ? null
            : await widget.store.works(_author));
    if (saved == null || !mounted) return;
    final old = AiAnswer.fromJson(saved);
    final books = old.books.where(_ofCycle).toList();
    if (books.isNotEmpty) setState(() => answer = old.withBooks(books));
  }

  /// The last question and its answer: closing the page loses neither.
  String get _memoryKey =>
      'recommendations-ai-search-${widget.pick ? 'pick' : 'write'}';

  Future<void> _remember() => widget.store.repository.setMeta(
    _memoryKey,
    jsonEncode({
      'query': answer == null ? query.text.trim() : answeredQuery,
      'answer': ?answer?.toJson(),
    }),
  );

  Future<void> _restore() async {
    final raw = await widget.store.repository.meta(_memoryKey);
    if (raw == null || !mounted) return;
    try {
      final saved = jsonDecode(raw);
      if (saved is! Map) return;
      final asked = '${saved['query'] ?? ''}', now = query.text.trim();
      // Another question starts anew.
      if (now.isNotEmpty && now != asked) return;
      setState(() {
        query.text = answeredQuery = asked;
        if (saved['answer'] case final Map old) {
          answer = AiAnswer.fromJson(Map<String, dynamic>.from(old));
        }
      });
      if (answer != null) FocusManager.instance.primaryFocus?.unfocus();
    } on FormatException {
      // A damaged memory is an empty one.
    }
  }

  String? _request() {
    if (entry != null) return authorRequest(_author, series: _cycle);
    final text = query.text.trim();
    if (text.isEmpty) return null;
    unawaited(_remember());
    return findRequest(text);
  }

  Future<void> _answered(AiAnswer next) async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      // A continuation keeps what was ticked before it.
      if (asking || answer == null || answeredQuery != query.text.trim()) {
        selected.clear();
        collapsed.clear();
      }
      answer = next;
      answeredQuery = query.text.trim();
      asking = false;
      error = null;
    });
    try {
      if (entry != null) {
        return await widget.store.saveWorks(
          _key(_author, _cycle),
          next.toJson(),
        );
      }
      await _remember();
      // A list of one author is what the author's own page shows.
      if (!widget.pick && next.author.isNotEmpty && next.books.length > 5) {
        final old = await widget.store.works(next.author);
        await widget.store.saveWorks(
          next.author,
          (old == null
                  ? next
                  : next.withBooks(next.and(AiAnswer.fromJson(old)).books))
              .toJson(),
        );
      }
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  /// The answer, and what is written down but not in it.
  List<CatalogBook> get _books {
    final named = answer?.books ?? const <CatalogBook>[];
    if (entry == null) return named;
    final known = {for (final b in named) ?shelved.record(b)?.id};
    return [
      ...named,
      for (final b in shelf?.books ?? const <RecommendedBook>[])
        if (b.isBook &&
            !known.contains(b.id) &&
            _ofCycle(b.catalog) &&
            (_author.isEmpty
                ? _cycle.isNotEmpty
                : b.catalog.authors.any((a) => sameAuthor(a, _author))))
          b.catalog,
    ];
  }

  Future<void> _write(List<CatalogBook> books) async {
    if (books.isEmpty || saving) return;
    setState(() => saving = true);
    final entry = this.entry, now = DateTime.now().toUtc().toIso8601String();
    try {
      final ids = books.map(pickId).toSet();
      final full = answer?.author ?? '';
      RecommendedBook named(RecommendedBook b) => chosenEntry(b, full, {
        for (final b in books)
          if (cycleOf(b).isNotEmpty) cycleOf(b),
      });
      var updated = entry == null || full.isEmpty ? entry : named(entry);
      final added = await widget.store.addMany(
        [
          for (final b in books)
            RecommendedBook(
              id: uuid.v4(),
              catalog: b,
              notes: '',
              // They join the folder and genres chosen for their author.
              categories: entry?.categories ?? const {},
              genres: entry?.genres,
              createdAt: now,
            ),
        ],
        // Opened from a book there is no record to rename.
        update: entry == null || entry.id.isEmpty || full.isEmpty
            ? const {}
            // The record as it is now: it may have changed meanwhile.
            : {entry.id: (live) => updated = named(live)},
      );
      this.entry = updated;
      if (entry != null && answer != null) {
        // The record took the full name: the answer must be found by it.
        await widget.store.saveWorks(_key(_author, _cycle), answer!.toJson());
      }
      selected.removeAll(ids);
      await _loadShelf();
      // Said in the bottom bar: a message over it would cover the button.
      if (mounted) setState(() => written += added);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _push(Widget page) async {
    await Navigator.push<Object?>(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (mounted) await _loadShelf();
  }

  Future<void> _open(CatalogBook book) async {
    if (widget.pick) return Navigator.pop(context, book);
    if (shelved.record(book) case final mine?) {
      return _push(
        RecommendationDetailPage(
          store: widget.store,
          book: mine,
          library: widget.library,
          progress: widget.progress,
        ),
      );
    }
    final action = await showBookPreview(context, book);
    if (!mounted) return;
    switch (action) {
      case BookPreviewAction.add:
        await _write([book]);
      case BookPreviewAction.edit:
        await _push(
          RecommendationEditor(store: widget.store, shelf: shelf!, found: book),
        );
        selected.remove(pickId(book));
      case null:
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final books = _books;
    final free = [
      for (final b in books)
        if (shelved.record(b) == null) b,
    ];
    final ticked = free.where((b) => selected.contains(pickId(b))).toList();
    final stale = entry == null && query.text.trim() != answeredQuery;
    // The books matter more than the panel that is no longer needed.
    final folded =
        !asking && !stale && books.isNotEmpty && (answer?.complete ?? true);
    final done = books.where((b) => _status(b).label == 'прочитано').length;
    final head = [
      if (entry == null)
        TextField(
          key: const ValueKey('ai-question'),
          controller: query,
          autofocus: widget.answer == null && widget.query.isEmpty,
          maxLength: 300,
          minLines: 1,
          maxLines: 3,
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {}),
          style: AppFonts.book(palette.text, size: 20),
          decoration: const InputDecoration(
            labelText: 'Что найти',
            hintText: 'Все книги Иггульдена по циклам',
            counterText: '',
          ),
        ),
      if (folded)
        Row(
          children: [
            Expanded(
              child: Text(
                [
                  if (entry == null)
                    answer!.author.isEmpty ? 'Ответ ИИ' : answer!.author,
                  'книг: ${books.length}',
                  if (done > 0) 'прочитано: $done',
                ].join(' · '),
                style: TextStyle(color: palette.muted),
              ),
            ),
            TextButton.icon(
              key: const ValueKey('ai-again'),
              onPressed: () => setState(() => asking = true),
              icon: const Icon(Icons.auto_awesome_outlined, size: 18),
              label: Text(answer == null ? 'Дополнить через ИИ' : 'Заново'),
            ),
          ],
        )
      else if (!loading)
        AiAskPanel(
          store: widget.store,
          // Other words are another question, not a continuation.
          answer: asking || stale ? null : answer,
          onRestart: () => setState(() => asking = true),
          onAnswer: _answered,
          request: _request,
          hint: entry == null
              ? 'Пишите как угодно: «все книги Иггульдена по циклам» или «про мужика, который застрял на Марсе».'
              : 'ИИ перечислит все книги ${_cycle.isEmpty ? 'автора' : 'цикла'} по порядку. Отметьте, что записать.',
        ),
      if (error != null)
        Text(
          error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      if (_cycle.isNotEmpty && _author.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('all-by-author'),
            onPressed: () => _push(
              RecommendationBooksPage(
                store: widget.store,
                library: widget.library,
                progress: widget.progress,
                entry: relatedEntry('author', _author, '', entry!.categories),
              ),
            ),
            icon: const Icon(Icons.person_outline, size: 18),
            label: Text('Все книги: $_author'),
          ),
        ),
      if (!widget.pick && free.length > 1)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('tick-all'),
            onPressed: () => setState(
              () => ticked.length == free.length
                  ? selected.clear()
                  : selected.addAll(free.map(pickId)),
            ),
            icon: const Icon(Icons.done_all, size: 18),
            label: Text(
              ticked.length == free.length ? 'Снять отметки' : 'Отметить все',
            ),
          ),
        ),
    ];
    return PepeSubpage(
      title: entry?.catalog.title ?? 'Спросить ИИ',
      subtitle: switch (entry?.kind) {
        'author' => 'Автор',
        'series' => ['Цикл', if (_author.isNotEmpty) _author].join(' · '),
        _ => null,
      },
      back: 'Рекомендации',
      section: PepeSection.recommendations,
      maxWidth: 1200,
      body: LayoutBuilder(
        builder: (context, c) {
          final pad = c.maxWidth >= 700 ? 28.0 : 16.0;
          return Column(
            children: [
              if (loading) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(pad, 8, pad, 8),
                      sliver: SliverList.list(
                        children: [
                          for (final w in head)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: w,
                            ),
                        ],
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(pad, 0, pad, 16),
                      sliver: SliverPickList(
                        books: books,
                        guesses: entry == null,
                        // With nothing left to add there is nothing to tick.
                        selected: widget.pick || free.isEmpty ? null : selected,
                        collapsed: collapsed,
                        record: shelved.record,
                        status: _status,
                        onChanged: () => setState(() {}),
                        onOpen: (b) => unawaited(_open(b)),
                      ),
                    ),
                  ],
                ),
              ),
              if (!widget.pick && (free.isNotEmpty || written > 0))
                Material(
                  color: palette.panel,
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(pad, 10, pad, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              [
                                if (written > 0) 'Добавлено: $written',
                                'Отмечено: ${ticked.length} из ${free.length}',
                              ].join(' · '),
                              style: TextStyle(
                                fontSize: 13,
                                color: palette.muted,
                              ),
                            ),
                          ),
                          FilledButton(
                            key: const ValueKey('books-add'),
                            onPressed: ticked.isEmpty || saving
                                ? null
                                : () => _write(ticked),
                            child: Text('Добавить ${ticked.length}'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  ({String label, bool strong}) _status(CatalogBook book) =>
      shelved.status(book, library: widget.library, progress: widget.progress);
}

/// An author or a cycle without a record of its own, to open its books.
RecommendedBook relatedEntry(
  String kind,
  String author,
  String cycle,
  Map<String, int?> categories,
) => RecommendedBook(
  id: '',
  kind: kind,
  catalog: CatalogBook(
    source: 'manual',
    sourceId: '',
    sourceUrl: '',
    data: {
      'title': kind == 'author' ? author : cycle,
      'authors': [if (kind != 'author' && author.isNotEmpty) author],
      if (kind == 'series') 'series': cycle,
    },
  ),
  notes: '',
  categories: categories,
  createdAt: '',
);
