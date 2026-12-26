import 'dart:async';

import 'package:flutter/material.dart';

import '../library/models.dart';
import '../ui/shelf_components.dart';
import '../diagnostics/user_message.dart';
import 'media_editor_page.dart' show MediaPoster;
import 'media_episode_alerts.dart';
import 'media_episodes.dart';
import 'media_library.dart';
import 'media_online.dart';
import 'media_online_page.dart';
import 'media_work_page.dart';

/// New episodes count as new for this long after they air.
const mediaFreshDays = 30;

/// One episode of a card on a date: aired or to come.
class MediaEpisodeEvent {
  final LibraryItem item;
  final MediaOnlineEpisode episode;
  final DateTime date;
  const MediaEpisodeEvent(this.item, this.episode, this.date);
}

DateTime? _day(String? value) {
  final date = DateTime.tryParse(value ?? '');
  return date == null ? null : DateTime(date.year, date.month, date.day);
}

DateTime _today(DateTime? now) {
  final at = now ?? DateTime.now();
  return DateTime(at.year, at.month, at.day);
}

/// Episodes of [item] that aired in the last [mediaFreshDays] days and are
/// past what was watched. A season watched to the end or abandoned has
/// none.
List<MediaEpisodeEvent> mediaFreshEpisodes(LibraryItem item, {DateTime? now}) {
  final status = mediaStatus(item);
  if (status == 'finished' || status == 'abandoned') return const [];
  final episodes = mediaEpisodes(item.values);
  if (episodes.isEmpty) return const [];
  final today = _today(now);
  final since = today.subtract(const Duration(days: mediaFreshDays));
  final watched = mediaWatchedEpisodeSet(item, now: now);
  return [
    for (final episode in episodes)
      if (!watched.contains(episode.number))
        if (_day(episode.date) case final date?)
          if (!date.isAfter(today) && !date.isBefore(since))
            MediaEpisodeEvent(item, episode, date),
  ];
}

/// Episodes of [item] still to air.
List<MediaEpisodeEvent> mediaComingEpisodes(LibraryItem item, {DateTime? now}) {
  if (mediaStatus(item) == 'abandoned') return const [];
  final today = _today(now);
  return [
    for (final episode in mediaEpisodes(item.values))
      if (_day(episode.date) case final date? when date.isAfter(today))
        MediaEpisodeEvent(item, episode, date),
  ];
}

/// The library's new and coming episodes, and films still to come out.
class MediaUpcoming {
  final List<MediaEpisodeEvent> fresh, coming;
  final List<(LibraryItem, DateTime)> films;
  const MediaUpcoming(this.fresh, this.coming, this.films);

  bool get isEmpty => fresh.isEmpty && coming.isEmpty && films.isEmpty;

  factory MediaUpcoming.of(Iterable<LibraryItem> items, {DateTime? now}) {
    final today = _today(now);
    final fresh = <MediaEpisodeEvent>[], coming = <MediaEpisodeEvent>[];
    final films = <(LibraryItem, DateTime)>[];
    for (final item in items) {
      if (item.values['episodes'] is! List) {
        final date = item.mediaType == 'movie'
            ? _day('${item.values['releaseDate'] ?? ''}')
            : null;
        if (date != null && date.isAfter(today)) films.add((item, date));
        continue;
      }
      fresh.addAll(mediaFreshEpisodes(item, now: now));
      coming.addAll(mediaComingEpisodes(item, now: now));
    }
    fresh.sort((a, b) => b.date.compareTo(a.date));
    coming.sort((a, b) => a.date.compareTo(b.date));
    films.sort((a, b) => a.$2.compareTo(b.$2));
    return MediaUpcoming(fresh, coming, films);
  }
}

const mediaUpcomingAutoKey = 'media-upcoming-auto';
const mediaUpcomingLastKey = 'media-upcoming-last';

/// Cards whose online data can have changed: a season still airing or
/// aired lately, a film still to come out. At most [limit], those airing
/// soonest first.
List<LibraryItem> mediaRefreshCandidates(
  Iterable<LibraryItem> items, {
  DateTime? now,
  int limit = 40,
}) {
  final today = _today(now);
  final since = today.subtract(const Duration(days: 60));
  final found = <(LibraryItem, int)>[];
  for (final item in items) {
    if (item.values['pepehub_online'] is! Map) continue;
    if (mediaStatus(item) == 'abandoned') continue;
    final dates = [
      for (final e in mediaEpisodes(item.values)) ?_day(e.date),
      if (item.mediaType == 'movie')
        ?_day('${item.values['releaseDate'] ?? ''}'),
    ];
    if (dates.isEmpty) continue;
    final last = dates.reduce((a, b) => a.isAfter(b) ? a : b);
    if (last.isBefore(since)) continue;
    found.add((item, last.difference(today).inDays.abs()));
  }
  found.sort((a, b) => a.$2.compareTo(b.$2));
  return [for (final (item, _) in found.take(limit)) item];
}

