import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pepehub/audio/audio_daily_totals.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/export/pepehome_export.dart';
import 'package:pepehub/export/pepehome_export_service.dart';
import 'package:pepehub/library/activity_store.dart';
import 'package:pepehub/library/library_repository.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/library/personal_library.dart';

import 'folder_fixture.dart';

const _card = '00000000-0000-4000-8000-000000000001';
const _slot = '00000000-0000-5000-8000-0000000000aa';

Future<void> _book(
  Repository r,
  String id,
  String title, {
  bool audio = false,
}) => r.db.customStatement("INSERT INTO records VALUES(?,'book',1,0,?)", [
  id,
  jsonEncode({'title': title, 'format': audio ? 'audio' : 'epub'}),
]);

Future<void> _session(
  Repository r,
  String id,
  List<Map<String, dynamic>> spans,
) => r.setMeta(
  'reading-session:$id',
  jsonEncode({
    'id': id,
    'bookId': 'b1',
    'startedAt': spans.first['start'],
    'closed': true,
    'spans': spans,
  }),
);

Future<void> _audio(
  Repository r,
  String id,
  String day,
  int ms, {
  String kind = 'listen',
  int end = 1000,
}) =>
    r.db.customStatement("INSERT INTO records VALUES(?,'audio_event',1,0,?)", [
      id,
      jsonEncode({
        'kind': kind,
        'bookId': 'a1',
        'trackId': 't',
        'at': '${day}T10:00:00.000Z',
        'localDay': day,
        'wallMs': ms,
        'mediaMs': ms,
        'positionMs': 0,
        'endMs': end,
      }),
    ]);

