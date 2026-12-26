import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:drift/drift.dart' show Variable;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/repository.dart';
import '../library/cover_sync.dart';
import '../library/library_backup.dart';
import '../media/asset_store.dart';
import '../statistics/statistics_exchange.dart';
import '../video/video_covers.dart';
import '../video/video_repository.dart';

/// The parts of a full backup, in the order they are listed.
enum PepeHubBackupSection {
  library('Библиотека книг', 'library.zip'),
  media('Медиатека', 'media.zip'),
  recommendations('Рекомендации', 'recommendations.zip'),
  notes('Словарь, заметки и плейлисты', 'notes.json'),
  statistics('Статистика', 'statistics.json'),
  settings('Настройки', 'settings.json');

  final String label, file;
  const PepeHubBackupSection(this.label, this.file);
}

/// Records of the «Словарь, заметки и плейлисты» part: vocabulary cards, notes and
/// bookmarks of audiobooks, notes on videos, playlists and the marks
/// «Просмотрено» and «Понято» of files.
const backupNoteRecordTypes = [
  'vocabulary_card',
  'audio_note',
  'audio_bookmark',
  'video_annotation',
  'video_playlist',
  'video_learning',
];

/// Notes, highlights and bookmarks made in the reader; bookmarks belong to
/// the file's content, so they find it on another device.
const backupNoteMetaPrefixes = [
  'reading-note:',
  'reader-bookmark:',
  _layoutPrefix,
];

/// The text layout the offsets of a book's notes and bookmarks count in:
/// without it another device would move them as if they were old.
const _layoutPrefix = 'reader-layout-version:';

/// Settings that mean the same on any device. Paths, folders, tokens, the
/// device id and update state stay where they are.
const backupSettingKeys = {
  'appearance-settings',
  'reader:appearance',
  'navigation-layout-v1',
  'startup-section',
  'goal-reminder',
  'video-preferences',
  'video-auto-next',
  'audio-sleep-settings',
  'music-audio-effects',
  'pdf-reader-mode',
  'media-view',
  'media-sort',
  'media-tab',
  'media-grouping',
  'media-status-filter',
  'media-length-filter',
  'media-online-history',
  'course-sort',
  'reading-sort',
  'reading-sort-reverse',
  'reading-shelf-view',
  'reading-shelf-group-series',
  'audio-sort',
  'audio-sort-reverse',
  'audio-shelf-view',
  'audio-shelf-group-series',
  'library-group-series-v1',
  'recommendations-sources',
  'recommendations-view-v1',
  'recommendations-ai-service',
  'update-auto',
};

const _format = 'pepehub-backup';
// Three catalogs, each up to its own limit in practice far below it.
const _maxArchive = 1024 * 1024 * 1024;
const _maxPart = 512 * 1024 * 1024;

/// What a full backup holds, read without changing anything.
class PepeHubBackupPreview {
  final String createdAt, device;
  final Map<PepeHubBackupSection, Uint8List> parts;

  /// Cards, records and settings in each part, for the restore dialog.
  final Map<PepeHubBackupSection, int> counts;
  const PepeHubBackupPreview({
    required this.createdAt,
    required this.device,
    required this.parts,
    required this.counts,
  });

  Set<PepeHubBackupSection> get sections => parts.keys.toSet();
}

/// The whole of PepeHub's own data in one zip: both catalogs (with their
/// covers, history and notes), vocabulary and notes, statistics and the
/// settings that travel. Book and video files are not part of it.
class PepeHubBackup {
  final Repository repository;
  final LibraryBackup? library, media, recommendations;
  final AssetStore? assets;
  final VideoCovers videoCovers;
  PepeHubBackup(
    this.repository, {
    this.library,
    this.media,
    this.recommendations,
    this.assets,
    VideoCovers? videoCovers,
  }) : videoCovers = videoCovers ?? VideoCovers.instance;

  static const fileStem = 'PepeHub-backup';
  static const _beforeRestore = 'перед восстановлением';

  Future<Directory> directory() async {
    final root = assets?.directory ?? await getApplicationSupportDirectory();
    return Directory(p.join(root.path, 'backups')).create(recursive: true);
  }

  /// A file name that sorts by time and says which device made it.
  static String fileName(String device, DateTime at) {
    final stamp = at.toUtc().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    return '${_nameStem(device)}$stamp.zip';
  }

  static String _nameStem(String device) {
    final clean = device.replaceAll(
      RegExp(r'[^\p{L}\p{N}_-]+', unicode: true),
      '_',
    );
    return '$fileStem-$clean-';
  }

