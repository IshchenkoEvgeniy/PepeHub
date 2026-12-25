part of 'recommendations_page.dart';

/// Records without a genre, sorted in one go: the catalog suggests, the
/// user checks, nothing is written before «Сохранить».
class RecommendationOrganizePage extends StatefulWidget {
  final RecommendationStore store;
  final BookCatalog catalog;
  const RecommendationOrganizePage({
    super.key,
    required this.store,
    required this.catalog,
  });
  @override
  State<RecommendationOrganizePage> createState() =>
      _RecommendationOrganizePageState();
}

class _RecommendationOrganizePageState
    extends State<RecommendationOrganizePage> {
  RecommendationShelf? shelf;
  List<RecommendedBook> books = const [];
  final genres = <String, List<String>>{};

  /// Whom the catalog matched, or why there is no suggestion.
  final remarks = <String, String>{};
  final chosen = <String>{};
  bool running = false, stopping = false, saving = false;
  int done = 0;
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
      setState(() {
        shelf = next;
        books = next.books.where((b) => next.genresOf(b).isEmpty).toList();
      });
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  Future<void> _suggest() async {
    setState(() {
      running = true;
      stopping = false;
      done = 0;
      error = null;
    });
    var failures = 0;
    for (final book in books) {
      if (!mounted || stopping) break;
      if (!genres.containsKey(book.id)) {
        try {
          final hint = await widget.catalog.suggestGenres(book);
          failures = 0;
          if (!mounted) return;
          // A choice made while the catalog was answering stays.
          if (!genres.containsKey(book.id)) {
            final shelves = hint == null
                ? const <String>[]
                : cleanGenres(
                    genresFromSource(hint.genres)
                        .map((g) => shelf!.genreNames[g] ?? g),
                  );
            if (shelves.isEmpty) {
              remarks[book.id] = 'Каталог не знает жанр';
            } else {
              genres[book.id] = shelves;
              remarks[book.id] =
                  '${hint!.unsure ? 'Проверьте: ' : ''}${hint.matched}';
              if (!hint.unsure) chosen.add(book.id);
            }
          }
        } catch (e) {
          remarks[book.id] = 'Не удалось проверить';
          if (++failures >= 3) {
            error = 'Каталог не отвечает: ${describeError(e)}';
            break;
          }
        }
      }
      if (mounted) setState(() => done++);
    }
    if (mounted) setState(() => running = false);
  }

  Future<void> _pick(RecommendedBook book) async {
    final next = await pickGenres(
      context,
      shelf!,
      genres[book.id] ?? const <String>[],
    );
    if (next == null || !mounted) return;
    setState(() {
      genres[book.id] = next;
      next.isEmpty ? chosen.remove(book.id) : chosen.add(book.id);
    });
  }

  Future<void> _save() async {
    setState(() {
      saving = true;
      stopping = true;
    });
    try {
      await widget.store.editBooks(
        chosen,
        (b) => b.copyWith(genres: () => genres[b.id]),
      );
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
      title: 'Разложить по жанрам',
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          books.isEmpty
              ? 'У всех записей есть жанр.'
              : 'Без жанра: ${books.length}. Жанры можно подобрать по каталогу '
                    'в интернете или поставить самому: нажмите на запись.',
          style: TextStyle(fontSize: 13, height: 1.45, color: palette.muted),
        ),
        if (books.isNotEmpty) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const ValueKey('organize-suggest'),
            onPressed: saving
                ? null
                : running
                ? () => setState(() => stopping = true)
                : _suggest,
            icon: Icon(running ? Icons.stop : Icons.auto_awesome_outlined),
            label: Text(
              running
                  ? 'Остановить · $done из ${books.length}'
                  : 'Подобрать жанры',
            ),
          ),
        ],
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
    final own = genres[book.id] ?? const <String>[];
    final remark = remarks[book.id];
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
            onChanged: own.isEmpty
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
              ?remark,
            ].join(' · '),
            maxLines: 2,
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
