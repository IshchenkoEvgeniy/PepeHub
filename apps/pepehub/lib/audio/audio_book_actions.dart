import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Variable;

import 'package:path/path.dart' as p;

import '../reader/reading_book_actions.dart';
import 'audio_roots.dart';

/// File operations are scoped to one selected book, never its parent folder.
/// Track IDs, durations, locators, artwork and journal records stay intact.
class AudioBookActions extends ReadingBookActions {
  AudioBookActions(super.assets);

  @override
  Future<bool> hasRegisteredFiles(String id) async =>
      (await assets.audioTracks(id, firstOnly: true)).isNotEmpty ||
      await super.hasRegisteredFiles(id);

  @override
  Future<void> hideMany(Iterable<String> ids, {bool hidden = true}) async {
    await assets.repository.db.transaction(() async {
      for (final id in ids.toSet()) {
        await assets.repository.setMeta(
          'audio-user-hidden:$id',
          hidden ? '1' : '0',
        );
        await assets.repository.setMeta(
          'audio-library-hidden:$id',
          hidden ? '1' : '0',
        );
      }
    });
    assets.repository.notifyExternalChange();
  }

  /// A missing file was deleted only when its folder is still there; a
  /// disconnected drive says nothing about it.
  Future<void> _checkDrive(String path) async {
    var folder = p.rootPrefix(path);
    for (final root in await AudioRoots(assets).list()) {
      if (p.isWithin(root.path, path)) folder = root.path;
    }
    if (folder.isEmpty || await Directory(folder).exists()) return;
    throw StateError(
      'Папка «$folder» недоступна, файлы не удалены. Подключите диск или уберите книгу только из PepeHub.',
    );
  }

  @override
  Future<void> deleteForever(String id) async {
    final tracks = await assets.audioTracks(id);
    final trackIds = tracks.map((track) => track.id).toSet();
    final legacy = await assets.localBookAssets(id);
    final selected = <String, ReadingBookSource>{};
    for (final track in [
      ...tracks,
      ...legacy.where((a) => !trackIds.contains(a.id)),
    ]) {
      if (selected.containsKey(track.path)) continue;
      // A shared physical file must not disappear from another book/edition.
      final shared = await assets.repository.db
          .customSelect(
            'SELECT 1 FROM audio_tracks t JOIN audio_editions e ON e.id=t.edition_id '
            'JOIN audio_resources r ON r.sha256=t.asset_hash '
            'WHERE r.path=? AND e.book_id<>? '
            'UNION ALL SELECT 1 FROM local_assets WHERE path=? AND book_id<>? LIMIT 1',
            variables: [
              Variable(track.path),
              Variable(id),
              Variable(track.path),
              Variable(id),
            ],
          )
          .getSingleOrNull();
      if (shared != null) {
        throw StateError(
          'Файл используется другой аудиокнигой. Уберите книгу из списка.',
        );
      }
      var hash = track.hash;
      // Folder links have opaque external: IDs. Hash only on explicit deletion,
      // streaming one file at a time; never read audio bytes for a shelf screen.
      if (hash.startsWith('external:')) {
        if (track.path.startsWith('content:')) {
          if (track.bytes <= 0) {
            throw StateError(
              'Не удалось проверить размер аудиофайла. Обновите папку аудиокниг или уберите книгу из списка.',
            );
          }
          // Android checks the registered size and exact document URI instead.
          hash = 'external:${track.bytes}';
        } else {
          final file = File(track.path);
          final type = await FileSystemEntity.type(
            track.path,
            followLinks: false,
          );
          if (type == FileSystemEntityType.notFound) {
            await _checkDrive(track.path);
            continue;
          }
          if (type != FileSystemEntityType.file ||
              (track.bytes > 0 && await file.length() != track.bytes)) {
            throw StateError('Файл изменился. Обновите папку аудиокниг.');
          }
          hash = (await sha256.bind(file.openRead()).first).toString();
        }
      }
      selected[track.path] = ReadingBookSource(
        track.path,
        hash,
        track.filename,
      );
    }
    await deleteFiles(selected.values.toList());
    await hide(id);
  }
}