  Future<Uint8List> create({required String device}) async {
    final archive = Archive();
    final counts = <String, int>{};
    void add(PepeHubBackupSection section, List<int> bytes, int count) {
      archive.addFile(ArchiveFile(section.file, bytes.length, bytes));
      counts[section.name] = count;
    }

    if (library case final backup?) {
      final bytes = await backup.create();
      add(
        PepeHubBackupSection.library,
        bytes,
        (await backup.host.repository.entries()).length,
      );
    }
    if (media case final backup?) {
      final bytes = await backup.create();
      add(
        PepeHubBackupSection.media,
        bytes,
        (await backup.host.repository.entries()).length,
      );
    }
    if (recommendations case final backup?) {
      final bytes = await backup.create();
      add(
        PepeHubBackupSection.recommendations,
        bytes,
        [
          for (final e in (await backup.host.repository.entries()).values)
            if (backup.profile.shelves.containsKey(e.item.mediaType)) e,
        ].length,
      );
    }
    final notes = await _notes();
    add(
      PepeHubBackupSection.notes,
      utf8.encode(jsonEncode(notes)),
      (notes['records'] as List).length +
          (notes['metadata'] as Map).keys
              .where((key) => !'$key'.startsWith(_layoutPrefix))
              .length,
    );
    final statistics = await StatisticsExchange(
      repository,
      limited: false,
    ).exportJson();
    add(
      PepeHubBackupSection.statistics,
      utf8.encode(statistics),
      await compute(_countRecords, statistics),
    );
    final settings = <String, String>{};
    for (final key in backupSettingKeys) {
      final value = await repository.meta(key);
      if (value != null) settings[key] = value;
    }
    add(
      PepeHubBackupSection.settings,
      utf8.encode(
        jsonEncode({'format': 'pepehub-settings', 'values': settings}),
      ),
      settings.length,
    );
    final manifest = utf8.encode(
      jsonEncode({
        'format': _format,
        'version': 1,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
        'device': device,
        'counts': counts,
      }),
    );
    archive.addFile(ArchiveFile('manifest.json', manifest.length, manifest));
    // Packing takes seconds on a large library: off the screen's thread.
    final encoded = await compute(zipArchive, archive);
    if (encoded.length > _maxArchive) {
      throw StateError('Резервная копия больше 1 ГиБ');
    }
    return encoded;
  }

  Future<Map<String, dynamic>> _notes() async {
    final records = <Map<String, dynamic>>[];
    for (final type in backupNoteRecordTypes) {
      for (final row
          in await repository.db
              .customSelect(
                'SELECT id,revision,payload FROM records '
                "WHERE type=? AND deleted=0 AND json_valid(payload)",
                variables: [Variable(type)],
              )
              .get()) {
        records.add({
          'id': row.read<String>('id'),
          'type': type,
          'revision': row.read<int>('revision'),
          'payload': jsonDecode(row.read<String>('payload')),
        });
      }
    }
    return {
      'format': 'pepehub-notes',
      'version': 1,
      'records': records,
      'metadata': await repository.metadataPrefixes(backupNoteMetaPrefixes),
      'videoCovers': await _videoCovers(),
    };
  }

  static const _maxVideoCovers = 64 * 1024 * 1024;

  /// Pictures the user chose for folders and videos, by item. The key finds
  /// the same folder again when it was added anew.
  Future<List<Map<String, dynamic>>> _videoCovers() async {
    final covers = <Map<String, dynamic>>[];
    var size = 0;
    for (final row
        in await repository.db
            .customSelect(
              "SELECT id,json_extract(payload,'\$.cover') AS cover,"
              "json_extract(payload,'\$.discoveryKey') AS key FROM records "
              "WHERE type='video_item' AND deleted=0 AND json_valid(payload) "
              "AND json_extract(payload,'\$.cover') IS NOT NULL ORDER BY id",
            )
            .get()) {
      await videoCovers.ready();
      final file = videoCovers.file(row.readNullable<String>('cover'));
      if (file == null || !await file.exists()) continue;
      size += await file.length();
      if (size > _maxVideoCovers) break;
      covers.add({
        'item': row.read<String>('id'),
        'key': ?row.readNullable<String>('key'),
        'png': base64Encode(await file.readAsBytes()),
      });
    }
    return covers;
  }

