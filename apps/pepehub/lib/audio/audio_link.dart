import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;

import '../data/repository.dart';
import 'audio_folder.dart';
import 'audio_import.dart' show naturalAudioOrder;

/// Device-local source references. No audio bytes are opened, hashed or copied.
/// `external:` resource keys are opaque IDs, never content hashes.
class AudioLinkService {
  final Repository repository;
  AudioLinkService(this.repository);

  Future<String> connect(
    List<XFile> files, {
    required String root,
    required String title,
    String? replaceBookId,
    bool restoreRemoved = false,
  }) async {
    if (files.isEmpty || files.length > 1000 || root.isEmpty) {
      throw ArgumentError('Выберите папку с 1–1000 аудиофайлов');
    }
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty || cleanTitle.length > 500) {
      throw ArgumentError('Укажите название книги');
    }
    final names = [
      for (final file in files)
        file is FolderAudioFile ? file.name : p.basename(file.path),
    ];
    if (names.toSet().length != files.length) {
      throw ArgumentError('Повторяющиеся пути треков');
    }
    final sizes = [for (final file in files) await file.length()];
    final key = 'audio-folder:${sha256.convert(utf8.encode(root))}';
    return repository.db.transaction(() async {
      final linked = await repository.meta(key);
      final existingId = replaceBookId ?? linked;
      if (existingId != null) {
        final book = await repository.record(existingId);
        if (book == null || book.deleted) {
          throw StateError(
            'Книга удалена. Подключение не восстановит её автоматически.',
          );
        }
        if (replaceBookId != null && linked != null && linked != existingId) {
          throw StateError('Эта папка уже подключена к другой книге');
        }
        final tracks = await repository.db
            .customSelect(
              'SELECT t.id,t.title,r.bytes FROM audio_tracks t JOIN audio_editions e ON e.id=t.edition_id JOIN audio_resources r ON r.sha256=t.asset_hash WHERE e.book_id=? ORDER BY t.ordinal',
              variables: [Variable(existingId)],
            )
            .get();
        await _relink(existingId, tracks, files, names, sizes);
        final oldKey = await repository.meta('audio-folder-book:$existingId');
        if (oldKey != null && oldKey != key) {
          await repository.db.customStatement(
            'DELETE FROM metadata WHERE key=? AND value=?',
            [oldKey, existingId],
          );
        }
        await repository.setMeta(key, existingId);
        await repository.setMeta('audio-folder-book:$existingId', key);
        if (restoreRemoved) {
          await repository.restoreRemovedShelfBook(existingId, audio: true);
        }
        return existingId;
      }
      final bookId = uuid.v4(), editionId = uuid.v4();
      await repository.put('book', bookId, {
        'title': cleanTitle,
        'authors': <String>[],
        'format': 'audio',
        'status': 'planned',
      });
      await repository.db.customStatement(
        'INSERT INTO audio_editions VALUES(?,?,1)',
        [editionId, bookId],
      );
      for (var i = 0; i < files.length; i++) {
        final trackId = uuid.v4();
        final resource = 'external:$trackId';
        await repository.db.customStatement(
          'INSERT INTO audio_resources VALUES(?,?,?)',
          [resource, files[i].path, sizes[i] < 0 ? 0 : sizes[i]],
        );
        await repository.db.customStatement(
          'INSERT INTO audio_tracks VALUES(?,?,?,?,?,NULL)',
          [trackId, editionId, resource, i, names[i]],
        );
      }
      await repository.setMeta(key, bookId);
      await repository.setMeta('audio-folder-book:$bookId', key);
      return bookId;
    });
  }

  /// Points the book's tracks to [files], which may have changed: chapters
  /// added, renamed, encoded again or removed. Tracks keep their IDs, so the
  /// place, bookmarks and history stay.
  Future<void> _relink(
    String bookId,
    List<QueryRow> tracks,
    List<XFile> files,
    List<String> names,
    List<int> sizes,
  ) async {
    final byName = {for (var i = 0; i < files.length; i++) names[i]: i};
    final trackOf = <int, String>{}, changed = <String>{};
    final lost = <QueryRow>[];
    var same = 0;
    for (final track in tracks) {
      final id = track.read<String>('id'), bytes = track.read<int>('bytes');
      final i = byName[track.read<String>('title')];
      if (i == null) {
        lost.add(track);
        continue;
      }
      trackOf[i] = id;
      if (sizes[i] >= 0 && bytes > 0 && sizes[i] != bytes) {
        changed.add(id);
      } else {
        same++;
      }
    }
    // A renamed file is known by its size, when no other has the same.
    int? renamed(QueryRow track) {
      final bytes = track.read<int>('bytes');
      if (bytes <= 0) return null;
      final free = [
        for (var i = 0; i < files.length; i++)
          if (!trackOf.containsKey(i) && sizes[i] == bytes) i,
      ];
      return free.length == 1 &&
              lost.where((t) => t.read<int>('bytes') == bytes).length == 1
          ? free.single
          : null;
    }

    final moved = <String, int>{
      for (final track in lost) track.read<String>('id'): ?renamed(track),
    };
    for (final MapEntry(key: id, value: i) in moved.entries) {
      trackOf[i] = id;
      same++;
    }
    lost.removeWhere((t) => moved.containsKey(t.read<String>('id')));
    // Another book's folder shares a few names at most.
    if (same == 0 || same * 2 < tracks.length) {
      throw StateError(
        'Состав или размеры файлов отличаются. Выберите прежнюю книгу; позиция сохранена.',
      );
    }
    final order = [for (final track in tracks) track.read<String>('id')];
    final editionId =
        (await repository.db
                .customSelect(
                  'SELECT edition_id FROM audio_tracks WHERE id=?',
                  variables: [Variable(order.first)],
                )
                .getSingle())
            .read<String>('edition_id');
    // A chapter that is gone and was never touched is dropped; one with a
    // place, a bookmark or history waits for its file.
    for (final track in lost) {
      final id = track.read<String>('id');
      if (await _used(id)) continue;
      order.remove(id);
      for (final table in ['audio_chapters', 'audio_tracks']) {
        await repository.db.customStatement(
          'DELETE FROM $table WHERE ${table == 'audio_tracks' ? 'id' : 'track_id'}=?',
          [id],
        );
      }
    }
    final added = <String, int>{};
    final byOrder = [for (var i = 0; i < files.length; i++) i]
      ..sort((a, b) => naturalAudioOrder(names[a], names[b]));
    String? before;
    for (final i in byOrder) {
      final known = trackOf[i];
      if (known == null) {
        final id = trackOf[i] = uuid.v4();
        added[id] = i;
        order.insert(before == null ? 0 : order.indexOf(before) + 1, id);
      }
      before = trackOf[i];
    }
    for (final MapEntry(key: i, value: id) in trackOf.entries) {
      final resource = 'external:$id';
      await repository.db.customStatement(
        'INSERT INTO audio_resources VALUES(?,?,?) ON CONFLICT(sha256) DO UPDATE SET path=excluded.path,bytes=excluded.bytes',
        [resource, files[i].path, sizes[i] < 0 ? 0 : sizes[i]],
      );
      if (added.containsKey(id)) continue;
      await repository.db.customStatement(
        'UPDATE audio_tracks SET asset_hash=?,title=?${changed.contains(id) ? ',duration_ms=NULL' : ''} WHERE id=?',
        [resource, names[i], id],
      );
    }
    if (added.isEmpty && changed.isEmpty && order.length == tracks.length) {
      return;
    }
    // Places are unique: out of the way first.
    await repository.db.customStatement(
      'UPDATE audio_tracks SET ordinal=ordinal+1000000 WHERE edition_id=?',
      [editionId],
    );
    for (final (ordinal, id) in order.indexed) {
      if (added[id] case final i?) {
        await repository.db.customStatement(
          'INSERT INTO audio_tracks VALUES(?,?,?,?,?,NULL)',
          [id, editionId, 'external:$id', ordinal, names[i]],
        );
      } else {
        await repository.db.customStatement(
          'UPDATE audio_tracks SET ordinal=? WHERE id=?',
          [ordinal, id],
        );
      }
    }
    // Lengths are measured again for the new list of chapters.
    await repository.db.customStatement(
      "DELETE FROM metadata WHERE key>=? AND key<?",
      [
        'audio-duration-bounds-v1:$editionId:',
        'audio-duration-bounds-v1:$editionId;',
      ],
    );
  }

  Future<bool> _used(String trackId) async =>
      await repository.db
          .customSelect(
            'SELECT 1 FROM audio_progress WHERE track_id=? '
            "UNION ALL SELECT 1 FROM records WHERE type IN ('audio_event','audio_note','audio_bookmark') "
            "AND json_valid(payload) AND json_extract(payload,'\$.trackId')=? LIMIT 1",
            variables: [Variable(trackId), Variable(trackId)],
          )
          .getSingleOrNull() !=
      null;
}
