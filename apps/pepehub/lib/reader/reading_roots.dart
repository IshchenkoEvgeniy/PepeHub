import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../audio/audio_folder.dart';
import '../media/asset_store.dart';
import '../media/folder_scan_progress.dart';
export '../media/folder_scan_progress.dart';
import '../media/verified_stream_copy.dart';
import '../media/library_folder_preference.dart';
import '../media/library_recovery.dart';
import '../data/repository.dart';
import '../library/book_trash.dart';
import 'book_archive.dart';
import 'book_formats.dart';
import 'reading_book_visibility.dart';
import 'reading_library.dart';
import 'reading_log.dart';
import 'same_book.dart';
import 'reading_state_move.dart';
import '../diagnostics/user_message.dart';

// Folder scans share one progress model with audiobook folders.
typedef ReadingScanCancelled = FolderScanCancelled;
typedef ReadingScanProgress = FolderScanProgress;
ValueNotifier<FolderScanProgress?> get activeReadingScan => activeFolderScan;

class ReadingRoot {
  final String key, path, title;
  final List<String> bookIds;
  final List<String>? presentBookIds;
  final DateTime? lastScan;
  final List<String> warnings;
  final Map<String, dynamic>? report;
  List<String> get availableIds => presentBookIds ?? bookIds;
  ReadingRoot(
    this.key,
    this.path,
    this.title,
    this.bookIds, {
    this.presentBookIds,
    this.lastScan,
    this.warnings = const [],
    this.report,
  });
}

/// Per-folder cache of file hashes; outside the `reading-library-root:`
/// range so [ReadingRoots.list] never reads it as a folder.
const _hashCachePrefix = 'reading-root-hashes:';

class ReadingRoots {
  final AssetStore assets;
  ReadingRoots(this.assets);
  Future<List<ReadingRoot>> list() async {
    final rows = await assets.repository.db
        .customSelect(
          "SELECT key,value FROM metadata WHERE key>='reading-library-root:' AND key<'reading-library-root;'",
        )
        .get();
    return [
      for (final row in rows)
        _root(
          row.read<String>('key'),
          jsonDecode(row.read<String>('value')) as Map<String, dynamic>,
        ),
    ];
  }

  ReadingRoot _root(String key, Map<String, dynamic> value) => ReadingRoot(
    key,
    value['path'] as String,
    value['title'] as String,
    (value['bookIds'] as List).cast<String>(),
    presentBookIds: (value['presentBookIds'] as List?)?.cast<String>(),
    lastScan: DateTime.tryParse('${value['lastScan']}'),
    warnings: (value['warnings'] as List?)?.cast<String>() ?? const [],
    report: (value['lastReport'] as Map?)?.cast<String, dynamic>(),
  );
  Future<void> rename(ReadingRoot root, String title) async {
    final clean = title.trim();
    if (clean.isEmpty || clean.length > 500) {
      throw ArgumentError('Название: от 1 до 500 символов');
    }
    await assets.repository.db.transaction(() async {
      final raw = await assets.repository.meta(root.key);
      if (raw == null) throw StateError('Папка уже отключена');
      await assets.repository.setMeta(
        root.key,
        jsonEncode({
          ...jsonDecode(raw) as Map,
          'title': clean,
          'displayTitle': clean,
        }),
      );
    });
    assets.repository.notifyExternalChange();
  }

  Future<ReadingRoot> refresh(
    ReadingRoot root, {
    ReadingScanProgress? progress,
  }) => connectFromScan(root.path, progress: progress);

  /// Checks the folders one by one: one on a disconnected drive does not hold
  /// up the others and is named in `failed`.
  Future<
    ({int checked, int added, int missing, int errors, List<String> failed})
  >
  refreshEach(List<ReadingRoot> roots, {ReadingScanProgress? progress}) async {
    var checked = 0, added = 0, missing = 0, errors = 0;
    final failed = <String>[];
    for (final (index, root) in roots.indexed) {
      progress?.update(
        title: roots.length == 1
            ? 'Проверка «${root.title}»'
            : 'Папка ${index + 1} из ${roots.length}: ${root.title}',
      );
      try {
        final result = await refresh(root, progress: progress);
        checked++;
        added += (result.report?['added'] as num? ?? 0).toInt();
        missing += (result.report?['missing'] as num? ?? 0).toInt();
        errors += result.warnings.length;
      } on ReadingScanCancelled {
        rethrow;
      } catch (e) {
        failed.add('«${root.title}»: ${describeError(e)}');
      }
    }
    return (
      checked: checked,
      added: added,
      missing: missing,
      errors: errors,
      failed: failed,
    );
  }