  /// Own covers come back to folders that have none now.
  Future<void> _restoreVideoCovers(Object? saved) async {
    if (saved is! List || saved.isEmpty) return;
    final videos = VideoRepository(repository);
    final items = await videos.items();
    for (final raw in saved) {
      if (raw is! Map || raw['png'] is! String) continue;
      final item =
          items.where((item) => item.id == raw['item']).firstOrNull ??
          items
              .where(
                (item) => raw['key'] != null && item.discoveryKey == raw['key'],
              )
              .firstOrNull;
      if (item == null) continue;
      await videoCovers.ready();
      final current = videoCovers.file(item.cover);
      if (current != null && await current.exists()) continue;
      final Uint8List png;
      try {
        png = base64Decode(raw['png'] as String);
      } on FormatException {
        continue;
      }
      if (!CoverSync.validPng(png)) continue;
      await videos.setCover(item.id, await videoCovers.saveRaw(png));
    }
  }

  /// Reads [bytes] and checks every part, so a damaged copy is refused
  /// before anything is changed.
  PepeHubBackupPreview inspect(Uint8List bytes) {
    if (bytes.length > _maxArchive) {
      throw const FormatException('Архив больше 1 ГиБ');
    }
    final archive = ZipDecoder().decodeBytes(bytes, verify: true);
    final known = {for (final s in PepeHubBackupSection.values) s.file: s};
    final parts = <PepeHubBackupSection, Uint8List>{};
    Map<String, dynamic>? manifest;
    for (final file in archive.files) {
      if (!file.isFile) continue;
      if (file.size > _maxPart) {
        throw const FormatException('Слишком большая часть копии');
      }
      final content = Uint8List.fromList(file.content);
      if (file.name == 'manifest.json') {
        manifest = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(content)) as Map,
        );
      } else if (known[file.name] case final section?) {
        parts[section] = content;
      } else {
        throw const FormatException('Неизвестный файл в резервной копии');
      }
    }
    final data = manifest;
    if (data == null ||
        data['format'] != _format ||
        data['version'] != 1 ||
        data['createdAt'] is! String ||
        DateTime.tryParse(data['createdAt']) == null) {
      throw const FormatException('Это не резервная копия PepeHub');
    }
    // The catalogs check their own archives here; the rest is JSON.
    if (parts[PepeHubBackupSection.library] case final part?) {
      (library ?? _refuse('библиотеки')).inspect(part);
    }
    if (parts[PepeHubBackupSection.media] case final part?) {
      (media ?? _refuse('медиатеки')).inspect(part);
    }
    if (parts[PepeHubBackupSection.recommendations] case final part?) {
      (recommendations ?? _refuse('рекомендаций')).inspect(part);
    }
    for (final section in [
      PepeHubBackupSection.notes,
      PepeHubBackupSection.settings,
      PepeHubBackupSection.statistics,
    ]) {
      if (parts[section] case final part?) {
        if (jsonDecode(utf8.decode(part)) is! Map) {
          throw FormatException('Повреждена часть «${section.label}»');
        }
      }
    }
    final counts = Map<String, dynamic>.from(data['counts'] as Map? ?? {});
    return PepeHubBackupPreview(
      createdAt: data['createdAt'],
      device: '${data['device'] ?? ''}',
      parts: parts,
      counts: {
        for (final section in parts.keys)
          section: (counts[section.name] as num?)?.toInt() ?? 0,
      },
    );
  }

  static Never _refuse(String what) =>
      throw StateError('Восстановление $what здесь недоступно');

  /// Brings back the chosen [sections]. [replace] swaps the catalogs for the
  /// copy's; otherwise they are merged. Notes and statistics are always
  /// merged: what this device has and the copy lacks stays.
  Future<void> restore(
    PepeHubBackupPreview preview, {
    required Set<PepeHubBackupSection> sections,
    bool replace = false,
  }) async {
    final chosen = sections.intersection(preview.sections);
    if (chosen.isEmpty) return;
    // Whatever is about to change can be brought back from this copy.
    await saveLocal(device: _beforeRestore);
    await pruneBackups(
      await directory(),
      (name) => name.startsWith(_nameStem(_beforeRestore)),
    );
    if (chosen.contains(PepeHubBackupSection.library)) {
      final backup = library ?? _refuse('библиотеки');
      await backup.restore(
        backup.inspect(preview.parts[PepeHubBackupSection.library]!),
        replace: replace,
      );
    }
    if (chosen.contains(PepeHubBackupSection.media)) {
      final backup = media ?? _refuse('медиатеки');
      await backup.restore(
        backup.inspect(preview.parts[PepeHubBackupSection.media]!),
        replace: replace,
      );
    }
    if (chosen.contains(PepeHubBackupSection.recommendations)) {
      final backup = recommendations ?? _refuse('рекомендаций');
      await backup.restore(
        backup.inspect(preview.parts[PepeHubBackupSection.recommendations]!),
        replace: replace,
      );
    }
    if (chosen.contains(PepeHubBackupSection.notes)) {
      final notes = _json(preview, PepeHubBackupSection.notes);
      await _restoreNotes(notes);
      await _restoreVideoCovers(notes['videoCovers']);
    }
    if (chosen.contains(PepeHubBackupSection.statistics)) {
      final exchange = StatisticsExchange(repository, limited: false);
      await exchange.importData(
        await exchange.decode(
          utf8.decode(preview.parts[PepeHubBackupSection.statistics]!),
        ),
        apply: true,
      );
    }
    if (chosen.contains(PepeHubBackupSection.settings)) {
      final values = _json(preview, PepeHubBackupSection.settings)['values'];
      if (values is Map) {
        for (final e in values.entries) {
          if (backupSettingKeys.contains(e.key) && e.value is String) {
            await repository.setMeta(e.key as String, e.value as String);
          }
        }
      }
    }
  }

  Map<String, dynamic> _json(
    PepeHubBackupPreview preview,
    PepeHubBackupSection section,
  ) => Map<String, dynamic>.from(
    jsonDecode(utf8.decode(preview.parts[section]!)) as Map,
  );

  /// A record comes back unless this device has a newer edit of it, or
  /// deleted it after the copy was made.
  Future<void> _restoreNotes(Map<String, dynamic> data) =>
      repository.db.transaction(() async {
        for (final raw in data['records'] as List? ?? const []) {
          if (raw is! Map ||
              raw['id'] is! String ||
              !backupNoteRecordTypes.contains(raw['type']) ||
              raw['payload'] is! Map ||
              raw['revision'] is! int) {
            continue;
          }
          final existing = await repository.record(raw['id'] as String);
          if (existing != null &&
              (existing.type != raw['type'] ||
                  existing.revision >= (raw['revision'] as int))) {
            continue;
          }
          await repository.db.customStatement(
            'INSERT INTO records(id,type,revision,deleted,payload) '
            'VALUES(?,?,?,0,?) ON CONFLICT(id) DO UPDATE SET '
            'revision=excluded.revision,deleted=0,payload=excluded.payload',
            [
              raw['id'],
              raw['type'],
              raw['revision'],
              jsonEncode(raw['payload']),
            ],
          );
        }
        final metadata = data['metadata'];
        if (metadata is Map) {
          for (final e in metadata.entries) {
            if (e.key is String &&
                e.value is String &&
                backupNoteMetaPrefixes.any((e.key as String).startsWith) &&
                await repository.meta(e.key as String) == null) {
              await repository.setMeta(e.key as String, e.value as String);
            }
          }
        }
      });

  /// Writes a copy into [directory]; the part file never looks complete.
  Future<File> saveLocal({required String device}) async {
    final folder = await directory();
    final file = File(p.join(folder.path, fileName(device, DateTime.now())));
    final partial = File('${file.path}.partial');
    await partial.writeAsBytes(await create(device: device), flush: true);
    return partial.rename(file.path);
  }
}

