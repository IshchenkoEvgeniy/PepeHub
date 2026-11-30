import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/library_service.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/library/personal_library.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/media_library_import.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, shared;
  final closers = <Future<void> Function()>[];
  final previousWarnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  tearDownAll(
    () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarnings,
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('media-library-');
    shared = await Directory('${root.path}/shared').create();
  });
  tearDown(() async {
    for (final close in closers.reversed) {
      await close();
    }
    closers.clear();
    await root.delete(recursive: true);
  });

  /// One device: the books' library chooses the folder, media follows it.
  ({LibraryService books, MediaLibrary media}) device() {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = Repository(db);
    final client = MockClient((_) => throw StateError('No network'));
    final assets = AssetStore(
      repo,
      Directory('${root.path}/device-${closers.length}'),
    );
    final books = LibraryService(repo, client, assets: assets);
    final media = MediaLibrary(repo, assets: assets);
    closers.add(() async {
      media.dispose();
      books.dispose();
      client.close();
      await db.close();
    });
    return (books: books, media: media);
  }

  LibraryItem film(String title, {String status = 'finished'}) =>
      mediaLibraryItem('movie', {
        ...mediaDraftValues('movie', status: status),
        'title': title,
        'year': 2010,
        'author': ['Кристофер Нолан'],
      });

  Future<Map<String, dynamic>> catalog(String path) async =>
      jsonDecode(await File('${shared.path}/$path').readAsString())
          as Map<String, dynamic>;

  test('the media catalog lives in its own subfolder and travels between '
      'devices without entering the books\' catalog', () async {
    final a = device();
    await a.books.add(
      personalLibraryItem(uuid.v4(), 'book', {
        'title': 'Книга',
        'status': 'finished',
      }),
      '',
    );
    final inception = await a.media.save(film('Начало'));
    final cycle = uuid.v4();
    await a.media.saveAll([
      for (final season in [1, 2])
        mediaLibraryItem('series', {
          ...mediaDraftValues(
            'series',
            status: season == 1 ? 'finished' : mediaUnwatchedStatus,
          ),
          'title': 'Сезон $season',
          'series': 'Тьма',
          'seriesIndex': season,
          'pepehub_series_id': cycle,
          'total': 10,
        }),
    ]);
    await a.media.save(film('Дюна', status: mediaPlannedStatus));

    await a.books.folderStorage.connect(shared.path);
    await a.media.reload();
    expect(a.media.error, isNull);

    final books = await catalog('PepeHub-library/library.json');
    expect(
      (books['documents'] as Map).keys.where((k) => k.startsWith('cards/')),
      hasLength(1),
      reason: 'versions without the media library must not see its cards',
    );
    final media = await catalog('PepeHub-library/Медиа/library.json');
    expect(
      (media['documents'] as Map).keys.where((k) => k.startsWith('cards/')),
      hasLength(4),
    );
    expect(
      File('${shared.path}/PepeHub-library/Медиа/Фильмы/Начало.json')
          .existsSync(),
      isTrue,
    );
    expect(
      Directory('${shared.path}/PepeHub-library/Медиа/Сериалы/Тьма')
          .listSync()
          .whereType<File>(),
      hasLength(2),
    );
    expect(
      File('${shared.path}/PepeHub-library/Медиа/Хочу посмотреть/Дюна.json')
          .existsSync(),
      isTrue,
    );
    // The books' cleanup only knows its own objects.
    final report = await a.books.folderStorage.inspect();
    final bookObjects = Directory('${shared.path}/PepeHub-library/objects')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => RegExp(r'[a-f0-9]{64}\.json$').hasMatch(f.path))
        .length;
    expect(report!.objects, bookObjects);

    final b = device();
    await b.books.folderStorage.connect(shared.path);
    await b.media.reload();
    expect(b.media.archive.map((e) => mediaDisplayTitle(e.item)).toSet(), {
      'Начало',
      'Тьма · Сезон 1',
      'Тьма · Сезон 2',
    });
    expect(b.media.planned.single.item.title, 'Дюна');
    expect(b.media.cycle('series-id:$cycle'), hasLength(2));

    // Edits of different fields on two devices are both kept.
    await b.media.save(
      inception.withValues({...inception.values, 'rating': 9}),
    );
    await a.media.save(
      inception.withValues({...inception.values, 'notes': 'Сон во сне'}),
    );
    await b.media.reload();
    await a.media.reload();
    await b.media.reload();
    for (final device in [a, b]) {
      final card = device.media.byId(inception.id)!.item;
      expect(card.value('rating'), 9);
      expect(card.value('notes'), 'Сон во сне');
    }

    // Disconnecting the books' folder stops the media exchange as well.
    await a.books.folderStorage.disconnect();
    await a.media.reload();
    expect(a.media.folderStorage.enabled, isFalse);
    await a.media.save(film('Интерстеллар'));
    await a.media.reload();
    final after = await catalog('PepeHub-library/Медиа/library.json');
    expect(
      (after['documents'] as Map).keys.where((k) => k.startsWith('cards/')),
      hasLength(4),
    );
  });

  test('statuses, rewatches, trash and purge', () async {
    final a = device();
    final card = await a.media.save(film('Начало'));
    await a.media.rewatch(card.id);
    var item = a.media.byId(card.id)!.item;
    expect(item.value('rereadCount'), 1);
    expect(item.value('status'), 'finished');
    await a.media.setStatus([card.id], 'abandoned');
    expect(a.media.archive.single.item.value('status'), 'abandoned');
    await a.media.delete([card.id]);
    expect(a.media.archive, isEmpty);
    expect(a.media.trash, hasLength(1));
    await a.media.restore([card.id]);
    expect(a.media.archive, hasLength(1));
    await a.media.setLink(card.id, const MediaLibraryLink('video-item'));
    expect((await a.media.linksByItem())['video-item'], {card.id});
    await a.media.purge([card.id]);
    expect(a.media.entries, isEmpty);
    expect(await a.media.link(card.id), isNull);
    expect(
      () => a.media.save(mediaLibraryItem('book', {'title': 'X'})),
      throwsArgumentError,
    );
  });

  test('two thousand cards travel through the folder', () async {
    final a = device(), b = device();
    await a.media.saveAll([
      for (var i = 0; i < 2000; i++)
        mediaLibraryItem(i.isEven ? 'movie' : 'anime', {
          ...mediaDraftValues('movie'),
          'title': 'Фильм $i',
          'notes': 'Впечатления $i',
        }),
    ]);
    await a.books.folderStorage.connect(shared.path);
    final watch = Stopwatch()..start();
    await a.media.reload();
    await b.books.folderStorage.connect(shared.path);
    await b.media.reload();
    watch.stop();
    expect(b.media.archive, hasLength(2000));
    // The first exchange writes every card and its named file once.
    expect(watch.elapsed, lessThan(const Duration(minutes: 3)));
  }, timeout: const Timeout(Duration(minutes: 5)));
  test('a folder finds its series by name; a watched season never goes '
      'back to paused', () async {
    final a = device();
    await a.media.saveAll([
      for (final name in ['Dark', 'Тьма'])
        mediaLibraryItem('series', {
          ...mediaDraftValues('series'),
          'title': 'Сезон 1',
          'series': name,
          'seriesIndex': 1,
          'pepehub_series_id': 'id-$name',
          'rating': 9,
          'endDate': '2026-01-10',
        }),
    ]);
    expect(mediaMatchingCycle(a.media, 'Dark Season 1')?.name, 'Dark');
    expect(mediaMatchingCycle(a.media, 'тьма')?.name, 'Тьма');
    expect(mediaMatchingCycle(a.media, 'Другое'), isNull);
    final proposal = MediaLibraryProposal(
      mediaLibraryItem('series', {
        ...mediaDraftValues('series', status: 'paused'),
        'progress': 3,
        'total': 8,
        'startDate': '2025-12-01',
      }),
      const MediaLibraryLink('item'),
      watched: false,
      files: 8,
      watchedFiles: 3,
    );
    final plan = mediaPlanSeasons(a.media, [
      proposal,
    ], cycle: mediaMatchingCycle(a.media, 'Dark')).single;
    expect(plan.updates, isTrue);
    expect(plan.item.value('status'), 'finished');
    expect(plan.item.value('rating'), 9);
    expect(plan.item.value('endDate'), '2026-01-10');
    expect(plan.item.value('startDate'), '2025-12-01');
    final fresh = mediaPlanSeasons(
      a.media,
      [proposal],
      name: 'Новый',
      whole: 4,
    ).single;
    expect(fresh.updates, isFalse);
    expect(fresh.item.value('seriesIndex'), 4);
    expect(fresh.item.value('series'), 'Новый');
  });
}
