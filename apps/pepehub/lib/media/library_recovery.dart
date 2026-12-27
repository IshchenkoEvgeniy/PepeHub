import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Variable;

import '../data/database_schema.dart';
import '../data/repository.dart';

import '../audio/audio_roots.dart';
import '../audio/audio_sidecar.dart';
import '../reader/reading_library.dart';
import '../reader/reading_state_move.dart';
import 'asset_store.dart';
import 'support_files.dart';
import '../diagnostics/user_message.dart';

/// Merges the folder's snapshots and journals. Returns the files that cannot
/// be read: a damaged one stays where it is and does not stop new ones from
/// being saved beside it.
Future<List<String>> recoverAudioRoot(AssetStore assets, AudioRoot root) async {
  final failures = <String>[], damaged = <String>[];
  await assets.repository.setMeta(
    'recovery-error:${root.key}',
    'Восстановление не завершено',
  );
  final files = await supportFiles(root.path);
  final protectedPositions = <String>{};
  final protectedEvents = {
    for (final row
        in await assets.repository.db
            .customSelect("SELECT id FROM records WHERE type='audio_event'")
            .get())
      row.read<String>('id'),
  };
  for (final row
      in await assets.repository.db
          .customSelect(
            'SELECT e.book_id,p.position_ms FROM audio_progress p JOIN audio_editions e ON e.id=p.edition_id',
          )
          .get()) {
    if (row.read<int>('position_ms') > 0) {
      protectedPositions.add(row.read<String>('book_id'));
    }
  }
  // A deliberate rewind to zero is still protected when local listening exists.
  for (final row
      in await assets.repository.db
          .customSelect(
            "SELECT DISTINCT ${SchemaSql.audioEventBook} AS book_id FROM records "
            "WHERE ${SchemaSql.audioEventRows} AND deleted=0 "
            "AND json_extract(payload,'\$.kind')='listen' "
            "AND json_extract(payload,'\$.wallMs')>0",
          )
          .get()) {
    protectedPositions.add(row.read<String>('book_id'));
  }
  // Snapshot names contain creation time. Restore newest available position
  // first, then merge older journals without rewinding existing progress.
  files.sort((a, b) {
    final x = a.name.contains('library-'), y = b.name.contains('library-');
    if (x != y) return x ? -1 : 1;
    final base = b.name
        .replaceFirst(RegExp(r'\.bak$'), '')
        .compareTo(a.name.replaceFirst(RegExp(r'\.bak$'), ''));
    return base != 0 ? base : a.name.compareTo(b.name);
  });
  final known = await AudioRootFiles.load(assets, root.bookIds);
  for (final file in files) {
    if (!file.name.contains('library-') && !file.name.contains('events-')) {
      continue;
    }
    final Map<String, dynamic> snapshot;
    try {
      final String text;
      try {
        text = await file.read();
      } on FileSystemException catch (e) {
        // Broken text is damage; a file that cannot be opened now is not.
        if (e.osError != null) rethrow;
        damaged.add(file.name);
        continue;
      } on FormatException {
        damaged.add(file.name);
        continue;
      }
      try {
        snapshot = parseAudioSnapshot(text);
      } catch (_) {
        damaged.add(file.name);
        continue;
      }
    } catch (e) {
      failures.add('${file.name}: ${describeError(e)}');
      continue;
    }
    try {
      await restoreAudioSnapshot(
        assets,
        root,
        snapshot,
        backup: false,
        merge: true,
        preserveProgressBookIds: protectedPositions,
        preserveEventIds: protectedEvents,
        files: known,
      );
    } catch (e) {
      failures.add('${file.name}: ${describeError(e)}');
    }
  }
  await assets.repository.setMeta(
    'recovery-error:${root.key}',
    failures.join('\n'),
  );
  if (failures.isNotEmpty) {
    throw StateError(
      'Часть истории не восстановлена. Исходные журналы сохранены. ${failures.first}',
    );
  }
  return damaged;
}

