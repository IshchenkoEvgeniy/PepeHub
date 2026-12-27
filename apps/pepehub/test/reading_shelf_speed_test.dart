import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/audio/audio_folder.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/reading_book_actions.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_roots.dart';
import 'package:pepehub/storage/folder_files.dart';
import 'package:pepehub/ui/library_page.dart';

import 'support/reading_root.dart';
import 'video_player_tools_widget_test.dart' show ready;

/// Calls [onIndex] once, while the first book is being indexed.
class _Repository extends Repository {
  Future<void> Function()? onIndex;
  _Repository(super.db);
  @override
  Future<void> setMeta(String key, String value) async {
    if (key.startsWith('reading-index:')) {
      final call = onIndex;
      onIndex = null;
      await call?.call();
    }
    await super.setMeta(key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('a cancelled check keeps the files it has already read', () async {
    await withReadingFolder((folder) async {
      final pc = await ReadingDevice.open(folder);
      try {
        for (var i = 0; i < 25; i++) {
          await File('${folder.path}/book-$i.txt').writeAsString('Книга $i');
        }
        final progress = ReadingScanProgress('Проверка');
        progress.addListener(() {
          if (progress.done >= 10) progress.cancel();
        });
        await expectLater(
          pc.roots.connect(
            await scanAudioFolder(folder.path, books: true),
            skipUnreadable: true,
            progress: progress,
          ),
          throwsA(isA<ReadingScanCancelled>()),
        );
        expect(await pc.roots.list(), isEmpty);
        final cache = await pc.repo.metadataPrefixes(['reading-root-hashes:']);
        expect(
          (jsonDecode(cache.values.single) as Map).length,
          greaterThanOrEqualTo(10),
        );
      } finally {
        await pc.close();
      }
    });
  });

  test('Android looks up a book without listing the whole folder', () async {
    const root = 'content://books.test/tree/books';
    const file = '$root/document/books%2Fstory.txt';
    final db = AppDatabase(NativeDatabase.memory());
    final temp = await Directory.systemTemp.createTemp('reading-saf-');
    final scans = <String>[];
    messenger.setMockMethodCallHandler(audioFolderChannel, (call) async {
      scans.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(folderFilesChannel, (call) async {
      expect(call.method, 'locate');
      expect(call.arguments['path'], 'story.txt');
      return file;
    });
    try {
      final repo = Repository(db);
      final assets = AssetStore(repo, temp);
      await repo.addBook('Книга', '', 'txt');
      final id = (await repo.records('book')).single.id;
      await db.customStatement(
        "INSERT INTO local_assets(id,book_id,filename,path,sha256,bytes) VALUES('a',?,'story.txt','content://old',?,1)",
        [id, 'a' * 64],
      );
      await repo.setMeta(
        'reading-source-path:$id',
        jsonEncode({'root': root, 'relativePath': 'story.txt'}),
      );
      await repo.setMeta(
        'reading-library-root:x',
        jsonEncode({
          'path': root,
          'title': 'Книги',
          'bookIds': [id],
        }),
      );
      final sources = await ReadingBookActions(assets).sources(id);
      expect(sources.where((s) => s.root == root).single.path, file);
      expect(scans, isEmpty);
    } finally {
      messenger.setMockMethodCallHandler(audioFolderChannel, null);
      messenger.setMockMethodCallHandler(folderFilesChannel, null);
      await db.close();
      await temp.delete(recursive: true);
    }
  });

  test('a book of an Android folder is read through the system', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final temp = await Directory.systemTemp.createTemp('reading-saf-hash-');
    final text = utf8.encode('Книга из папки Android.');
    var left = [text];
    messenger.setMockMethodCallHandler(audioFolderChannel, (call) async {
      if (call.method == 'open') return 'handle';
      if (call.method != 'read') return null;
      final next = left;
      left = [];
      return Uint8List.fromList([for (final part in next) ...part]);
    });
    try {
      final assets = AssetStore(Repository(db), temp);
      final root = await ReadingRoots(assets).connect(
        AudioFolder('Книги', [
          SafAudioFile('content://books/a', 'a.txt', text.length),
        ], root: 'content://books/tree/root'),
        skipUnreadable: true,
      );
      expect(root.warnings, isEmpty);
      expect((await assets.list()).single.hash, '${sha256.convert(text)}');
    } finally {
      messenger.setMockMethodCallHandler(audioFolderChannel, null);
      await db.close();
      await temp.delete(recursive: true);
    }
  });

  test('an archive of an Android folder is looked into', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final temp = await Directory.systemTemp.createTemp('reading-saf-zip-');
    final text = utf8.encode('<FictionBook/>');
    final zip = ZipEncoder().encode(
      Archive()..addFile(ArchiveFile('a.fb2', text.length, text)),
    );
    var opened = false;
    messenger.setMockMethodCallHandler(audioFolderChannel, (call) async {
      if (call.method == 'open') {
        opened = true;
        return 'handle';
      }
      if (call.method != 'read') return null;
      final data = opened ? zip : const <int>[];
      opened = false;
      return Uint8List.fromList(data);
    });
    try {
      final assets = AssetStore(Repository(db), temp);
      final root = await ReadingRoots(assets).connect(
        AudioFolder('Книги', [
          SafAudioFile('content://books/a', 'a.zip', zip.length),
        ], root: 'content://books/tree/root'),
        skipUnreadable: true,
      );
      expect(root.warnings, isEmpty);
      expect(root.report!['added'], 1);
    } finally {
      messenger.setMockMethodCallHandler(audioFolderChannel, null);
      await db.close();
      await temp.delete(recursive: true);
    }
  });

  testWidgets('a book added while others are indexed is indexed too', (
    tester,
  ) async {
    late Directory temp;
    final db = AppDatabase(NativeDatabase.memory());
    final repo = _Repository(db);
    late AssetStore assets;
    late ReadingRoots roots;
    late String books;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('reading-queue-');
      assets = AssetStore(repo, Directory('${temp.path}/m'));
      books = (await Directory('${temp.path}/books').create()).path;
      roots = ReadingRoots(assets);
      await File('$books/one.txt').writeAsString('Первая книга.');
      await roots.connect(await scanAudioFolder(books, books: true));
      await repo.setMeta('library-section', 'reading');
    });
    repo.onIndex = () async {
      await File('$books/two.txt').writeAsString('Вторая книга.');
      await roots.connect(await scanAudioFolder(books, books: true));
    };
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(repository: repo, assets: assets),
      ),
    );
    final dynamic state = tester.state(find.byType(LibraryPage));
    await ready(
      tester,
      () =>
          !(state.indexing as bool) && (state.readingIndex as Map).length == 2,
    );
    final library = ReadingLibrary(repo);
    await tester.runAsync(() async {
      for (final asset in await assets.list()) {
        expect((await library.shelfInfo(asset.hash))['length'], isNotNull);
      }
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await db.close();
      await temp.delete(recursive: true);
    });
  });
}
