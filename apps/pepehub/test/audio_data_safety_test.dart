import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/audio/audio_book_actions.dart';
import 'package:pepehub/audio/audio_folder.dart';
import 'package:pepehub/audio/audio_merge.dart';
import 'package:pepehub/audio/audio_sidecar.dart';
import 'package:pepehub/library/book_trash.dart';

import 'support/audio_shelf.dart';

const _day = '2026-12-01';

Future<void> _save(AudioShelf shelf) async => saveAudioSidecar(
  shelf.assets,
  AudioFolder('books', const [], root: (await shelf.audioRoot).path),
);

Future<Map<String, dynamic>> _snapshot(AudioShelf shelf) async =>
    parseAudioSnapshot(
      await Directory('${shelf.root.path}/.pepehub')
          .listSync()
          .whereType<File>()
          .firstWhere(
            (f) => f.path.contains('library-') && f.path.endsWith('.json'),
          )
          .readAsString(),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('two devices keep their journals side by side', () async {
    final root = await audioFolder({'A/01.mp3': 16});
    final phone = AudioShelf(root), pc = AudioShelf(root);
    await phone.connect();
    await pc.connect();
    await phone.listen('e-phone', (await phone.books())['A']!, _day);
    await exportAudioJournal(phone.assets, await phone.audioRoot);
    await pc.listen('e-pc', (await pc.books())['A']!, _day);
    await exportAudioJournal(pc.assets, await pc.audioRoot);
    // Refreshing the folder brings each device the other's listening.
    await phone.refresh();
    await pc.refresh();
    for (final shelf in [phone, pc]) {
      expect(
        {for (final e in await shelf.repo.records('audio_event')) e.id},
        {'e-phone', 'e-pc'},
      );
    }
  });

  test('a new book does not rewrite the journals of other days', () async {
    final shelf = AudioShelf(await audioFolder({'A/01.mp3': 16}));
    await shelf.connect();
    await shelf.listen('e', (await shelf.books())['A']!, _day);
    await exportAudioJournal(shelf.assets, await shelf.audioRoot);
    final file = File(
      '${shelf.root.path}/.pepehub/logs/$_day/'
      '${await audioJournalFileName(shelf.repo, _day)}',
    );
    await file.writeAsString('untouched');
    await Directory('${shelf.root.path}/B').create();
    await File('${shelf.root.path}/B/01.mp3').writeAsBytes([1, 2]);
    await shelf.refresh();
    await exportAudioJournal(shelf.assets, await shelf.audioRoot);
    expect(await file.readAsString(), 'untouched');
  });

  test('files on a disconnected drive are not reported as deleted', () async {
    final shelf = AudioShelf(await audioFolder({'A/01.mp3': 16}));
    await shelf.connect();
    final id = (await shelf.books())['A']!;
    final away = await shelf.root.rename('${shelf.root.path}-away');
    final actions = AudioBookActions(shelf.assets);
    await expectLater(actions.deleteForever(id), throwsStateError);
    expect(await shelf.repo.meta('audio-library-hidden:$id'), isNot('1'));
    await away.rename(shelf.root.path);
    // Really deleted by hand: the book may go.
    await File('${shelf.root.path}/A/01.mp3').delete();
    await actions.deleteForever(id);
    expect(await shelf.repo.meta('audio-library-hidden:$id'), '1');
  });

  test('joining the parts of one book leaves other books alone', () async {
    final shelf = AudioShelf(
      await audioFolder({
        'A/01/1.mp3': 16,
        'A/02/1.mp3': 17,
        'B/01/1.mp3': 18,
        'B/02/1.mp3': 19,
      }),
    );
    await shelf.connect();
    final before = await shelf.books();
    await shelf.goTo(before['B/01']!, 0, 5000);
    final joined = await AudioMerge(shelf.assets)
        .merge([before['A/01']!, before['A/02']!], 'A');
    final result = await shelf.refresh();
    expect(result.added, 0);
    expect(result.warnings, isEmpty);
    final after = await shelf.books();
    expect(after, {
      'A': joined,
      'B/01': before['B/01'],
      'B/02': before['B/02'],
    });
    expect((await shelf.place(after['B/01']!)).positionMs, 5000);
    // Connected apart again, it stays apart.
    await shelf.connect();
    await shelf.refresh();
    expect((await shelf.audioRoot).joinedFolders, isEmpty);
  });

  test('a joined book keeps status, favourite, groups and cover', () async {
    final shelf = AudioShelf(
      await audioFolder({'A/01/1.mp3': 16, 'A/02/1.mp3': 17}),
    );
    await shelf.connect();
    final parts = await shelf.books();
    final one = parts['A/01']!, two = parts['A/02']!;
    await shelf.repo.setMeta('audio-status-override:$one', 'finished');
    await shelf.repo.setMeta('audio-book:$one', '{"collections":["x"]}');
    await shelf.repo.setMeta(
      'audio-book:$two',
      '{"favorite":true,"collections":["y"]}',
    );
    await shelf.repo.setMeta('audio-cover:$two', 'cover.png');
    final id = await AudioMerge(shelf.assets).merge([one, two], 'A');
    expect(await shelf.repo.meta('audio-status-override:$id'), 'active');
    expect(jsonDecode((await shelf.repo.meta('audio-book:$id'))!), {
      'favorite': true,
      'collections': ['x', 'y'],
    });
    expect(await shelf.repo.meta('audio-cover:$id'), 'cover.png');
  });

  test('joining again does not move the joined book back', () async {
    final shelf = AudioShelf(
      await audioFolder({for (var i = 1; i < 6; i++) 'A/0$i/1.mp3': 16 + i}),
    );
    await shelf.connect(mode: 'parts');
    final joined = (await shelf.books())['A']!;
    await shelf.goTo(joined, 4, 1000);
    await shelf.connect();
    await shelf.goTo((await shelf.books())['A/02']!, 0, 500);
    await shelf.connect(mode: 'parts');
    final place = await shelf.place(joined);
    expect(place.trackId, (await shelf.assets.audioTracks(joined))[4].id);
    expect(place.positionMs, 1000);
  });

  test('a damaged journal does not stop saving', () async {
    final shelf = AudioShelf(await audioFolder({'A/01.mp3': 16}));
    await shelf.connect();
    final day = Directory('${shelf.root.path}/.pepehub/logs/$_day');
    await day.create(recursive: true);
    final broken = File('${day.path}/events-$_day.json');
    await broken.writeAsString('{"for');
    await File('${day.path}/events-${'a' * 64}.json')
        .writeAsBytes([0xff, 0xfe, 0xff]);
    final result = await shelf.refresh();
    expect(result.warnings.single, contains('(2)'));
    await _save(shelf);
    expect(await broken.readAsString(), '{"for');
  });

  test('a book deleted for good and added again takes its history', () async {
    final shelf = AudioShelf(await audioFolder({'A/01.mp3': 16}));
    await shelf.connect();
    final old = (await shelf.books())['A']!;
    await shelf.goTo(old, 0, 7000);
    await shelf.listen('e', old, _day);
    await _save(shelf);
    await BookTrash(shelf.repo).move([old]);
    await BookTrash(shelf.repo).purge([old]);
    await shelf.refresh();
    // A check of the folder leaves it deleted; connecting the folder adds it.
    expect((await shelf.books())['A'], isNull);
    await shelf.connect();
    final id = (await shelf.books())['A']!;
    expect(id, isNot(old));
    final event = (await shelf.repo.records('audio_event')).single.payload!;
    expect(event['bookId'], id);
    expect(event['trackId'], (await shelf.assets.audioTracks(id)).single.id);
    expect((await shelf.place(id)).positionMs, 7000);
    await shelf.refresh();
    await _save(shelf);
  });

  test('a snapshot with a deleted session is still restored', () async {
    final shelf = AudioShelf(await audioFolder({'A/01.mp3': 16}));
    await shelf.connect();
    final id = (await shelf.books())['A']!;
    await shelf.goTo(id, 0, 7000);
    await shelf.repo.put('session', 's', {'bookId': id, 'activeSeconds': 20});
    await _save(shelf);
    final snapshot = await _snapshot(shelf);
    await shelf.repo.delete('session', 's');
    await shelf.goTo(id, 0, 1);
    await restoreAudioSnapshot(shelf.assets, await shelf.audioRoot, snapshot);
    expect((await shelf.place(id)).positionMs, 7000);
    expect(await shelf.repo.records('session'), isEmpty);
  });

  test('a position past the local length ends at the end', () async {
    final shelf = AudioShelf(await audioFolder({'A/01.mp3': 16}));
    await shelf.connect();
    final id = (await shelf.books())['A']!;
    await shelf.goTo(id, 0, 3600123);
    await _save(shelf);
    final snapshot = await _snapshot(shelf);
    await shelf.db.customStatement(
      'UPDATE audio_tracks SET duration_ms=3600000',
    );
    await restoreAudioSnapshot(shelf.assets, await shelf.audioRoot, snapshot);
    expect((await shelf.place(id)).positionMs, 3600000);
  });
}
