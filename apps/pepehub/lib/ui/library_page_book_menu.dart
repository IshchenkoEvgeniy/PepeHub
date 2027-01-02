part of 'library_page.dart';

/// The per-book menu and the actions behind it.
extension _LibraryPageBookMenu on _LibraryPageState {
  Future<void> _deletedBookInfo(LibraryRecord book) async {
    final add = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Файл книги удалён'),
        content: SingleChildScrollView(
          child: Text(
            '«${_title(book)}»\n\nПрогресс, заметки и статистика сохранены. Добавьте тот же файл заново или верните его в подключённую папку и обновите её. Файл с другим содержимым будет отдельной книгой.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Закрыть'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Добавить файл'),
          ),
        ],
      ),
    );
    if (add == true && mounted) await _importBook();
  }

  Future<void> _bookSource(LibraryRecord book) async {
    final canHide =
        widget.assets != null && !deletedReadingBooks.contains(book.id);
    final files = shelfSources.byBook[book.id] ?? <LocalAsset>[];
    final connected = roots.where((r) => r.bookIds.contains(book.id)).toList();
    final lines = <String>[
      if (files.isEmpty) 'Карточка без подключённого файла.',
      if (connected.isEmpty)
        'Связи с папкой библиотеки на этом устройстве нет.',
      for (final root in connected)
        'Папка библиотеки: ${root.title}\n${root.path}',
    ];
    for (final file in files) {
      bool available;
      try {
        available = await audioSourceExists(file.path);
      } catch (_) {
        available = false;
      }
      lines.add(
        '${widget.assets?.isManagedBookPath(file) == true ? 'Копия внутри приложения' : 'Подключённый файл'}: ${file.filename}\n${file.path}\n${available ? 'Доступен' : 'Нет доступа или файл отсутствует'} · ${file.bytes} байт',
      );
    }
    final source = readingSourcePaths[book.id];
    if (source != null) {
      lines.add(
        'Последний подключённый источник: ${source['root']}\n${source['relativePath']}',
      );
    }
    if (!mounted) return;
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Источник и файл'),
        content: SizedBox(
          width: 600,
          child: SingleChildScrollView(
            child: SelectableText(
              '${_title(book)}\n\n${lines.join('\n\n')}${canHide ? '\n\n«Скрыть с полки» скрывает карточку только на этом устройстве. Файлы, заметки и история сохраняются.' : ''}',
            ),
          ),
        ),
        actions: [
          if (files.isNotEmpty)
            TextButton(
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(this.context);
                try {
                  await Clipboard.setData(
                    ClipboardData(text: files.map((f) => f.path).join('\n')),
                  );
                  if (!mounted) return;
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        files.length == 1
                            ? 'Путь скопирован'
                            : 'Пути скопированы',
                      ),
                    ),
                  );
                } catch (error) {
                  if (!mounted) return;
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        'Не удалось скопировать путь: ${describeError(error)}',
                      ),
                    ),
                  );
                }
              },
              child: const Text('Копировать путь'),
            ),
          if (files.isEmpty &&
              canHide &&
              connected.isEmpty &&
              book.payload?['format'] != 'audio')
            FilledButton(
              onPressed: () => Navigator.pop(context, 'attach'),
              child: const Text('Подключить файл'),
            ),
          if (canHide)
            TextButton(
              onPressed: () => Navigator.pop(context, 'hide-book'),
              child: const Text('Скрыть с полки'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'attach') {
      await _importBook(card: book);
    } else if (action != null) {
      await _bookMenu(book, action);
    }
  }

  Future<void> _bookMenu(LibraryRecord book, String value) async {
    if (value == 'source') {
      await _bookSource(book);
      return;
    }
    if (value == 'restore-deleted') {
      await _importBook();
      return;
    }
    if (value == 'delete-library-card') {
      final entry = personalLibrary.sourceDraft(book.id);
      if (entry == null || !isSeriesCatalogItem(entry.item)) return;
      await deleteLibraryCards(
        context,
        personalLibrary,
        [entry.item.id],
        fromTrash: isLibraryDeleted(entry.item),
        checkBookClosed: () => _checkBookClosed(book.id),
      );
      return;
    }
    if (value == 'hide-book' ||
        value == 'delete-book' ||
        value == 'reveal-book') {
      if (widget.assets == null) return;
      final audio = book.payload?['format'] == 'audio';
      final actions = audio
          ? AudioBookActions(widget.assets!)
          : ReadingBookActions(widget.assets!);
      if (value == 'reveal-book') {
        await _action(() => actions.reveal(book.id));
        return;
      }
      if (value == 'delete-book') {
        await _deleteBooks([book]);
        return;
      }
      await _action(() async {
        if (audio && widget.audio?.current?.bookId == book.id) {
          await widget.audio!.unload();
        }
        _checkBookClosed(book.id);
        await actions.hide(book.id);
      });
      if (value == 'hide-book' && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            // Flutter keeps snack bars with an action until dismissed.
            persist: false,
            content: const Text(
              'Книга скрыта с полки. Файл и история сохранены.',
            ),
            action: SnackBarAction(
              label: 'Вернуть',
              onPressed: () =>
                  _action(() => actions.hide(book.id, hidden: false)),
            ),
          ),
        );
      }
      return;
    }
    if (value == 'obsidian') {
      try {
        await _addToLibrary(book);
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Не удалось добавить в библиотеку: ${describeError(error)}',
              ),
            ),
          );
        }
      }
      return;
    }
    if (value == 'share') {
      await _action(() async {
        final files = book.payload!['format'] == 'audio'
            ? await widget.assets!.audioTracks(book.id)
            : shelfSources.byBook[book.id] ?? <LocalAsset>[];
        await shareBookFiles(files);
      });
      return;
    }
    if (value == 'reading-plan') {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ReadingPlanPage(repository: widget.repository, bookId: book.id),
        ),
      );
      return;
    }
    if (value == 'details') {
      final deleted = deletedReadingBooks.contains(book.id);
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => ReadingBookPage(
            repository: widget.repository,
            book: book,
            assets: widget.assets,
            asset: shelfSources.first(book.id),
            onRead:
                shelfSources.first(book.id) == null ||
                    deletedReadingBooks.contains(book.id)
                ? null
                : (note) async {
                    // A quote opens in the file it was taken from.
                    final asset =
                        shelfSources.byBook[book.id]
                            ?.where((a) => a.hash == note?.hash)
                            .firstOrNull ??
                        shelfSources.first(book.id);
                    if (asset != null) await _openReader(asset, note: note);
                  },
            actions: () => _bookActions(book),
            onAction: (id) async {
              // The card saves status and details itself: read them first.
              await _reload();
              final fresh = await widget.repository.record(book.id) ?? book;
              if (!mounted) return true;
              await _bookMenu(fresh, id);
              await _reload();
              return books.any((b) => b.id == book.id) &&
                  (deleted || !deletedReadingBooks.contains(book.id));
            },
          ),
        ),
      );
      await _reload();
      return;
    }
    if (value == 'status') {
      final audio = book.payload!['format'] == 'audio';
      final next = await showBookStatusDialog(
        context,
        current: _status(book),
        names: audio
            ? const {
                'planned': 'В планах',
                'active': 'Слушаю',
                'paused': 'Отложена',
                'abandoned': 'Брошена',
                'finished': 'Завершена',
              }
            : readingStatusNames,
      );
      if (next != null && next != _status(book) && mounted) {
        await _bookMenu(book, next);
      }
      return;
    }
    if (value == 'favorite') {
      final prefix = book.payload!['format'] == 'audio' ? 'audio' : 'reading';
      await _action(
        () => readingLibrary.update('$prefix-book:${book.id}', {
          'favorite': bookPrefs[book.id]?['favorite'] != true,
        }),
      );
      return;
    }
    if (value == 'collections') {
      await showLibraryCollections(
        context,
        widget.repository,
        bookId: book.id,
        audio: book.payload!['format'] == 'audio',
      );
      await _reload();
      return;
    }
    if (value == 'metadata') {
      final asset = shelfSources.first(book.id);
      if (asset != null && widget.assets != null) {
        await _action(
          () => readingLibrary.index(widget.assets!, asset, retry: true),
        );
      }
      return;
    }
    if (value == 'session') {
      await _addSession(book);
      return;
    }
    if (value == 'reconnect') {
      await _reconnectAudio(book);
      return;
    }
    if (value == 'folder') {
      if (widget.assets == null) return;
      await _action(
        () => showBookFolderDialog(
          context,
          widget.assets!,
          widget.audio,
          book.id,
        ),
      );
      return;
    }
    await _action(() async {
      await setShelfStatus(widget.repository, book, value);
    });
    await personalLibrary.reload();
  }

  /// What a text book offers right on the shelf; the rest is in its card.
  static const _textMenu = {
    'restore-deleted',
    'details',
    'status',
    'favorite',
    'collections',
    'obsidian',
    'delete-book',
  };

  String _statusName(LibraryRecord book) {
    final status = _status(book);
    if (status == 'active' && book.payload!['format'] == 'audio') {
      return 'Слушаю';
    }
    return readingStatusNames[status] ?? status;
  }

  /// Everything this book supports now, with labels of its current state.
  Map<String, String> _bookActions(LibraryRecord book) {
    final audio = book.payload!['format'] == 'audio';
    final asset = shelfSources.first(book.id);
    final deleted = !audio && deletedReadingBooks.contains(book.id);
    return {
      if (deleted && widget.assets != null)
        'restore-deleted': 'Добавить файл заново',
      'obsidian':
          personalLibrary.sourceDraft(book.id) != null &&
              isUnreadSeriesItem(personalLibrary.sourceDraft(book.id)!.item) &&
              !isLibraryDeleted(personalLibrary.sourceDraft(book.id)!.item)
          ? 'Карточка серии'
          : personalLibrary.forBook(book.id) == null ||
                personalLibrary.forBook(book.id)!.state == 'removed' ||
                (!isFinishedLibraryItem(
                      personalLibrary.forBook(book.id)!.item,
                    ) &&
                    personalLibrary
                            .forBook(book.id)!
                            .item
                            .values['pepehub_auto_discovered'] !=
                        false)
          ? 'Добавить в библиотеку'
          : isLibraryDeleted(personalLibrary.forBook(book.id)!.item)
          ? 'Вернуть в библиотеку'
          : libraryState(personalLibrary.forBook(book.id)!),
      if (!deleted &&
          Platform.isAndroid &&
          widget.assets != null &&
          asset != null)
        'share': 'Поделиться файлом книги',
      'favorite': bookPrefs[book.id]?['favorite'] == true
          ? 'Убрать из избранного'
          : 'В избранное',
      'collections': 'Коллекции книги',
      if (personalLibrary.sourceDraft(book.id) case final entry?
          when isSeriesCatalogItem(entry.item))
        'delete-library-card': 'Удалить карточку библиотеки…',
      if (!audio) ...{
        'source': 'Источник и файл',
        if (widget.assets != null &&
            asset != null &&
            (!Platform.isAndroid ||
                asset.path.startsWith('content:') ||
                readingSourcePaths.containsKey(book.id)))
          'reveal-book': Platform.isAndroid
              ? 'Показать папку файла'
              : 'Показать в проводнике',
        'details': 'Карточка книги',
        if (!deleted && asset != null) 'metadata': 'Обновить сведения из файла',
        if (widget.assets != null) ...{
          if (!deleted) 'hide-book': 'Скрыть с полки',
          'delete-book': 'Удалить…',
        },
      },
      'status': 'Статус: ${_statusName(book)}',
      'session': 'Записать сессию',
      if (audio) ...{
        if (widget.assets != null) ...{
          'hide-book': 'Скрыть с полки',
          'delete-book': 'Удалить…',
        },
        'folder': 'Переименовать / переместить папку',
        'reconnect': 'Указать папку заново',
      },
    };
  }

  Widget _bookMenuButton(LibraryRecord book) {
    final audio = book.payload!['format'] == 'audio';
    return IconButton(
      tooltip: 'Действия с книгой',
      icon: const Icon(Icons.more_vert),
      onPressed: () async {
        final action = await showBookActionMenu(
          context: context,
          repository: widget.repository,
          title: _title(book),
          audio: audio,
          available: {
            for (final MapEntry(:key, :value) in _bookActions(book).entries)
              if (audio || _textMenu.contains(key)) key: value,
          },
        );
        if (mounted && action != null) await _bookMenu(book, action);
      },
    );
  }
}
