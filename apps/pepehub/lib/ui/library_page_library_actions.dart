part of 'library_page.dart';

/// Adding shelf books and recommendations to the personal library.
extension _LibraryPageLibraryActions on _LibraryPageState {
  /// «Книга прослушана»: how the listening went, and the offer to rate the
  /// book and add it to the library. Only the listener's choice adds it.
  Future<void> _offerFinishedAudioBook(String id, AudioController audio) async {
    try {
      final book = await widget.repository.record(id);
      if (book == null || book.deleted || !mounted) return;
      final stats = await loadAudioBookFinishStats(
        widget.repository,
        id,
        lengthMs: audio.timeline.totalMs,
      );
      await personalLibrary.loadCached();
      if (!mounted) return;
      final linked = personalLibrary.forBook(id);
      final inLibrary =
          linked != null &&
          !isLibraryDeleted(linked.item) &&
          isFinishedLibraryItem(linked.item);
      final author = book.payload?['author'];
      final choice = await showAudioFinishedSheet(
        context,
        title: '${book.payload?['title'] ?? audio.title}',
        author: author is List ? author.join(', ') : '${author ?? ''}',
        stats: stats,
        inLibrary: inLibrary,
      );
      if (choice == AudioFinishedChoice.library && mounted) {
        await _addToLibrary(book);
      }
    } catch (_) {
      // The offer is a convenience: listening never fails because of it.
    }
  }

  /// A text book left halfway is offered as paused and without an end date.
  Map<String, dynamic> _archiveStatus(LibraryRecord book) {
    final status = book.payload!['format'] == 'audio'
        ? 'finished'
        : libraryStatusForShelf(_status(book));
    return {'status': status, if (status != 'finished') 'endDate': null};
  }

  /// Why a book being read arrives as «Отложена».
  String? _archiveNotice(LibraryRecord book, Map<String, dynamic> values) =>
      values['status'] == 'paused' && _status(book) != 'paused'
      ? 'Книга ещё не дочитана, а в библиотеке хранятся результаты чтения. Поэтому статус здесь — «Отложено», на полке он не изменится. Статус можно выбрать другой.'
      : null;