List<Map<String, dynamic>> _rows(Map<String, dynamic> data, String type) => [
  for (final row in data['activity'] as List)
    if (row['t'] == type) Map<String, dynamic>.from(row as Map),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FolderFixture f;
  setUp(() async {
    f = FolderFixture();
    await f.open();
  });
  tearDown(() => f.close());

  test(
    'reading is split by day, the saved day wins, removed spans are out',
    () async {
      await _book(f.repository, 'b1', 'Книга');
      final night = DateTime(2026, 12, 30, 23, 50);
      await _session(f.repository, 's1', [
        {
          'start': night.toUtc().toIso8601String(),
          'end': night
              .add(const Duration(minutes: 20))
              .toUtc()
              .toIso8601String(),
          'activeMs': 1200000,
        },
        {
          'start': '2026-12-31T09:00:00.000Z',
          'end': '2026-12-31T09:05:00.000Z',
          'activeMs': 300000,
          'localDay': '2026-12-25',
        },
        {
          'start': '2026-12-31T10:00:00.000Z',
          'end': '2026-12-31T10:05:00.000Z',
          'activeMs': 300000,
          'localDay': '2026-12-31',
          'pepehubDeleted': true,
        },
      ]);
      final data = await buildPepeHomeExport(f.repository);
      expect(data['books'], {'b1': 'Книга'});
      expect(
        {for (final r in _rows(data, 'reading')) r['d']: r['ms']},
        {'2026-12-30': 600000, '2026-12-31': 600000, '2026-12-25': 300000},
      );
      expect(_rows(data, 'reading').last['k'], ['reader:s1:1']);
    },
  );

  test('listening matches the daily totals of the statistics', () async {
    await _book(f.repository, 'a1', 'Аудио', audio: true);
    await _audio(f.repository, 'e1', '2026-12-30', 60000);
    await _audio(f.repository, 'e2', '2026-12-30', 30000, kind: 'journal');
    await _audio(f.repository, 'e3', '2026-12-31', 45000);
    // Not progress: the statistics leave it out too.
    await _audio(f.repository, 'e4', '2026-12-31', 45000, end: 0);
    final rows = _rows(await buildPepeHomeExport(f.repository), 'listening');
    final days = <String, int>{};
    for (final r in rows) {
      days[r['d'] as String] = (days[r['d']] ?? 0) + (r['ms'] as int);
    }
    expect(days, {'2026-12-30': 90000, '2026-12-31': 45000});
    expect(days, (await AudioDailyStore(f.repository).lifetime()).days);
  });

  test(
    'a mirrored session has both keys, a received one only the shared key',
    () async {
      await _book(f.repository, 'a1', 'Аудио', audio: true);
      await _audio(f.repository, 'e1', '2026-12-30', 60000);
      final catalog = LibraryRepository(
        f.repository,
        personalLibraryNamespace,
        storageKey: personalLibraryKey,
      );
      await catalog.mutate((entries) async {
        entries[_card] = LibraryEntry(
          personalLibraryItem(_card, 'audiobook', {
            'title': 'Карточка',
            'status': 'finished',
          }),
          sourceBookId: 'a1',
          state: 'synced',
        );
      });
      final store = ActivityStore(
        f.repository,
        personalLibraryNamespace,
        catalog: catalog,
      );
      await store.capture();
      await store.mutate((state) async {
        state['slots'][_slot] = {
          'value': ActivityStore.entry(
            id: _slot,
            itemId: _card,
            mediaType: 'audiobook',
            day: '2026-12-29',
            durationMs: 120000,
            progress: 2,
            unit: 'minutes',
            mediaMs: 120000,
            origin: 'app-audio',
          ),
          'synced': null,
          'revision': 0,
        };
      });
      final before = (await catalog.entries()).length;
      final rows = _rows(await buildPepeHomeExport(f.repository), 'listening');
      expect(rows, hasLength(2));
      final own = rows.singleWhere((r) => r['d'] == '2026-12-30');
      expect((own['k'] as List).first, 'audio:e1');
      expect(own['k'], hasLength(2));
      final foreign = rows.singleWhere((r) => r['d'] == '2026-12-29');
      expect(foreign['k'], [_slot]);
      expect((await catalog.entries()).length, before);
    },
  );

  test(
    'a linked book has the shared key before the journal is written',
    () async {
      await _book(f.repository, 'a1', 'Аудио', audio: true);
      await _audio(f.repository, 'e1', '2026-12-30', 60000);
      final catalog = LibraryRepository(
        f.repository,
        personalLibraryNamespace,
        storageKey: personalLibraryKey,
      );
      await catalog.mutate((entries) async {
        entries[_card] = LibraryEntry(
          personalLibraryItem(_card, 'audiobook', {
            'title': 'Карточка',
            'status': 'finished',
          }),
          sourceBookId: 'a1',
        );
      });
      List<Object?> keys(Map<String, dynamic> data) =>
          _rows(data, 'listening').single['k'] as List;
      final before = keys(await buildPepeHomeExport(f.repository));
      final store = ActivityStore(
        f.repository,
        personalLibraryNamespace,
        catalog: catalog,
      );
      await store.capture();
      final slot = ((await store.state())['slots'] as Map).keys.single;
      expect(before, ['audio:e1', slot]);
      expect(keys(await buildPepeHomeExport(f.repository)), before);
    },
  );

  test(
    'a damaged interval does not shift the keys, a mistyped time is cut',
    () async {
      await _book(f.repository, 'b1', 'Книга');
      await _book(f.repository, 'a1', 'Аудио', audio: true);
      await _session(f.repository, 's1', [
        {'start': 'x', 'end': 'y', 'activeMs': 1000},
        {
          'start': '2026-12-31T09:00:00.000Z',
          'end': '2026-12-31T09:05:00.000Z',
          'activeMs': 300000,
          'localDay': '2026-12-31',
        },
      ]);
      await _audio(f.repository, 'e1', '2026-12-30', 900000000);
      final data = await buildPepeHomeExport(f.repository);
      expect(_rows(data, 'reading').single['k'], ['reader:s1:1']);
      expect(_rows(data, 'listening').single['ms'], 86400000);
    },
  );

  test('listening estimated from a card is not activity of a day', () async {
    final catalog = LibraryRepository(
      f.repository,
      personalLibraryNamespace,
      storageKey: personalLibraryKey,
    );
    await catalog.mutate((entries) async {
      entries[_card] = LibraryEntry(
        personalLibraryItem(_card, 'audiobook', {
          'title': 'Карточка',
          'status': 'finished',
          'progress': 600,
          'unit': 'minutes',
          'endDate': '2026-12-01',
        }),
      );
    });
    expect((await buildPepeHomeExport(f.repository))['activity'], isEmpty);
  });

  group('service', () {
    late PepeHomeExportService service;
    var now = DateTime(2027, 1, 1, 12);
    setUp(() async {
      now = DateTime(2027, 1, 1, 12);
      await _book(f.repository, 'a1', 'Аудио', audio: true);
      await _audio(f.repository, 'e1', '2026-12-30', 60000);
      service = PepeHomeExportService(
        f.repository,
        deviceName: 'Телефон',
        now: () => now,
      );
    });
    tearDown(() => service.dispose());
    List<File> files() => f.root
        .listSync()
        .whereType<File>()
        .where((e) => e.path.endsWith('.json'))
        .toList();

    test(
      'writes one file and replaces it only when something changed',
      () async {
        await service.connect(f.root.path);
        expect(service.error, isNull);
        final file = files().single;
        expect(p.basename(file.path), matches(r'^pepehub-[0-9a-f]{16}\.json$'));
        final first = jsonDecode(file.readAsStringSync()) as Map;
        expect(first['format'], 'pepehome-source');
        expect(first['version'], 1);
        expect(first['source'], 'pepehub');
        expect(first['deviceName'], 'Телефон');
        expect(first['activity'], hasLength(1));

        now = DateTime(2027, 1, 1, 13);
        expect(await service.exportNow(), isFalse);
        await _audio(f.repository, 'e2', '2026-12-31', 1000);
        expect(await service.exportNow(), isTrue);
        expect(
          (jsonDecode(files().single.readAsStringSync()) as Map)['activity'],
          hasLength(2),
        );
        // The next day the file is renewed, so that «ноль» differs from «нет данных».
        now = DateTime(2027, 1, 2, 9);
        expect(await service.exportNow(), isTrue);
      },
    );

    test('a file changed by someone else is written again', () async {
      await service.connect(f.root.path);
      files().single.writeAsStringSync('{"format":');
      expect(await service.exportNow(), isTrue);
      jsonDecode(files().single.readAsStringSync());
    });

    test('a request during a write is carried out after it', () async {
      await service.connect(f.root.path);
      final gate = Completer<void>();
      final slow = PepeHomeExportService(
        f.repository,
        deviceName: 'Телефон',
        now: () => now,
        flush: () => gate.future,
      );
      addTearDown(slow.dispose);
      slow.folder = f.root.path;
      final first = slow.exportNow(force: true);
      final other = Directory(p.join(f.base.path, 'other'))..createSync();
      final connected = slow.connect(other.path);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete();
      await Future.wait([first, connected]);
      expect(other.listSync().whereType<File>(), hasLength(1));
      expect(slow.folder, other.path);
      expect(slow.error, isNull);
    });

    test('a file removed from the folder is written again', () async {
      await service.connect(f.root.path);
      files().single.deleteSync();
      expect(await service.exportNow(), isTrue);
      expect(files(), hasLength(1));
    });

    test(
      'the library folder is refused and nothing is written there',
      () async {
        File(p.join(f.root.path, 'library.json')).writeAsStringSync('{}');
        await expectLater(service.connect(f.root.path), throwsStateError);
        expect(service.folder, isNull);
        expect(files(), hasLength(1));
      },
    );

    test('a lost folder is reported and does not throw', () async {
      await service.connect(f.root.path);
      f.root.deleteSync(recursive: true);
      await _audio(f.repository, 'e2', '2026-12-31', 1000);
      expect(await service.exportNow(), isFalse);
      expect(service.error, isNotNull);
      await f.root.create();
    });
  });
}
