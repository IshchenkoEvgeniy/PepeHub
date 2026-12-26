import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/video/media_editor_page.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/media_online.dart';
import 'package:pepehub/video/media_online_page.dart';
import 'package:pepehub/video/media_upcoming.dart';

http.Response _json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json'},
);

final _show = {
  'id': 169,
  'name': 'Breaking Bad',
  'type': 'Scripted',
  'language': 'English',
  'genres': ['Drama'],
  'premiered': '2008-01-20',
  '_embedded': {
    'cast': <Object>[],
    'crew': <Object>[],
    'episodes': [
      for (var n = 1; n <= 7; n++)
        {'season': 1, 'number': n, 'name': 'S1E$n', 'airdate': '2008-01-2$n'},
    ],
  },
};

void main() {
  late AppDatabase db;
  late MediaLibrary media;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    media = MediaLibrary(Repository(db));
  });
  tearDown(() async {
    media.dispose();
    await db.close();
  });

  Future<LibraryItem> season([Map<String, dynamic> values = const {}]) =>
      media.save(
        mediaLibraryItem('series', {
          ...mediaDraftValues('series', status: 'paused'),
          'title': 'Сезон 1',
          'series': 'Breaking Bad',
          'seriesIndex': 1,
          'total': 5,
          'pepehub_online': {'source': 'tvmaze', 'id': '169', 'season': 1},
          ...values,
        }),
      );

  test(
    'an online refresh keeps what the user did while it was asked',
    () async {
      final item = await season();
      await refreshMediaOnline(
        media,
        item,
        client: MockClient((_) async {
          await media.setRating([item.id], 9);
          await media.delete([item.id]);
          return _json(_show);
        }),
      );
      final live = (await media.repository.entries())[item.id]!.item;
      expect(live.value('rating'), 9);
      expect(live.values['pepehub_deleted_at'], isNotNull);
      expect(live.value('total'), 7);
    },
  );

  test('an online refresh does not bring back a purged card', () async {
    final item = await season();
    await refreshMediaOnline(
      media,
      item,
      client: MockClient((_) async {
        await media.purge([item.id]);
        return _json(_show);
      }),
    );
    expect(await media.repository.entries(), isEmpty);
  });

  testWidgets('the editor writes only the fields changed in it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final item = await season({'notes': 'Старое'});
    await tester.pumpWidget(
      MaterialApp(
        home: MediaEditorPage(library: media, item: item),
      ),
    );
    await tester.pumpAndSettle();
    // Meanwhile the folder brings changes from the phone.
    await media.setRating([item.id], 8);
    await media.markEpisodes(item.id, {1, 2, 3});
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.controller?.text == 'Старое',
      ),
      'Новое',
    );
    await tester.tap(find.byKey(const ValueKey('media-editor-save')));
    await tester.pumpAndSettle();
    final live = media.byId(item.id)!.item;
    expect(live.value('notes'), 'Новое');
    expect(live.value('rating'), 8);
    expect(live.value('progress'), 3);
  });

  group('the daily refresh', () {
    late http.Client Function() previous;
    setUp(() => previous = mediaOnlineHttpClient);
    tearDown(() => mediaOnlineHttpClient = previous);
    final today = DateTime.now().toIso8601String().substring(0, 10);

    test('is asked again when there was no connection', () async {
      mediaOnlineHttpClient = () =>
          MockClient((_) async => throw http.ClientException('offline'));
      await season({
        'episodes': [
          {'n': 1, 'd': today},
        ],
      });
      expect(mediaRefreshCandidates([media.archive.single.item]), isNotEmpty);
      expect(await refreshMediaUpcoming(media), 0);
      expect(await media.local.meta(mediaUpcomingLastKey), isNull);
    });

    test('is done for the day when there is nothing to ask', () async {
      expect(await refreshMediaUpcoming(media), 0);
      expect(await media.local.meta(mediaUpcomingLastKey), isNotNull);
    });
  });
}