  Future<ReadingRoot> connectFromScan(
    String path, {
    ReadingScanProgress? progress,
  }) async {
    progress?.update(
      phase: 'Поиск файлов',
      done: 0,
      total: 0,
      cancellable: true,
    );
    final folder = await rescanAudioFolder(path, books: true);
    progress?.check();
    return connect(folder, skipUnreadable: true, progress: progress);
  }

  Future<void> disconnect(ReadingRoot root) async {
    await assets.repository.db.transaction(() async {
      await LibraryFolderPreference(
        assets.repository,
        reading: true,
      ).replace(root.key, null);
      await assets.repository.db.customStatement(
        'DELETE FROM metadata WHERE key IN (?,?,?)',
        [
          root.key,
          root.key.replaceFirst('reading-library-root:', _hashCachePrefix),
          readingJournalCacheKey(root.path),
        ],
      );
      final remaining = (await list()).expand((r) => r.availableIds).toSet();
      for (final id in root.bookIds) {
        if (!remaining.contains(id)) {
          final managed = await assets.restoreManagedBookCopy(id);
          final imported =
              managed ||
              await assets.repository.meta('reading-imported:$id') == '1';
          if (managed) {
            await ReadingBookVisibility(assets.repository).available(id);
          }
          if (managed) {
            await assets.repository.setMeta('reading-imported:$id', '1');
          }
          await assets.repository.setMeta(
            'reading-library-hidden:$id',
            imported &&
                    await assets.repository.meta('reading-user-hidden:$id') !=
                        '1'
                ? '0'
                : '1',
          );
          if (imported) {
            await assets.repository.db.customStatement(
              'DELETE FROM metadata WHERE key=?',
              ['reading-source-path:$id'],
            );
          }
        } else {
          await _useOtherCopy(id, root.path);
        }
      }
    });
    assets.repository.notifyExternalChange();
  }

  /// The book is no longer in the folder [lost] but is in another connected
  /// one: it opens from there. Paths come from the last check of that folder.
  Future<void> _useOtherCopy(String id, String lost) async {
    final repository = assets.repository;
    final raw = await repository.meta('reading-source-path:$id');
    if (raw == null || (jsonDecode(raw) as Map)['root'] != lost) return;
    final files = await assets.localBookAssets(id);
    for (final root in await list()) {
      if (root.path == lost ||
          root.path.startsWith('content:') ||
          !root.availableIds.contains(id)) {
        continue;
      }
      final cache = await repository.meta(
        root.key.replaceFirst('reading-library-root:', _hashCachePrefix),
      );
      if (cache == null) continue;
      for (final MapEntry(:key, :value) in (jsonDecode(cache) as Map).entries) {
        final asset = files
            .where((a) => value is Map && a.hash == value['hash'])
            .firstOrNull;
        if (asset == null) continue;
        final path = p.joinAll([root.path, ...p.posix.split('$key')]);
        if (!await File(path).exists()) continue;
        if (!assets.isManagedBookPath(asset)) {
          await repository.db.customStatement(
            'UPDATE local_assets SET path=?,filename=? WHERE id=?',
            [path, p.basename(path), asset.id],
          );
        }
        await repository.setMeta(
          'reading-source-path:$id',
          jsonEncode({'root': root.path, 'relativePath': '$key'}),
        );
        return;
      }
    }
  }

