part of 'library_page.dart';

/// Batch actions on the books selected on a file shelf.
extension _LibraryPageBatch on _LibraryPageState {
  Future<void> _batchBooks(String action) async {
    final chosen =
        books.where((book) => selectedBooks.contains(book.id)).toList()..sort(
          (a, b) => naturalAudioOrder(
            '${audioSourcePaths[a.id]?['relativePath'] ?? _title(a)}',
            '${audioSourcePaths[b.id]?['relativePath'] ?? _title(b)}',
          ),
        );
    if (chosen.isEmpty) return;
    if (action == 'merge') {
      final matchingRoot = roots
          .where(
            (root) => chosen.every((book) => root.bookIds.contains(book.id)),
          )
          .firstOrNull;
      final title = TextEditingController(
        text: matchingRoot?.title ?? _title(chosen.first),
      );
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Объединить аудиокниги'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Треки будут идти в показанном порядке. Исходные карточки скроются; позиции, события и заметки перейдут в объединённую книгу.',
                ),
                const SizedBox(height: 12),
                Text(chosen.map((book) => _title(book)).join(' → ')),
                TextField(
                  controller: title,
                  decoration: const InputDecoration(
                    labelText: 'Название книги',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Объединить'),
            ),
          ],
        ),
      );
      if (confirmed != true) {
        title.dispose();
        return;
      }
      final name = title.text;
      title.dispose();
      await _action(() async {
        final player = widget.audio;
        if (chosen.any((book) => book.id == player?.current?.bookId)) {
          await player?.unload();
        } else {
          await player?.stop();
        }
        final id = await AudioMerge(widget.assets!)
            .merge(chosen.map((book) => book.id).toList(), name);
        await widget.audio?.sidecar.update(id, force: true);
        if (mounted) _update(_clearSelection);
      });
      return;
    }
    if (action == 'delete') {
      await _deleteBooks(chosen);
      return;
    }
    if (action == 'collection') {
      final name = await addBooksToCollection(context, widget.repository, [
        for (final book in chosen) book.id,
      ], audio: !reading);
      if (name == null || !mounted) return;
      _update(_clearSelection);
      await _action(() async {});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('В коллекции «$name»: +${chosen.length}')),
      );
      return;
    }
    await _action(() async {
      if (action == 'hide') {
        final ids = chosen.map((book) => book.id).toList();
        final actions = reading
            ? ReadingBookActions(widget.assets!)
            : AudioBookActions(widget.assets!);
        await actions.hideMany(ids);
        if (mounted) {
          _update(_clearSelection);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              // Flutter keeps snack bars with an action until dismissed.
              persist: false,
              content: Text('Скрыто с полки: ${ids.length}'),
              action: SnackBarAction(
                label: 'Вернуть',
                onPressed: () =>
                    _action(() => actions.hideMany(ids, hidden: false)),
              ),
            ),
          );
        }
        return;
      }
      final status = action != 'favorite';
      if (status) {
        final shown = _visibleBooks().map((book) => book.id).toSet();
        final unseen = chosen.where((b) => !shown.contains(b.id)).length;
        if ((chosen.length >= 5 || unseen > 0) &&
            !await _confirmBatchStatus(chosen.length, unseen, action)) {
          return;
        }
      }
      final undo = status
          ? await shelfStatusSnapshot(widget.repository, chosen)
          : null;
      await widget.repository.db.transaction(() async {
        for (final book in chosen) {
          if (action == 'favorite') {
            final prefix = reading ? 'reading' : 'audio';
            await readingLibrary.update('$prefix-book:${book.id}', {
              'favorite': true,
            });
          } else {
            await setShelfStatus(widget.repository, book, action);
          }
        }
      });
      if (!mounted) return;
      _update(_clearSelection);
      if (undo == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          persist: false,
          content: Text(
            'Статус «${readingStatusNames[action] ?? action}»: ${chosen.length}',
          ),
          action: SnackBarAction(
            label: 'Отменить',
            onPressed: () => _action(undo),
          ),
        ),
      );
    });
  }

  Future<bool> _confirmBatchStatus(
    int count,
    int unseen,
    String action,
  ) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Изменить статус?'),
          content: Text(
            [
              'Статус «${readingStatusNames[action] ?? action}» получат выбранные книги: $count.',
              if (unseen > 0)
                'Из них сейчас не видны из-за поиска или фильтра: $unseen.',
            ].join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Изменить'),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _deleteBooks(List<LibraryRecord> chosen) async {
    final assets = widget.assets;
    if (assets == null || chosen.isEmpty) return;
    List<String> moved = const [];
    await _action(() async {
      moved = await deleteBooksToTrash(context, assets, [
        for (final book in chosen)
          (
            id: book.id,
            title: _title(book),
            audio: book.payload?['format'] == 'audio',
            hasFile:
                shelfSources.first(book.id) != null ||
                (book.payload?['format'] == 'audio' &&
                    audioSourcePaths.containsKey(book.id)),
          ),
      ], beforeDelete: _checkBookClosed);
      if (mounted && moved.isNotEmpty) _update(_clearSelection);
    });
    if (mounted) showMovedToTrash(context, assets, moved, onRestored: _reload);
  }
}
