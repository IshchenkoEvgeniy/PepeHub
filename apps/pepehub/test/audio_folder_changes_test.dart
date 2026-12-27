import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/audio/audio_book_actions.dart';
import 'package:pepehub/audio/audio_folder.dart';
import 'package:pepehub/audio/audio_journal.dart';
import 'package:pepehub/audio/audio_merge.dart';
import 'package:pepehub/audio/audio_sidecar.dart';
import 'package:pepehub/ui/audio_roots_page.dart';

import 'support/audio_shelf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<List<String>> names(AudioShelf shelf, String book) async => [
    for (final t in await shelf.assets.audioTracks(book)) t.filename,
  ];
  Future<void> write(AudioShelf shelf, String name, int size) =>
      File('${shelf.root.path}/$name').writeAsBytes(List.filled(size, 1));

  test('new, renamed and re-encoded chapters join the book', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01.mp3': 16, 'A/03.mp3': 17, 'A/04.mp3': 18}),
    );
    await shelf.connect();
    final id = (await shelf.books())['A']!;
    final before = await shelf.assets.audioTracks(id);
    await shelf.goTo(id, 1, 9000);
    await AudioJournal(shelf.repo).bookmark(id, before[1].id, 500, 'Тут');
    await write(shelf, 'A/02.mp3', 20);
    await write(shelf, 'A/05.mp3', 21);
    await write(shelf, 'A/01.mp3', 99);
    await File('${shelf.root.path}/A/04.mp3')
        .rename('${shelf.root.path}/A/04 Финал.mp3');
    final result = await shelf.refresh();
    expect(result.warnings, isEmpty);
    expect(await names(shelf, id), [
      '01.mp3',
      '02.mp3',
      '03.mp3',
      '04 Финал.mp3',
      '05.mp3',
    ]);
    final after = await shelf.assets.audioTracks(id);
    expect([after[0].id, after[2].id, after[3].id], before.map((t) => t.id));
    expect(after[0].bytes, 99);
    final place = await shelf.place(id);
    expect((place.trackId, place.positionMs), (before[1].id, 9000));
    // Nothing more to do the next time.
    await shelf.refresh();
    expect((await shelf.assets.audioTracks(id)).map((t) => t.id), [
      for (final t in after) t.id,
    ]);
  });

  test('a removed chapter goes, one with a place waits', () async {
    final shelf = AudioShelf(
      await audioFolder({for (var i = 1; i < 6; i++) 'A/0$i.mp3': 15 + i}),
    );
    await shelf.connect();
    final id = (await shelf.books())['A']!;
    await shelf.goTo(id, 2, 9000);
    await File('${shelf.root.path}/A/01.mp3').delete();
    await File('${shelf.root.path}/A/03.mp3').delete();
    await shelf.refresh();
    expect(await names(shelf, id), ['02.mp3', '03.mp3', '04.mp3', '05.mp3']);
    expect((await shelf.place(id)).positionMs, 9000);
  });

  test('a snapshot made before new chapters still restores', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01.mp3': 16, 'A/02.mp3': 17}),
    );
    await shelf.connect();
    final id = (await shelf.books())['A']!;
    await shelf.goTo(id, 1, 7000);
    final root = await shelf.audioRoot;
    await saveAudioSidecar(
      shelf.assets,
      AudioFolder('x', const [], root: root.path),
    );
    await write(shelf, 'A/03.mp3', 18);
    final other = AudioShelf(shelf.root);
    await other.connect();
    expect((await other.place((await other.books())['A']!)).positionMs, 7000);
  });

  test('one book in trouble does not keep the others out', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01.mp3': 16, 'B/01.mp3': 17, 'C/01.mp3': 18}),
    );
    await shelf.connect(pick: (d) => d.relativeFolder == 'A');
    await write(shelf, 'A/01.mp3', 32);
    expect(await shelf.connect(), 2);
    final root = await shelf.audioRoot;
    expect(root.bookIds, hasLength(3));
    expect((root.data['warnings'] as List).single, startsWith('A: '));
  });

  test('books left out stay out after a refresh', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01.mp3': 16, 'Лекции/01.mp3': 17}),
    );
    await shelf.connect(pick: (d) => d.relativeFolder == 'A');
    await Directory('${shelf.root.path}/B').create();
    await write(shelf, 'B/01.mp3', 18);
    expect((await shelf.refresh()).added, 1);
    expect((await shelf.books()).keys, unorderedEquals(['A', 'B']));
    await shelf.connect();
    expect((await shelf.books()).keys, hasLength(3));
  });

  test('one book of the whole folder comes back to the shelf', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01.mp3': 16, 'B/01.mp3': 17}),
    );
    await shelf.connect(mode: 'single');
    final id = (await shelf.audioRoot).bookIds.single;
    await shelf.connect();
    expect(await shelf.repo.meta('audio-library-superseded:$id'), '1');
    await shelf.connect(mode: 'single');
    expect(await shelf.repo.meta('audio-library-superseded:$id'), isNull);
  });

  test('a joined book can be deleted with its files', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01/1.mp3': 16, 'A/02/1.mp3': 17, 'B/1.mp3': 18}),
    );
    await shelf.connect();
    final books = await shelf.books();
    final id = await AudioMerge(shelf.assets)
        .merge([books['A/01']!, books['A/02']!], 'A');
    await AudioBookActions(shelf.assets).deleteForever(id);
    expect(await File('${shelf.root.path}/A/01/1.mp3').exists(), isFalse);
    expect(await File('${shelf.root.path}/A/02/1.mp3').exists(), isFalse);
    expect(await File('${shelf.root.path}/B/1.mp3').exists(), isTrue);
  });

  test('a closed folder is passed over, its books are not missing', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01.mp3': 16, 'B/01.mp3': 17}),
    );
    await shelf.connect();
    final scan = await scanAudioFolder(
      (await shelf.audioRoot).path,
      list: (folder) => folder.path.endsWith('B')
          ? Stream.error(const FileSystemException('Отказано в доступе'))
          : folder.list(followLinks: false),
    );
    expect(scan.skipped, ['B']);
    final result = await shelf.roots.refresh(
      await shelf.audioRoot,
      replacement: scan,
    );
    expect(result.warnings.single, contains('B'));
    final id = (await shelf.books())['B']!;
    expect(await shelf.repo.meta('audio-source-missing:$id'), isNot('1'));
  });

  test('nothing is written into a folder the user closed for it', () async {
    final shelf = AudioShelf(await audioFolder({'A/01.mp3': 16}));
    await shelf.connect();
    await shelf.roots.setSidecar(await shelf.audioRoot, false);
    final id = (await shelf.books())['A']!;
    await AudioSidecarWriter(shelf.assets).update(id, force: true);
    expect(await Directory('${shelf.root.path}/.pepehub').exists(), isFalse);
    await shelf.refresh();
    await shelf.roots.setSidecar(await shelf.audioRoot, true);
    await AudioSidecarWriter(shelf.assets).update(id, force: true);
    expect(await Directory('${shelf.root.path}/.pepehub').exists(), isTrue);
  });

  test('a snapshot and the table keep the data of books apart', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01.mp3': 16, 'A/02.mp3': 17, 'B/01.mp3': 18}),
    );
    await shelf.connect();
    final books = await shelf.books();
    final a = books['A']!, b = books['B']!;
    await shelf.goTo(a, 1, 9000);
    final track = (await shelf.assets.audioTracks(b)).single.id;
    await AudioJournal(shelf.repo).bookmark(b, track, 500, 'Тут');
    await shelf.repo.setMeta('audio-status-override:$b', 'finished');
    final root = await shelf.audioRoot;
    await saveAudioSidecar(
      shelf.assets,
      AudioFolder('x', const [], root: root.path),
    );
    final folder = Directory('${shelf.root.path}/.pepehub');
    final file = (await folder.list().toList()).whereType<File>().singleWhere(
      (f) => f.path.endsWith('.json'),
    );
    final saved = {
      for (final book
          in parseAudioSnapshot(await file.readAsString())['books'] as List)
        book['id']: book,
    };
    expect(saved[a]['progress'].single['position_ms'], 9000);
    expect(saved[a]['tracks'], hasLength(2));
    expect(saved[a]['bookmarks'], isEmpty);
    expect(saved[a]['card']['title'], 'A');
    expect(saved[b]['progress'], isEmpty);
    expect(saved[b]['bookmarks'].single['data']['title'], 'Тут');
    final rows = (await File(
      '${folder.path}/library.csv',
    ).readAsString()).split('\r\n');
    expect(rows.singleWhere((r) => r.contains(a)), contains('"planned";"2"'));
    expect(rows.singleWhere((r) => r.contains(b)), contains('"finished";"1"'));
  });

  testWidgets('an absent folder does not hold up the others', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late AudioShelf shelf;
    await tester.runAsync(() async {
      shelf = AudioShelf(await audioFolder({'A/01.mp3': 16}));
      await shelf.connect();
      final first = await shelf.audioRoot;
      // The absent one is refreshed first.
      await shelf.repo.setMeta(
        'audio-library-root:0',
        '{"root":"${shelf.root.path.replaceAll(r'\', '/')}-gone","title":"0","bookIds":[],"mode":"folders"}',
      );
      expect(first.title, isNot('0'));
      await Directory('${shelf.root.path}/B').create();
      await write(shelf, 'B/01.mp3', 17);
    });
    await tester.pumpWidget(
      MaterialApp(home: AudioRootsPage(assets: shelf.assets)),
    );
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    await tester.tap(find.byTooltip('Обновить все папки'));
    await settle();
    for (var i = 0; i < 5; i++) {
      if (find.textContaining('Остальные').evaluate().isEmpty) await settle();
    }
    expect(find.textContaining('Остальные папки обновлены: 1'), findsWidgets);
    final books = await tester.runAsync(() => shelf.repo.records('book'));
    expect(books, hasLength(2));
  });
}
