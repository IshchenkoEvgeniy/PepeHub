import 'dart:isolate';

import 'package:uuid/uuid.dart';

import '../audio/audio_statistics_history.dart';
import '../data/repository.dart';
import '../library/activity_store.dart';
import '../library/library_repository.dart';
import '../library/personal_library.dart';
import '../reader/reading_activity.dart';
import '../reader/reading_statistics_data.dart' show prepareReadingSessions;
import '../reader/reading_statistics_history.dart';

/// Time spent reading and listening, by session and day, for PepeHome.
///
/// A read-only view of the same data the statistics pages use. Nothing here
/// adds cards to the library: a title only labels the time of its book. Book
/// text, quotes, notes and file paths are never included.
///
/// Every row carries the keys its session is known by (`k`): the id on this
/// device and, once the library journal mirrored it, the id other devices
/// receive. Rows of two devices sharing a key are one session.
Future<Map<String, dynamic>> buildPepeHomeExport(Repository repository) async {
  final reading = await ReadingStatisticsHistory.load(repository);
  final listening = await AudioStatisticsHistory.load(repository);
  // The conditions of `audio_daily_totals_v1`, so the days add up to it.
  final native = [
    for (final row
        in await repository.db
            .customSelect(
              "SELECT id,json_extract(payload,'\$.bookId') AS book,"
              "json_extract(payload,'\$.localDay') AS day,"
              "CAST(json_extract(payload,'\$.wallMs') AS INTEGER) AS ms "
              "FROM records WHERE type='audio_event' AND deleted=0 AND json_valid(payload) "
              "AND json_extract(payload,'\$.kind') IN ('listen','journal') "
              "AND json_extract(payload,'\$.wallMs')>0 "
              "AND typeof(json_extract(payload,'\$.bookId'))='text' "
              "AND typeof(json_extract(payload,'\$.localDay'))='text' "
              "AND (json_extract(payload,'\$.kind')='journal' OR "
              "json_extract(payload,'\$.endMs')>json_extract(payload,'\$.positionMs')) "
              'ORDER BY id',
            )
            .get())
      (
        row.read<String>('id'),
        row.read<String>('book'),
        row.read<String>('day'),
        row.read<int>('ms'),
      ),
  ];
  final slots =
      (await ActivityStore(
            repository,
            personalLibraryNamespace,
          ).state())['slots']
          as Map;
  final shared = <String, String>{
    for (final slot in slots.values)
      if (slot['source'] case final Map source)
        [source['kind'], source['id'], ?source['span']].join(':'):
            '${slot['value']['id']}',
  };
  // The id the library journal gives a session (see [ActivityStore.capture]) is
  // known in advance. Without it a session of a book just added to the library
  // would count twice until this device exports again.
  final cards = <String, List<String>>{};
  for (final entry in (await LibraryRepository(
    repository,
    personalLibraryNamespace,
    storageKey: personalLibraryKey,
  ).entries()).values) {
    if (entry.sourceBookId case final book?) {
      (cards[book] ??= []).add(entry.item.id);
    }
  }
  final titles = {
    for (final book in await repository.bookHeaders()) book.id: book.title,
    ...listening.titles,
    ...reading.titles,
  };
  final sessions = reading.sessions, events = listening.events;
  return Isolate.run(
    () => _compose(sessions, events, native, shared, cards, titles),
  );
}

final _day = RegExp(r'^\d{4}-\d\d-\d\d$');

Map<String, dynamic> _compose(
  List<Map<String, dynamic>> sessions,
  List<Map<String, dynamic>> events,
  List<(String, String, String, int)> native,
  Map<String, String> shared,
  Map<String, List<String>> cards,
  Map<String, String> titles,
) {
  final activity = <Map<String, dynamic>>[], used = <String>{};
  void add(List<String> keys, String type, String book, String day, int ms) {
    if (ms <= 0 || !_day.hasMatch(day)) return;
    used.add(book);
    activity.add({
      'k': keys,
      't': type,
      'b': book,
      'd': day,
      // A time typed by hand may be longer than a day.
      'ms': ms.clamp(0, Duration.millisecondsPerDay),
    });
  }

  const uuid = Uuid();
  List<String> own(String key, String book) => {
    key,
    for (final card in cards[book] ?? const <String>[]) uuid.v5(card, key),
    ?shared[key],
  }.toList();

  for (final session in sessions) {
    final book = session['bookId'] as String;
    final id =
        '${session['id'] ?? '${session['bookId']}@${session['startedAt']}'}';
    final spans = session['spans'];
    if (spans is! List) continue;
    for (var i = 0; i < spans.length; i++) {
      final keys = switch (session['source']) {
        'obsidian' || 'library' || 'import' => [id],
        'manual' => own('manual:$id:$i', book),
        _ => own('reader:$id:$i', book),
      };
      // The same day rules as the reading statistics.
      final totals = readingTotals(
        prepareReadingSessions([
          {
            ...session,
            'spans': [spans[i]],
          },
        ]),
      );
      for (final day in totals.days.entries) {
        add(keys, 'reading', book, day.key, day.value);
      }
    }
  }
  for (final (id, book, day, ms) in native) {
    add(own('audio:$id', book), 'listening', book, day, ms);
  }
  for (final event in events) {
    // Time guessed from a card's progress belongs to no particular day.
    if (event['estimated'] == true || event['dateKnown'] == false) continue;
    final track = '${event['trackId']}';
    add(
      [track.substring(track.indexOf(':') + 1)],
      'listening',
      event['bookId'] as String,
      event['localDay'] as String,
      (event['wallMs'] as num).toInt(),
    );
  }
  return {
    'books': {
      for (final id in used.toList()..sort())
        id: titles[id] ?? 'Книга без названия',
    },
    'activity': activity,
  };
}
