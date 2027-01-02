import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pepehub/audio/audio_roots.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/book_trash.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/library/library_features.dart';
import 'package:pepehub/library/library_service.dart';
import 'package:pepehub/library/personal_library.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/reading_activity.dart';
import 'package:pepehub/reader/reading_book_actions.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/reading_roots.dart';

void main() {
  late Directory temp;
  late AppDatabase db;
  late Repository repo;
  late AssetStore assets;
  setUp(() async {
    final raw = await Directory.systemTemp.createTemp('shelf-fixes');
    temp = Directory(await raw.resolveSymbolicLinks());
    db = AppDatabase(NativeDatabase.memory());
    repo = Repository(db);
    assets = AssetStore(repo, Directory(p.join(temp.path, 'app')));
  });
  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  Future<File> file(String folder, String name, [String text = 'Текст']) async {
    final f = File(p.join(temp.path, folder, name));
    await f.parent.create(recursive: true);
    return f.writeAsString(text);
  }

  Future<ReadingRoot> check(String folder) =>
      ReadingRoots(assets).connectFromScan(p.join(temp.path, folder));
  Future<LocalAsset> only() async => (await assets.list()).single;

  for (final way in ['deleted', 'disconnected']) {
    test('a book in two folders opens from the other, one $way', () async {
      final a = await file('a', 'x.txt');
      final b = await file('b', 'x.txt');
      await check('a');
      final second = await check('b');
      expect((await only()).path, b.path);
      await b.delete();
      if (way == 'deleted') {
        await check('b');
      } else {
        await ReadingRoots(assets).disconnect(second);
      }
      expect(p.equals((await only()).path, a.path), isTrue);
      final source = jsonDecode(
        (await repo.meta('reading-source-path:${(await only()).bookId}'))!,
      );
      expect((source as Map)['root'], p.dirname(a.path));
    });
  }

  test('a file on a disconnected drive is not reported deleted', () async {
    final own = await file('a', 'x.txt');
    await check('a');
    final id = (await only()).bookId;
    await Directory(p.dirname(own.path)).rename(p.join(temp.path, 'away'));
    await expectLater(
      ReadingBookActions(assets).deleteForever(id),
      throwsA(isA<StateError>()),
    );
  });

  test('an audiobook deleted for good stays deleted on a refresh', () async {
    await file('audio/One', '01.mp3', 'one');
    await file('audio/Two', '01.mp3', 'two');
    final path = p.join(temp.path, 'audio');
    await repo.setMeta(
      audioRootKey(path),
      jsonEncode({
        'root': path,
        'title': 'audio',
        'mode': 'folders',
        'sidecar': false,
        'bookIds': <String>[],
      }),
    );
    Future<RootRefreshResult> refresh() async =>
        AudioRoots(assets).refresh((await AudioRoots(assets).list()).single);
    expect((await refresh()).added, 2);
    final books = await repo.records('book');
    final gone = books.firstWhere((b) => b.payload!['title'] == 'One').id;
    await BookTrash(repo).move([gone]);
    await BookTrash(repo).purge([gone]);
    expect((await refresh()).added, 0);
    expect(await repo.records('book'), hasLength(1));
    // A lost book is reported once, and not as an unreadable file.
    await Directory(p.join(path, 'Two')).rename(p.join(temp.path, 'Two'));
    final lost = await refresh();
    expect((lost.missing, lost.errors), (1, 0));
    expect((await refresh()).missing, 0);
  });

  group('library', () {
    late LibraryService library;
    setUp(() {
      library = LibraryService(
        repo,
        MockClient((_) async => throw StateError('No network')),
        assets: assets,
      );
    });
    tearDown(() async {
      await library.idle;
      library.dispose();
    });

    Future<LibraryRecord> book() async {
      await repo.addBook('Книга', 'Автор', 'txt');
      return (await repo.records('book')).single;
    }

    test('a card added halfway is finished with the book', () async {
      final record = await book();
      await db.customStatement(
        'INSERT INTO local_assets(id,sha256,path,filename,bytes,book_id) '
        'VALUES(?,?,?,?,?,?)',
        ['f', 'h', p.join(temp.path, 'x.txt'), 'x.txt', 1, record.id],
      );
      await repo.setMeta(
        'reading-index:h',
        jsonEncode({
          'title': 'Книга',
          'length': 1000,
          'starts': [0],
          'lengths': [1000],
        }),
      );
      await repo.setMeta('reader:h', '{"chapter":0,"textOffset":500}');
      final draft = await library.prepareDraft(record);
      await library.add(
        draft.withValues({
          ...draft.values,
          'status': 'paused',
          'endDate': null,
        }),
        record.id,
        original: draft.values,
        reading: true,
      );
      final shelf = await ReadingLibrary(repo)
          .value('reading-book:${record.id}');
      expect((shelf['overrides'] as Map?)?['status'], isNull);
      await library.reload();
      expect(libraryStatus(library.forBook(record.id)!.item), 'paused');

      var now = DateTime(2027, 1, 2, 12);
      final activity = ReadingActivity(
        repo,
        bookId: record.id,
        hash: 'h',
        length: 1000,
        clock: () => now,
      );
      await activity.start(500, runTimer: false);
      now = now.add(const Duration(seconds: 60));
      activity.move(1000);
      await activity.close();
      await repo.setMeta('reader:h', '{"chapter":0,"textOffset":1000}');
      await library.reload();
      await library.idle;
      expect(libraryStatus(library.forBook(record.id)!.item), 'finished');
    });

    test('a card of a book deleted for good can take the new file', () async {
      final first = await book();
      final draft = await library.prepareDraft(first);
      await library.add(
        draft.withValues({...draft.values, 'status': 'finished', 'rating': 9}),
        first.id,
        original: draft.values,
      );
      expect(await library.linkableCards(), isEmpty);
      await BookTrash(repo).move([first.id]);
      await BookTrash(repo).purge([first.id]);
      await library.loadCached();
      final card = (await library.linkableCards()).single;
      final again = await book();
      // The file's own service record does not stand in the way.
      await library.repository.mutate((cards) async {
        cards['service'] = LibraryEntry(
          personalLibraryItem('service', 'book', {
            'title': 'Книга',
            'status': 'planned',
          }),
          sourceBookId: again.id,
        );
      });
      await library.link(card.item.id, again.id);
      expect(library.forBook(again.id)!.item.value('rating'), 9);
      expect(
        library.entries.where((e) => isLibraryArchiveItem(e.item)),
        hasLength(1),
      );
    });
  });
}
