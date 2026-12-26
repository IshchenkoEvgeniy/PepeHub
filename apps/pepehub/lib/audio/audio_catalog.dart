import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;

import '../diagnostics/user_message.dart';
import '../media/asset_store.dart';
import '../media/library_recovery.dart';
import 'audio_roots.dart';
import 'audio_folder.dart';
import 'audio_import.dart';
import 'audio_library_repository.dart';
import 'audio_merge.dart';
import 'models.dart';

class CatalogFile extends FolderAudioFile {
  final XFile original;
  CatalogFile(this.original, String label) : super(original.path, label);
  @override
  Future<int> length() => original.length();
  @override
  Stream<Uint8List> openRead([int? start, int? end]) =>
      original.openRead(start, end);
}

class AudioBookDraft {
  final String relativeFolder;
  String title;
  final List<XFile> files;
  bool selected = true;
  AudioBookDraft(this.relativeFolder, this.title, this.files);
}

/// Numbered top-level folders often represent volumes of one audiobook.
List<String> numberedAudioParts(AudioFolder folder) {
  final names = <String>{};
  for (final file in folder.files) {
    final segments = file.name.replaceAll('\\', '/').split('/');
    if (segments.length > 1 && RegExp(r'^\d{1,3}$').hasMatch(segments.first)) {
      names.add(segments.first);
    }
  }
  return names.length < 2
      ? const []
      : (names.toList()..sort(naturalAudioOrder));
}

/// Heuristics are always shown before saving. Disc folders belong to their
/// parent; unrelated book folders never collapse into a single root book.
List<AudioBookDraft> groupAudioCatalog(
  AudioFolder folder, {
  String mode = 'folders',

  /// Folders whose numbered subfolders the user joined into one book.
  Set<String> joined = const {},
}) {
  final groups = <String, List<XFile>>{};
  final disc = RegExp(
    r'^(?:(?:cd|disc|disk|диск|часть|part|том)\s*[-_. ]*\d+|audio|аудио|tracks|chapters)$',
    caseSensitive: false,
  );
  final numbered = RegExp(r'^\d{1,3}$');
  for (final file in folder.files) {
    final relative = file.name.replaceAll('\\', '/');
    if (relative.split('/').any(isAudioSupportFolder)) continue;
    var parent = p.posix.dirname(relative);
    if (parent == '.') parent = '';
    bool part(String folder) {
      if (!numbered.hasMatch(p.posix.basename(folder))) return false;
      final above = p.posix.dirname(folder);
      return mode == 'parts' || joined.contains(above == '.' ? '' : above);
    }

    while (parent.isNotEmpty &&
        (disc.hasMatch(p.posix.basename(parent)) || part(parent))) {
      parent = p.posix.dirname(parent);
      if (parent == '.') parent = '';
    }
    final key = mode == 'single'
        ? ''
        : mode == 'files'
        ? relative
        : parent;
    final label = (mode == 'folders' || mode == 'parts') && key.isNotEmpty
        ? relative.substring(key.length + 1)
        : relative;
    groups.putIfAbsent(key, () => []).add(CatalogFile(file, label));
  }
  final result = [
    for (final entry in groups.entries)
      AudioBookDraft(
        entry.key,
        entry.key.isEmpty
            ? folder.title
            : mode == 'files'
            ? p.posix.basenameWithoutExtension(entry.key)
            : p.posix.basename(entry.key),
        entry.value..sort((a, b) => naturalAudioOrder(a.name, b.name)),
      ),
  ];
  result.sort((a, b) => naturalAudioOrder(a.relativeFolder, b.relativeFolder));
  return result;
}