/// Refreshes [mediaRefreshCandidates] one by one; a card that fails is
/// skipped. Returns how many were refreshed.
Future<int> refreshMediaUpcoming(
  MediaLibrary library, {
  void Function(int done, int total)? progress,
}) async {
  final items = mediaRefreshCandidates([
    for (final e in [...library.archive, ...library.planned]) e.item,
  ]);
  final client = mediaOnlineHttpClient();
  var done = 0, refreshed = 0;
  // Written ten at a time: each write goes over the whole catalog.
  final news = <String, Map<String, dynamic> Function(LibraryItem)>{};
  Future<void> flush() async {
    if (news.isEmpty) return;
    final ready = Map.of(news);
    news.clear();
    await library.editAll(ready);
  }

  try {
    for (final item in items) {
      progress?.call(done, items.length);
      try {
        final current = library.byId(item.id)?.item;
        if (current != null) {
          news[item.id] = await fetchMediaOnlineNews(
            library,
            current,
            client: client,
          );
          refreshed++;
        }
      } catch (_) {
        // A source down or a title gone: the others still refresh.
      }
      done++;
      if (news.length >= 10) await flush();
    }
  } finally {
    client.close();
    await flush();
  }
  // Nothing answered (no connection): not done for the day yet.
  if (refreshed > 0 || items.isEmpty) {
    await library.local.setMeta(
      mediaUpcomingLastKey,
      DateTime.now().toUtc().toIso8601String(),
    );
  }
  return refreshed;
}

bool _refreshing = false;

/// The daily refresh, if the user turned it on (or the alerts of new
/// episodes, which need fresh dates) and a day has passed. One at a time:
/// the library opened twice does not refresh twice. The alerts follow the
/// dates either way.
Future<void> maybeRefreshMediaUpcoming(MediaLibrary library) async {
  if (_refreshing) return;
  _refreshing = true;
  try {
    await _maybeRefresh(library);
  } finally {
    _refreshing = false;
    await syncMediaEpisodeAlerts(library).catchError((_) {});
  }
}

Future<void> _maybeRefresh(MediaLibrary library) async {
  if (await library.local.meta(mediaUpcomingAutoKey) != '1' &&
      await library.local.meta(mediaEpisodeAlertsKey) != '1') {
    return;
  }
  final last = DateTime.tryParse(
    await library.local.meta(mediaUpcomingLastKey) ?? '',
  );
  if (last != null &&
      DateTime.now().toUtc().difference(last) < const Duration(hours: 23)) {
    return;
  }
  await refreshMediaUpcoming(library);
}

String _dayLabel(DateTime date, DateTime today) {
  final days = date.difference(today).inDays;
  if (days == 0) return 'Сегодня';
  if (days == 1) return 'Завтра';
  if (days == -1) return 'Вчера';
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
  return '${date.day} ${months[date.month - 1]}'
      '${date.year != today.year ? ' ${date.year}' : ''}';
}

/// «Скоро выйдет»: new episodes of the library's series, those to come and
/// films still to come out.
class MediaUpcomingPage extends StatefulWidget {
  final MediaLibrary library;
  final MediaOpenFiles? openFiles;
  final DateTime Function()? clock;
  const MediaUpcomingPage({
    super.key,
    required this.library,
    this.openFiles,
    this.clock,
  });
  @override
  State<MediaUpcomingPage> createState() => _MediaUpcomingPageState();
}

class _MediaUpcomingPageState extends State<MediaUpcomingPage> {
  bool auto = false, alerts = false;
  String? progress;

  @override
  void initState() {
    super.initState();
    unawaited(
      widget.library.local.meta(mediaUpcomingAutoKey).then((value) {
        if (mounted) setState(() => auto = value == '1');
      }),
    );
    unawaited(
      widget.library.local.meta(mediaEpisodeAlertsKey).then((value) {
        if (mounted) setState(() => alerts = value == '1');
      }),
    );
  }

