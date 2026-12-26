import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/audio/audio_catalog.dart';
import 'package:pepehub/audio/audio_folder.dart';
import 'package:pepehub/audio/audio_journal.dart';
import 'package:pepehub/audio/audio_library_repository.dart';
import 'package:pepehub/audio/audio_roots.dart';
import 'package:pepehub/audio/models.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';

/// Creates [names] (path → size) in a new folder, removed after the test.
Future<Directory> audioFolder(Map<String, int> names) async {
  final base = await Directory.systemTemp.createTemp('audio-shelf-');
  addTearDown(() => base.delete(recursive: true));
  final root = await Directory('${base.path}/books').create();
  for (final MapEntry(key: name, value: size) in names.entries) {
    final file = File('${root.path}/$name');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(size, 1));
  }
  return root;
}

/// One device's audiobook shelf over a folder on disk.
class AudioShelf {
  final Directory root;
  final db = AppDatabase(NativeDatabase.memory());
  late final repo = Repository(db);
  late final assets = AssetStore(
    repo,
    Directory('${root.parent.path}/managed-${identityHashCode(this)}'),
  );
  late final roots = AudioRoots(assets);
  late final library = AudioLibraryRepository(db);
  AudioShelf(this.root) {
    addTearDown(db.close);
  }

  Future<int> connect({
    String mode = 'folders',
    bool Function(AudioBookDraft draft)? pick,
  }) async {
    final scan = await scanAudioFolder(root.path);
    final drafts = groupAudioCatalog(scan, mode: mode);
    for (final draft in drafts) {
      draft.selected = pick?.call(draft) ?? true;
    }
    return connectAudioCatalog(assets, scan, drafts, mode: mode);
  }

  Future<AudioRoot> get audioRoot async => (await roots.list()).single;
  Future<RootRefreshResult> refresh() async => roots.refresh(await audioRoot);

  /// Book IDs by their folder inside the root.
  Future<Map<String, String>> books() async => {
    for (final id in (await audioRoot).bookIds)
      (jsonDecode((await repo.meta('audio-source-path:$id'))!)
                  as Map)['relativePath']
              as String:
          id,
  };

  Future<AudioLocator> place(String book) async =>
      (await library.progressForTrack(
        (await assets.audioTracks(book)).first.id,
      )).locator;

  Future<void> goTo(String book, int track, int ms) async {
    final id = (await assets.audioTracks(book))[track].id;
    final now = (await library.progressForTrack(id)).locator;
    await library.saveProgress(
      AudioProgress(
        AudioLocator(
          bookId: book,
          editionId: now.editionId,
          trackId: id,
          positionMs: ms,
          manifestRevision: now.manifestRevision,
        ),
        1,
      ),
    );
  }

  Future<void> listen(String event, String book, String day) async =>
      AudioJournal(repo).put('audio_event', event, {
        'bookId': book,
        'trackId': (await assets.audioTracks(book)).first.id,
        'kind': 'listen',
        'positionMs': 0,
        'endMs': 60000,
        'wallMs': 60000,
        'speed': 1.0,
        'at': '${day}T10:00:00.000Z',
        'localDay': day,
        'offsetMinutes': 0,
      });
}
