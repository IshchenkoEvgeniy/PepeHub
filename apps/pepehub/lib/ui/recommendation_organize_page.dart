part of 'recommendations_page.dart';

/// Genres and cycles for what was written down without them, in one request
/// to an AI assistant. Nothing is written before «Сохранить», and nothing
/// already filled in is changed.
class RecommendationOrganizePage extends StatefulWidget {
  final RecommendationStore store;
  const RecommendationOrganizePage({super.key, required this.store});
  @override
  State<RecommendationOrganizePage> createState() =>
      _RecommendationOrganizePageState();
}

class _RecommendationOrganizePageState
    extends State<RecommendationOrganizePage> {
  /// A longer list tends to break off in the answer.
  static const _atOnce = 60;
  RecommendationShelf? shelf;
  List<RecommendedBook> books = const [];
  final genres = <String, List<String>>{};
  final found = <String, CatalogBook>{};
  final chosen = <String>{};
  AiAnswer? answer;
  bool asking = false, saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final next = await widget.store.load();
      if (!mounted) return;
      bool bare(RecommendedBook b) => next.genresOf(b).isEmpty;
      setState(() {
        shelf = next;
        books = [
          ...next.books.where(bare),
          ...next.books.where(
            (b) => !bare(b) && b.isBook && cycleOf(b.catalog).isEmpty,
          ),
        ];
      });
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  List<RecommendedBook> get _asked => books.take(_atOnce).toList();

  void _answered(AiAnswer next) {
    final asked = _asked;
    setState(() {
      answer = next;
      asking = false;
      error = null;
      for (final card in next.books) {
        final n = card.data['line'];
        final book = n is int && n > 0 && n <= asked.length
            ? asked[n - 1]
            : asked
                  .where(
                    (b) =>
                        normalizedTitle(b.catalog.title) ==
                        normalizedTitle(card.title),
                  )
                  .firstOrNull;
        if (book == null) continue;
        found[book.id] = card;
        if (shelf!.genresOf(book).isEmpty && !genres.containsKey(book.id)) {
          final named = [
            for (final g in strings(card.data['genres']))
              shelf!.genreNames[g] ?? g,
          ];
          if (named.isNotEmpty) genres[book.id] = cleanGenres(named);
        }
        if (_hasNews(book)) chosen.add(book.id);
      }
    });
  }

  bool _hasNews(RecommendedBook b) =>
      genres.containsKey(b.id) || _cycle(b).isNotEmpty;

  /// The cycle the answer would add.
  String _cycle(RecommendedBook b) => !b.isBook || cycleOf(b.catalog).isNotEmpty
      ? ''
      : found[b.id] == null
      ? ''
      : cycleLabel(found[b.id]!);

  Future<void> _pick(RecommendedBook book) async {
    final next = await pickGenres(
      context,
      shelf!,
      genres[book.id] ?? shelf!.genresOf(book),
    );
    if (next == null || !mounted) return;
    setState(() {
      genres[book.id] = next;
      chosen.add(book.id);
    });
  }

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      await widget.store.editBooks(chosen, (b) {
        final card = found[b.id];
        final next = card == null
            ? b
            : b.withCatalog(filledFromAnswer(b.catalog, card, kind: b.kind));
        final picked = genres[b.id];
        return picked == null ? next : next.copyWith(genres: () => picked);
      });
      if (mounted) Navigator.pop(context);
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
    return PepeSubpage(
      title: 'Жанры и циклы',
      back: 'Рекомендации',
      section: PepeSection.recommendations,
      maxWidth: 900,
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(
            key: const ValueKey('organize-save'),
            onPressed: chosen.isEmpty || saving ? null : _save,
            child: Text('Сохранить: ${chosen.length}'),
          ),
        ),
      ),
      body: shelf == null
          ? Center(
              child: error == null
                  ? const CircularProgressIndicator()
                  : Text(error!),
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              itemCount: books.length + 1,
              itemBuilder: (_, i) =>
                  i == 0 ? _header(palette) : _row(palette, books[i - 1]),
            ),
    );
  }

  Widget _header(ShelfPalette palette) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (books.isEmpty)
          Text(
            'У всех записей есть жанр и цикл.',
            style: TextStyle(fontSize: 13, color: palette.muted),
          )
        else
          AiAskPanel(
            store: widget.store,
            answer: asking ? null : answer,
            onRestart: () => setState(() => asking = true),
            onAnswer: _answered,
            request: () => sortRequest([
              for (final b in _asked)
                (
                  kind: b.kind,
                  title: b.catalog.title,
                  author: b.catalog.authors.join(', '),
                ),
            ]),
            hint:
                'ИИ подскажет жанры и циклы для записей без них: ${books.length > _atOnce ? 'первые $_atOnce из ${books.length}' : books.length}. '
                'Проверьте и сохраните. Жанр можно поставить и самому: нажмите на запись.',
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    ),
  );

  Widget _row(ShelfPalette palette, RecommendedBook book) {
    final own = genres[book.id] ?? shelf!.genresOf(book);
    final cycle = _cycle(book);
    return Padding(
      key: ValueKey('organize:${book.id}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: palette.panel,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(4, 2, 14, 2),
          leading: Checkbox(
            value: chosen.contains(book.id),
            onChanged: !_hasNews(book)
                ? null
                : (on) => setState(
                    () => on! ? chosen.add(book.id) : chosen.remove(book.id),
                  ),
          ),
          title: Text(
            book.catalog.title,
            style: AppFonts.book(palette.text, size: 17),
          ),
          subtitle: Text(
            [
              recommendationKinds[book.kind]!,
              if (book.catalog.authors.isNotEmpty)
                book.catalog.authors.join(', '),
              if (cycle.isNotEmpty) cycle,
            ].join(' · '),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 150),
            child: Text(
              own.isEmpty ? 'Выбрать' : own.join(', '),
              textAlign: TextAlign.end,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: own.isEmpty ? palette.muted : palette.accent,
              ),
            ),
          ),
          onTap: () => _pick(book),
        ),
      ),
    );
  }
}
