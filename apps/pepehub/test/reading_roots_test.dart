import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/media/library_folder_preference.dart';
import 'package:pepehub/reader/reading_roots.dart';
import 'package:pepehub/audio/audio_roots.dart';
import 'package:pepehub/audio/audio_folder.dart';

void main() {
  test('reading roots isolate formats and retain identity after rename and reconnect', () async {
    final dir = await Directory.systemTemp.createTemp('reading-roots-');
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    addTearDown(() => dir.delete(recursive: true));
    final repo = Repository(db);
    final assets = AssetStore(repo, Directory('${dir.path}/managed'));
    final roots = ReadingRoots(assets);
    final text = await File('${dir.path}/story.txt')
        .writeAsString('A book to read');
    await File('${dir.path}/chapter.mp3').writeAsBytes([1, 2, 3]);
    final support = Directory('${dir.path}/.pepehub');
    await support.create();
    await File('${support.path}/log.txt').writeAsString('ignore');
    expect((await scanAudioFolder(dir.path)).files.single.name, 'chapter.mp3');
    final root = await roots.connect(
      await scanAudioFolder(dir.path, books: true),
    );
    expect(root.bookIds, hasLength(1));
    final preference = LibraryFolderPreference(repo, reading: true);
    await preference.set(root.key);
    final asset = (await assets.list()).single;
    expect(p.normalize(asset.path), p.normalize(text.path));
    await repo.setMeta('reader:${asset.hash}', 'saved-position');
    await text.rename('${dir.path}/renamed.txt');
    final updated = await roots.connect(
      await scanAudioFolder(dir.path, books: true),
    );
    expect(updated.bookIds, root.bookIds);
    expect(await preference.load(), updated.key);
    expect((await assets.list()).single.path, endsWith('renamed.txt'));
    expect(await repo.meta('reader:${asset.hash}'), 'saved-position');
    expect(await AudioRoots(assets).list(), isEmpty);
    await roots.disconnect(updated);
    expect(await preference.load(), isNull);
    expect(await repo.meta('reading-library-hidden:${asset.bookId}'), '1');
    expect(await File('${dir.path}/renamed.txt').exists(), isTrue);
    await roots.connect(await scanAudioFolder(dir.path, books: true));
    expect(await repo.meta('reading-library-hidden:${asset.bookId}'), '0');
    expect(await repo.records('book'), hasLength(1));
  });

  test(
    'refresh skips re-hashing unchanged files and re-reads changed ones',
    () async {
      final dir = await Directory.systemTemp.createTemp('reading-hash-cache-');
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(() => dir.delete(recursive: true));
      final repo = Repository(db);
      final assets = AssetStore(repo, Directory('${dir.path}/managed'));
      final roots = ReadingRoots(assets);
      final file = await File('${dir.path}/story.txt')
          .writeAsString('AAAA book');
      final stamp = DateTime(2026, 1, 2, 3, 4, 5);
      await file.setLastModified(stamp);
      final root = await roots.connect(
        await scanAudioFolder(dir.path, books: true),
      );
      final first = (await assets.list()).single.hash;
      // Same size and time: a refresh trusts the cached hash and does not read
      // the file, so the swapped content is not noticed.
      await file.writeAsString('BBBB book');
      await file.setLastModified(stamp);
      await roots.refresh(root);
      expect((await assets.list()).single.hash, first);
      // A new modification time is a changed file: it is hashed again.
      await file.setLastModified(stamp.add(const Duration(minutes: 1)));
      await roots.refresh((await roots.list()).single);
      // Nothing in it matches the former text, so it is another book.
      expect(
        (await assets.list()).map((a) => a.hash).where((h) => h != first),
        hasLength(1),
      );
      // The cache never shows up as a folder, and leaves with its folder.
      expect(await roots.list(), hasLength(1));
      await roots.disconnect((await roots.list()).single);
      final left = await db
          .customSelect(
            "SELECT COUNT(*) AS n FROM metadata WHERE key LIKE 'reading-root-hashes:%'",
          )
          .getSingle();
      expect(left.read<int>('n'), 0);
    },
  );

  test('invalid scan fails without a partially registered library', () async {
    final dir = await Directory.systemTemp.createTemp('reading-atomic-');
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    addTearDown(() => dir.delete(recursive: true));
    final repo = Repository(db);
    final good = await File('${dir.path}/good.txt').writeAsString('valid');
    final bad = await File('${dir.path}/empty.txt').writeAsString('');
    final roots = ReadingRoots(
      AssetStore(repo, Directory('${dir.path}/managed')),
    );
    await expectLater(
      roots.connect(
        AudioFolder('Books', [
          FolderAudioFile(good.path, 'good.txt'),
          FolderAudioFile(bad.path, 'empty.txt'),
        ], root: dir.path),
      ),
      throwsStateError,
    );
    expect(await repo.records('book'), isEmpty);
    expect(await roots.list(), isEmpty);
  });
}
