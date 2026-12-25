import 'package:flutter/material.dart';

import '../diagnostics/user_message.dart';
import '../recommendations/recommendation_genres.dart';
import '../recommendations/recommendation_store.dart';
import 'shelf_components.dart';

/// Asks for a name; null when cancelled or left empty.
Future<String?> askRecommendationName(
  BuildContext context,
  String title, {
  String initial = '',
  String? hint,
}) => showDialog<String>(
  context: context,
  builder: (_) => _NameDialog(title: title, initial: initial, hint: hint),
);

class _NameDialog extends StatefulWidget {
  final String title, initial;
  final String? hint;
  const _NameDialog({required this.title, required this.initial, this.hint});
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final name = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void _done() {
    final value = name.text.trim();
    Navigator.pop(context, value.isEmpty ? null : value);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('recommendation-name'),
      controller: name,
      autofocus: true,
      maxLength: 80,
      onSubmitted: (_) => _done(),
      decoration: InputDecoration(
        labelText: 'Название',
        helperText: widget.hint,
        helperMaxLines: 3,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(onPressed: _done, child: const Text('Сохранить')),
    ],
  );
}

Future<bool> confirmRecommendation(
  BuildContext context,
  String title,
  String message,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    ) ??
    false;

/// How many records each value has, most used first.
Map<String, int> _usage(Iterable<Iterable<String>> values) {
  final counts = <String, int>{};
  for (final list in values) {
    for (final v in list) {
      counts[v] = (counts[v] ?? 0) + 1;
    }
  }
  final keys = counts.keys.toList()
    ..sort((a, b) {
      final byCount = counts[b]!.compareTo(counts[a]!);
      return byCount != 0 ? byCount : a.compareTo(b);
    });
  return {for (final k in keys) k: counts[k]!};
}

Map<String, int> genreUsage(RecommendationShelf shelf) =>
    _usage(shelf.books.map(shelf.genresOf));
Map<String, int> tagUsage(RecommendationShelf shelf) =>
    _usage(shelf.books.map((b) => b.tags));

Future<List<String>?> pickGenres(
  BuildContext context,
  RecommendationShelf shelf,
  Iterable<String> selected,
) => showDialog<List<String>>(
  context: context,
  builder: (_) => _LabelsDialog(
    title: 'Жанры',
    hint: 'Свой жанр',
    options: {
      ...genreUsage(shelf).keys,
      for (final g in standardGenres)
        // A shelf the user renamed is offered under the new name only.
        if (!shelf.genreNames.containsKey(g)) g,
    },
    selected: selected,
    clean: cleanGenres,
    split: RegExp(r'[,;\n]'),
  ),
);

Future<List<String>?> pickTags(
  BuildContext context,
  RecommendationShelf shelf,
  Iterable<String> selected,
) => showDialog<List<String>>(
  context: context,
  builder: (_) => _LabelsDialog(
    title: 'Теги',
    hint: 'Новый тег',
    prefix: '#',
    options: tagUsage(shelf).keys.toSet(),
    selected: selected,
    clean: cleanTags,
    split: RegExp(r'[,;\n]|\s(?=#)'),
  ),
);

class _LabelsDialog extends StatefulWidget {
  final String title, hint, prefix;
  final Set<String> options;
  final Iterable<String> selected;
  final List<String> Function(Iterable<String>) clean;
  final RegExp split;
  const _LabelsDialog({
    required this.title,
    required this.hint,
    required this.options,
    required this.selected,
    required this.clean,
    required this.split,
    this.prefix = '',
  });
  @override
  State<_LabelsDialog> createState() => _LabelsDialogState();
}

class _LabelsDialogState extends State<_LabelsDialog> {
  late final options = {...widget.selected, ...widget.options}.toList();
  late final selected = {...widget.selected};
  final added = TextEditingController();
  @override
  void dispose() {
    added.dispose();
    super.dispose();
  }

