import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/repository.dart';
import '../diagnostics/user_message.dart';
import '../recommendations/book_sections.dart';
import '../recommendations/recommendation_genres.dart';
import '../recommendations/recommendation_groups.dart';
import '../recommendations/recommendation_import.dart';
import '../recommendations/recommendation_progress.dart';
import '../recommendations/ai_request.dart';
import '../recommendations/recommendation_library.dart';
import '../recommendations/recommendation_store.dart';
import 'library_cover_search.dart';
import 'recommendation_ai_panel.dart';
import 'library_archive_page.dart' show ShelfBookCover;
import 'pepe_widgets.dart';
import 'recommendation_import_page.dart';
import 'recommendation_labels.dart';
import 'recommendation_pick_list.dart';
import 'shelf_components.dart';

part 'recommendation_books_page.dart';
part 'recommendation_filter_sheet.dart';
part 'recommendation_organize_page.dart';
part 'recommendation_quick_add.dart';
part 'recommendations_page_views.dart';

/// «Рекомендации»: the books, authors and series written down to read some
/// day. Looks like the library, but its stacks are genres, folders and tags.
class RecommendationsPage extends StatefulWidget {
  final RecommendationStore store;
  final ShelfNavigation? navigation;

  /// Files a read book into the library.
  final Future<void> Function(RecommendedBook)? onCompleted;
  final LibraryLookup? library;
  final ProgressLookup? progress;

  /// Finds the files on this device; read after the list is on screen.
  final Future<FileLookup> Function()? files;
  final void Function(ShelfFile)? onOpenFile;
  const RecommendationsPage({
    super.key,
    required this.store,
    this.navigation,
    this.onCompleted,
    this.library,
    this.progress,
    this.files,
    this.onOpenFile,
    this.host,
    this.shared,
  });

  /// Exchange with the library folder and the covers.
  final RecommendationLibrary? host;

  /// Text shared from another application, to be written down.
  final ValueNotifier<String?>? shared;

  /// The form of a new recommendation is on screen.
  static bool get adding => _RecommendationsPageState._adding > 0;
  @override
  State<RecommendationsPage> createState() => _RecommendationsPageState();
}

class _RecommendationsPageState extends State<RecommendationsPage> {
  /// Grouping, order and grid or list, remembered between visits.
  static const viewKey = 'recommendations-view-v1';

  RecommendationIndex? index;
  RecommendationShelf? get shelf => index?.shelf;
  FileLookup? fileOf;
  String? error;

  var grouping = RecommendationGrouping.genre;
  var order = RecommendationOrder.newest;
  bool grid = true;
  var filter = const RecommendationFilter();
  final search = TextEditingController();
  String query = '';
  Timer? _searchTimer;
  final expanded = <String>{};

  /// Records ticked for a change of many at once; null outside that mode.
  Set<String>? selection;

  /// The record in the side panel of a wide window.
  String? selectedId;

  Object? _foundKey;
  List<RecommendedBook> _found = const [];
  List<RecommendationGroup> _groups = const [];

  /// Cycles of the open stacks, laid out once per change of the list.
  final _sections = <String, List<BookSection<RecommendedBook>>>{};

  /// Closed cycles, by their section.
  final closed = <String>{};

  void _update(VoidCallback change) => setState(change);

  @override
  void initState() {
    super.initState();
    widget.store.repository.externalChanges.addListener(_load);
    widget.host?.addListener(_load);
    widget.shared?.addListener(_takeShared);
    unawaited(_loadView());
    unawaited(_load().then((_) => _takeShared()));
    unawaited(_loadFiles());
    // A folder may have been connected since the start.
    unawaited(widget.host?.reload());
  }

  @override
  void didUpdateWidget(RecommendationsPage old) {
    super.didUpdateWidget(old);
    if (!identical(old.progress, widget.progress) && shelf != null) {
      index = _indexOf(shelf!);
    }
  }

  @override
  void dispose() {
    widget.store.repository.externalChanges.removeListener(_load);
    widget.host?.removeListener(_load);
    widget.shared?.removeListener(_takeShared);
    _searchTimer?.cancel();
    search.dispose();
    super.dispose();
  }

  void _takeShared() {
    final text = widget.shared?.value;
    if (text == null || !mounted || shelf == null) return;
    widget.shared!.value = null;
    // An assistant's answer brought back after its window was closed.
    final answer = parseAiAnswer(text);
    unawaited(answer == null ? _add(shared: text) : _books(answer: answer));
  }

  ShelfFile? _file(RecommendedBook b) =>
      b.isBook ? fileOf?.call(b.catalog.title, b.catalog.authors) : null;