  /// Alerts need fresh dates: turning them on turns the daily refresh on.
  Future<void> _setAlerts(bool on) async {
    final messenger = ScaffoldMessenger.of(context);
    final local = widget.library.local;
    setState(() {
      alerts = on;
      if (on) auto = true;
    });
    await local.setMeta(mediaEpisodeAlertsKey, on ? '1' : '0');
    if (on) await local.setMeta(mediaUpcomingAutoKey, '1');
    try {
      await syncMediaEpisodeAlerts(widget.library, requestPermission: on);
    } catch (e) {
      await local.setMeta(mediaEpisodeAlertsKey, '0');
      if (mounted) setState(() => alerts = false);
      messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }

  Future<void> _refresh() async {
    setState(() => progress = 'Обновляю…');
    final messenger = ScaffoldMessenger.of(context);
    final count = await refreshMediaUpcoming(
      widget.library,
      progress: (done, total) {
        if (mounted) setState(() => progress = 'Обновляю: $done из $total');
      },
    );
    await syncMediaEpisodeAlerts(widget.library).catchError((_) {});
    if (!mounted) return;
    setState(() => progress = null);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          count == 0
              ? 'Нечего обновлять: нет выходящих сериалов с данными из интернета'
              : 'Обновлено карточек: $count',
        ),
      ),
    );
  }

  void _open(LibraryItem item) => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => MediaWorkPage(
        library: widget.library,
        id: item.id,
        openFiles: widget.openFiles,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final today = _today(widget.clock?.call());
    return ListenableBuilder(
      listenable: widget.library,
      builder: (context, _) {
        final upcoming = MediaUpcoming.of([
          for (final e in [
            ...widget.library.archive,
            ...widget.library.planned,
          ])
            e.item,
        ], now: widget.clock?.call());
        Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(0, 18, 0, 6),
          child: Text(text, style: Theme.of(context).textTheme.titleMedium),
        );
        Widget episode(MediaEpisodeEvent e) => ListTile(
          key: ValueKey('media-upcoming:${e.item.id}:${e.episode.number}'),
          contentPadding: EdgeInsets.zero,
          leading: MediaPoster(
            path: widget.library.coverPath(e.item),
            type: e.item.mediaType,
            width: 36,
          ),
          title: Text(
            [
              '${e.item.value('series') ?? ''}'.trim().isNotEmpty
                  ? '${e.item.value('series')}'.trim()
                  : mediaDisplayTitle(e.item),
            ].join(),
          ),
          subtitle: Text(
            [
              if (num.tryParse('${e.item.value('seriesIndex')}')
                  case final season?)
                'S${season.round()}E${e.episode.number}'
              else
                'Серия ${e.episode.number}',
              if (e.episode.title.isNotEmpty) '«${e.episode.title}»',
            ].join(' · '),
          ),
          trailing: Text(
            _dayLabel(e.date, today),
            style: TextStyle(color: palette.muted),
          ),
          onTap: () => _open(e.item),
        );
        Widget film((LibraryItem, DateTime) row) {
          final (item, date) = row;
          return ListTile(
            key: ValueKey('media-upcoming-film:${item.id}'),
            contentPadding: EdgeInsets.zero,
            leading: MediaPoster(
              path: widget.library.coverPath(item),
              type: item.mediaType,
              width: 36,
            ),
            title: Text(mediaDisplayTitle(item)),
            trailing: Text(
              _dayLabel(date, today),
              style: TextStyle(color: palette.muted),
            ),
            onTap: () => _open(item),
          );
        }

        final coming = upcoming.coming.take(200).toList();
        return Scaffold(
          appBar: AppBar(
            title: const Text('Скоро выйдет'),
            actions: [
              IconButton(
                key: const ValueKey('media-upcoming-refresh'),
                tooltip: 'Обновить данные выходящих сериалов',
                onPressed: progress == null ? _refresh : null,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverList.list(
                      children: [
                        if (progress != null) ...[
                          const LinearProgressIndicator(),
                          const SizedBox(height: 6),
                          Text(
                            progress!,
                            style: TextStyle(color: palette.muted),
                          ),
                        ],
                        SwitchListTile(
                          key: const ValueKey('media-upcoming-auto'),
                          contentPadding: EdgeInsets.zero,
                          value: auto,
                          title: const Text('Обновлять раз в день'),
                          subtitle: const Text(
                            'При открытии «Медиа» данные выходящих сериалов и фильмов '
                            'обновляются из интернета не чаще раза в сутки',
                          ),
                          onChanged: alerts
                              ? null
                              : (on) {
                                  setState(() => auto = on);
                                  widget.library.local.setMeta(
                                    mediaUpcomingAutoKey,
                                    on ? '1' : '0',
                                  );
                                },
                        ),
                        if (mediaEpisodeAlertsSupported)
                          SwitchListTile(
                            key: const ValueKey('media-upcoming-alerts'),
                            contentPadding: EdgeInsets.zero,
                            value: alerts,
                            title: const Text('Уведомлять о новых сериях'),
                            subtitle: const Text(
                              'В день выхода серии сериала из библиотеки, кроме '
                              'брошенных. Даты обновляются раз в день при открытии '
                              '«Медиа»',
                            ),
                            onChanged: _setAlerts,
                          ),
                        if (upcoming.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 32),
                            child: Text(
                              'Здесь появятся новые и будущие серии сериалов, '
                              'заполненных из интернета. Нажмите «Обновить», чтобы '
                              'подтянуть свежее расписание.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: palette.muted),
                            ),
                          ),
                      ],
                    ),
                    if (upcoming.fresh.isNotEmpty) ...[
                      SliverToBoxAdapter(
                        child: header('Вышло, ещё не смотрели'),
                      ),
                      SliverList.builder(
                        itemCount: upcoming.fresh.length,
                        itemBuilder: (_, i) => episode(upcoming.fresh[i]),
                      ),
                    ],
                    if (coming.isNotEmpty) ...[
                      SliverToBoxAdapter(child: header('Скоро')),
                      SliverList.builder(
                        itemCount: coming.length,
                        itemBuilder: (_, i) => episode(coming[i]),
                      ),
                    ],
                    if (upcoming.films.isNotEmpty) ...[
                      SliverToBoxAdapter(child: header('Фильмы')),
                      SliverList.builder(
                        itemCount: upcoming.films.length,
                        itemBuilder: (_, i) => film(upcoming.films[i]),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
