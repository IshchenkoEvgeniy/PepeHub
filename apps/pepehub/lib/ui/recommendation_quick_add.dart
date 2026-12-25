part of 'recommendations_page.dart';

/// What the quick line ended with.
sealed class QuickAddResult {
  const QuickAddResult();
}

class QuickAddSaved extends QuickAddResult {
  final RecommendedBook book;
  const QuickAddSaved(this.book);
}

class QuickAddImport extends QuickAddResult {
  final String text;
  const QuickAddImport(this.text);
}

class QuickAddSearch extends QuickAddResult {
  final String text;
  const QuickAddSearch(this.text);
}

class QuickAddManual extends QuickAddResult {
  const QuickAddManual();
}

/// One line is enough: «Гиперион #на-отпуск». Folder, genre and where it was
/// seen are optional; an AI assistant can find the book or a whole list.
class RecommendationQuickAdd extends StatefulWidget {
  final RecommendationStore store;

  /// Text from another application to start from.
  final String? shared;
  const RecommendationQuickAdd({super.key, required this.store, this.shared});
  @override
  State<RecommendationQuickAdd> createState() => _RecommendationQuickAddState();
}

class _RecommendationQuickAddState extends State<RecommendationQuickAdd> {
  final line = TextEditingController();
  final seen = TextEditingController(), notes = TextEditingController();
  RecommendationShelf? shelf;

  /// What the user said it is; null follows the guess.
  String? kind;
  String guess = 'book';
  bool saving = false, more = false;
  String? error;
  String _looked = '';

  List<String>? genres;
  List<String> tags = const [];
  String? folder;

  @override
  void initState() {
    super.initState();
    unawaited(_loadShelf());
    line.addListener(_typed);
    if (widget.shared case final text?) {
      final note = sharedNote(text);
      seen.text = note.seen;
      notes.text = note.note;
      more = note.seen.isNotEmpty || note.note.isNotEmpty;
      line.text = note.line;
    }
  }

  @override
  void dispose() {
    line.dispose();
    seen.dispose();
    notes.dispose();
    super.dispose();
  }

  Future<void> _loadShelf() async {
    try {
      final next = await widget.store.load();
      if (mounted) setState(() => shelf = next);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  ({String text, List<String> tags}) get _note => parseQuickNote(line.text);

  /// Several pasted lines are a list, not one book.
  int get _lines =>
      line.text.split('\n').where((l) => l.trim().isNotEmpty).length;

  void _typed() {
    final text = _note.text;
    if (text == _looked) return setState(() {});
    _looked = text;
    setState(() {
      guess = _guess(text);
      error = null;
    });
  }

  /// «Желязны» and «Гиперион» look alike: a lone word is an author only when
  /// the shelf knows one of that name.
  String _guess(String text) {
    if (text.isEmpty) return 'book';
    final kind = quickEntry(text).kind;
    if (kind != 'author' || text.contains(' ')) return kind;
    final known =
        shelf?.books.any(
          (b) =>
              b.catalog.authors.any((a) => sameAuthor(a, text)) ||
              (b.kind == 'author' && sameAuthor(b.catalog.title, text)),
        ) ??
        false;
    return known ? 'author' : 'book';
  }

  String get _kind => kind ?? guess;

  Future<void> _save() async {
    final note = _note;
    if (saving || shelf == null) return;
    if (_lines > 1) return Navigator.pop(context, QuickAddImport(line.text));
    if (note.text.isEmpty) {
      return setState(() => error = 'Введите название, автора или серию');
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final entry = quickEntry(note.text).copyWith(kind: _kind);
      final current = await widget.store.load();
      final written = importedToRecommendation(
        entry,
        id: uuid.v4(),
        categories: {?folder: null},
        createdAt: DateTime.now().toUtc().toIso8601String(),
      );
      final book = RecommendedBook(
        id: written.id,
        kind: written.kind,
        catalog: written.catalog,
        categories: written.categories,
        createdAt: written.createdAt,
        notes: [
          written.notes,
          notes.text.trim(),
        ].where((s) => s.isNotEmpty).join('\n'),
        genres: genres,
        tags: cleanTags([...note.tags, ...tags]),
        seen: seen.text.trim(),
      );
      final repeated = importDuplicates([
        ImportedRecommendation(
          kind: book.kind,
          author: book.kind == 'author'
              ? book.catalog.title
              : book.catalog.authors.join(' '),
          title: book.kind == 'author' ? '' : book.catalog.title,
          line: '',
        ),
      ], current.books).single;
      if (repeated != null || await widget.store.addMany([book]) == 0) {
        throw StateError('«${book.catalog.title}» уже есть в списке');
      }
      if (mounted) Navigator.pop(context, QuickAddSaved(book));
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
    final several = _lines > 1;
    final written = _note.tags;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('quick-line'),
                controller: line,
                autofocus: true,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                style: AppFonts.book(palette.text, size: 20),
                decoration: const InputDecoration(
                  hintText: 'Гиперион #на-отпуск',
                  helperText: 'Книга, автор или серия. Теги через #',
                ),
              ),
              if (written.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    written.map((t) => '#$t').join('  '),
                    style: TextStyle(color: palette.accent),
                  ),
                ),
              const SizedBox(height: 10),
              if (several)
                Text(
                  'Это список, строк: $_lines. Его можно проверить перед записью.',
                  style: TextStyle(color: palette.muted),
                )
              else ...[
                Wrap(
                  spacing: 8,
                  children: [
                    for (final e in recommendationKinds.entries)
                      ChoiceChip(
                        key: ValueKey('quick-kind:${e.key}'),
                        label: Text(e.value),
                        showCheckmark: false,
                        selected: _kind == e.key,
                        onSelected: (_) => setState(() => kind = e.key),
                      ),
                  ],
                ),
                if (!more)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('quick-more'),
                      onPressed: () => setState(() => more = true),
                      icon: const Icon(Icons.expand_more),
                      label: const Text('Жанр, папка, где увидел'),
                    ),
                  )
                else if (shelf != null) ...[
                  const SizedBox(height: 12),
                  RecommendationLabelFields(
                    store: widget.store,
                    shelf: shelf!,
                    genres: genres ?? const [],
                    folder: folder,
                    tags: tags,
                    onGenres: (v) => setState(() => genres = v),
                    onTags: (v) => setState(() => tags = v),
                    onFolder: (v) {
                      setState(() => folder = v);
                      unawaited(_loadShelf());
                    },
                  ),
                  TextField(
                    key: const ValueKey('quick-seen'),
                    controller: seen,
                    decoration: const InputDecoration(labelText: 'Где увидел'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const ValueKey('quick-notes'),
                    controller: notes,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(labelText: 'Заметка'),
                  ),
                ],
              ],
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              FilledButton(
                key: const ValueKey('quick-save'),
                onPressed: saving || shelf == null ? null : _save,
                child: Text(several ? 'Проверить список' : 'Записать'),
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                key: const ValueKey('quick-search'),
                onPressed: () =>
                    Navigator.pop(context, QuickAddSearch(_note.text)),
                icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                label: const Text('Найти через ИИ'),
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  TextButton.icon(
                    key: const ValueKey('recommendation-import'),
                    onPressed: () =>
                        Navigator.pop(context, QuickAddImport(line.text)),
                    icon: const Icon(Icons.document_scanner_outlined),
                    label: const Text('Список или скриншот'),
                  ),
                  TextButton.icon(
                    key: const ValueKey('quick-manual'),
                    onPressed: () =>
                        Navigator.pop(context, const QuickAddManual()),
                    icon: const Icon(Icons.edit_note),
                    label: const Text('Вручную'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
