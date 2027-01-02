import 'package:flutter/material.dart';

import '../library/library_service.dart';
import '../reader/reading_book_actions.dart';
import '../diagnostics/user_message.dart';

enum _Removal { trash, card }

/// Removes library cards and nothing else: books on the shelves, their files,
/// progress and notes stay. Files are deleted from the shelves only.
Future<bool> deleteLibraryCards(
  BuildContext context,
  LibraryService service,
  Iterable<String> ids, {
  bool fromTrash = false,
}) async {
  final selected = ids.toSet();
  if (selected.isEmpty) return false;
  try {
    return await _removeLibraryCards(
      context,
      service,
      selected,
      fromTrash: fromTrash,
    );
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Не удалось завершить удаление. ${describeError(error)}',
          ),
        ),
      );
    }
    return false;
  }
}

Future<bool> _removeLibraryCards(
  BuildContext context,
  LibraryService service,
  Set<String> selected, {
  required bool fromTrash,
}) async {
  final single = selected.length == 1;
  final entry = single
      ? service.entries
            .where((entry) => entry.item.id == selected.single)
            .firstOrNull
      : null;
  final choice = await showDialog<_Removal>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(
        entry != null
            ? 'Удаление «${entry.item.title}»'
            : 'Удаление карточек (${selected.length})',
      ),
      content: Text(
        'Удаляется только карточка библиотеки. Книга на полке, её файл, '
        'прогресс и заметки читалки и плеера останутся.\n\n'
        'При удалении навсегда исчезнут и цитаты карточки, и её журнал библиотеки.'
        '${fromTrash ? '' : ' Из корзины карточку можно вернуть.'}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        if (!fromTrash)
          TextButton(
            onPressed: () => Navigator.pop(context, _Removal.trash),
            child: const Text('В корзину'),
          ),
        FilledButton.tonal(
          onPressed: () => Navigator.pop(context, _Removal.card),
          child: Text(
            single ? 'Удалить карточку навсегда' : 'Удалить карточки навсегда',
          ),
        ),
      ],
    ),
  );
  if (choice == null || !context.mounted) return false;
  var removed = selected.length;
  if (choice == _Removal.trash) {
    await service.deleteCards(selected);
  } else {
    removed = await service.purgeCards(selected, includeVisible: !fromTrash);
    if (removed == 0) return false;
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        // Flutter keeps snack bars with an action until dismissed.
        persist: false,
        content: Text(switch (choice) {
          _Removal.trash => 'В корзине: ${selected.length}',
          _Removal.card =>
            'Карточек удалено: $removed. Книги и файлы на месте.',
        }),
        action: choice == _Removal.trash
            ? SnackBarAction(
                label: 'Вернуть',
                onPressed: () => service.restoreCards(selected),
              )
            : null,
      ),
    );
  }
  return true;
}

Future<bool> deleteBookFilesWithAccess(
  BuildContext context,
  ReadingBookActions actions,
  String id,
) async {
  final requested = <String>{};
  while (context.mounted) {
    try {
      await actions.deleteForever(id);
      return true;
    } on ReadingBookWriteAccessRequired catch (failure) {
      final root = failure.root;
      if (root == null || !requested.add(root)) rethrow;
      if (!context.mounted) return false;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Нужен доступ к папке'),
          content: const Text(
            'Android не разрешает удалять файлы из этой папки. Нажмите «Выбрать папку» и подтвердите доступ к той же папке в системном окне.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Выбрать папку'),
            ),
          ],
        ),
      );
      if (confirm != true || !context.mounted) return false;
      if (!await actions.requestWriteAccess(failure)) return false;
      // Recheck every file after the picker, which may have taken time.
    }
  }
  return false;
}