  Future<ReadingRoot> connect(
    AudioFolder folder, {
    Map<String, ({String hash, int bytes})> verified = const {},
    bool skipUnreadable = false,
    ReadingScanProgress? progress,
    // Choosing a folder is an explicit add: its books leave the trash.
    // A plain refresh keeps the user's removals.
    bool restoreRemoved = false,
  }) async {
    final path = folder.root!;
    final key = 'reading-library-root:${sha256.convert(utf8.encode(path))}';
    final ids = <String>[];
    final present = <String>{};
    final warnings = <String>[];
    // What this check could not see is neither present nor missing.
    final unseen = <String>{};
    var added = 0, updated = 0, duplicates = 0, notBooks = 0;
    if (folder.skipped.isNotEmpty) {
      if (!skipUnreadable) {
        throw StateError('Нет доступа к папке «${folder.skipped.first}»');
      }
      for (final name in folder.skipped) {
        warnings.add('$name: папка недоступна');
      }
    }
    final scannedHashes = <String>{};
    final candidates =
        <({String name, String path, String format, String hash, int size})>[];
    final total = folder.files.length;
    // Hashes of the previous scan by relative path and file stamp: an
    // unchanged file is not read again, so a refresh takes seconds.
    final cacheKey = '$_hashCachePrefix${sha256.convert(utf8.encode(path))}';
    final cached = <String, Map<String, dynamic>>{};
    try {
      final raw = await assets.repository.meta(cacheKey);
      if (raw != null) {
        for (final e in (jsonDecode(raw) as Map).entries) {
          if (e.value is Map) cached['${e.key}'] = (e.value as Map).cast();
        }
      }
    } catch (_) {
      // A damaged cache only costs a full re-hash.
    }
    final nextCache = <String, Map<String, dynamic>>{
      for (final e in cached.entries)
        if (folder.skipped.any((s) => e.key.startsWith('$s/'))) e.key: e.value,
    };
    progress?.update(
      phase: 'Проверка файлов',
      done: 0,
      total: total,
      cancellable: true,
    );
    // What has been read is kept in portions and on cancel: the next check
    // goes on from there.
    Future<void> saveCache() => assets.repository.setMeta(
      cacheKey,
      jsonEncode({...cached, ...nextCache}),
    );
    final sinceSaved = Stopwatch()..start();
    for (final (index, file) in folder.files.indexed) {
      // Hashing is the slow part; cancelling here leaves the library untouched.
      if (progress?.cancelled == true) await saveCache();
      progress?.check();
      if (sinceSaved.elapsed > const Duration(seconds: 15)) {
        await saveCache();
        sinceSaved.reset();
      }
      if (progress != null && (index % 10 == 0 || index == total - 1)) {
        progress.update(done: index);
      }
      try {
        final format = bookFormat(file.name);
        final declaredSize = await file.length();
        final maxSize = (format == 'pdf' ? 256 : 64) * 1024 * 1024;
        if (declaredSize > maxSize && _plainZip(file.name)) {
          notBooks++;
          continue;
        }
        if (declaredSize > maxSize) {
          throw StateError('Недопустимый размер: ${file.name}');
        }
        var actualBytes = 0;
        final stamp = await folderFileStamp(file);
        final hit = cached[file.name];
        final known =
            verified[file.name] ??
            (stamp != null &&
                    hit?['stamp'] == stamp &&
                    hit?['bytes'] == declaredSize &&
                    hit?['hash'] is String
                ? (hash: hit!['hash'] as String, bytes: declaredSize)
                : null);
        if (known != null &&
            (known.bytes != declaredSize ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(known.hash))) {
          throw StateError('Файл изменился: ${file.name}');
        }
        final tail = _ZipTail();
        var ended = true;
        final hash = known != null
            ? known.hash
            : file is FolderAudioFile && file is! SafAudioFile
            ? await _hashInBackground(
                file.path,
                onRead: (bytes, zipEnd) {
                  actualBytes = bytes;
                  ended = zipEnd;
                },
              )
            : (await sha256
                      .bind(
                        file.openRead().map((chunk) {
                          actualBytes += chunk.length;
                          if (actualBytes > maxSize ||
                              declaredSize > 0 && actualBytes > declaredSize) {
                            throw StateError('Файл изменился: ${file.name}');
                          }
                          tail.add(chunk);
                          return chunk;
                        }),
                      )
                      .first)
                  .toString();
        if (known != null) {
          actualBytes = known.bytes;
        } else if (tail.bytes.isNotEmpty) {
          ended = tail.hasZipEnd;
        }
        if (actualBytes == 0 ||
            declaredSize > 0 && actualBytes != declaredSize) {
          throw StateError('Файл изменился: ${file.name}');
        }
        final notBook =
            _plainZip(file.name) &&
            (known != null && hit?['hash'] == hash && hit?['book'] is bool
                ? hit!['book'] == false
                : !await _holdsOneFb2(file));
        // A book already on the shelf stays there, whatever became of it.
        final damaged =
            format == 'epub' &&
            (known == null
                ? !ended
                : hit?['hash'] == hash && hit?['damaged'] == true) &&
            await assets.byHash(hash) == null;
        if (stamp != null) {
          nextCache[file.name] = {
            'stamp': stamp,
            'bytes': actualBytes,
            'hash': hash,
            if (_plainZip(file.name)) 'book': !notBook,
            if (damaged) 'damaged': true,
          };
        }
        if (damaged) {
          unseen.add(file.name.replaceAll('\\', '/'));
          warnings.add(
            '${file.name}: файл повреждён или скопирован не полностью',
          );
          continue;
        }
        if (notBook) {
          notBooks++;
          continue;
        }
        if (!scannedHashes.add(hash)) {
          duplicates++;
          continue;
        }
        candidates.add((
          name: file.name,
          path: file.path,
          format: format,
          hash: hash,
          size: actualBytes,
        ));
      } catch (e) {
        if (!skipUnreadable) rethrow;
        unseen.add(file.name.replaceAll('\\', '/'));
        warnings.add('${file.name}: ${describeError(e)}');
      }
    }
    progress?.check();
    // A file whose content changed is compared with the former one before
    // anything is written: it may as well be another book under the same name.
    final edited = <String, LocalAsset>{};
    final unreadable = <String>{};
    final former = await assets.repository.meta(key);
    final replaced = former == null
        ? const <String, String>{}
        : await _booksByPath(key, jsonDecode(former) as Map);
    for (final file in candidates) {
      progress?.check();
      final old = await _formerFile(file, replaced[file.name], scannedHashes);
      if (old == null) continue;
      switch (await _sameBook(old, file)) {
        case true:
          edited[file.hash] = old;
        case false:
          break;
        case null:
          // Perhaps still being copied: the book waits for the whole file.
          unreadable.add(file.hash);
          unseen.add(file.name.replaceAll('\\', '/'));
          warnings.add('${file.name}: файл изменился и пока не читается');
      }
    }
    progress?.check();
    progress?.update(phase: 'Сохранение', done: total, cancellable: false);
    await assets.repository.db.transaction(() async {
      final previous = await assets.repository.meta(key);
      if (previous != null) {
        // A temporarily missing file stays associated with its root and retains its notes/history.
        ids.addAll((jsonDecode(previous) as Map)['bookIds'].cast<String>());
      }
      // Deleted for good: these ids will never have a file again.
      final erased = {
        for (final row
            in await assets.repository.db
                .customSelect(
                  "SELECT id FROM records WHERE type='book' AND deleted=1",
                )
                .get())
          row.read<String>('id'),
      };
      ids.removeWhere(erased.contains);
      final knownIds = ids.toSet();
      final purged = await assets.repository.metadataPrefixes([
        BookTrash.purgedFilePrefix,
      ]);
      for (final file in candidates) {
        final hash = file.hash, format = file.format, size = file.size;
        if (unreadable.contains(hash)) continue;
        var existing = await assets.byHash(hash);
        final purgedKey = '${BookTrash.purgedFilePrefix}$hash';
        if (purged.containsKey(purgedKey)) {
          if (existing == null && previous != null && !restoreRemoved) continue;
          await assets.repository.db.customStatement(
            'DELETE FROM metadata WHERE key=?',
            [purgedKey],
          );
        }
        if (existing == null && edited[hash] != null) {
          existing = await _moveToEdited(edited[hash]!, hash, size);
        }
        if (existing != null &&
            (await assets.repository.record(existing.bookId))
                    ?.payload?['format'] ==
                'audio') {
          continue;
        }
        final id = existing?.bookId ?? uuid.v4();
        if (existing == null) {
          added++;
          await assets.repository.put('book', id, {
            'title': p.basenameWithoutExtension(file.name),
            'authors': <String>[],
            'format': format,
            'status': 'planned',
          });
          await assets.repository.db.customStatement(
            'INSERT INTO local_assets(id,book_id,filename,path,sha256,bytes) VALUES(?,?,?,?,?,?)',
            [uuid.v4(), id, p.basename(file.name), file.path, hash, size],
          );
        } else {
          updated++;
          final managed = await assets.managedBookCopy(existing);
          if (managed != null || assets.isManagedBookPath(existing)) {
            await assets.repository.setMeta('reading-imported:$id', '1');
          }
          await assets.repository.db.customStatement(
            'UPDATE local_assets SET path=?,filename=? WHERE id=?',
            [
              managed?.path ?? file.path,
              managed?.filename ?? p.basename(file.name),
              existing.id,
            ],
          );
        }
        present.add(id);
        await ReadingBookVisibility(assets.repository).available(id);
        await assets.repository.setMeta(
          'reading-source-path:$id',
          jsonEncode({
            'root': path,
            'relativePath': file.name.replaceAll('\\', '/'),
          }),
        );
        if (knownIds.add(id)) ids.add(id);
      }
      // Keep historical IDs for reconnects, while removing absent sources from
      // the shelf. Independently imported copies and other roots remain usable.
      final other = (await list())
          .where((r) => r.key != key)
          .expand((r) => r.availableIds)
          .toSet();
      final paths = warnings.isEmpty
          ? const <String, String>{}
          : await assets.repository.metadataPrefixes(['reading-source-path:']);
      bool uncertain(String id) {
        if (warnings.isEmpty) return false;
        try {
          final source = jsonDecode(paths['reading-source-path:$id'] ?? '');
          if (source is! Map || source['root'] != path) return true;
          final name = '${source['relativePath']}';
          return unseen.contains(name) ||
              folder.skipped.any((s) => name.startsWith('$s/'));
        } on FormatException {
          return true;
        }
      }

      final missing = [
        for (final id in ids)
          if (!present.contains(id) && !uncertain(id)) id,
      ];
      final gone = missing.toSet();
      final before = {
        if (previous != null)
          ...?((jsonDecode(previous) as Map)['presentBookIds'] as List?)
              ?.cast<String>(),
      };
      final reported =
          previous != null &&
          (jsonDecode(previous) as Map)['presentBookIds'] != null;
      // Books lost long ago are already marked; only new losses are reported.
      final marked = await ReadingBookVisibility(assets.repository)
          .deletedIds();
      for (final id in missing.where(
        (id) => !other.contains(id) && !marked.contains(id),
      )) {
        if (await assets.restoreManagedBookCopy(id)) {
          await ReadingBookVisibility(assets.repository).available(id);
        } else {
          await ReadingBookVisibility(assets.repository).deleted(id);
        }
      }
      for (final id in missing.where(other.contains)) {
        await _useOtherCopy(id, path);
      }
      await assets.repository.setMeta(
        key,
        jsonEncode({
          if (previous != null) ...jsonDecode(previous) as Map<String, dynamic>,
          'path': path,
          'title': previous == null
              ? folder.title
              : (jsonDecode(previous) as Map)['displayTitle'] ?? folder.title,
          if (previous != null &&
              (jsonDecode(previous) as Map)['displayTitle'] != null)
            'displayTitle': (jsonDecode(previous) as Map)['displayTitle'],
          'lastScan': DateTime.now().toUtc().toIso8601String(),
          'warnings': warnings,
          'lastReport': {
            'found': folder.foundFiles,
            'supported': folder.files.length,
            'added': added,
            'updated': updated,
            'unsupported': folder.unsupportedFiles + notBooks,
            'duplicates': duplicates,
            'errors': warnings.length,
            'missing': missing
                .where(
                  (id) => reported ? before.contains(id) : !marked.contains(id),
                )
                .length,
          },
          'bookIds': ids,
          'presentBookIds': [
            ...present,
            for (final id in ids)
              if (!present.contains(id) &&
                  !gone.contains(id) &&
                  before.contains(id))
                id,
          ],
        }),
      );
      await assets.repository.setMeta(cacheKey, jsonEncode(nextCache));
    });
    if (restoreRemoved && present.isNotEmpty) {
      final trashed = await assets.repository.metadataPrefixes([
        Repository.removedShelfBookPrefix,
      ]);
      await BookTrash(assets.repository).restore(
        present.where(
          (id) => trashed['${Repository.removedShelfBookPrefix}$id'] == '1',
        ),
      );
    }
    try {
      final notes = <String>[];
      final damaged = await recoverReadingRoot(assets, path, ids);
      if (damaged.isNotEmpty) {
        notes.add(
          'Повреждённые файлы истории пропущены (${damaged.length}): '
          '${damaged.take(3).join(', ')}',
        );
      }
      // The journals of earlier days name the former file; no other device
      // could match them to the present one.
      for (final old in edited.values) {
        try {
          await ReadingLog(assets.repository).exportAll(bookId: old.bookId);
        } catch (e) {
          notes.add(
            '${old.filename}: журнал чтения не обновлён: ${describeError(e)}',
          );
        }
      }
      if (notes.isNotEmpty) {
        final saved = jsonDecode((await assets.repository.meta(key))!) as Map;
        await assets.repository.setMeta(
          key,
          jsonEncode({
            ...saved,
            'warnings': [...warnings, ...notes],
          }),
        );
      }
    } finally {
      assets.repository.notifyExternalChange();
    }
    return _root(
      key,
      jsonDecode((await assets.repository.meta(key))!) as Map<String, dynamic>,
    );
  }