  Future<void> _addToLibrary(LibraryRecord book) async {
    await personalLibrary.loadCached();
    if (!mounted) return;
    final linked =
        personalLibrary.forBook(book.id) ??
        personalLibrary.sourceDraft(book.id);
    if (linked != null &&
        isSeriesCatalogItem(linked.item) &&
        !isLibraryDeleted(linked.item) &&
        (isFinishedLibraryItem(linked.item) ||
            linked.item.values['pepehub_auto_discovered'] == false)) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              LibraryWorkPage(library: personalLibrary, itemId: linked.item.id),
        ),
      );
      return;
    }
    // A service record of the file is no answer to «which card is this».
    final free =
        linked == null ||
            linked.state == 'removed' ||
            !isSeriesCatalogItem(linked.item)
        ? await personalLibrary.linkableCards()
        : const <LibraryEntry>[];
    if (!mounted) return;
    // Link a file to an existing personal card rather than duplicating it.
    if (free.isNotEmpty) {
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Добавить в библиотеку'),
          children: [
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, 'create'),
              child: const Text('Создать карточку в библиотеке'),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, 'link'),
              child: const Text('Связать с существующей карточкой'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'link') {
        final id = await pickLibraryCard(context, [
          for (final entry in free)
            (
              id: entry.item.id,
              title: entry.item.title,
              details: [
                if (entry.item.authors.isNotEmpty) entry.item.authors,
                entry.item.path,
              ].join('\n'),
            ),
        ]);
        if (id != null && mounted) {
          final target = personalLibrary.entries
              .where((e) => e.item.id == id)
              .first
              .item;
          final preview = await personalLibrary.previewLink(book, target);
          if (!mounted) return;
          final policy = await reviewLibraryLink(context, target, preview);
          if (policy != null) {
            await personalLibrary.link(id, book.id, policy: policy);
          }
        }
        return;
      }
    }
    if (linked != null && linked.state != 'removed') {
      final editableItem = linked.item.withValues({
        ...linked.item.values,
        // A card coming back from the trash keeps its result and its dates.
        if (!isLibraryDeleted(linked.item) ||
            !libraryStatusesLocal.containsKey(libraryStatus(linked.item)))
          ..._archiveStatus(book),
        'pepehub_deleted_at': null,
        'pepehub_recommendation_only': false,
      });
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => LibraryMetadataEditor(
            notice: _archiveNotice(book, editableItem.values),
            saveLabel: 'Добавить в библиотеку',
            coverResolver: personalLibrary.coverReferencePath,
            suggestions: personalLibrary.suggestions,
            seriesEntries: personalLibrary.seriesEntries,
            collection: personalLibrary.collectionFor(linked.item),
            collections:
                (personalLibrary.snapshot?['collections'] as List? ?? [])
                    .map((c) => Map<String, dynamic>.from(c as Map))
                    .toList(),
            syncPolicy: personalLibrary.policies[linked.item.id] ?? const {},
            onSavePolicy: (policy) =>
                personalLibrary.savePolicy(linked.item.id, policy),
            onPickCover: personalLibrary.chooseCover,
            item: editableItem,
            entry: linked,
            onSave: (values) => personalLibrary.add(
              linked.item.withValues(values),
              book.id,
              original: linked.item.values,
              reading: _status(book) == 'active',
            ),
          ),
        ),
      );
      return;
    }
    final source = await personalLibrary.prepareDraft(book);
    final draft = source.withValues({
      ...source.values,
      ..._archiveStatus(book),
    });
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => LibraryMetadataEditor(
          coverResolver: personalLibrary.coverReferencePath,
          suggestions: personalLibrary.suggestions,
          seriesEntries: personalLibrary.seriesEntries,
          collection: personalLibrary.collectionFor(draft),
          collections: (personalLibrary.snapshot?['collections'] as List? ?? [])
              .map((c) => Map<String, dynamic>.from(c as Map))
              .toList(),
          onSavePolicy: (policy) =>
              personalLibrary.savePolicy(draft.id, policy),
          onPickCover: personalLibrary.chooseCover,
          item: draft,
          notice: _archiveNotice(book, draft.values),
          saveLabel: 'Добавить в библиотеку',
          onSave: (values) => personalLibrary.add(
            draft.withValues(values),
            book.id,
            original: draft.values,
            reading: _status(book) == 'active',
          ),
        ),
      ),
    );
  }

  Future<void> _archiveRecommendation(RecommendedBook book) async {
    final audio = await showDialog<bool>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Сохранить результат'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Книга прочитана'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Аудиокнига прослушана'),
          ),
        ],
      ),
    );
    if (audio == null || !mounted) return;
    await personalLibrary.reload();
    var draft = personalLibrary.fromRecommendation(book, audio: audio);
    final existing = personalLibrary.entries
        .where((e) => e.item.id == draft.id)
        .firstOrNull;
    // The library keeps a copy of its own.
    final cover = recommendationLibrary.coverOf(book);
    if (existing == null && cover != null && personalLibrary.covers != null) {
      final hash = await personalLibrary.covers!.upload(
        await File(cover).readAsBytes(),
      );
      draft = draft.withValues({
        ...draft.values,
        'cover': 'pepehub-cover:$hash',
      });
    }
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => LibraryMetadataEditor(
          item: draft,
          collection: personalLibrary.collectionFor(draft),
          suggestions: personalLibrary.suggestions,
          seriesEntries: personalLibrary.seriesEntries,
          coverResolver: personalLibrary.coverReferencePath,
          onPickCover: personalLibrary.chooseCover,
          saveLabel: 'Сохранить в библиотеке',
          onSave: (values) => existing == null
              ? personalLibrary.add(draft.withValues(values), '')
              : personalLibrary.save(
                  existing.item.id,
                  values,
                  original: existing.item.values,
                ),
        ),
      ),
    );
  }
}
