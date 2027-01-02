import 'dart:convert';

import 'package:drift/drift.dart' show Variable;

import '../data/database_schema.dart';
import '../data/repository.dart';
import 'hidden_files.dart' show shownTitles;
import '../reader/reading_book_visibility.dart';
import '../reader/reading_state_move.dart';
import 'purged_books.dart';

/// A book or audiobook removed from PepeHub and kept in the trash.
class TrashedBook {
  final String id, title;
  final bool audio, hasSource;

  /// When it was removed; null for removals made before the trash existed.
  final DateTime? removedAt;
  const TrashedBook(
    this.id,
    this.title, {
    required this.audio,
    required this.hasSource,
    this.removedAt,
  });
}

/// One trash for books and audiobooks removed from PepeHub.
///
/// Removal keeps the record, progress, notes and history, so restoring is
/// lossless. A book stays here for [retentionDays] (30 by default) and is then
/// deleted for good. Files are never touched by the trash itself.
class BookTrash {
  final Repository repository;
  const BookTrash(this.repository);

  static const removedAtPrefix = 'book-shelf-removed-at:';

  /// Contents of books deleted for good: a folder refresh passes them over,
  /// only choosing the folder or the file again adds them.
  static const purgedFilePrefix = 'reading-purged-file:';
  static const retentionKey = 'book-trash-retention-days';

  /// Retention starts no earlier than this, so updating the app never deletes
  /// books removed by older versions straight away.
  static const policyStartKey = 'book-trash-policy-start';
  static const retentionChoices = [0, 7, 30, 90];

  Future<void> move(Iterable<String> ids) async {
    final selected = ids.toSet();
    if (selected.isEmpty) return;
    final now = DateTime.now().toUtc().toIso8601String();
    await repository.db.transaction(() async {
      await repository.removeShelfBooks(selected);
      for (final id in selected) {
        await repository.setMeta('$removedAtPrefix$id', now);
      }
    });
    repository.notifyExternalChange();
  }

  Future<void> restore(Iterable<String> ids) async {
    final selected = ids.toSet();
    if (selected.isEmpty) return;
    await repository.db.transaction(() async {
      for (final id in selected) {
        final book = await repository.record(id);
        final audio = book?.payload?['format'] == 'audio';
        final files = ReadingBookVisibility(repository);
        final missing =
            !audio &&
            await repository.meta('${ReadingBookVisibility.prefix}$id') == '1';
        await repository.restoreRemovedShelfBook(id, audio: audio);
        // Its file is still gone: the book returns to «Файл не найден».
        if (missing) await files.deleted(id);
        await repository.db.customStatement(
          'DELETE FROM metadata WHERE key=?',
          ['$removedAtPrefix$id'],
        );
      }
    });
    repository.notifyExternalChange();
  }

  /// Books in the trash, newest first. List projection only.
  Future<List<TrashedBook>> list() async {
    final rows = await repository.db
        .customSelect(
          '''
      SELECT b.id,json_extract(b.payload,'\$.title') AS title,
        IFNULL(json_extract(b.payload,'\$.format'),'')='audio' AS audio,
        at.value AS removed_at,
        (EXISTS(SELECT 1 FROM local_assets a WHERE a.book_id=b.id)
          OR EXISTS(SELECT 1 FROM audio_editions e WHERE e.book_id=b.id)) AS has_source
      FROM metadata m
      JOIN records b ON b.id=substr(m.key,?) AND b.type='book' AND b.deleted=0
      LEFT JOIN metadata at ON at.key=?||b.id
      WHERE m.key>=? AND m.key<? AND m.value='1'
      ''',
          variables: [
            Variable(Repository.removedShelfBookPrefix.length + 1),
            const Variable(removedAtPrefix),
            const Variable(Repository.removedShelfBookPrefix),
            Variable('${Repository.removedShelfBookPrefix}￿'),
          ],
        )
        .get();
    final titles = await shownTitles(repository, [
      for (final row in rows) row.read<String>('id'),
    ]);
    final books = [
      for (final row in rows)
        TrashedBook(
          row.read<String>('id'),
          titles[row.read<String>('id')] ??
              row.readNullable<String>('title') ??
              'Без названия',
          audio: row.read<int>('audio') == 1,
          hasSource: row.read<int>('has_source') == 1,
          removedAt: DateTime.tryParse(
            row.readNullable<String>('removed_at') ?? '',
          )?.toLocal(),
        ),
    ];
    books.sort((a, b) {
      final x = a.removedAt, y = b.removedAt;
      if (x == null || y == null) {
        return x == null && y == null
            ? a.title.compareTo(b.title)
            : (x == null ? 1 : -1);
      }
      return y.compareTo(x);
    });
    return books;
  }

