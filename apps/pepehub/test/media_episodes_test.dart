import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/library/library_features.dart';
import 'package:pepehub/library/models.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/video/media_episodes.dart';
import 'package:pepehub/video/media_library.dart';
import 'package:pepehub/video/media_library_page.dart';
import 'package:pepehub/video/media_work_page.dart';

String _iso(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

LibraryItem _season(
  int index, {
  String status = 'paused',
  num? progress,
  num? total,
  int episodes = 0,
  int upcoming = 0,
  DateTime? now,
  String series = 'Тьма',
  List<int>? ticked,
}) {
  final today = now ?? DateTime.now();
  return mediaLibraryItem('series', {
    ...mediaDraftValues('series', status: status),
    'title': 'Сезон $index',
    'series': series,
    'seriesIndex': index,
    'pepehub_series_id': 'tma',
    'progress': ?progress,
    'total': ?total,
    mediaWatchedEpisodesKey: ?ticked,
    if (episodes > 0)
      'episodes': [
        for (var n = 1; n <= episodes; n++)
          {
            'n': n,
            'd': _iso(
              today.add(Duration(days: (n - (episodes - upcoming)) * 7)),
            ),
          },
      ],
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

Future<void> _show(WidgetTester tester, Widget home, {Size? size}) async {
  tester.view.physicalSize = size ?? const Size(1280, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(theme: AppTheme.data(Brightness.dark), home: home),
  );
  await _settle(tester);
}

void main() {
  final now = DateTime(2026, 12, 7);

  group('episodes', () {
    test('the first «Просмотрено серий», or the ticked ones while they agree '
        'with it', () {
      expect(mediaWatchedEpisodeSet(_season(1, progress: 3)), {1, 2, 3});
      expect(
        mediaWatchedEpisodeSet(_season(1, progress: 3, ticked: [1, 2, 5])),
        {1, 2, 5},
      );
      // The count edited by hand: the ticks no longer apply.
      expect(
        mediaWatchedEpisodeSet(_season(1, progress: 4, ticked: [1, 2, 5])),
        {1, 2, 3, 4},
      );
      // Watched: every aired episode, not those to come.
      expect(
        mediaWatchedEpisodeSet(
          _season(1, status: 'finished', episodes: 10, upcoming: 2, now: now),
          now: now,
        ),
        {for (var n = 1; n <= 8; n++) n},
      );
      expect(mediaWatchedEpisodeSet(_season(1, status: 'finished', total: 6)), {
        1,
        2,
        3,
        4,
        5,
        6,
      });
      expect(
        mediaWatchedEpisodeSet(
          mediaLibraryItem('movie', {
            ...mediaDraftValues('movie'),
            'title': 'Дюна',
            'progress': 90,
          }),
        ),
        isEmpty,
      );
    });

    test('the next episode is the first gap, up to the season\'s end', () {
      expect(mediaNextEpisode(_season(1, progress: 3, total: 10)), 4);
      expect(
        mediaNextEpisode(_season(1, progress: 3, total: 10, ticked: [1, 3, 4])),
        2,
      );
      expect(mediaNextEpisode(_season(1, progress: 10, total: 10)), isNull);
      expect(mediaNextEpisode(_season(1, status: 'finished', total: 10)), null);
      expect(
        mediaNextEpisode(_season(1, status: 'abandoned', total: 10)),
        null,
      );
      expect(mediaNextEpisode(_season(1, status: 'planned', total: 10)), null);
      // Neither a total nor a list: counting goes on.
      expect(mediaNextEpisode(_season(1, progress: 30)), 31);
      // The list online sets the end without a total.
      expect(
        mediaNextEpisode(_season(1, progress: 5, episodes: 5, now: now)),
        isNull,
      );
    });

    test('ticking every episode finishes the season; unticking one of a '
        'watched season reopens it', () {
      final season = _season(1, status: mediaUnwatchedStatus, total: 3);
      final started = mediaEpisodeChanges(season, {2}, now: now);
      expect(started['status'], mediaWatchingStatus);
      expect(started['progress'], 1);
      expect(started[mediaWatchedEpisodesKey], [2]);
      expect(started['startDate'], '2026-12-07');
      expect(started.containsKey('endDate'), isFalse);

      final done = mediaEpisodeChanges(season, {1, 2, 3}, now: now);
      expect(done['status'], 'finished');
      expect(done['progress'], 3);
      // The first ones in a row need no list.
      expect(done[mediaWatchedEpisodesKey], isNull);
      expect(done['endDate'], '2026-12-07');

      final watched = _season(1, status: 'finished', total: 3);
      final reopened = mediaEpisodeChanges(watched, {1, 3}, now: now);
      expect(reopened['status'], mediaWatchingStatus);
      expect(reopened['progress'], 2);

      // A season still airing is not finished by its aired episodes.
      final airing = _season(1, episodes: 6, upcoming: 2, now: now);
      expect(
        mediaEpisodeChanges(airing, {1, 2, 3, 4}, now: now)['status'],
        mediaWatchingStatus,
      );
      // Abandoned stays abandoned while episodes are ticked.
      expect(
        mediaEpisodeChanges(_season(1, status: 'abandoned', total: 8), {
          1,
          2,
        }, now: now)['status'],
        'abandoned',
      );
    });

    test('the season a cycle\'s «+1» ticks: the one being watched, else the '
        'first not started', () {
      final first = LibraryEntry(_season(1, status: 'finished', total: 8));
      final second = LibraryEntry(
        _season(2, status: mediaUnwatchedStatus, total: 8),
      );
      final third = LibraryEntry(_season(3, progress: 2, total: 8));
      expect(mediaCurrentPart([first, second, third])?.item.id, third.item.id);
      expect(mediaCurrentPart([first, second])?.item.id, second.item.id);
      expect(mediaCurrentPart([first]), isNull);
    });
  });

  group('library', () {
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

    test(
      'marks, adds and undoes episodes; rates a series as a whole',
      () async {
        final season = _season(1, progress: 2, total: 3);
        final other = _season(2, status: mediaUnwatchedStatus, total: 3);
        await media.saveAll([season, other]);

        final previous = await media.addEpisode(season.id, now: now);
        var card = media.byId(season.id)!.item;
        expect(mediaStatus(card), 'finished');
        expect(card.value('progress'), 3);
        expect(card.value('endDate'), '2026-12-07');

        await media.undoEpisodes(season.id, previous!);
        card = media.byId(season.id)!.item;
        expect(mediaStatus(card), 'paused');
        expect(card.value('progress'), 2);
        expect(card.value('endDate'), isNull);

        await media.markEpisodes(season.id, {1, 3}, now: now);
        card = media.byId(season.id)!.item;
        expect(mediaWatchedEpisodeSet(card), {1, 3});
        expect(mediaNextEpisode(card), 2);

        await media.setRating([season.id], 8);
        expect(libraryRating(media.byId(season.id)!.item), 8);
        await media.setCycleRating(librarySeriesKey(card), 9);
        final parts = media.cycle(librarySeriesKey(card));
        expect(mediaSeriesRating(parts), 9);
        // Seasons keep their own ratings.
        expect(libraryRating(media.byId(season.id)!.item), 8);
        await media.setCycleRating(librarySeriesKey(card), null);
        expect(mediaSeriesRating(media.cycle(librarySeriesKey(card))), isNull);
      },
    );

    testWidgets('a tap ticks an episode, a long press every one up to it', (
      tester,
    ) async {
      final season = _season(1, progress: 1, episodes: 6);
      await media.saveAll([season]);
      await _show(tester, MediaWorkPage(library: media, id: season.id));
      await tester.tap(find.byKey(const ValueKey('media-work-episodes')));
      await tester.pumpAndSettle();
      expect(find.textContaining('просмотрено 1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('media-episode:3')));
      await _settle(tester);
      expect(mediaWatchedEpisodeSet(media.byId(season.id)!.item), {1, 3});

      await tester.longPress(find.byKey(const ValueKey('media-episode:5')));
      await _settle(tester);
      expect(mediaWatchedEpisodeSet(media.byId(season.id)!.item), {
        1,
        2,
        3,
        4,
        5,
      });

      await tester.tap(find.byKey(const ValueKey('media-episode:6')));
      await _settle(tester);
      expect(mediaStatus(media.byId(season.id)!.item), 'finished');
      expect(find.byKey(const ValueKey('media-episode-outcome')), findsOne);
      await tester.tap(find.text('Вернуть'));
      await _settle(tester);
      // Ticking a paused season resumed it: back to watching.
      expect(mediaStatus(media.byId(season.id)!.item), mediaWatchingStatus);
    });

    testWidgets('«+1» and the rating right on the rows of the library', (
      tester,
    ) async {
      final single = mediaLibraryItem('anime', {
        ...mediaDraftValues('anime', status: 'paused'),
        'title': 'Фрирен',
        'progress': 4,
        'total': 28,
      });
      final film = mediaLibraryItem('movie', {
        ...mediaDraftValues('movie'),
        'title': 'Дюна',
      });
      final watched = _season(1, status: 'finished', total: 8);
      final current = _season(2, progress: 3, total: 8);
      await media.saveAll([single, film, watched, current]);
      await _show(
        tester,
        Scaffold(body: MediaLibraryView(library: media)),
        size: const Size(400, 900),
      );

      // A film has no episodes to add.
      expect(
        find.byKey(ValueKey('media-row-add-episode:${film.id}')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(ValueKey('media-row-add-episode:${single.id}')),
      );
      await _settle(tester);
      expect(media.byId(single.id)!.item.value('progress'), 5);
      expect(find.byKey(const ValueKey('media-episode-added')), findsOne);

      // The cycle's «+1» goes to the season being watched.
      final cycleRow = find.byKey(
        ValueKey('media-cycle:${librarySeriesKey(current)}'),
      );
      expect(cycleRow, findsOneWidget);
      expect(
        find.descendant(of: cycleRow, matching: find.textContaining('3/8')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: cycleRow, matching: find.text('+1')),
      );
      await _settle(tester);
      expect(media.byId(current.id)!.item.value('progress'), 4);

      // A film is rated from its row.
      await tester.tap(find.byKey(ValueKey('media-row-rating:${film.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-rate:7')));
      await _settle(tester);
      expect(libraryRating(media.byId(film.id)!.item), 7);

      // The series as a whole, from its row; seasons keep theirs.
      await tester.tap(
        find.descendant(
          of: cycleRow,
          matching: find.byKey(ValueKey('media-row-rating:${watched.id}')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Оценка сериала'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-rate:9')));
      await _settle(tester);
      expect(mediaSeriesRating(media.cycle(librarySeriesKey(current))), 9);
      expect(libraryRating(media.byId(watched.id)!.item), isNull);
      expect(
        find.descendant(of: cycleRow, matching: find.text('9')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  test('scores with a plus or a minus are numbers in between', () {
    expect(mediaScoreOf(7, 1), 7.25);
    expect(mediaScoreOf(9, -1), 8.75);
    expect(mediaScoreOf(10, 1), 10);
    expect(mediaScoreText(7.25), '7+');
    expect(mediaScoreText(8.75), '9−');
    expect(mediaScoreText(8), '8');
    expect(mediaScoreText(8.5), '8.5');
    expect(mediaScoreParts(8.75), (9, -1));
    expect(mediaScoreParts(7.25), (7, 1));
  });
}