  /// Reads a file off the interface thread.
  static Future<String> _hashInBackground(
    String path, {
    required void Function(int bytes, bool zipEnd) onRead,
  }) async {
    final result = await Isolate.run(() async {
      var bytes = 0;
      final tail = _ZipTail();
      final digest = await sha256
          .bind(
            File(path).openRead().map((chunk) {
              bytes += chunk.length;
              tail.add(chunk);
              return chunk;
            }),
          )
          .first;
      return (hash: '$digest', bytes: bytes, zipEnd: tail.hasZipEnd);
    });
    onRead(result.bytes, result.zipEnd);
    return result.hash;
  }

  static bool _plainZip(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.zip') && !lower.endsWith('.fb2.zip');
  }

  /// A plain ZIP is a book only when it packs a single FB2.
  static Future<bool> _holdsOneFb2(XFile file) async {
    final data = BytesBuilder(copy: false);
    // openRead also works for files of Android folders.
    await file.openRead().forEach(data.add);
    try {
      return BookArchive(data.takeBytes()).entries.keys
              .where((name) => name.toLowerCase().endsWith('.fb2'))
              .length ==
          1;
    } catch (_) {
      return false;
    }
  }

  /// Books the previous scan found in this folder only, by relative path.
  Future<Map<String, String>> _booksByPath(String key, Map root) async {
    final present = {...?(root['presentBookIds'] as List?)?.cast<String>()};
    for (final other in await list()) {
      if (other.key != key) present.removeAll(other.availableIds);
    }
    final sources = await assets.repository.metadataPrefixes([
      'reading-source-path:',
    ]);
    final result = <String, String>{};
    for (final id in present) {
      try {
        final source = jsonDecode(sources['reading-source-path:$id'] ?? '');
        if (source is Map && source['root'] == root['path']) {
          result['${source['relativePath']}'] = id;
        }
      } on FormatException {
        continue;
      }
    }
    return result;
  }

