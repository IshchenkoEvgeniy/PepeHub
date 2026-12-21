import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';

import '../audio/audio_journal.dart';
import '../data/repository.dart';
import 'shelf_components.dart';

/// What listening to one audiobook took, from its listening history.
class AudioBookFinishStats {
  /// Time actually spent listening, at any speed.
  final int listenedMs;

  /// Days with listening, the first and the last of them (`yyyy-mm-dd`).
  final int days;
  final String? firstDay, lastDay;

  /// The speed most of the time was spent at; null without history.
  final double? speed;

  /// The book's length, when every track's length is known.
  final int? lengthMs;
  const AudioBookFinishStats({
    required this.listenedMs,
    required this.days,
    this.firstDay,
    this.lastDay,
    this.speed,
    this.lengthMs,
  });

  bool get isEmpty => listenedMs <= 0;
}

/// The listening history of the book [bookId]: its own events only, so a
/// large library costs nothing here.
Future<AudioBookFinishStats> loadAudioBookFinishStats(
  Repository repository,
  String bookId, {
  int? lengthMs,
}) async {
  final rows = await repository.db
      .customSelect(
        "SELECT payload FROM records WHERE type='audio_event' AND deleted=0 "
        "AND json_valid(payload) AND json_extract(payload,'\$.bookId')=?",
        variables: [Variable(bookId)],
      )
      .get();
  final events = <Map<String, dynamic>>[];
  for (final row in rows) {
    try {
      final event = jsonDecode(row.read<String>('payload'));
      if (event is Map<String, dynamic>) events.add(event);
    } catch (_) {
      // A damaged event leaves the rest.
    }
  }
  final stats = AudioStats(events);
  final days = stats.activityDays.keys.toList()..sort();
  double? speed;
  var most = 0;
  for (final e in stats.speeds.entries) {
    final value = double.tryParse(e.key);
    if (value != null && e.value > most) {
      most = e.value;
      speed = value;
    }
  }
  return AudioBookFinishStats(
    listenedMs: stats.wallMs,
    days: days.length,
    firstDay: days.firstOrNull,
    lastDay: days.lastOrNull,
    speed: speed,
    lengthMs: lengthMs,
  );
}

String _duration(int ms) {
  final minutes = (ms / 60000).round();
  final hours = minutes ~/ 60;
  if (hours == 0) return '$minutes мин';
  final rest = minutes % 60;
  return rest == 0 ? '$hours ч' : '$hours ч $rest мин';
}

String _day(String day) {
  final date = DateTime.tryParse(day);
  if (date == null) return day;
  const months = [
    'января',
    'февраля',
    'марта',
    'апреля',
    'мая',
    'июня',
    'июля',
    'августа',
    'сентября',
    'октября',
    'ноября',
    'декабря',
  ];
  return '${date.day} ${months[date.month - 1]} ${date.year}';
}

String _days(int n) {
  final ten = n % 100, unit = n % 10;
  final word = ten >= 11 && ten <= 14
      ? 'дней'
      : unit == 1
      ? 'день'
      : unit >= 2 && unit <= 4
      ? 'дня'
      : 'дней';
  return '$n $word';
}

/// What the listener chose in [showAudioFinishedSheet].
enum AudioFinishedChoice { library, later }

/// «Книга прослушана»: a short card of how the listening went, and an
/// offer to rate the book and add it to the library. Nothing is added
/// unless the listener chooses so. [inLibrary]: the library has the book
/// already; the offer then opens its card.
Future<AudioFinishedChoice?> showAudioFinishedSheet(
  BuildContext context, {
  required String title,
  String author = '',
  required AudioBookFinishStats stats,
  bool inLibrary = false,
}) => showModalBottomSheet<AudioFinishedChoice>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) {
    final palette = ShelfPalette.of(context);
    final text = Theme.of(context).textTheme;
    Widget fact(IconData icon, String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 20, color: palette.muted),
          const SizedBox(width: 12),
          Expanded(child: Text(label)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
    final speed = stats.speed;
    return SafeArea(
      child: Padding(
        key: const ValueKey('audio-finished-sheet'),
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.headphones, color: palette.accent, size: 28),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('Книга прослушана', style: text.titleLarge),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              title,
              style: text.titleMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (author.isNotEmpty)
              Text(author, style: TextStyle(color: palette.muted)),
            const SizedBox(height: 12),
            if (stats.isEmpty)
              Text(
                'Истории прослушивания этой книги нет: статистика появится '
                'для книг, прослушанных в PepeHub.',
                style: TextStyle(color: palette.muted),
              )
            else ...[
              fact(
                Icons.timer_outlined,
                'Слушали',
                _duration(stats.listenedMs),
              ),
              if (stats.lengthMs case final length? when length > 0)
                fact(
                  Icons.menu_book_outlined,
                  'Длина книги',
                  _duration(length),
                ),
              fact(
                Icons.calendar_month_outlined,
                'Дней с книгой',
                _days(stats.days),
              ),
              if (stats.firstDay case final first?)
                fact(
                  Icons.event_outlined,
                  stats.firstDay == stats.lastDay ? 'Дата' : 'С',
                  _day(first),
                ),
              if (stats.lastDay case final last? when last != stats.firstDay)
                fact(Icons.event_available_outlined, 'По', _day(last)),
              if (speed != null && speed != 1)
                fact(
                  Icons.speed,
                  'Обычная скорость',
                  '×${speed.toStringAsFixed(speed == speed.roundToDouble() ? 0 : 2).replaceFirst(RegExp(r'0$'), '')}',
                ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('audio-finished-library'),
              onPressed: () =>
                  Navigator.pop(context, AudioFinishedChoice.library),
              icon: Icon(inLibrary ? Icons.open_in_new : Icons.star_outline),
              label: Text(
                inLibrary
                    ? 'Открыть карточку в библиотеке'
                    : 'Оценить и добавить в библиотеку',
              ),
            ),
            const SizedBox(height: 6),
            TextButton(
              key: const ValueKey('audio-finished-later'),
              onPressed: () =>
                  Navigator.pop(context, AudioFinishedChoice.later),
              child: const Text('Позже'),
            ),
          ],
        ),
      ),
    );
  },
);
