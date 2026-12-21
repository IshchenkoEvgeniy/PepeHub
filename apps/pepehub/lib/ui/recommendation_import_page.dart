import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/repository.dart';
import '../diagnostics/user_message.dart';
import '../reader/text_book.dart' show decodeBookText;
import '../recommendations/recommendation_import.dart';
import '../recommendations/recommendation_store.dart';
import '../recommendations/text_recognition.dart';
import 'pepe_widgets.dart';
import 'shelf_components.dart';

/// Adds many recommendations at once from a pasted list, a text file or a
/// screenshot. Lines are read as authors, series or books and shown for
/// checking before anything is saved.
class RecommendationImportPage extends StatefulWidget {
  final RecommendationStore store;
  final String? initialCategory;
  const RecommendationImportPage({
    super.key,
    required this.store,
    this.initialCategory,
  });

  @override
  State<RecommendationImportPage> createState() =>
      _RecommendationImportPageState();
}

class _RecommendationImportPageState extends State<RecommendationImportPage> {
  final text = TextEditingController();
  RecommendationShelf? shelf;
  List<ImportedRecommendation>? entries;
  List<String?> duplicates = [];
  List<bool> chosen = [];
  Set<String> categories = {};
  bool busy = false, recognizing = false;
  String? error;

  @override
  void initState() {
    super.initState();
    if (widget.initialCategory?.isNotEmpty == true) {
      categories = {widget.initialCategory!};
    }
    widget.store.load().then((value) {
      if (mounted) setState(() => shelf = value);
    });
    text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void _message(String value) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(value)));

  void _append(String value) {
    final current = text.text.trimRight();
    text.text = current.isEmpty ? value.trim() : '$current\n${value.trim()}';
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text?.trim().isNotEmpty == true) {
      _append(data!.text!);
    } else if (mounted) {
      _message('В буфере обмена нет текста');
    }
  }

  Future<void> _openFile() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Текст', extensions: ['txt', 'csv', 'md', 'text']),
      ],
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.length > 4 * 1024 * 1024) {
      if (mounted) _message('Файл больше 4 МБ: это не похоже на список');
      return;
    }
    _append(decodeBookText(bytes));
  }

  Future<void> _screenshot() async {
    if (!await TextRecognition.available()) {
      if (mounted) {
        _message(
          Platform.isAndroid
              ? 'На телефоне распознавание пока недоступно. Скопируйте текст со скриншота (например, через Google Объектив) и вставьте сюда.'
              : 'Распознавание текста на этом устройстве недоступно',
        );
      }
      return;
    }
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Изображения',
          extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
        ),
      ],
    );
    if (file == null) return;
    setState(() => recognizing = true);
    try {
      final recognized = await TextRecognition.recognize(file.path);
      if (!mounted) return;
      if (recognized.trim().isEmpty) {
        _message('На изображении не найден текст');
      } else {
        _append(recognized);
        _message(
          'Текст со скриншота добавлен. Проверьте его: мелкий шрифт '
          'распознаётся с ошибками.',
        );
      }
    } catch (e) {
      if (mounted) _message(describeError(e));
    } finally {
      if (mounted) setState(() => recognizing = false);
    }
  }

  void _parse() {
    final parsed = parseRecommendationList(text.text);
    if (parsed.isEmpty) {
      setState(
        () => error = 'Не нашлось ни одной строки с названием или именем',
      );
      return;
    }
    // In a «Название // Автор» list a line without an author is a heading.
    final authored = parsed.where((e) => e.line.contains('//')).length;
    final dupes = importDuplicates(parsed, shelf?.books ?? const []);
    setState(() {
      error = null;
      entries = parsed;
      duplicates = dupes;
      chosen = [
        for (var i = 0; i < parsed.length; i++)
          dupes[i] == null &&
              !(authored >= 2 &&
                  parsed[i].kind == 'book' &&
                  parsed[i].author.isEmpty),
      ];
    });
  }

  void _setKind(int index, String kind) {
    final next = [...entries!];
    next[index] = next[index].copyWith(kind: kind);
    final dupes = importDuplicates(next, shelf?.books ?? const []);
    setState(() {
      entries = next;
      duplicates = dupes;
    });
  }

  Future<void> _editEntry(int index) async {
    final entry = entries![index];
    final author = TextEditingController(text: entry.author);
    final title = TextEditingController(text: entry.title);
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(recommendationKinds[entry.kind]!),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: author,
              autofocus: entry.kind == 'author',
              decoration: const InputDecoration(labelText: 'Автор'),
            ),
            if (entry.kind != 'author')
              TextField(
                controller: title,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: entry.kind == 'series' ? 'Серия' : 'Название',
                ),
              ),
            if (entry.line.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  'Строка: ${entry.line}',
                  style: const TextStyle(fontSize: 12),
                ),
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
            child: const Text('Готово'),
          ),
        ],
      ),
    );
    if (saved == true && mounted) {
      final next = [...entries!];
      next[index] = entry.copyWith(
        author: author.text.trim(),
        title: title.text.trim(),
      );
      setState(() {
        entries = next;
        duplicates = importDuplicates(next, shelf?.books ?? const []);
      });
    }
    author.dispose();
    title.dispose();
  }

  Future<void> _add() async {
    final list = entries;
    if (list == null || busy) return;
    final now = DateTime.now().toUtc().toIso8601String();
    final picked = [
      for (var i = 0; i < list.length; i++)
        if (chosen[i] && list[i].name.trim().isNotEmpty)
          importedToRecommendation(
            list[i],
            id: uuid.v4(),
            categories: {for (final c in categories) c: null},
            createdAt: now,
          ),
    ];
    if (picked.isEmpty) return;
    setState(() => busy = true);
    try {
      final added = await widget.store.addMany(picked);
      if (mounted) Navigator.pop(context, added);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final list = entries;
    return PepeSubpage(
      title: list == null ? 'Импорт списка' : 'Проверьте список',
      section: PepeSection.recommendations,
      maxWidth: 900,
      body: list == null ? _input(palette) : _preview(palette, list),
    );
  }

  Widget _input(ShelfPalette palette) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
    children: [
      Text(
        'По одной рекомендации в строке. Нумерация не мешает. Понимаются '
        '«Автор», «Автор (Серия)», «Название // Автор», «Автор — Название» '
        'и «Автор «Название»». После разбора можно поправить каждую строку.',
        style: TextStyle(fontSize: 13, height: 1.45, color: palette.muted),
      ),
      const SizedBox(height: 14),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          OutlinedButton.icon(
            key: const ValueKey('import-paste'),
            onPressed: _paste,
            icon: const Icon(Icons.content_paste),
            label: const Text('Вставить'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('import-file'),
            onPressed: _openFile,
            icon: const Icon(Icons.description_outlined),
            label: const Text('Из файла'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('import-screenshot'),
            onPressed: recognizing ? null : _screenshot,
            icon: recognizing
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.document_scanner_outlined),
            label: Text(recognizing ? 'Распознаю…' : 'Со скриншота'),
          ),
        ],
      ),
      const SizedBox(height: 14),
      TextField(
        key: const ValueKey('import-text'),
        controller: text,
        minLines: 10,
        maxLines: 22,
        keyboardType: TextInputType.multiline,
        decoration: const InputDecoration(
          hintText:
              '1. Асприн (Мифическая серия)\n2. Гейман Нил\n'
              '3. Ещё один великолепный миф // Роберт Асприн',
          alignLabelWithHint: true,
        ),
      ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          key: const ValueKey('import-parse'),
          onPressed: text.text.trim().isEmpty ? null : _parse,
          icon: const Icon(Icons.checklist),
          label: const Text('Разобрать'),
        ),
      ),
    ],
  );

  Widget _preview(ShelfPalette palette, List<ImportedRecommendation> list) {
    final count = chosen.where((c) => c).length;
    final kinds = {
      for (final kind in recommendationKinds.keys)
        kind: [
          for (var i = 0; i < list.length; i++)
            if (chosen[i] && list[i].kind == kind) i,
        ].length,
    };
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            itemCount: list.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) return _previewHeader(palette, list);
              return _previewRow(palette, list, index - 1);
            },
          ),
        ),
        Material(
          color: palette.panel,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if ((shelf?.categories ?? []).isNotEmpty)
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          Text(
                            'В подборки: ',
                            style: TextStyle(color: palette.muted),
                          ),
                          for (final c in shelf!.categories)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: FilterChip(
                                label: Text(c.name),
                                selected: categories.contains(c.id),
                                onSelected: (on) => setState(
                                  () => on
                                      ? categories.add(c.id)
                                      : categories.remove(c.id),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          [
                            if (kinds['author']! > 0)
                              'авторов: ${kinds['author']}',
                            if (kinds['series']! > 0)
                              'серий: ${kinds['series']}',
                            if (kinds['book']! > 0) 'книг: ${kinds['book']}',
                          ].join(' · '),
                          style: TextStyle(color: palette.muted, fontSize: 13),
                        ),
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() => entries = null),
                        child: const Text('К тексту'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const ValueKey('import-add'),
                        onPressed: busy || count == 0 ? null : _add,
                        child: Text('Добавить $count'),
                      ),
                    ],
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _previewHeader(
    ShelfPalette palette,
    List<ImportedRecommendation> list,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Строк: ${list.length}. Авторов и серии потом можно раскрыть в '
          'список книг: «Подобрать книги» в подборках. Нажмите на строку, '
          'чтобы исправить имя или название.',
          style: TextStyle(fontSize: 13, height: 1.45, color: palette.muted),
        ),
        Wrap(
          spacing: 6,
          children: [
            TextButton(
              onPressed: () => setState(
                () => chosen = [
                  for (var i = 0; i < list.length; i++) duplicates[i] == null,
                ],
              ),
              child: const Text('Отметить все'),
            ),
            TextButton(
              onPressed: () =>
                  setState(() => chosen = List.filled(list.length, false)),
              child: const Text('Снять все'),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _previewRow(
    ShelfPalette palette,
    List<ImportedRecommendation> list,
    int index,
  ) {
    final entry = list[index];
    final duplicate = duplicates[index];
    final detail = switch (entry.kind) {
      'author' => entry.note,
      _ => entry.author,
    };
    return Padding(
      key: ValueKey('import-row-$index'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: palette.panel,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _editEntry(index),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 10, 6),
            child: Row(
              children: [
                Checkbox(
                  value: chosen[index],
                  onChanged: (on) => setState(() => chosen[index] = on!),
                ),
                PopupMenuButton<String>(
                  key: ValueKey('import-kind-$index'),
                  tooltip: 'Что это',
                  initialValue: entry.kind,
                  onSelected: (kind) => _setKind(index, kind),
                  itemBuilder: (_) => [
                    for (final e in recommendationKinds.entries)
                      PopupMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  child: Container(
                    width: 74,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      recommendationKinds[entry.kind]!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: palette.text),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name.isEmpty ? '—' : entry.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          color: palette.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (detail.isNotEmpty || duplicate != null)
                        Text(
                          [
                            ?duplicate,
                            if (detail.isNotEmpty) detail,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.muted,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
