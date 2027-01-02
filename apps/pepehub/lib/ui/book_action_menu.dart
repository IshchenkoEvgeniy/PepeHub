import 'dart:convert';

import 'package:flutter/material.dart';

import '../data/repository.dart';

class BookMenuAction {
  final String id, label;
  final IconData icon;
  const BookMenuAction(this.id, this.label, this.icon);
}

/// The quick menu of a shelf book. A text book keeps only the everyday part
/// here; its file, plan and sessions are in the book card.
const bookMenuActions = [
  BookMenuAction(
    'restore-deleted',
    'Добавить файл заново',
    Icons.restore_page_outlined,
  ),
  BookMenuAction('details', 'Карточка книги', Icons.menu_book_outlined),
  BookMenuAction('status', 'Статус', Icons.flag_outlined),
  BookMenuAction('favorite', 'В избранное', Icons.favorite_border),
  BookMenuAction('collections', 'Коллекции книги', Icons.folder_copy_outlined),
  BookMenuAction(
    'obsidian',
    'Добавить в библиотеку',
    Icons.library_add_outlined,
  ),
  BookMenuAction('session', 'Записать сессию', Icons.more_time),
  BookMenuAction('share', 'Поделиться файлом книги', Icons.share_outlined),
  BookMenuAction(
    'folder',
    'Переименовать / переместить папку',
    Icons.drive_file_rename_outline,
  ),
  BookMenuAction('reconnect', 'Указать папку заново', Icons.folder_open),
  BookMenuAction('hide-book', 'Скрыть с полки', Icons.visibility_off_outlined),
  BookMenuAction(
    'delete-library-card',
    'Удалить карточку библиотеки…',
    Icons.delete_outline,
  ),
  BookMenuAction('delete-book', 'Удалить…', Icons.delete_outline),
];

/// Picks a status; the current one is marked.
Future<String?> showBookStatusDialog(
  BuildContext context, {
  required String current,
  required Map<String, String> names,
}) => showDialog<String>(
  context: context,
  builder: (context) => SimpleDialog(
    title: const Text('Статус книги'),
    children: [
      for (final MapEntry(:key, :value) in names.entries)
        SimpleDialogOption(
          key: ValueKey('book-status:$key'),
          onPressed: () => Navigator.pop(context, key),
          child: Row(
            children: [
              Expanded(child: Text(value)),
              if (key == current) const Icon(Icons.check, size: 20),
            ],
          ),
        ),
    ],
  ),
);

const bookMenuHiddenKey = 'book-menu-hidden-actions';

String bookMenuHiddenKeyFor({bool audio = false}) =>
    '$bookMenuHiddenKey:${audio ? 'audio' : 'reading'}';

Future<String?> showBookActionMenu({
  required BuildContext context,
  required Repository repository,
  required String title,
  bool audio = false,
  // Only actions supported by this book; labels can reflect its current state.
  required Map<String, String> available,
}) async {
  final settingsKey = bookMenuHiddenKeyFor(audio: audio);
  // Preserve the pre-existing choice until each shelf saves its own preference.
  final raw =
      await repository.meta(settingsKey) ??
      await repository.meta(bookMenuHiddenKey);
  var hidden = <String>{};
  try {
    final decoded = raw == null ? null : jsonDecode(raw);
    if (decoded is List) hidden = decoded.whereType<String>().toSet();
  } on FormatException {
    // A damaged local preference must not make book actions inaccessible.
  }
  if (!context.mounted) return null;
  return showDialog<String>(
    context: context,
    builder: (_) => _BookActionMenu(
      repository: repository,
      title: title,
      audio: audio,
      settingsKey: settingsKey,
      available: available,
      hidden: hidden,
    ),
  );
}

class _BookActionMenu extends StatefulWidget {
  final Repository repository;
  final String title, settingsKey;
  final bool audio;
  final Map<String, String> available;
  final Set<String> hidden;
  const _BookActionMenu({
    required this.repository,
    required this.title,
    required this.audio,
    required this.settingsKey,
    required this.available,
    required this.hidden,
  });
  @override
  State<_BookActionMenu> createState() => _BookActionMenuState();
}

class _BookActionMenuState extends State<_BookActionMenu> {
  late Set<String> hidden = {...widget.hidden};
  bool configuring = false, saving = false;
  String? error;

  Future<void> _save(Set<String> next) async {
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.repository.setMeta(
        widget.settingsKey,
        jsonEncode(next.toList()..sort()),
      );
      if (mounted) setState(() => hidden = next);
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Не удалось сохранить настройку меню');
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void _setVisible(String id, bool visible) {
    final next = {...hidden};
    if (visible) {
      next.remove(id);
    } else {
      next.add(id);
    }
    _save(next);
  }

  @override
  Widget build(BuildContext context) {
    final visible = bookMenuActions
        .where(
          (action) =>
              widget.available.containsKey(action.id) &&
              // The card holds everything the short menu leaves out.
              (action.id == 'details' || !hidden.contains(action.id)),
        )
        .toList();
    final scheme = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 520,
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      configuring ? 'Настроить действия' : 'Действия с книгой',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('book-menu-configure'),
                    tooltip: configuring
                        ? 'Готово'
                        : 'Настроить список действий',
                    onPressed: () => setState(() => configuring = !configuring),
                    icon: Icon(configuring ? Icons.check : Icons.tune),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                configuring
                    ? widget.audio
                          ? 'Отметьте нужные функции. Настройка применяется только к аудиокнигам на этом устройстве.'
                          : 'Отметьте нужные функции. Настройка применяется только к текстовым книгам на этом устройстве.'
                    : widget.title,
                maxLines: configuring ? null : 2,
                overflow: configuring ? null : TextOverflow.ellipsis,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(error!, style: TextStyle(color: scheme.error)),
              ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!configuring && visible.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'Все действия скрыты. Вернуть их можно кнопкой настройки вверху.',
                        ),
                      ),
                    if (configuring)
                      for (final action in bookMenuActions)
                        if (action.id != 'details' &&
                            widget.available.containsKey(action.id))
                          CheckboxListTile(
                            key: ValueKey('book-menu-visible:${action.id}'),
                            value: !hidden.contains(action.id),
                            title: Text(action.label),
                            onChanged: saving
                                ? null
                                : (value) =>
                                      _setVisible(action.id, value == true),
                          ),
                    if (!configuring)
                      for (final action in visible)
                        ListTile(
                          key: ValueKey('book-menu-action:${action.id}'),
                          leading: Icon(action.icon),
                          title: Text(widget.available[action.id]!),
                          textColor: action.id.startsWith('delete-')
                              ? scheme.error
                              : null,
                          iconColor: action.id.startsWith('delete-')
                              ? scheme.error
                              : null,
                          onTap: () => Navigator.pop(context, action.id),
                        ),
                  ],
                ),
              ),
            ),
            if (configuring)
              Padding(
                padding: const EdgeInsets.all(8),
                child: TextButton(
                  onPressed: saving || hidden.isEmpty ? null : () => _save({}),
                  child: const Text('Показать все функции'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