  void _take() {
    for (final value in widget.clean(added.text.split(widget.split))) {
      final known = options
          .where((o) => o.toLowerCase() == value.toLowerCase())
          .firstOrNull;
      if (known == null) options.insert(0, value);
      selected.add(known ?? value);
    }
    added.clear();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 460,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('recommendation-label-new'),
            controller: added,
            onSubmitted: (_) => setState(_take),
            decoration: InputDecoration(
              labelText: widget.hint,
              prefixText: widget.prefix.isEmpty ? null : widget.prefix,
              suffixIcon: IconButton(
                tooltip: 'Добавить',
                onPressed: () => setState(_take),
                icon: const Icon(Icons.add),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final o in options)
                    FilterChip(
                      key: ValueKey('recommendation-label:$o'),
                      label: Text('${widget.prefix}$o'),
                      selected: selected.contains(o),
                      onSelected: (on) => setState(
                        () => on ? selected.add(o) : selected.remove(o),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () {
          // A typed label counts even without «+».
          _take();
          Navigator.pop(context, selected.toList());
        },
        child: const Text('Готово'),
      ),
    ],
  );
}

/// The chosen folder; a null id takes the record out of its folder. Null
/// when cancelled.
Future<({String? id})?> pickFolder(
  BuildContext context,
  RecommendationStore store, {
  String? current,
}) async {
  final shelf = await store.load();
  if (!context.mounted) return null;
  final picked = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Папка'),
      children: [
        for (final (id, name, icon) in [
          ('', 'Без папки', Icons.folder_off_outlined),
          for (final c in shelf.categories)
            (c.id, c.name, Icons.folder_outlined),
          ('+', 'Новая папка…', Icons.create_new_folder_outlined),
        ])
          ListTile(
            key: ValueKey('recommendation-folder:$name'),
            leading: Icon(icon),
            title: Text(name),
            trailing: id == (current ?? '') ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(context, id),
          ),
      ],
    ),
  );
  if (picked == null) return null;
  if (picked != '+') return (id: picked.isEmpty ? null : picked);
  if (!context.mounted) return null;
  final name = await askRecommendationName(context, 'Новая папка');
  if (name == null) return null;
  try {
    return (id: await store.saveCategory(name));
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(describeError(e))));
    }
    return null;
  }
}

/// Genres, folder and tags of a record as chips; a tap changes them.
class RecommendationLabelFields extends StatelessWidget {
  final RecommendationStore store;
  final RecommendationShelf shelf;
  final List<String> genres, tags;
  final String? folder;
  final ValueChanged<List<String>> onGenres, onTags;
  final ValueChanged<String?> onFolder;
  const RecommendationLabelFields({
    super.key,
    required this.store,
    required this.shelf,
    required this.genres,
    required this.folder,
    required this.tags,
    required this.onGenres,
    required this.onFolder,
    required this.onTags,
  });

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final folderName = shelf.categories
        .where((c) => c.id == folder)
        .firstOrNull
        ?.name;
    Widget row(String key, String label, List<Widget> chips) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        key: ValueKey('recommendation-field:$key'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 62,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                label,
                style: TextStyle(fontSize: 12.5, color: palette.muted),
              ),
            ),
          ),
          Expanded(child: Wrap(spacing: 6, runSpacing: 6, children: chips)),
        ],
      ),
    );
    Future<void> changeGenres() async {
      final next = await pickGenres(context, shelf, genres);
      if (next != null) onGenres(next);
    }

    Future<void> changeTags() async {
      final next = await pickTags(context, shelf, tags);
      if (next != null) onTags(next);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row('genres', 'Жанр', [
          for (final g in genres) ShelfPill(label: g, onTap: changeGenres),
          ShelfPill(
            label: genres.isEmpty ? 'Выбрать' : '+',
            onTap: changeGenres,
          ),
        ]),
        row('folder', 'Папка', [
          ShelfPill(
            label: folderName ?? 'Выбрать',
            onTap: () async {
              final next = await pickFolder(context, store, current: folder);
              if (next != null) onFolder(next.id);
            },
          ),
        ]),
        row('tags', 'Теги', [
          for (final t in tags) ShelfPill(label: '#$t', onTap: changeTags),
          ShelfPill(label: tags.isEmpty ? 'Добавить' : '+', onTap: changeTags),
        ]),
      ],
    );
  }
}
