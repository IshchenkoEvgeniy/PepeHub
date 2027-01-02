import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show Response;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pepehub/audio/audio_folder.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/book_trash.dart';
import 'package:pepehub/library/library_service.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/media/import_folder.dart';
import 'package:pepehub/reader/reader_bookmarks.dart';
import 'package:pepehub/reader/reading_book_actions.dart';
import 'package:pepehub/reader/reading_book_visibility.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_roots.dart';
import 'package:pepehub/reader/reading_statistics_data.dart';
import 'package:pepehub/storage/folder_files.dart';
import 'package:pepehub/ui/hidden_deleted_page.dart';
import 'package:pepehub/ui/library_page.dart';
import 'package:pepehub/ui/reading_book_page.dart';
import 'package:pepehub/ui/reading_roots_page.dart';

import 'support/reading_root.dart';
import 'video_player_tools_widget_test.dart' show ready;

const _fb2 =
    '<FictionBook><body><section><p>Текст книги.</p></section></body></FictionBook>';

Future<void> _zip(String path, Map<String, String> files) async {
  final archive = Archive();
  for (final MapEntry(:key, :value) in files.entries) {
    final bytes = utf8.encode(value);
    archive.addFile(ArchiveFile(key, bytes.length, bytes));
  }
  await File(path).writeAsBytes(ZipEncoder().encode(archive));
}