/// What a backup holds, without the moments it was made: two copies of an
/// unchanged PepeHub have the same digest.
String backupContentDigest(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final parts = <String>[];
  Object? strip(Object? value) => switch (value) {
    final Map map => {
      for (final e in map.entries)
        if (!const {'createdAt', 'exportedAt'}.contains(e.key))
          e.key: strip(e.value),
    },
    final List list => [for (final v in list) strip(v)],
    _ => value,
  };
  String json(List<int> content) =>
      jsonEncode(strip(jsonDecode(utf8.decode(content))));
  for (final file in archive.files) {
    if (!file.isFile || file.name == 'manifest.json') continue;
    final content = file.content;
    if (file.name.endsWith('.zip')) {
      for (final inner in ZipDecoder().decodeBytes(content).files) {
        if (!inner.isFile) continue;
        parts.add(
          '${file.name}/${inner.name}:'
          '${inner.name.endsWith('.json') ? sha256.convert(utf8.encode(json(inner.content))) : sha256.convert(inner.content)}',
        );
      }
    } else {
      parts.add('${file.name}:${sha256.convert(utf8.encode(json(content)))}');
    }
  }
  parts.sort();
  return sha256.convert(utf8.encode(parts.join('\n'))).toString();
}

int _countRecords(String statistics) {
  final data = jsonDecode(statistics) as Map;
  return (data['records'] as List).length + (data['video'] as List).length;
}
