import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/library_service.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/recommendations/book_catalog.dart';
import 'package:pepehub/recommendations/recommendation_library.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';

RecommendedBook record(
  String id,
  String title, {
  String author = '',
  String kind = 'book',
  String notes = '',
  List<String> tags = const [],
  String? folder,
  String? url,
  String createdAt = '2026-12-01',
}) => RecommendedBook(
  id: id,
  kind: kind,
  catalog: CatalogBook(
    source: 'manual',
    sourceId: '',
    sourceUrl: '',
    data: {
      'title': title,
      'authors': [if (author.isNotEmpty) author],
      'coverUrl': ?url,
    },
  ),
  notes: notes,
  tags: tags,
  categories: {?folder: null},
  createdAt: createdAt,
);

typedef _Device = ({
  Repository repo,
  LibraryService books,
  RecommendationLibrary shelf,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, shared;
  final closers = <Future<void> Function()>[];
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recommendation-library-');
    shared = await Directory('${root.path}/shared').create();
  });
  tearDown(() async {
    for (final close in closers.reversed) {
      await close();
    }
    closers.clear();
    await root.delete(recursive: true);
  });

  _Device device({http.Client? client}) {
    final repo = Repository(AppDatabase(NativeDatabase.memory()));
    final net = client ?? MockClient((_) => throw StateError('No network'));
    final assets = AssetStore(
      repo,
      Directory('${root.path}/device-${closers.length}'),
    );
    final books = LibraryService(repo, net, assets: assets);
    final shelf = RecommendationLibrary(
      repo,
      assets: assets,
      catalog: BookCatalog(net),
      client: client == null ? null : net,
    );
    closers.add(() async {
      shelf.dispose();
      books.dispose();
      net.close();
      await repo.db.close();
    });
    return (repo: repo, books: books, shelf: shelf);
  }

  Future<void> connect(_Device d) => d.books.folderStorage.connect(shared.path);

  Future<void> sync(_Device d) async {
    await d.shelf.reload();
    expect(d.shelf.error, isNull);
  }

  test(
    'records travel through the folder without entering the library',
    () async {
      final a = device(), b = device();
      final folder = await a.shelf.store.saveCategory('От друзей');
      await a.shelf.store.addMany([
        record('not-a-uuid', 'Гиперион', author: 'Дэн Симмонс', folder: folder),
        record('z', 'Желязны', kind: 'author', tags: ['амбер']),
      ]);
      await a.shelf.store.saveWorks('Роджер Желязны', {'books': []});
      await connect(a);
      await sync(a);
      final top = Directory('${shared.path}/PepeHub-library/Рекомендации');
      final names = [
        for (final f in top.listSync(recursive: true))
          f.path.split(RegExp(r'[\\/]')).last,
      ];
      expect(names, contains('Гиперион.json'));
      expect(names, contains('Желязны.json'));
      expect(names, isNot(contains('От друзей.json')));

      await connect(b);
      await sync(b);
      final got = await b.shelf.store.load();
      expect(got.books.map((r) => r.catalog.title).toSet(), {
        'Гиперион',
        'Желязны',
      });
      expect(got.categories.single.name, 'От друзей');
      expect(
        got.books.firstWhere((r) => r.isBook).folder,
        got.categories.single.id,
      );
      expect(await b.shelf.store.works('Желязны Роджер'), {'books': []});
      await b.shelf.store.saveWorks('Кук Отряд 1', {'n': 1});
      expect(await b.shelf.store.works('Кук Отряд 2'), isNull);
      expect(await b.books.repository.entries(), isEmpty);
    },
  );

  test('the same books written down apart become one record on both', () async {
    final a = device(), b = device();
    final fa = await a.shelf.store.saveCategory('Друзья');
    final fb = await b.shelf.store.saveCategory('друзья');
    await a.shelf.store.addMany([
      record(
        'a1',
        'Дюна',
        author: 'Фрэнк Герберт',
        notes: 'А',
        tags: ['x'],
        folder: fa,
      ),
      record('a2', 'Только А'),
    ]);
    await b.shelf.store.addMany([
      record(
        'b1',
        'Дюна',
        author: 'Герберт Фрэнк',
        notes: 'Б',
        tags: ['y'],
        folder: fb,
      ),
      record('b2', 'Только Б'),
    ]);
    await connect(a);
    await connect(b);
    for (var i = 0; i < 4; i++) {
      await sync(a);
      await sync(b);
    }
    final x = await a.shelf.store.load(), y = await b.shelf.store.load();
    for (final s in [x, y]) {
      expect(s.books, hasLength(3));
      expect(s.categories, hasLength(1));
      final dune = s.books.firstWhere((r) => r.catalog.title == 'Дюна');
      expect(dune.notes, 'А\nБ');
      expect(dune.tags.toSet(), {'x', 'y'});
      expect(dune.folder, s.categories.single.id);
    }
    expect(x.books.map((r) => r.id).toSet(), y.books.map((r) => r.id).toSet());
  });

  test('edits of one record on both devices settle by themselves', () async {
    final a = device(), b = device();
    await a.shelf.store.addMany([record('r', 'Дюна'), record('d', 'Прочь')]);
    await connect(a);
    await sync(a);
    await connect(b);
    await sync(b);
    await a.shelf.store.editBooks([
      'r',
    ], (r) => r.copyWith(seen: 'Telegram', tags: ['a']));
    await a.shelf.store.deleteBook('d');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await b.shelf.store.editBooks(['r'], (r) => r.copyWith(tags: ['b']));
    await b.shelf.store.editBooks(['d'], (r) => r.copyWith(tags: ['жив']));
    for (var i = 0; i < 3; i++) {
      await sync(a);
      await sync(b);
    }
    for (final d in [a, b]) {
      final books = (await d.shelf.store.load()).books;
      final r = books.firstWhere((r) => r.id == 'r');
      expect(r.seen, 'Telegram');
      expect(r.tags, ['b'], reason: 'the later edit wins');
      expect(books.where((r) => r.id == 'd').single.tags, ['жив']);
    }
  });

  test(
    'an old shelf moves into rows; a restored old value adds nothing twice',
    () async {
      final d = device();
      final raw = jsonEncode({
        'version': 1,
        'layout': 2,
        'categories': [
          {'id': 'c', 'name': 'Папка'},
        ],
        'books': [
          for (var i = 0; i < 48; i++)
            record('id$i', 'Книга $i', folder: 'c').toJson(),
        ],
      });
      await d.repo.setMeta(RecommendationStore.storageKey, raw);
      expect((await d.shelf.store.load()).books, hasLength(48));
      expect(await d.repo.meta(RecommendationStore.storageKey), isNull);
      expect(await d.repo.meta(RecommendationStore.movedShelfKey), raw);
      await d.shelf.store.deleteBook('id0');
      await d.repo.setMeta(RecommendationStore.storageKey, raw);
      expect((await d.shelf.store.load()).books, hasLength(48));
    },
  );

  test('five thousand records: one change writes one card', () async {
    final d = device();
    await d.shelf.store.addMany([
      for (var i = 0; i < 5000; i++)
        record('id$i', 'Книга $i', author: 'Автор ${i % 300}'),
    ]);
    final before = await d.shelf.repository.entries();
    final watch = Stopwatch()..start();
    await d.shelf.store.editBooks(['id7'], (r) => r.copyWith(tags: ['t']));
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    final after = await d.shelf.repository.entries();
    expect([
      for (final id in after.keys)
        if (jsonEncode(after[id]!.item.values) !=
            jsonEncode(before[id]!.item.values))
          id,
    ], hasLength(1));
    expect(await d.shelf.store.mergeRepeated(), isFalse);
  });

  test('covers are saved, looked for, and travel with the folder', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
    );
    final asked = <Uri>[];
    final a = device(
      client: MockClient((request) async {
        asked.add(request.url);
        if (request.url.host == 'covers.openlibrary.org' ||
            request.url.host == 'pics.example.com') {
          return http.Response.bytes(Uint8List.fromList(png), 200);
        }
        if (request.url.host == 'openlibrary.org') {
          return http.Response(
            jsonEncode({
              'docs': [
                {
                  'key': '/works/OL1W',
                  'title': 'Hyperion',
                  'author_name': ['Dan Simmons'],
                  'cover_i': 7,
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 500);
      }),
    );
    await a.shelf.store.setSources({'openlibrary'});
    await a.shelf.store.addMany([
      record('r1', 'Ссылка', url: 'https://pics.example.com/1.png'),
      RecommendedBook(
        id: 'r2',
        catalog: const CatalogBook(
          source: aiSource,
          sourceId: 'hyperion',
          sourceUrl: '',
          data: {
            'title': 'Гиперион',
            'originalTitle': 'Hyperion',
            'authors': ['Дэн Симмонс'],
            'originalAuthor': 'Dan Simmons',
          },
        ),
        categories: const {},
        createdAt: '2026-12-01',
        notes: '',
      ),
    ]);
    await a.shelf.fetchCovers();
    var books = (await a.shelf.store.load()).books;
    expect(books.map(a.shelf.coverOf), everyElement(isNotNull));
    expect(books.last.catalog.coverUrl, contains('/b/id/7-L.jpg'));
    final count = asked.length;
    await a.shelf.fetchCovers();
    expect(asked, hasLength(count), reason: 'nothing is fetched twice');

    await connect(a);
    await sync(a);
    final b = device();
    await connect(b);
    await sync(b);
    books = (await b.shelf.store.load()).books;
    expect(books.map(b.shelf.coverOf), everyElement(isNotNull));
    // Another link chosen by hand: the old picture is no longer shown.
    await b.shelf.store.saveBook(
      books.first.withCatalog(
        books.first.catalog.withData({
          ...books.first.catalog.data,
          'coverUrl': 'https://pics.example.com/2.png',
        }),
      ),
    );
    expect(b.shelf.coverOf((await b.shelf.store.load()).books.first), isNull);
  });
}