  /// The file that lay at the place of [file] with another content, if that
  /// content is nowhere in the folder now.
  Future<LocalAsset?> _formerFile(
    ({String name, String path, String format, String hash, int size}) file,
    String? bookId,
    Set<String> scannedHashes,
  ) async {
    if (bookId == null || await assets.byHash(file.hash) != null) return null;
    final repo = assets.repository;
    if ((await repo.record(bookId))?.deleted != false) return null;
    final files = await assets.localBookAssets(bookId);
    if (files.length != 1) return null;
    final old = files.single;
    if (scannedHashes.contains(old.hash) ||
        bookFormat(old.filename) != file.format ||
        await assets.managedBookCopy(old) != null) {
      return null;
    }
    return old;
  }

  /// Whether [file] is an edition of the book in [old] (metadata, cover,
  /// corrections) rather than another book; null when it cannot be read.
  Future<bool?> _sameBook(
    LocalAsset old,
    ({String name, String path, String format, String hash, int size}) file,
  ) async {
    final library = ReadingLibrary(assets.repository);
    final before = await library.value('reading-index:${old.hash}');
    await library.index(
      assets,
      LocalAsset(
        id: old.id,
        bookId: old.bookId,
        filename: p.basename(file.name),
        path: file.path,
        hash: file.hash,
        bytes: file.size,
      ),
    );
    final after = await library.value('reading-index:${file.hash}');
    if (after['error'] != null) {
      await assets.repository.db.customStatement(
        'DELETE FROM metadata WHERE key=?',
        ['reading-index:${file.hash}'],
      );
      return null;
    }
    return sameBookIndex(
      before,
      after,
      sameCover: await _sameFile(before['cover'], after['cover']),
    );
  }