  /// Deletes books for good: the record, its file registrations, folder
  /// bindings, shelf settings and the personal library's service record for
  /// the file. Cards the user added to the library, statistics and notes stay.
  /// Audio editions, tracks and positions go too, so reconnecting the folder
  /// later adds the files as new books. [withNotes] also deletes notes,
  /// bookmarks and progress; statistics stay in any case.
  Future<void> purge(Iterable<String> ids, {bool withNotes = false}) async {
    final selected = ids.toSet();
    if (selected.isEmpty) return;
    await repository.db.transaction(() async {
      for (final id in selected) {
        final audio =
            (await repository.record(id))?.payload?['format'] == 'audio';
        if (withNotes && audio) {
          await repository.db.customStatement(
            "UPDATE records SET deleted=1,revision=revision+1 WHERE type='audio_note' "
            "AND deleted=0 AND json_valid(payload) AND json_extract(payload,'\$.bookId')=?",
            [id],
          );
        }
        if (withNotes && !audio) {
          final files = await repository.db
              .customSelect(
                'SELECT sha256 FROM local_assets WHERE book_id=?',
                variables: [Variable(id)],
              )
              .get();
          await eraseReadingState(repository, id, [
            for (final row in files) row.read<String>('sha256'),
          ]);
        }
        if (!audio) {
          await repository.db.customStatement(
            "INSERT OR REPLACE INTO metadata(key,value) SELECT ?||sha256,'1' FROM local_assets WHERE book_id=?",
            [purgedFilePrefix, id],
          );
        }
        if (audio) await _excludeAudioFolder(id);
        await repository.delete('book', id);
        await repository.db.customStatement(
          'DELETE FROM local_assets WHERE book_id=?',
          [id],
        );
        await purgeAudioEditionsWhere(repository.db, '?', [id]);
        await repository.db.customStatement(
          "DELETE FROM metadata WHERE key>='audio-folder:' AND key<'audio-folder;' AND value=?",
          [id],
        );
        final keys = [
          '$removedAtPrefix$id',
          '${Repository.removedShelfBookPrefix}$id',
          ...purgedBookMetaKeys(id),
        ];
        await repository.db.customStatement(
          'DELETE FROM metadata WHERE key IN '
          '(${List.filled(keys.length, '?').join(',')})',
          keys,
        );
      }
      await discardPurgedBookDrafts(repository, sourceIds: selected);
    });
    repository.notifyExternalChange();
  }

  /// A refresh passes the folder of a deleted audiobook over, as one the user
  /// left out. Connecting the folder again offers it anew.
  Future<void> _excludeAudioFolder(String id) async {
    final source = await repository.meta('audio-source-path:$id');
    if (source == null) return;
    final folder = (jsonDecode(source) as Map)['relativePath'];
    if (folder is! String) return;
    final roots = await repository.metadataPrefixes(['audio-library-root:']);
    for (final MapEntry(:key, :value) in roots.entries) {
      final root = jsonDecode(value) as Map<String, dynamic>;
      if (!(root['bookIds'] as List? ?? const []).contains(id)) continue;
      await repository.setMeta(
        key,
        jsonEncode({
          ...root,
          'excluded': {...?root['excluded'] as List?, folder}.toList(),
        }),
      );
    }
  }

  Future<int> retentionDays() async {
    final value = int.tryParse(await repository.meta(retentionKey) ?? '');
    return retentionChoices.contains(value) ? value! : 30;
  }

  Future<void> setRetention(int days) async {
    if (!retentionChoices.contains(days)) {
      throw ArgumentError('Срок хранения: 0, 7, 30 или 90 дней');
    }
    await repository.setMeta(retentionKey, '$days');
    await purgeExpired();
  }

  /// Removes books kept longer than the retention period. Returns how many.
  Future<int> purgeExpired({DateTime? now}) async {
    final days = await retentionDays();
    if (days == 0) return 0;
    final current = now ?? DateTime.now();
    var start = DateTime.tryParse(await repository.meta(policyStartKey) ?? '');
    if (start == null) {
      start = current;
      await repository.setMeta(
        policyStartKey,
        current.toUtc().toIso8601String(),
      );
    }
    final cutoff = current.subtract(Duration(days: days));
    final expired = [
      for (final book in await list())
        if ((book.removedAt == null || book.removedAt!.isBefore(start)
                ? start
                : book.removedAt!)
            .isBefore(cutoff))
          book.id,
    ];
    await purge(expired);
    return expired.length;
  }
}
