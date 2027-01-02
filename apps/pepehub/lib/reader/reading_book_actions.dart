import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../audio/audio_folder.dart';
import '../media/asset_store.dart';
import '../storage/folder_files.dart';
import 'reading_roots.dart';
import 'reading_book_visibility.dart';

class ReadingBookSource {
  final String path, hash, name;
  final String? root;
  ReadingBookSource(this.path, this.hash, this.name, [this.root]);
}

class ReadingBookWriteAccessRequired implements Exception {
  final String? root;
  final String message;
  const ReadingBookWriteAccessRequired(this.root, this.message);
  @override
  String toString() => message;
}

String readingBookActionMessage(Object error) {
  if (error is PlatformException) {
    return error.message ?? 'Не удалось выполнить действие с файлом книги';
  }
  if (error is StateError) return error.message;
  return error.toString();
}

/// Visibility is local to this device. Removing a file is a separate,
/// explicitly confirmed action and never erases reading history.
class ReadingBookActions {
  final AssetStore assets;
  ReadingBookActions(this.assets);
  Future<bool> requestWriteAccess(
    ReadingBookWriteAccessRequired failure,
  ) async {
    if (failure.root == null) throw failure;
    return await audioFolderChannel.invokeMethod<bool>(
          'requestBookWriteAccess',
          {'root': failure.root},
        ) ??
        false;
  }

  Future<void> hide(String id, {bool hidden = true}) =>
      hideMany([id], hidden: hidden);

  Future<void> hideMany(Iterable<String> ids, {bool hidden = true}) async {
    final selected = ids.toSet();
    if (selected.isEmpty) return;
    await assets.repository.db.transaction(() async {
      for (final id in selected) {
        await assets.repository.setMeta(
          'reading-user-hidden:$id',
          hidden ? '1' : '0',
        );
        await assets.repository.setMeta(
          'reading-library-hidden:$id',
          hidden ? '1' : '0',
        );
      }
    });
    assets.repository.notifyExternalChange();
  }

  Future<List<ReadingBookSource>> sources(String id) async {
    final files = await assets.localBookAssets(id);
    final result = <String, ReadingBookSource>{};
    for (final asset in files) {
      result[asset.path] = ReadingBookSource(
        asset.path,
        asset.hash,
        asset.filename,
      );
      final managed = await assets.managedBookCopy(asset);
      if (managed != null) {
        result[managed.path] = ReadingBookSource(
          managed.path,
          managed.hash,
          managed.filename,
        );
      }
      final legacy = await assets.managedBookCopy(asset, legacyOnly: true);
      if (legacy != null) {
        result[legacy.path] = ReadingBookSource(
          legacy.path,
          legacy.hash,
          legacy.filename,
        );
      }
    }
    final raw = await assets.repository.meta('reading-source-path:$id');
    if (raw != null && files.isNotEmpty) {
      final value = jsonDecode(raw) as Map;
      final root = value['root'] as String,
          relative = value['relativePath'] as String;
      if ((await ReadingRoots(
        assets,
      ).list()).any((r) => r.path == root && r.bookIds.contains(id))) {
        final current = files.first;
        if (root.startsWith('content:')) {
          final path = await _locate(root, relative);
          if (path != null) {
            result[path] = ReadingBookSource(
              path,
              current.hash,
              relative,
              root,
            );
          }
        } else {
          if (p.posix.isAbsolute(relative) ||
              relative
                  .split('/')
                  .any((v) => v == '..' || v.isEmpty || v.contains('\\'))) {
            throw StateError('Недопустимый путь книги');
          }
          final path = p.normalize(p.joinAll([root, ...relative.split('/')]));
          if (!p.isWithin(root, path)) {
            throw StateError('Файл за пределами папки книг');
          }
          result[path] = ReadingBookSource(path, current.hash, relative, root);
        }
      }
    }
    return result.values.toList();
  }

  /// One file is looked up by its path: listing the whole folder for every
  /// book took minutes when many were deleted.
  Future<String?> _locate(String root, String relative) async {
    try {
      return await folderFileSystem(root).source(relative);
    } on FormatException {
      // Android allows names the common folder code does not.
      final folder = await rescanAudioFolder(root, books: true);
      return folder.files.where((f) => f.name == relative).firstOrNull?.path;
    }
  }