  static Future<bool> _sameFile(Object? a, Object? b) async {
    if (a is! String || b is! String) return false;
    try {
      return listEquals(
        await File(a).readAsBytes(),
        await File(b).readAsBytes(),
      );
    } on FileSystemException {
      return false;
    }
  }

  /// The reading state of [old] moves to its new content.
  Future<LocalAsset?> _moveToEdited(
    LocalAsset old,
    String hash,
    int bytes,
  ) async {
    final repo = assets.repository;
    await moveReadingState(repo, old.bookId, from: old.hash, to: hash);
    await repo.db.customStatement(
      'UPDATE local_assets SET sha256=?,bytes=? WHERE id=?',
      [hash, bytes, old.id],
    );
    return assets.byHash(hash);
  }

  Future<LocalAsset> forReading(LocalAsset asset) async {
    if (!asset.path.startsWith('content:')) return asset;
    final maxBytes =
        (bookFormat(asset.filename) == 'pdf' ? 256 : 64) * 1024 * 1024;
    if (asset.bytes <= 0 || asset.bytes > maxBytes) {
      throw StateError('Недопустимый размер книги. Обновите папку книг.');
    }
    // Text/PDF engines need a seekable local file. Cache only the opened book.
    final cache = Directory(p.join(assets.directory.path, 'reading-cache'));
    await cache.create(recursive: true);
    final file = File(
      p.join(cache.path, '${asset.hash}${p.extension(asset.filename)}'),
    );
    if (!await file.exists()) {
      final temporary = File('${file.path}.partial');
      try {
        final copied = await copyVerifiedStream(
          SafAudioFile(asset.path, asset.filename, asset.bytes).openRead(),
          temporary,
          expectedBytes: asset.bytes,
        );
        if (copied.hash != asset.hash) {
          throw StateError('Файл изменился. Обновите папку книг.');
        }
        await temporary.rename(file.path);
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    }
    return LocalAsset(
      id: asset.id,
      bookId: asset.bookId,
      filename: asset.filename,
      path: file.path,
      hash: asset.hash,
      bytes: asset.bytes,
    );
  }
}

/// The end of a file being read. Every whole ZIP, and so every EPUB, closes
/// with a directory record there; a file cut short has none.
class _ZipTail {
  static const _reach = 65557;
  Uint8List bytes = Uint8List(0);
  void add(List<int> chunk) {
    final all =
        (BytesBuilder(copy: false)
              ..add(bytes)
              ..add(chunk))
            .takeBytes();
    bytes = all.length <= _reach
        ? all
        : Uint8List.sublistView(all, all.length - _reach);
  }

  bool get hasZipEnd {
    for (var i = bytes.length - 22; i >= 0; i--) {
      if (bytes[i] == 0x50 &&
          bytes[i + 1] == 0x4B &&
          bytes[i + 2] == 5 &&
          bytes[i + 3] == 6) {
        return true;
      }
    }
    return false;
  }
}