void main() {
  Future<void> device(
    Future<void> Function(ReadingDevice pc, String folder) body,
  ) => withReadingFolder((folder) async {
    final pc = await ReadingDevice.open(folder);
    try {
      await body(pc, folder.path);
    } finally {
      await pc.close();
    }
  });
  Future<void> write(String folder, String name, String text) async {
    final file = File(p.join(folder, name));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  test('a refresh does not bring back a book purged from the trash', () async {
    await device((pc, folder) async {
      await write(folder, 'gone.txt', 'Удалённая книга.');
      await write(folder, 'kept.txt', 'Другая книга.');
      await pc.scan();
      final trash = BookTrash(pc.repo);
      final id = (await pc.book('gone.txt')).bookId;
      await trash.move([id]);
      await trash.purge([id]);

      final root = await pc.scan();
      expect(root.report!['added'], 0);
      expect(
        [for (final a in await pc.assets.list()) a.filename],
        ['kept.txt'],
      );

      // Choosing the folder again is an explicit add.
      await pc.roots.connect(
        await scanAudioFolder(folder, books: true),
        skipUnreadable: true,
        restoreRemoved: true,
      );
      expect(await pc.assets.list(), hasLength(2));
      // And it stays from then on.
      await pc.scan();
      expect(await pc.assets.list(), hasLength(2));
    });
  });

  test('a book without its file returns from the trash as missing', () async {
    await device((pc, folder) async {
      await write(folder, 'a.txt', 'Книга.');
      await pc.scan();
      final id = (await pc.book('a.txt')).bookId;
      await File(p.join(folder, 'a.txt')).delete();
      await ReadingBookVisibility(pc.repo).deleted(id);
      final trash = BookTrash(pc.repo);
      await trash.move([id]);
      await trash.restore([id]);
      expect(await ReadingBookVisibility(pc.repo).deletedIds(), {id});
    });
  });

  test(
    'one unreadable file does not keep deleted books on the shelf',
    () async {
      await device((pc, folder) async {
        await write(folder, 'a.txt', 'Первая.');
        await write(folder, 'b.txt', 'Вторая.');
        await write(folder, 'c.txt', 'Третья.');
        await pc.scan();
        final a = (await pc.book('a.txt')).bookId;
        await File(p.join(folder, 'a.txt')).delete();
        await write(folder, 'b.txt', '');
        final root = await pc.scan();
        expect(root.warnings, hasLength(1));
        expect(root.report!['missing'], 1);
        expect(await ReadingBookVisibility(pc.repo).deletedIds(), {a});
      });
    },
  );

  test('a closed subfolder does not stop the check of the others', () async {
    await device((pc, folder) async {
      await write(folder, 'open.txt', 'Открытая.');
      await write(folder, 'closed/inside.txt', 'Закрытая.');
      await pc.scan();
      await write(folder, 'new.txt', 'Новая.');
      final scan = await scanAudioFolder(
        folder,
        books: true,
        list: (dir) => p.basename(dir.path) == 'closed'
            ? Stream.error(FileSystemException('denied', dir.path))
            : dir.list(followLinks: false),
      );
      expect(scan.skipped, ['closed']);
      final root = await pc.roots.connect(scan, skipUnreadable: true);
      expect(root.report!['added'], 1);
      expect(root.warnings.single, contains('closed'));
      expect(await ReadingBookVisibility(pc.repo).deletedIds(), isEmpty);
    });
  });

  test(
    'an unavailable folder does not stop the refresh of the others',
    () async {
      await device((pc, folder) async {
        final other = await Directory.systemTemp.createTemp('reading-other-');
        await write(other.path, 'other.txt', 'Книга с отключённого диска.');
        await pc.roots.connect(await scanAudioFolder(other.path, books: true));
        await other.delete(recursive: true);
        await write(folder, 'a.txt', 'Первая.');
        await pc.scan();
        await write(folder, 'b.txt', 'Вторая.');
        final result = await pc.roots.refreshEach(await pc.roots.list());
        expect(result.checked, 1);
        expect(result.added, 1);
        expect(result.failed.single, contains(p.basename(other.path)));
      });
    },
  );

  test('only archives with one FB2 inside are books', () async {
    await device((pc, folder) async {
      await _zip(p.join(folder, 'photos.zip'), {'a.jpg': 'x', 'b.jpg': 'y'});
      await _zip(p.join(folder, 'book.zip'), {'book.fb2': _fb2});
      await _zip(p.join(folder, 'named.fb2.zip'), {'named.fb2': '$_fb2 '});
      for (var i = 0; i < 2; i++) {
        final root = await pc.scan();
        expect(root.warnings, isEmpty);
        expect(root.report!['unsupported'], 1);
        expect(
          {for (final a in await pc.assets.list()) a.filename},
          {'book.zip', 'named.fb2.zip'},
        );
      }
    });
  });

  test('a huge archive is not reported as an unreadable book', () async {
    await device((pc, folder) async {
      final file = await File(p.join(folder, 'photos.zip'))
          .open(mode: FileMode.write);
      await file.truncate(65 * 1024 * 1024);
      await file.close();
      final root = await pc.scan();
      expect(root.warnings, isEmpty);
      expect(root.report!['unsupported'], 1);
    });
  });

  test('a book that could not be read is indexed at the next chance', () async {
    await device((pc, folder) async {
      await write(folder, 'a.txt', 'Книга с диска, который отключали.');
      await pc.scan();
      final asset = await pc.book('a.txt');
      final file = File(asset.path);
      await file.rename('${asset.path}.away');
      final library = ReadingLibrary(pc.repo);
      await library.index(pc.assets, asset);
      expect(
        ReadingLibrary.needsIndex(await library.shelfInfo(asset.hash), 'a.txt'),
        isTrue,
      );
      await File('${asset.path}.away').rename(asset.path);
      await library.index(pc.assets, asset);
      final index = await library.shelfInfo(asset.hash);
      expect(index['error'], isNull);
      expect(index['length'], greaterThan(0));
      expect(ReadingLibrary.needsIndex(index, 'a.txt'), isFalse);
    });
  });

  test('a damaged book is not read again and again', () async {
    await device((pc, folder) async {
      // The file is whole, but its contents are not a book.
      await write(folder, 'bad.epub', 'это не EPUB PK\x05\x06${' ' * 18}');
      await pc.scan();
      final asset = await pc.book('bad.epub');
      final library = ReadingLibrary(pc.repo);
      await library.index(pc.assets, asset);
      final index = await library.shelfInfo(asset.hash);
      expect(index['error'], isNotNull);
      expect(ReadingLibrary.needsIndex(index, 'bad.epub'), isFalse);
    });
  });

  test('a cover from another device is prepared here', () {
    const done = {'metadataVersion': 2, 'title': 'Книга'};
    expect(ReadingLibrary.needsIndex(done, 'a.epub'), isFalse);
    expect(
      ReadingLibrary.needsIndex({...done, 'needsCoverRefresh': true}, 'a.epub'),
      isTrue,
    );
    expect(ReadingLibrary.needsIndex({'title': 'Книга'}, 'a.epub'), isTrue);
    expect(ReadingLibrary.needsIndex({'pdfCoverVersion': 1}, 'a.pdf'), isFalse);
  });

  test('copying to the import folder goes on past a missing file', () async {
    final temp = await Directory.systemTemp.createTemp('reading-copy-');
    final db = AppDatabase(NativeDatabase.memory());
    try {
      final repo = Repository(db);
      final assets = AssetStore(repo, Directory(p.join(temp.path, 'm')));
      for (final name in ['one', 'two', 'three']) {
        final path = p.join(temp.path, '$name.txt');
        await File(path).writeAsString('Книга $name.');
        final id = 'book-$name';
        await repo.put('book', id, {
          'title': name,
          'authors': <String>[],
          'format': 'txt',
          'status': 'planned',
        });
        await repo.setMeta('reading-imported:$id', '1');
        await db.customStatement(
          'INSERT INTO local_assets(id,book_id,filename,path,sha256,bytes) VALUES(?,?,?,?,?,?)',
          [
            'asset-$name',
            id,
            '$name.txt',
            path,
            await hashFolderFile(File(path)),
            await File(path).length(),
          ],
        );
      }
      await File(p.join(temp.path, 'two.txt')).delete();
      final target = await Directory(p.join(temp.path, 'import')).create();
      final folder = ImportFolder(assets);
      await folder.configure(target.path);
      final failed = <String>[];
      expect(await folder.copyExisting(failures: failed), 2);
      expect(failed.single, contains('two'));
    } finally {
      await db.close();
      await temp.delete(recursive: true);
    }
  });

  group('one damaged record', () {
    late AppDatabase db;
    late Repository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repository(db);
    });
    tearDown(() => db.close());

    test('does not hide the other notes', () async {
      final library = ReadingLibrary(repo);
      await library.saveNote(
        ReadingNote(
          id: 'ok',
          bookId: 'b',
          hash: 'h',
          bookTitle: 'Книга',
          chapterTitle: 'Глава',
          quote: 'Цитата',
          comment: '',
          color: 'yellow',
          updated: '2026-01-01T00:00:00Z',
          chapter: 0,
          start: 0,
          end: 1,
        ),
      );
      await repo.setMeta('reading-note:bad', '{"bookId":"b","hash":"h"}');
      await repo.setMeta('reading-note:worse', '{');
      expect([for (final n in await library.notes()) n.id], ['ok']);
      expect([for (final n in await library.notes(hash: 'h')) n.id], ['ok']);
    });

    test('does not hide the other bookmarks', () async {
      final mark = const ReaderBookmark(
        id: 'ok',
        title: 'Место',
        chapter: 0,
        offset: 5,
        createdAt: '2026-01-01T00:00:00Z',
      );
      await repo.setMeta('reader-bookmark:h:ok', jsonEncode(mark.toJson()));
      await repo.setMeta('reader-bookmark:h:bad', '{"id":"bad"}');
      expect(
        [for (final b in await ReaderBookmarkStore(repo, 'h').list()) b.id],
        ['ok'],
      );
    });

    test('does not hide the statistics', () {
      final sessions = prepareReadingSessions([
        {
          'id': 'bad',
          'spans': [
            {'start': 'когда-то', 'end': null},
            {'start': '2026-01-01T10:00:00Z', 'end': '2026-01-01T10:05:00Z'},
          ],
        },
        {'id': 'ok', 'spans': <Object?>[]},
      ]);
      expect([for (final s in sessions) s['id']], ['bad', 'ok']);
      expect(sessions.first['spans'], hasLength(1));
    });
  });

  testWidgets('saving a card keeps only what was changed', (tester) async {
    tester.view.physicalSize = const Size(600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    late LibraryRecord book;
    await tester.runAsync(() async {
      await repo.addBook('Имя файла', '', 'epub');
      book = (await repo.records('book')).single;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: ReadingBookPage(repository: repo, book: book),
      ),
    );
    final dynamic state = tester.state(find.byType(ReadingBookPage));
    await ready(tester, () => !(state.loading as bool));
    await tester.tap(find.text('О книге'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Серия'), 'Цикл');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Сохранить'));
    await tester.tap(find.text('Сохранить'));
    await ready(tester, () => !(state.saving as bool));
    final saved = await tester.runAsync(
      () => ReadingLibrary(repo).value('reading-book:${book.id}'),
    );
    expect(saved!['overrides'], {'series': 'Цикл'});
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  testWidgets('a corrected title is shown as it is', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    await tester.runAsync(() async {
      await repo.setMeta('library-section', 'reading');
      await repo.addBook('Из файла', '', 'epub');
      final id = (await repo.records('book')).single.id;
      await repo.setMeta(
        'reading-source-path:$id',
        jsonEncode({'root': 'x', 'relativePath': '03 Из файла.epub'}),
      );
      await repo.setMeta(
        'reading-book:$id',
        jsonEncode({
          'overrides': {'title': 'Верное название'},
        }),
      );
    });
    await tester.pumpWidget(MaterialApp(home: LibraryPage(repository: repo)));
    final dynamic state = tester.state(find.byType(LibraryPage));
    await ready(tester, () => !(state.loading as bool));
    expect(find.text('Верное название'), findsWidgets);
    expect(find.text('03 Верное название'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  test('a book is reported missing once, a purged one never again', () {
    return withReadingFolder((folder) async {
      final device = await ReadingDevice.open(folder);
      try {
        for (final name in ['a', 'b', 'c']) {
          await File('${folder.path}/$name.txt').writeAsString('Книга $name.');
        }
        await device.scan();
        final lost = (await device.book('a.txt')).bookId;
        final purged = (await device.book('b.txt')).bookId;
        await File('${folder.path}/a.txt').delete();
        await File('${folder.path}/b.txt').delete();
        expect((await device.scan()).report!['missing'], 2);
        final trash = BookTrash(device.repo);
        await trash.move([purged]);
        await trash.purge([purged]);
        final root = await device.scan();
        expect(root.report!['missing'], 0);
        expect(await device.repo.meta('reading-deleted:$lost'), '1');
        expect(await device.repo.meta('reading-deleted:$purged'), isNull);
        final ids = jsonDecode((await device.repo.meta(root.key))!)['bookIds'];
        expect(ids, contains(lost));
        expect(ids, isNot(contains(purged)));
      } finally {
        await device.close();
      }
    });
  });

  testWidgets('a failed deletion of files is shown with the way back', (
    tester,
  ) async {
    late Directory temp;
    final db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    late LibraryService library;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('reading-delete-');
      final assets = AssetStore(repo, Directory('${temp.path}/m'));
      library = LibraryService(
        repo,
        MockClient((_) async => Response('', 404)),
        assets: assets,
      );
      final books = await Directory('${temp.path}/books').create();
      for (final name in ['a', 'b']) {
        await File('${books.path}/$name.txt').writeAsString('Книга $name.');
      }
      await ReadingRoots(assets)
          .connect(await scanAudioFolder(books.path, books: true));
      await ReadingBookActions(assets).hideMany([
        for (final book in await repo.records('book')) book.id,
      ], hidden: true);
      // Not the file that was connected: it is not deleted.
      await File('${books.path}/b.txt').writeAsString('Другой текст.');
    });
    await tester.pumpWidget(
      MaterialApp(home: HiddenDeletedPage(library: library, initialTab: 0)),
    );
    final dynamic state = tester.state(find.byType(HiddenDeletedPage));
    await ready(tester, () => !(state.loading as bool));
    await tester.pump();
    await tester.longPress(find.text('a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hidden-delete')));
    await ready(
      tester,
      () =>
          find.byKey(const ValueKey('delete-with-files')).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-with-files')));
    await ready(
      tester,
      () => !(state.busy as bool) && (state.trashBooks as List).length == 1,
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(state.error, isNotNull);
    expect(find.text('Вернуть'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await db.close();
      await temp.delete(recursive: true);
    });
  });

  testWidgets('a file of an unknown format does not close the folders page', (
    tester,
  ) async {
    late Directory temp;
    final db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    late AssetStore assets;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('reading-unknown-');
      assets = AssetStore(repo, Directory('${temp.path}/m'));
      final books = await Directory('${temp.path}/books').create();
      await File('${books.path}/a.txt').writeAsString('Книга.');
      await ReadingRoots(assets)
          .connect(await scanAudioFolder(books.path, books: true));
      await db.customStatement(
        "INSERT INTO local_assets(id,book_id,filename,path,sha256,bytes) VALUES('x','x','old.mobi','x','x',1)",
      );
    });
    await tester.pumpWidget(
      MaterialApp(home: ReadingRootsPage(assets: assets)),
    );
    final dynamic state = tester.state(find.byType(ReadingRootsPage));
    await ready(tester, () => !(state.loading as bool));
    expect(state.error, isEmpty);
    expect(state.roots, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await db.close();
      await temp.delete(recursive: true);
    });
  });
}