Future<int> connectAudioCatalog(
  AssetStore assets,
  AudioFolder root,
  List<AudioBookDraft> drafts, {
  String mode = 'folders',

  /// Whether positions and history may be written into the folder.
  bool sidecar = true,
}) async {
  final selected = drafts.where((d) => d.selected).toList();
  if (selected.isEmpty) throw StateError('Выберите хотя бы одну книгу');
  // A blank title is a slip in the dialog, not a book in trouble.
  if (selected.any((draft) => draft.title.trim().isEmpty)) {
    throw ArgumentError('Укажите название книги');
  }
  final repository = assets.repository;
  final count = await repository.db.transaction(() async {
    final rootKey = audioRootKey(root.root!);
    final previousRoot = await repository.meta(rootKey);
    final priorRoot = previousRoot == null
        ? <String, dynamic>{}
        : jsonDecode(previousRoot) as Map<String, dynamic>;
    final priorIds = (priorRoot['bookIds'] as List? ?? []).cast<String>();
    final priorPaths = <String, Set<String>>{},
        booksByPath = <String, Set<String>>{};
    if (mode == 'parts' && priorIds.isNotEmpty) {
      final rows = await repository.db
          .customSelect(
            'SELECT e.book_id,r.path FROM audio_tracks t JOIN audio_editions e ON e.id=t.edition_id '
            'JOIN audio_resources r ON r.sha256=t.asset_hash WHERE e.book_id IN (SELECT value FROM json_each(?))',
            variables: [Variable(jsonEncode(priorIds.toList()))],
          )
          .get();
      for (final row in rows) {
        final id = row.read<String>('book_id'), path = row.read<String>('path');
        (priorPaths[id] ??= {}).add(path);
        (booksByPath[path] ??= {}).add(id);
      }
    }
    final absorbed = <String>{};
    final oldId = await repository.meta(
      'audio-folder:${sha256.convert(utf8.encode(root.root!))}',
    );
    final oldTracks = oldId == null
        ? <LocalAsset>[]
        : await assets.audioTracks(oldId);
    final createdTracks = <LocalAsset>[];
    final ids = <String>[], warnings = <String>[];
    Object? firstError;
    for (final draft in selected) {
      final source = draft.relativeFolder.isEmpty && drafts.length == 1
          ? root.root!
          : '${root.root!}#pepehub-book=${Uri.encodeComponent(draft.relativeFolder)}';
      final LocalAsset asset;
      try {
        asset = await assets.connectAudioFolder(
          draft.files,
          root: source,
          title: draft.title,
          restoreRemoved: true,
        );
      } catch (e) {
        // One book in trouble does not keep the others out.
        firstError ??= e;
        warnings.add('${draft.title}: ${describeError(e)}');
        continue;
      }
      await repository.db.customStatement('DELETE FROM metadata WHERE key=?', [
        'audio-library-superseded:${asset.bookId}',
      ]);
      await repository.setMeta(
        'audio-source-path:${asset.bookId}',
        jsonEncode({'relativePath': draft.relativeFolder}),
      );
      ids.add(asset.bookId);
      await repository.setMeta(
        'audio-library-hidden:${asset.bookId}',
        await repository.meta('audio-user-hidden:${asset.bookId}') == '1'
            ? '1'
            : '0',
      );
      final connectedTracks = await assets.audioTracks(asset.bookId);
      createdTracks.addAll(connectedTracks);
      if (mode == 'parts') {
        final newPaths = connectedTracks.map((track) => track.path).toSet();
        final oldParts = <String>[];
        final candidates = {for (final path in newPaths) ...?booksByPath[path]};
        for (final oldId in candidates) {
          if (oldId == asset.bookId || absorbed.contains(oldId)) continue;
          final oldPaths = priorPaths[oldId]!;
          if (oldPaths.isNotEmpty && oldPaths.every(newPaths.contains)) {
            oldParts.add(oldId);
          }
        }
        await AudioMerge(assets).absorb(asset.bookId, oldParts);
        absorbed.addAll(oldParts);
      }
    }
    if (ids.isEmpty) throw firstError!;
    // Replace the old accidental aggregate only when every original source is
    // represented. Keep its sessions and records, and preserve its locator.
    final byPath = {for (final track in createdTracks) track.path: track};
    if (oldId != null &&
        !absorbed.contains(oldId) &&
        !ids.contains(oldId) &&
        oldTracks.isNotEmpty &&
        oldTracks.every((t) => byPath.containsKey(t.path))) {
      final library = AudioLibraryRepository(repository.db);
      final oldProgress = await library.progressForTrack(oldTracks.first.id);
      // The saved position may point to a track the folder no longer has:
      // then the book starts from its first track.
      final listened = oldTracks
          .where((t) => t.id == oldProgress.locator.trackId)
          .firstOrNull;
      final target = byPath[(listened ?? oldTracks.first).path]!;
      final targetProgress = await library.progressForTrack(target.id);
      final hasProgress = await repository.db
          .customSelect(
            'SELECT 1 FROM audio_progress WHERE edition_id=?',
            variables: [Variable(targetProgress.locator.editionId)],
          )
          .get();
      if (hasProgress.isEmpty) {
        await library.saveForeignProgress(
          AudioProgress(
            AudioLocator(
              bookId: target.bookId,
              editionId: targetProgress.locator.editionId,
              trackId: target.id,
              positionMs: listened == null ? 0 : oldProgress.locator.positionMs,
              manifestRevision: targetProgress.locator.manifestRevision,
            ),
            oldProgress.speed,
          ),
        );
      }
      await repository.setMeta('audio-library-superseded:$oldId', '1');
    }
    final key = rootKey;
    final prior = priorRoot;
    await repository.setMeta(
      key,
      jsonEncode({
        ...prior,
        // Connected apart again: no longer one book.
        'joinedFolders': [
          for (final folder in (prior['joinedFolders'] as List? ?? []))
            if (selected.any((d) => d.relativeFolder == folder)) folder,
        ],
        'root': root.root,
        'title': prior['displayTitle'] ?? root.title,
        'mode': mode,
        'lastScan': DateTime.now().toUtc().toIso8601String(),
        'warnings': warnings,
        'sidecar': sidecar,
        // Left out by the user: a refresh does not add them.
        'excluded': [
          for (final draft in drafts)
            if (!draft.selected) draft.relativeFolder,
        ],
        'lastReport': {
          'found': root.foundFiles,
          'supported': root.files.length,
          'added': ids.where((id) => !priorIds.contains(id)).length,
          'updated': ids.where(priorIds.contains).length,
          'unsupported': root.unsupportedFiles,
          'errors': warnings.length,
          'missing': 0,
        },
        'bookIds': {
          for (final id in priorIds)
            if (!absorbed.contains(id)) id,
          ...ids,
        }.toList(),
      }),
    );
    return ids.length;
  });
  final key = audioRootKey(root.root!);
  try {
    await recoverAudioRoot(
      assets,
      AudioRoot(
        key,
        jsonDecode((await repository.meta(key))!) as Map<String, dynamic>,
      ),
    );
  } finally {
    repository.notifyExternalChange();
  }
  return count;
}