/// Restores what a reading log carries beyond the position: PDF page and
/// view, the book's shelf settings, bookmarks and reader notes. Existing
/// local values are never overwritten.
Future<void> _restoreFileState(
  Repository repo,
  LocalAsset asset,
  Map book, {
  bool replacePlace = false,
}) async {
  final hash = asset.hash;
  Future<void> setIfAbsent(String key, String value) async {
    if (await repo.meta(key) == null) await repo.setMeta(key, value);
  }

  if (replacePlace) {
    for (final key in ['pdf', 'pdf-view', 'reader-layout-version']) {
      await repo.db.customStatement('DELETE FROM metadata WHERE key=?', [
        '$key:$hash',
      ]);
    }
  }
  if (book['pdfPage'] case final String page when int.tryParse(page) != null) {
    await setIfAbsent('pdf:$hash', page);
  }
  // Journals of older versions name the layout only in the text index.
  final layout =
      book['layout'] ?? (book['reading-index'] as Map?)?['layoutVersion'];
  if (int.tryParse('$layout') != null) {
    await setIfAbsent('reader-layout-version:$hash', '$layout');
  }
  if (book['pdfView'] case final Map view when view.isNotEmpty) {
    await setIfAbsent('pdf-view:$hash', jsonEncode(view));
  }
  if (book['prefs'] case final Map prefs when prefs.isNotEmpty) {
    // Collections are ids of this device's shelf groups; they do not exist
    // on another device.
    final portable = Map<String, dynamic>.from(prefs)..remove('collections');
    final key = 'reading-book:${asset.bookId}';
    final local = await repo.meta(key);
    final current = local == null
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(local) as Map);
    await repo.setMeta(key, jsonEncode({...portable, ...current}));
  }
  if (book['bookmarks'] case final Map bookmarks) {
    for (final e in bookmarks.entries) {
      if (e.value is! Map || '${e.key}'.isEmpty || '${e.key}'.contains(':')) {
        continue;
      }
      await setIfAbsent('reader-bookmark:$hash:${e.key}', jsonEncode(e.value));
    }
  }
  if (book['notes'] case final List notes) {
    for (final raw in notes) {
      if (raw is! Map || raw['id'] is! String || raw['hash'] != hash) continue;
      // The note follows the file; its book id is this device's.
      await setIfAbsent(
        'reading-note:${raw['id']}',
        jsonEncode({...raw, 'bookId': asset.bookId}),
      );
    }
  }
}

/// Whether the first ISO time is after the second; no time is the oldest.
bool _later(String a, String b) {
  final x = DateTime.tryParse(a), y = DateTime.tryParse(b);
  return x != null && (y == null || x.isAfter(y));
}

/// Journals already read, by name and stamp; valid for one set of books.
const readingJournalCachePrefix = 'reading-journals-read:';

String readingJournalCacheKey(String path) =>
    '$readingJournalCachePrefix${sha256.convert(utf8.encode(path))}';

/// One device's own file of a day: nobody else replaces it, so its backup
/// holds nothing the file itself lacks.
final _deviceJournal = RegExp(r'reading-\d{4}-\d{2}-\d{2}-[a-f0-9]{8}\.json$');

Future<Object?> _decodeJournal(String text) => text.length < 64 * 1024
    ? Future.sync(() => jsonDecode(text))
    : Isolate.run(() => jsonDecode(text));