  RecommendationIndex _indexOf(RecommendationShelf shelf) =>
      RecommendationIndex(
        shelf,
        isRead: (b) =>
            b.isBook &&
            widget.progress?.call(b.catalog.title, b.catalog.authors) ==
                ReadingProgress.done,
        hasFile: (b) => _file(b) != null,
      );

  Future<void> _load() async {
    try {
      final next = await widget.store.load();
      if (!mounted) return;
      setState(() {
        index = _indexOf(next);
        error = null;
        final ids = {for (final b in next.books) b.id};
        selection?.retainAll(ids);
        if (!ids.contains(selectedId)) selectedId = null;
        // A folder deleted on this screen must not keep hiding everything.
        final folders = {'', for (final c in next.categories) c.id};
        if (!folders.containsAll(filter.folders)) {
          filter = filter.copyWith(
            folders: filter.folders.intersection(folders),
          );
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  Future<void> _loadFiles() async {
    try {
      final next = await widget.files?.call();
      if (next == null || !mounted) return;
      setState(() {
        fileOf = next;
        if (shelf != null) index = _indexOf(shelf!);
      });
    } catch (_) {
      // Without the files only the «Есть файл» marks are missing.
    }
  }

  Future<void> _loadView() async {
    final raw = await widget.store.repository.meta(viewKey);
    if (raw == null || !mounted) return;
    try {
      final saved = jsonDecode(raw);
      if (saved is! Map) return;
      setState(() {
        grouping =
            RecommendationGrouping.values.asNameMap()[saved['grouping']] ??
            grouping;
        order = RecommendationOrder.values.asNameMap()[saved['order']] ?? order;
        if (saved['grid'] is bool) grid = saved['grid'] as bool;
      });
    } on FormatException {
      // A damaged preference must not prevent the list from opening.
    }
  }

  void _changeView(VoidCallback change) {
    setState(change);
    unawaited(
      widget.store.repository.setMeta(
        viewKey,
        jsonEncode({
          'grouping': grouping.name,
          'order': order.name,
          'grid': grid,
        }),
      ),
    );
  }

  /// A search or a narrowing filter shows its finds at once, not in stacks.
  bool get flat =>
      grouping == RecommendationGrouping.all ||
      query.trim().isNotEmpty ||
      filter.narrows;

  void _find(RecommendationIndex index) {
    final key = (index, filter, query, order, grouping);
    if (key == _foundKey) return;
    _foundKey = key;
    _sections.clear();
    _found = index.find(filter: filter, query: query, order: order);
    _groups = flat
        ? const []
        : index.group(
            _found,
            grouping,
            byName: order == RecommendationOrder.title,
            emptyFolders: true,
          );
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<bool> _action(Future<void> Function() action) async {
    try {
      await action();
      if (mounted) await _load();
      return true;
    } catch (e) {
      if (mounted) _message(describeError(e));
      return false;
    }
  }

  Future<T?> _push<T>(Widget page) async {
    final result = await Navigator.push<T>(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (mounted) await _load();
    unawaited(widget.host?.fetchCovers());
    return result;
  }

  Future<void> _open(RecommendedBook book) => _push<void>(
    RecommendationDetailPage(
      store: widget.store,
      book: book,
      library: widget.library,
      progress: widget.progress,
      fileOf: fileOf,
      onOpenFile: widget.onOpenFile,
      onCompleted: widget.onCompleted,
    ),
  );

  Future<void> _edit({RecommendedBook? book, CatalogBook? found}) =>
      _push<void>(
        RecommendationEditor(
          store: widget.store,
          shelf: shelf!,
          book: book,
          found: found,
        ),
      );

  Future<void> _expand(RecommendedBook entry) => _books(entry: entry);

  /// The assistant's page. What was written down there can be seen at once
  /// where it now stands.
  Future<void> _books({
    String query = '',
    AiAnswer? answer,
    RecommendedBook? entry,
  }) async {
    final before = {for (final b in shelf!.books) b.id};
    await _push<void>(
      RecommendationBooksPage(
        store: widget.store,
        query: query,
        answer: answer,
        entry: entry,
        library: widget.library,
        progress: widget.progress,
      ),
    );
    if (!mounted) return;
    final added = shelf!.books.where((b) => !before.contains(b.id)).toList();
    if (added.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Добавлено: ${added.length}'),
        persist: false,
        action: SnackBarAction(
          label: 'Показать',
          onPressed: () {
            if (!mounted) return;
            _changeView(() {
              grouping = RecommendationGrouping.author;
              _searchTimer?.cancel();
              search.clear();
              this.query = '';
              filter = const RecommendationFilter();
              expanded
                ..clear()
                ..addAll([
                  for (final g in index!.group(
                    added,
                    RecommendationGrouping.author,
                  ))
                    g.key,
                ]);
            });
          },
        ),
      ),
    );
  }

  Future<void> _complete(RecommendedBook book) async {
    await widget.onCompleted?.call(book);
    if (mounted) await _load();
  }

  static int _adding = 0;

  Future<void> _add({String? shared}) async {
    _adding++;
    final result = await showModalBottomSheet<QuickAddResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) =>
          RecommendationQuickAdd(store: widget.store, shared: shared),
    ).whenComplete(() => _adding--);
    if (!mounted || result == null) return;
    switch (result) {
      case QuickAddSaved(:final book):
        await _load();
        if (!mounted) return;
        _message('Записано: ${book.catalog.title}');
      case QuickAddImport(:final text):
        final added = await _push<int>(
          RecommendationImportPage(store: widget.store, initialText: text),
        );
        if (mounted && added != null) {
          _message(
            added == 0
                ? 'Ничего не добавлено: всё уже записано'
                : 'Добавлено: $added',
          );
        }
      case QuickAddSearch(:final text):
        await _books(query: text);
      case QuickAddManual():
        await _edit();
    }
  }

  Future<void> _organize() =>
      _push<void>(RecommendationOrganizePage(store: widget.store));

  Future<void> _copyJson() async {
    await Clipboard.setData(
      ClipboardData(
        text: const JsonEncoder.withIndent('  ').convert(shelf!.toJson()),
      ),
    );
    if (mounted) _message('Копия рекомендаций в буфере обмена (JSON)');
  }

  Future<void> _openFilter() async {
    final next = await showModalBottomSheet<RecommendationFilter>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) => RecommendationFilterSheet(
        index: index!,
        initial: filter,
        query: query,
      ),
    );
    if (next != null && mounted) setState(() => filter = next);
  }

  Future<void> _delete(Set<String> ids) async {
    final only = ids.length == 1
        ? shelf!.books.where((b) => b.id == ids.single).firstOrNull
        : null;
    final sure = await confirmRecommendation(
      context,
      only == null
          ? 'Удалить записи: ${ids.length}?'
          : 'Удалить «${only.catalog.title}»?',
      'Заметки к ним тоже удалятся. Библиотека и файлы не изменятся.',
    );
    if (!sure || !mounted) return;
    final done = await _action(() => widget.store.deleteBooks(ids));
    if (done && mounted) setState(() => selection = null);
  }

  Future<void> _bookMenu(RecommendedBook book, String value) async {
    switch (value) {
      case 'open':
        await _open(book);
      case 'file':
        if (_file(book) case final file?) widget.onOpenFile?.call(file);
      case 'works':
        await _expand(book);
      case 'genres':
        await _changeGenres([book]);
      case 'folder':
        await _changeFolder([book]);
      case 'tags':
        await _changeTags([book]);
      case 'edit':
        await _edit(book: book);
      case 'finished':
        await _complete(book);
      case 'read':
        await _action(
          () => widget.store.editBooks([
            book.id,
          ], (b) => b.copyWith(read: !book.read)),
        );
      case 'select':
        setState(() => (selection ??= {}).add(book.id));
      case 'delete':
        await _delete({book.id});
    }
  }

  /// Ticks shared by all the records are changed for all; what only some
  /// have stays with them.
  static List<String> _merge(
    List<String> own,
    Set<String> common,
    List<String> picked,
  ) => [
    for (final v in own)
      if (!common.contains(v) || picked.contains(v)) v,
    for (final v in picked)
      if (!own.contains(v)) v,
  ];

  static Set<String> _common(Iterable<List<String>> lists) =>
      lists.map((l) => l.toSet()).reduce((a, b) => a.intersection(b));

  Future<void> _changeGenres(List<RecommendedBook> books) async {
    if (books.isEmpty) return;
    final shelf = this.shelf!;
    final common = _common(books.map(shelf.genresOf));
    final picked = await pickGenres(context, shelf, common);
    if (picked == null) return;
    await _action(
      () => widget.store.editBooks(
        books.map((b) => b.id),
        (b) =>
            b.copyWith(genres: () => _merge(shelf.genresOf(b), common, picked)),
      ),
    );
  }

  Future<void> _changeTags(List<RecommendedBook> books) async {
    if (books.isEmpty) return;
    final common = _common(books.map((b) => b.tags));
    final picked = await pickTags(context, shelf!, common);
    if (picked == null) return;
    await _action(
      () => widget.store.editBooks(
        books.map((b) => b.id),
        (b) => b.copyWith(tags: _merge(b.tags, common, picked)),
      ),
    );
  }

  Future<void> _changeFolder(List<RecommendedBook> books) async {
    if (books.isEmpty) return;
    final current = books.map((b) => b.folder).toSet();
    final picked = await pickFolder(
      context,
      widget.store,
      current: current.length == 1 ? current.single : null,
    );
    if (picked == null) return;
    await _action(
      () => widget.store.editBooks(
        books.map((b) => b.id),
        (b) => b.copyWith(folder: () => picked.id),
      ),
    );
  }

  Future<void> _newFolder() async {
    final name = await askRecommendationName(context, 'Новая папка');
    if (name == null) return;
    await _action(() => widget.store.saveCategory(name));
  }

  Future<void> _groupMenu(RecommendationGroup group, String value) async {
    final store = widget.store;
    final what = switch (group.grouping) {
      RecommendationGrouping.folder => 'папку',
      RecommendationGrouping.tag => 'тег',
      _ => 'жанр',
    };
    switch (value) {
      case 'select':
        setState(() => (selection ??= {}).addAll(group.books.map((b) => b.id)));
      case 'works':
        await _expand(relatedEntry('author', group.name, '', const {}));
      case 'rename':
        final name = await askRecommendationName(
          context,
          'Переименовать $what',
          initial: group.name,
          hint: group.grouping == RecommendationGrouping.folder
              ? null
              : 'Если такое название уже есть, записи объединятся',
        );
        if (name == null) return;
        await _action(
          () => switch (group.grouping) {
            RecommendationGrouping.folder => store.saveCategory(
              name,
              id: group.key,
            ),
            RecommendationGrouping.tag => store.renameTag(group.key, name),
            _ => store.renameGenre(group.key, name),
          },
        );
      case 'remove':
        final sure = await confirmRecommendation(
          context,
          'Удалить $what «${group.name}»?',
          'Сами записи останутся.',
        );
        if (!sure) return;
        await _action(
          () => switch (group.grouping) {
            RecommendationGrouping.folder => store.deleteCategory(group.key),
            RecommendationGrouping.tag => store.renameTag(group.key, ''),
            _ => store.renameGenre(group.key, ''),
          },
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final actions = [
      IconButton(
        key: const ValueKey('recommendation-add'),
        tooltip: 'Записать',
        onPressed: shelf == null ? null : _add,
        icon: const Icon(Icons.add_circle_outline),
      ),
      PopupMenuButton<String>(
        tooltip: 'Ещё',
        enabled: shelf != null,
        onSelected: (value) => switch (value) {
          'organize' => _organize(),
          'folder' => _newFolder(),
          'select' => Future.sync(() => setState(() => selection = {})),
          _ => _copyJson(),
        },
        itemBuilder: (_) => const [
          PopupMenuItem(
            value: 'organize',
            child: Text('Жанры и циклы через ИИ'),
          ),
          PopupMenuItem(value: 'folder', child: Text('Новая папка')),
          PopupMenuItem(value: 'select', child: Text('Выбрать несколько')),
          PopupMenuItem(value: 'copy', child: Text('Копировать всё (JSON)')),
        ],
      ),
    ];
    final body = LayoutBuilder(
      builder: (context, c) => _content(context, c.maxWidth),
    );
    final bar = selection == null ? null : _selectionBar();
    if (widget.navigation == null) {
      return PepeSubpage(
        title: 'Рекомендации',
        section: PepeSection.recommendations,
        actions: actions,
        maxWidth: 1800,
        bottomNavigationBar: bar,
        body: body,
      );
    }
    return ShelfShell(
      title: 'Рекомендации',
      navigation: widget.navigation!,
      actions: actions,
      bottomNavigationBar: bar,
      body: body,
    );
  }
}

/// «1 запись», «3 записи», «12 записей».
String recommendationCount(int n) {
  final tens = n % 100, ones = n % 10;
  final word = tens >= 11 && tens <= 14
      ? 'записей'
      : ones == 1
      ? 'запись'
      : ones >= 2 && ones <= 4
      ? 'записи'
      : 'записей';
  return '$n $word';
}

/// A record in full. Genres, folder and tags change by a tap; the rest is
/// changed in the editor.
class RecommendationDetails extends StatelessWidget {
  final RecommendationStore store;
  final RecommendationShelf shelf;
  final RecommendedBook book;
  final ShelfFile? file;
  final void Function(ShelfFile)? onOpenFile;
  final Future<void> Function() onChanged;
  final VoidCallback? onEdit, onWorks, onCompleted, onClose;
  final bool compact;
  const RecommendationDetails({
    super.key,
    required this.store,
    required this.shelf,
    required this.book,
    required this.onChanged,
    this.file,
    this.onOpenFile,
    this.onEdit,
    this.onWorks,
    this.onCompleted,
    this.onClose,
    this.compact = false,
  });

  Future<void> _change(
    BuildContext context,
    RecommendedBook Function(RecommendedBook) change,
  ) async {
    try {
      await store.editBooks([book.id], change);
      await onChanged();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final description = '${book.catalog.data['description'] ?? ''}'.trim();
    Widget remark(String label, String text) => Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PepeCaption(label),
          const SizedBox(height: 6),
          SelectableText(
            text,
            style: TextStyle(fontSize: 13.5, height: 1.45, color: palette.text),
          ),
        ],
      ),
    );
    return PepePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (onClose != null)
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: 'Закрыть',
                visualDensity: VisualDensity.compact,
                onPressed: onClose,
                icon: const Icon(Icons.close, size: 18),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RecommendationCover(
                book,
                width: compact ? 80 : 96,
                height: compact ? 120 : 144,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.catalog.title,
                      style: AppFonts.book(palette.text, size: 21),
                    ),
                    if (book.catalog.authors.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          book.catalog.authors.join(', '),
                          style: TextStyle(fontSize: 13, color: palette.muted),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Text(
                      [
                        recommendationKinds[book.kind]!,
                        if (book.isBook && cycleOf(book.catalog).isNotEmpty)
                          cycleLabel(book.catalog),
                        book.catalog.sourceLabel,
                      ].join(' · '),
                      style: TextStyle(fontSize: 12, color: palette.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          RecommendationLabelFields(
            store: store,
            shelf: shelf,
            genres: shelf.genresOf(book),
            folder: book.folder,
            tags: book.tags,
            onGenres: (v) =>
                _change(context, (b) => b.copyWith(genres: () => v)),
            onFolder: (v) =>
                _change(context, (b) => b.copyWith(folder: () => v)),
            onTags: (v) => _change(context, (b) => b.copyWith(tags: v)),
          ),
          if (book.seen.isNotEmpty) remark('Где увидел', book.seen),
          if (book.notes.isNotEmpty) remark('Заметка', book.notes),
          if (description.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              description,
              maxLines: compact ? 9 : null,
              overflow: compact ? TextOverflow.ellipsis : TextOverflow.visible,
              style: TextStyle(fontSize: 13, height: 1.5, color: palette.text),
            ),
          ],
          const SizedBox(height: 18),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (file != null && onOpenFile != null)
                FilledButton.icon(
                  key: const ValueKey('recommendation-open-file'),
                  onPressed: () => onOpenFile!(file!),
                  icon: Icon(
                    file!.audio
                        ? Icons.headphones_outlined
                        : Icons.menu_book_outlined,
                  ),
                  label: Text(file!.audio ? 'Слушать' : 'Читать'),
                ),
              if (onWorks != null)
                OutlinedButton(
                  key: const ValueKey('recommendation-works'),
                  onPressed: onWorks,
                  child: Text(
                    book.kind == 'author' ? 'Книги автора' : 'Книги цикла',
                  ),
                ),
              if (onEdit != null)
                OutlinedButton(
                  key: const ValueKey('recommendation-edit'),
                  onPressed: onEdit,
                  child: const Text('Изменить'),
                ),
              if (onCompleted != null)
                OutlinedButton(
                  key: const ValueKey('recommendation-completed'),
                  onPressed: onCompleted,
                  child: const Text('Уже прочитал'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class RecommendationDetailPage extends StatefulWidget {
  final RecommendationStore store;
  final RecommendedBook book;
  final LibraryLookup? library;
  final ProgressLookup? progress;
  final FileLookup? fileOf;
  final void Function(ShelfFile)? onOpenFile;
  final Future<void> Function(RecommendedBook)? onCompleted;
  const RecommendationDetailPage({
    super.key,
    required this.store,
    required this.book,
    this.library,
    this.progress,
    this.fileOf,
    this.onOpenFile,
    this.onCompleted,
  });
  @override
  State<RecommendationDetailPage> createState() =>
      _RecommendationDetailPageState();
}

class _RecommendationDetailPageState extends State<RecommendationDetailPage> {
  late RecommendedBook book = widget.book;
  RecommendationShelf? shelf;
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
      final live = next.books.where((b) => b.id == book.id).firstOrNull;
      setState(() {
        shelf = next;
        error = live == null ? 'Запись удалена' : null;
        if (live != null) book = live;
      });
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  Future<void> _push(Widget page) async {
    // Two quick taps must not open two editors.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await Navigator.push<Object?>(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (mounted) await _load();
  }

  Future<void> _works(RecommendedBook entry) => _push(
    RecommendationBooksPage(
      store: widget.store,
      library: widget.library,
      progress: widget.progress,
      entry: entry,
    ),
  );

  /// Opens the books of the book's author, or of its cycle.
  Future<void> _openRelated(String kind) => _works(
    relatedEntry(
      kind,
      book.catalog.authors.firstOrNull ?? '',
      cycleOf(book.catalog),
      // Books added from here join the book's own folder.
      book.categories,
    ),
  );

  Future<void> _delete() async {
    final sure = await confirmRecommendation(
      context,
      'Удалить «${book.catalog.title}»?',
      'Заметка тоже удалится. Библиотека и файлы не изменятся.',
    );
    if (!sure || !mounted) return;
    try {
      await widget.store.deleteBook(book.id);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final shelf = this.shelf;
    final completed = widget.onCompleted;
    return PepeSubpage(
      title: recommendationKinds[book.kind]!,
      back: 'Рекомендации',
      section: PepeSection.recommendations,
      maxWidth: 860,
      actions: [
        IconButton(
          tooltip: 'Удалить запись',
          onPressed: shelf == null || error != null ? null : _delete,
          icon: const Icon(Icons.delete_outline),
        ),
      ],
      body: error != null
          ? Center(child: Text(error!))
          : shelf == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                RecommendationDetails(
                  store: widget.store,
                  shelf: shelf,
                  book: book,
                  file: book.isBook
                      ? widget.fileOf?.call(
                          book.catalog.title,
                          book.catalog.authors,
                        )
                      : null,
                  onOpenFile: widget.onOpenFile,
                  onChanged: _load,
                  onWorks: book.isBook ? null : () => _works(book),
                  onCompleted: completed == null || !book.isBook
                      ? null
                      : () async {
                          await completed(book);
                          if (mounted) await _load();
                        },
                  onEdit: () => _push(
                    RecommendationEditor(
                      store: widget.store,
                      shelf: shelf,
                      book: book,
                    ),
                  ),
                ),
                if (book.isBook && book.catalog.authors.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (cycleOf(book.catalog).isNotEmpty)
                        OutlinedButton.icon(
                          key: const ValueKey('recommendation-open-series'),
                          onPressed: () => _openRelated('series'),
                          icon: const Icon(Icons.collections_bookmark_outlined),
                          label: Text('Цикл «${cycleOf(book.catalog)}»'),
                        ),
                      OutlinedButton.icon(
                        key: const ValueKey('recommendation-open-author'),
                        onPressed: () => _openRelated('author'),
                        icon: const Icon(Icons.person_outline),
                        label: Text('Все книги: ${book.catalog.authors.first}'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
    );
  }
}

class RecommendationEditor extends StatefulWidget {
  final RecommendationStore store;
  final RecommendationShelf shelf;
  final RecommendedBook? book;
  final CatalogBook? found;
  const RecommendationEditor({
    super.key,
    required this.store,
    required this.shelf,
    this.book,
    this.found,
  });
  @override
  State<RecommendationEditor> createState() => _RecommendationEditorState();
}

class _RecommendationEditorState extends State<RecommendationEditor> {
  final form = GlobalKey<FormState>();
  final controllers = <String, TextEditingController>{};
  final listValues = <String, List<String>>{};
  late RecommendationShelf shelf = widget.shelf;
  late String kind = widget.book?.kind ?? 'book';

  /// Null while the genres are the source's.
  late List<String>? genres = widget.book?.genres;
  late String? folder = widget.book?.folder;
  late List<String> tags = widget.book?.tags ?? const [];
  late String? cover = widget.book?.cover;
  late String coverFrom = widget.book?.coverFrom ?? '';
  late CatalogBook catalog;
  bool busy = false;
  String? error;
  static const listFields = {'authors', 'genres', 'tags', 'isbn'};
  static const fields = {
    'title': 'Название',
    'authors': 'Авторы',
    'description': 'Аннотация',
    'genres': 'Жанры источника',
    'tags': 'Теги источника',
    'series': 'Цикл / серия',
    'subseries': 'Подцикл',
    'seriesNumber': 'Номер в цикле',
    'publicationDate': 'Дата / год издания',
    'publisher': 'Издатель',
    'language': 'Язык',
    'pages': 'Страницы в выбранном издании',
    'isbn': 'ISBN',
    'coverUrl': 'Обложка (HTTPS-ссылка)',
  };
  @override
  void initState() {
    super.initState();
    catalog =
        widget.book?.catalog ??
        widget.found ??
        const CatalogBook(
          source: 'manual',
          sourceId: '',
          sourceUrl: '',
          data: {},
        );
    for (final key in fields.keys) {
      if (listFields.contains(key)) {
        listValues[key] = strings(catalog.data[key]);
      }
      controllers[key] = TextEditingController(
        text: listFields.contains(key)
            ? strings(catalog.data[key]).join(', ')
            : key == 'seriesNumber'
            ? '${cycleNumber(catalog) ?? ''}'
            : '${catalog.data[key] ?? ''}',
      );
    }
    controllers['notes'] = TextEditingController(
      text: widget.book?.notes ?? '',
    );
    controllers['seen'] = TextEditingController(text: widget.book?.seen ?? '');
  }

  @override
  void dispose() {
    for (final c in controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _findCover() async {
    final chosen = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => LibraryCoverSearch.of(
          covers: widget.store.covers,
          query: [
            controllers['title']!.text,
            if (kind != 'author') controllers['authors']!.text,
          ].join(' ').trim(),
        ),
      ),
    );
    if (!mounted || chosen == null) return;
    setState(() {
      cover = chosen;
      // A picture chosen by hand has no link that could replace it.
      coverFrom = '';
      controllers['coverUrl']!.clear();
    });
  }

  /// The cover as it will be saved.
  Widget _coverRow() {
    final link = safeWebUrl(controllers['coverUrl']!.text.trim());
    final preview = RecommendedBook(
      id: '',
      catalog: catalog.withData({
        'title': controllers['title']!.text,
        'coverUrl': link,
      }),
      notes: '',
      categories: const {},
      createdAt: '',
      cover: cover,
      coverFrom: coverFrom,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          RecommendationCover(preview, width: 56, height: 84),
          const SizedBox(width: 14),
          OutlinedButton.icon(
            key: const ValueKey('recommendation-find-cover'),
            onPressed: busy ? null : _findCover,
            icon: const Icon(Icons.image_search, size: 18),
            label: const Text('Найти обложку'),
          ),
        ],
      ),
    );
  }

  Future<void> _lookup() async {
    final found = await Navigator.push<CatalogBook>(
      context,
      MaterialPageRoute(
        builder: (_) => RecommendationBooksPage(
          store: widget.store,
          query: [
            controllers['title']!.text.trim(),
            controllers['authors']!.text.trim(),
          ].where((s) => s.isNotEmpty).join(', '),
          pick: true,
        ),
      ),
    );
    if (!mounted || found == null) return;
    setState(() {
      for (final key in fields.keys) {
        if (controllers[key]!.text.trim().isEmpty) {
          controllers[key]!.text = listFields.contains(key)
              ? strings(found.data[key]).join(', ')
              : '${found.data[key] ?? ''}';
          if (listFields.contains(key)) {
            listValues[key] = strings(found.data[key]);
          }
        }
      }
      catalog = catalog.withData({
        ...found.data,
        ...filledFields(catalog.data),
      });
    });
  }

  Future<void> _save() async {
    if (busy) return;
    if (!form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final data = {...catalog.data};
      for (final entry in controllers.entries.where(
        (e) => fields.containsKey(e.key),
      )) {
        final value = entry.value.text.trim();
        data[entry.key] = listFields.contains(entry.key)
            ? value == (listValues[entry.key] ?? []).join(', ')
                  ? listValues[entry.key] ?? <String>[]
                  : value
                        .split(RegExp(r'[,;\n]'))
                        .map((s) => s.trim())
                        .where((s) => s.isNotEmpty)
                        .toSet()
                        .toList()
            : entry.key == 'pages'
            ? int.tryParse(value)
            : value;
      }
      if (kind == 'series') data['series'] = data['title'];
      data['seriesIndex'] = num.tryParse('${data['seriesNumber']}');
      // A cover found in the background while the card was open stays,
      // unless another one was chosen here.
      final before = widget.book;
      if (before != null &&
          cover == before.cover &&
          '${data['coverUrl'] ?? ''}' ==
              '${before.catalog.data['coverUrl'] ?? ''}') {
        final live = (await widget.store.load()).books
            .where((b) => b.id == before.id)
            .firstOrNull;
        if (live != null) {
          data['coverUrl'] = live.catalog.data['coverUrl'];
          cover = live.cover;
          coverFrom = live.coverFrom;
        }
      }
      await widget.store.saveBook(
        RecommendedBook(
          id: widget.book?.id ?? uuid.v4(),
          catalog: catalog.withData(data),
          notes: controllers['notes']!.text,
          createdAt:
              widget.book?.createdAt ??
              DateTime.now().toUtc().toIso8601String(),
          categories: {?folder: null},
          kind: kind,
          genres: genres,
          tags: tags,
          seen: controllers['seen']!.text.trim(),
          read: widget.book?.read ?? false,
          cover: cover,
          coverFrom: coverFrom,
        ),
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _field(String key) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextFormField(
      key: ValueKey('recommendation-$key'),
      controller: controllers[key],
      enabled: !busy,
      minLines: key == 'description' ? 3 : 1,
      maxLines: key == 'description'
          ? 8
          : key == 'title'
          ? 3
          : 1,
      keyboardType: key == 'pages' ? TextInputType.number : null,
      decoration: InputDecoration(
        labelText: key == 'title' && kind == 'author' ? 'Имя' : fields[key],
        helperMaxLines: 3,
        helperText: listFields.contains(key)
            ? 'Через запятую или с новой строки'
            : null,
      ),
      validator: (value) {
        final text = value?.trim() ?? '';
        if (key == 'title' && text.isEmpty) return 'Введите название';
        if (key == 'coverUrl' && text.isNotEmpty && safeWebUrl(text) == null) {
          return 'Введите общедоступную HTTPS-ссылку';
        }
        if (key == 'pages' &&
            text.isNotEmpty &&
            (int.tryParse(text) == null || int.parse(text) < 1)) {
          return 'Введите положительное число страниц';
        }
        return null;
      },
    ),
  );
  @override
  Widget build(BuildContext context) {
    final main = PepePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (kind == 'book')
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: busy ? null : _lookup,
                icon: const Icon(Icons.auto_awesome_outlined),
                label: const Text('Заполнить через ИИ'),
              ),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              for (final e in recommendationKinds.entries)
                ChoiceChip(
                  key: ValueKey('recommendation-kind:${e.key}'),
                  label: Text(e.value),
                  showCheckmark: false,
                  selected: kind == e.key,
                  onSelected: busy ? null : (_) => setState(() => kind = e.key),
                ),
            ],
          ),
          const SizedBox(height: 14),
          _field('title'),
          // Authors are shown by their initials.
          if (kind != 'author' && widget.store.covers != null) _coverRow(),
          if (kind != 'author') _field('authors'),
          _field('description'),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Другие сведения о книге'),
              children: [
                for (final key in fields.keys.where(
                  (k) => !{'title', 'authors', 'description'}.contains(k),
                ))
                  _field(key),
                if (catalog.data['textLength'] != null)
                  ListTile(
                    title: const Text('Объём текста'),
                    subtitle: Text('${catalog.data['textLength']} знаков'),
                  ),
                if (catalog.data['publicationFinished'] is bool)
                  ListTile(
                    title: const Text('Публикация автора'),
                    subtitle: Text(
                      catalog.data['publicationFinished'] == true
                          ? 'Завершена'
                          : 'Продолжается',
                    ),
                  ),
                if (catalog.data['shortDescription'] != null)
                  Text('${catalog.data['shortDescription']}'),
                if (catalog.data['firstPublicationYear'] != null)
                  ListTile(
                    title: const Text('Первое издание произведения'),
                    subtitle: Text('${catalog.data['firstPublicationYear']}'),
                  ),
                if (catalog.data['publicationCompletedAt'] != null)
                  ListTile(
                    title: const Text('Завершение публикации автором'),
                    subtitle: Text('${catalog.data['publicationCompletedAt']}'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    final mine = PepePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PepeHeading('Куда положить'),
          const SizedBox(height: 12),
          RecommendationLabelFields(
            store: widget.store,
            shelf: shelf,
            genres:
                genres ??
                cleanGenres(
                  genresFromSource(
                    controllers['genres']!.text.split(RegExp(r'[,;\n]')),
                  ).map((g) => shelf.genreNames[g] ?? g),
                ),
            folder: folder,
            tags: tags,
            onGenres: (v) => setState(() => genres = v),
            onTags: (v) => setState(() => tags = v),
            onFolder: (v) async {
              final next = await widget.store.load();
              if (mounted) {
                setState(() {
                  shelf = next;
                  folder = v;
                });
              }
            },
          ),
          const SizedBox(height: 14),
          TextFormField(
            key: const ValueKey('recommendation-seen'),
            controller: controllers['seen'],
            enabled: !busy,
            decoration: const InputDecoration(
              labelText: 'Где увидел или кто посоветовал',
            ),
          ),
          const SizedBox(height: 14),
          TextFormField(
            key: const ValueKey('recommendation-notes'),
            controller: controllers['notes'],
            enabled: !busy,
            minLines: 3,
            maxLines: 12,
            decoration: const InputDecoration(labelText: 'Заметка'),
          ),
        ],
      ),
    );
    return PepeSubpage(
      title: widget.book == null ? 'Новая запись' : 'Изменить запись',
      back: 'Рекомендации',
      section: PepeSection.recommendations,
      maxWidth: 1240,
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Align(
            alignment: Alignment.centerRight,
            heightFactor: 1,
            child: FilledButton.icon(
              onPressed: busy ? null : _save,
              icon: const Icon(Icons.check),
              label: const Text('Сохранить'),
            ),
          ),
        ),
      ),
      body: Form(
        key: form,
        child: LayoutBuilder(
          builder: (context, c) {
            final pad = c.maxWidth >= 700 ? 28.0 : 16.0;
            return ListView(
              padding: EdgeInsets.fromLTRB(pad, 0, pad, 24),
              children: [
                if (busy) const LinearProgressIndicator(),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                PepeRow(breakpoint: 860, children: [(6, main), (5, mine)]),
              ],
            );
          },
        ),
      ),
    );
  }
}