  Future<bool> hasRegisteredFiles(String id) async =>
      (await assets.localBookAssets(id, firstOnly: true)).isNotEmpty;

  final _checked = <String, String>{};

  /// A file missing because its drive is disconnected is not a deleted file.
  Future<void> _checkDrive(String path) async {
    var folder = p.rootPrefix(path);
    for (final root in await ReadingRoots(assets).list()) {
      if (p.isWithin(root.path, path)) folder = root.path;
    }
    if (folder.isEmpty || await Directory(folder).exists()) return;
    throw StateError(
      'Папка «$folder» недоступна, файл не удалён. Подключите диск или уберите книгу только из PepeHub.',
    );
  }

  Future<void> _delete(
    ReadingBookSource source, {
    required bool checkOnly,
  }) async {
    if (source.path.startsWith('content:')) {
      try {
        await audioFolderChannel.invokeMethod<void>('deleteBookFile', {
          'uri': source.path,
          'hash': source.hash,
          'checkOnly': checkOnly,
        });
      } on PlatformException catch (error) {
        if (error.code != 'book_write_permission') rethrow;
        final details = error.details;
        throw ReadingBookWriteAccessRequired(
          details is Map ? details['root'] as String? : null,
          error.message ?? 'Нужен доступ на запись к папке книги',
        );
      }
      return;
    }
    final file = File(source.path);
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      await _checkDrive(source.path);
      return;
    }
    if (type != FileSystemEntityType.file ||
        !p.equals(
          await file.resolveSymbolicLinks(),
          p.normalize(file.absolute.path),
        )) {
      throw StateError('Путь книги заменён ссылкой или папкой');
    }
    final stat = await file.stat();
    final stamp = '${stat.size}:${stat.modified.microsecondsSinceEpoch}';
    // Read through once: untouched since the check, it is the same file.
    if (_checked[source.path] != stamp) {
      final same = source.hash.startsWith('external:')
          ? source.hash == 'external:${stat.size}'
          : (await sha256.bind(file.openRead()).first).toString() ==
                source.hash;
      if (!same) {
        throw StateError(
          'Файл изменился. Обновите папку книг перед удалением.',
        );
      }
      _checked[source.path] = stamp;
    }
    if (!checkOnly) {
      await file.delete();
      _checked.remove(source.path);
    }
  }

  Future<void> deleteForever(String id) async {
    final selected = await sources(id);
    await deleteFiles(selected);
    // Only generated files under the application's own cache directories.
    for (final hash in selected.map((s) => s.hash).toSet()) {
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) continue;
      final cache = Directory(p.join(assets.directory.path, 'reading-cache'));
      if (await FileSystemEntity.type(cache.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      await for (final file in cache.list(followLinks: false)) {
        if (file is File && p.basename(file.path).startsWith('$hash.')) {
          await file.delete();
        }
      }
    }
    await assets.repository.db.transaction(
      () => ReadingBookVisibility(assets.repository).deleted(id, byUser: true),
    );
    assets.repository.notifyExternalChange();
  }

  Future<void> deleteFiles(List<ReadingBookSource> selected) async {
    for (final source in selected) {
      await _delete(source, checkOnly: true);
    }
    for (final source in selected) {
      await _delete(source, checkOnly: false);
    }
  }

  Future<void> reveal(String id) async {
    final selected = await sources(id);
    if (selected.isEmpty) throw StateError('У книги нет локального файла');
    final source =
        selected.where((s) => s.root != null).firstOrNull ?? selected.first;
    if (source.path.startsWith('content:') || Platform.isAndroid) {
      await audioFolderChannel.invokeMethod<void>('revealBookFile', {
        'uri': source.path,
        'root': source.root,
      });
    } else if (Platform.isWindows) {
      final exists = await File(source.path).exists();
      final target = exists ? source.path : p.dirname(source.path);
      final result = await Process.run('explorer.exe', [
        if (exists) '/select,',
        p.windows.normalize(target),
      ]);
      // Explorer commonly returns 1 when it delegates to an existing window.
      if (result.exitCode != 0 && result.exitCode != 1) {
        throw StateError('Не удалось открыть Проводник');
      }
    } else {
      await Process.start(Platform.isMacOS ? 'open' : 'xdg-open', [
        if (Platform.isMacOS) '-R',
        Platform.isMacOS ? source.path : p.dirname(source.path),
      ]);
    }
  }
}