/// Reads the folder's reading journals that changed since the last check.
/// Returns the names of damaged files: they are left alone and skipped.
Future<List<String>> recoverReadingRoot(
  AssetStore assets,
  String path,
  List<String> ids,
) async {
  final repo = assets.repository;
  final library = ReadingLibrary(repo);
  final failures = <String>[], damaged = <String>[];
  await repo.setMeta(
    'reading-recovery-error:$path',
    'Восстановление не завершено',
  );
  final cacheKey = readingJournalCacheKey(path);
  final books = await repo.db
      .customSelect(
        "SELECT book_id||':'||sha256 AS book FROM local_assets "
        'WHERE book_id IN (SELECT value FROM json_each(?)) ORDER BY book',
        variables: [Variable(jsonEncode(ids))],
      )
      .get();
  // A new book may have its history in a journal read long ago.
  final fingerprint =
      '${sha256.convert(utf8.encode([for (final row in books) row.read<String>('book')].join('\n')))}';
  var known = const <String, dynamic>{};
  try {
    final cached = await library.value(cacheKey);
    if (cached['books'] == fingerprint) {
      known = (cached['files'] as Map).cast<String, dynamic>();
    }
  } catch (_) {
    // A damaged cache only costs reading the journals again.
  }
  final read = <String, String>{};
  final intact = <String>{};
  for (final file in await supportFiles(path)) {
    // A '.partial' file is an unfinished write left by an interrupted save.
    if (!file.name.contains('reading-') || file.name.contains('.partial')) {
      continue;
    }
    if (file.name.endsWith('.bak')) {
      final original = file.name.substring(0, file.name.length - 4);
      if (intact.contains(original) && _deviceJournal.hasMatch(original)) {
        continue;
      }
    }
    final stamp = file.stamp;
    if (stamp != null && known[file.name] == stamp) {
      read[file.name] = stamp;
      intact.add(file.name);
      continue;
    }
    try {
      final packet =
          await _decodeJournal(await file.read()) as Map<String, dynamic>;
      if (packet['format'] != 'pepehub-reading-log' || packet['version'] != 1) {
        continue;
      }
      await repo.db.transaction(() async {
        final changed = packet['changed'] is Map
            ? packet['changed'] as Map
            : const <String, Object?>{};
        // A change made on this device wins over one made elsewhere.
        Future<bool> ownChange(String id) async {
          final mark = await repo.meta(
            '${ReadingLibrary.changedSessionPrefix}$id',
          );
          return mark != null && !mark.endsWith(ReadingLibrary.remoteChange);
        }

        for (final MapEntry(:key, :value) in changed.entries) {
          if (value != 'deleted' || await ownChange('$key')) continue;
          await repo.db.customStatement('DELETE FROM metadata WHERE key=?', [
            'reading-session:$key',
          ]);
          final manual = await repo.record('$key');
          if (manual?.type == 'session') await repo.delete('session', '$key');
          await repo.setMeta(
            '${ReadingLibrary.changedSessionPrefix}$key',
            'deleted${ReadingLibrary.remoteChange}',
          );
        }
        for (final raw in packet['sessions'] as List) {
          final session = Map<String, dynamic>.from(raw as Map);
          final asset = await assets.byHash(session['hash'] as String);
          if (asset == null || !ids.contains(asset.bookId)) continue;
          session['bookId'] = asset.bookId;
          final key = 'reading-session:${session['id']}';
          final markKey =
              '${ReadingLibrary.changedSessionPrefix}${session['id']}';
          final mark = await repo.meta(markKey);
          final corrected =
              changed[session['id']] == 'edited' &&
              (mark == null || mark == 'edited${ReadingLibrary.remoteChange}');
          if (corrected) {
            await repo.setMeta(markKey, 'edited${ReadingLibrary.remoteChange}');
          } else if (mark != null) {
            continue;
          }
          final previous = await library.value(key);
          final end = DateTime.parse(session['endedAt'] as String);
          if (!corrected &&
              previous.isNotEmpty &&
              !end.isAfter(DateTime.parse(previous['endedAt'] as String))) {
            continue;
          }
          await repo.setMeta(key, jsonEncode(session));
          final pendingKey = 'reading-recovered-position:${asset.hash}';
          final pending = await library.value(pendingKey);
          if (pending.isEmpty ||
              end.isAfter(DateTime.parse(pending['endedAt'] as String))) {
            await repo.setMeta(
              pendingKey,
              jsonEncode({
                'position': session['position'],
                'endedAt': session['endedAt'],
              }),
            );
          }
          final dates = await library.value('reading-dates:${asset.bookId}');
          final started = session['startedAt'] as String;
          if (dates['startedAt'] == null ||
              DateTime.parse(started)
                  .isBefore(DateTime.parse(dates['startedAt'] as String))) {
            await library.update('reading-dates:${asset.bookId}', {
              'startedAt': started,
            });
          }
        }
        for (final raw in packet['manualSessions'] as List? ?? []) {
          final saved = Map<String, dynamic>.from(raw as Map);
          final hash = saved.remove('hash') as String?;
          final id = saved.remove('id') as String?;
          if (hash == null || id == null) continue;
          final asset = await assets.byHash(hash);
          if (asset == null || !ids.contains(asset.bookId)) continue;
          if (await repo.record(id) != null ||
              await repo.meta('${ReadingLibrary.changedSessionPrefix}$id') !=
                  null) {
            continue;
          }
          saved['bookId'] = asset.bookId;
          await repo.put('session', id, saved);
        }
        for (final raw in packet['books'] as List? ?? []) {
          final book = raw as Map;
          final hash = book['hash'] as String;
          final asset = await assets.byHash(hash);
          if (asset == null || !ids.contains(asset.bookId)) continue;
          // Bookmarks, notes and settings are restored only for a file this
          // device has never opened: on the device that wrote the log a note
          // deleted later must not come back from an older day's packet.
          // Packets are read newest first, so the newest copy wins.
          //
          // Several devices write a file for the same day, and each names the
          // place it knows: until the book is opened here, the latest wins.
          final place = book['reader'] is Map
              ? book['reader'] as Map
              : const {};
          final placeAt = '${place['updatedAt'] ?? ''}';
          final erased = await repo.meta('$erasedStateKey:$hash');
          if (erased != null && !_later(placeAt, erased)) continue;
          final current = await library.value('reader:$hash');
          final currentAt = '${current['updatedAt'] ?? ''}';
          final replace =
              current.isNotEmpty &&
              await repo.meta('$restoredPositionKey:$hash') == currentAt &&
              _later(placeAt, currentAt);
          if (replace ||
              current.isEmpty && await repo.meta('pdf:$hash') == null) {
            await _restoreFileState(repo, asset, book, replacePlace: replace);
            if (place.isNotEmpty) {
              await repo.setMeta('$restoredPositionKey:$hash', placeAt);
            }
          }
          for (final prefix in [
            'reader',
            'reading-coverage',
            'reading-index',
          ]) {
            final value = book[prefix];
            final key = '$prefix:$hash';
            if (value is Map &&
                value.isNotEmpty &&
                (replace && prefix != 'reading-index' ||
                    await repo.meta(key) == null)) {
              await repo.setMeta(
                key,
                jsonEncode(
                  prefix == 'reading-index'
                      ? {...value, 'cover': null, 'needsCoverRefresh': true}
                      : value,
                ),
              );
            }
          }
          final dates = book['dates'];
          if (dates is Map) {
            await repo.setMeta(
              'reading-dates:${asset.bookId}',
              jsonEncode({
                ...dates,
                ...await library.value('reading-dates:${asset.bookId}'),
              }),
            );
          }
        }
      });
      intact.add(file.name);
      if (stamp != null) read[file.name] = stamp;
    } on FormatException {
      damaged.add(file.name);
    } on TypeError {
      damaged.add(file.name);
    } on FileSystemException catch (e) {
      // Broken text is damage; a file that cannot be opened now is not.
      if (e.osError == null) {
        damaged.add(file.name);
      } else {
        failures.add('${file.name}: ${describeError(e)}');
      }
    } catch (e) {
      failures.add('${file.name}: ${describeError(e)}');
    }
  }
  await repo.setMeta(
    cacheKey,
    jsonEncode({'books': fingerprint, 'files': read}),
  );
  await repo.setMeta('reading-recovery-error:$path', failures.join('\n'));
  if (failures.isNotEmpty) {
    throw StateError(
      'Часть истории чтения не восстановлена. Журналы сохранены. ${failures.first}',
    );
  }
  return damaged;
}
