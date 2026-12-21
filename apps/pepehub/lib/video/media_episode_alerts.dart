import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../library/models.dart';
import 'media_library.dart';
import 'media_online.dart';

/// «1»: the phone tells when a new episode of a library series comes out.
const mediaEpisodeAlertsKey = 'media-episode-alerts';

/// The hour of the release day the alert comes at: streaming premieres are
/// usually out by then in Europe.
const mediaEpisodeAlertHour = 12;

/// One alert: the episodes of a series coming out on one day.
class MediaEpisodeAlert {
  final String key, title, text;
  final DateTime at;
  const MediaEpisodeAlert(this.key, this.title, this.text, this.at);

  Map<String, Object> toJson() => {
    'key': key,
    'title': title,
    'text': text,
    'at': at.millisecondsSinceEpoch,
  };
}

DateTime? _day(String? value) {
  final date = DateTime.tryParse(value ?? '');
  return date == null ? null : DateTime(date.year, date.month, date.day);
}

/// Alerts for the episodes coming out from today on: the ones «Скоро
/// выйдет» lists. An abandoned season has none. The [limit] soonest.
List<MediaEpisodeAlert> mediaEpisodeAlerts(
  Iterable<LibraryItem> items, {
  DateTime? now,
  int limit = 64,
}) {
  final at = now ?? DateTime.now();
  final today = DateTime(at.year, at.month, at.day);
  // Series and day → season and episode numbers.
  final days = <(String, DateTime), (LibraryItem, List<(num?, int)>)>{};
  for (final item in items) {
    if (item.mediaType == 'movie' || mediaStatus(item) == 'abandoned') {
      continue;
    }
    final series = '${item.value('series') ?? ''}'.trim();
    final season = num.tryParse('${item.value('seriesIndex') ?? ''}');
    for (final episode in mediaEpisodes(item.values)) {
      final date = _day(episode.date);
      if (date == null || date.isBefore(today)) continue;
      final key = series.isEmpty ? item.id : series.toLowerCase();
      final entry = days.putIfAbsent((key, date), () => (item, []));
      entry.$2.add((season, episode.number));
    }
  }
  final alerts = [
    for (final MapEntry(key: (series, date), value: (item, episodes))
        in days.entries)
      MediaEpisodeAlert(
        '$series:${date.year}-${date.month}-${date.day}',
        _title(item),
        _text(episodes),
        DateTime(date.year, date.month, date.day, mediaEpisodeAlertHour),
      ),
  ]..sort((a, b) => a.at.compareTo(b.at));
  return alerts.take(limit).toList();
}

String _title(LibraryItem item) {
  final series = '${item.value('series') ?? ''}'.trim();
  return series.isNotEmpty ? series : mediaDisplayTitle(item);
}

String _name((num?, int) episode) => switch (episode) {
  (final season?, final n) => 'S${season.round()}E$n',
  (null, final n) => '$n',
};

/// «Вышла серия S2E9», «Вышли серии S2E9, S2E10».
String _text(List<(num?, int)> episodes) {
  final sorted = [...episodes]
    ..sort(
      (a, b) => (a.$1 ?? 0) != (b.$1 ?? 0)
          ? (a.$1 ?? 0).compareTo(b.$1 ?? 0)
          : a.$2.compareTo(b.$2),
    );
  final names = sorted.map(_name).toList();
  return names.length == 1
      ? 'Вышла серия ${names.single}'
      : 'Вышли серии ${names.take(6).join(', ')}'
            '${names.length > 6 ? ' и ещё ${names.length - 6}' : ''}';
}

const _channel = MethodChannel('app.pepehub/reminders');

/// Alerts are shown by Android: elsewhere the list «Скоро выйдет» stays.
bool get mediaEpisodeAlertsSupported => Platform.isAndroid;

/// Hands the phone the alerts of [library]'s coming episodes, or takes them
/// away when they are off. [requestPermission]: asks for notifications when
/// the user has just turned the alerts on.
Future<void> syncMediaEpisodeAlerts(
  MediaLibrary library, {
  bool requestPermission = false,
}) async {
  if (!mediaEpisodeAlertsSupported) return;
  final enabled = await library.local.meta(mediaEpisodeAlertsKey) == '1';
  final alerts = enabled
      ? mediaEpisodeAlerts([
          for (final e in [...library.archive, ...library.planned]) e.item,
        ])
      : const <MediaEpisodeAlert>[];
  await _channel.invokeMethod<void>('episodes', {
    'enabled': enabled,
    'alerts': jsonEncode([for (final a in alerts) a.toJson()]),
    'requestPermission': requestPermission,
  });
}
