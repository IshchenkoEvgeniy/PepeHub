import 'package:flutter/material.dart';

import '../diagnostics/user_message.dart';
import '../ui/audio_mini_player.dart';
import '../ui/pepe_widgets.dart';
import '../ui/shelf_components.dart';
import '../video/models.dart';
import '../video/video_repository.dart';
import 'music_catalog.dart';

/// Listening of one period, counted by wall-clock time.
class MusicStats {
  final int totalMs, previousMs;

  /// `yyyy-mm-dd` → time of the period.
  final Map<String, int> days;

  /// Time of the period by hour of the day, 0–23.
  final List<int> hours;

  /// Lesson ID, artist and album key → time in the period.
  final Map<String, int> tracks, artists, albums;
  const MusicStats({
    required this.totalMs,
    required this.previousMs,
    required this.days,
    required this.hours,
    required this.tracks,
    required this.artists,
    required this.albums,
  });

  int get activeDays => days.length;
}

/// Counts [intervals] for the [days] before [now] (0: all time) and the
/// same span before it. [tracks] name the artist and album of each song.
MusicStats computeMusicStats(
  List<VideoInterval> intervals,
  Map<String, MusicTrack> tracks, {
  required DateTime now,
  required int days,
}) {
  final since = days == 0 ? null : now.subtract(Duration(days: days));
  final before = days == 0 ? null : now.subtract(Duration(days: days * 2));
  var total = 0, previous = 0;
  final byDay = <String, int>{}, byTrack = <String, int>{};
  final byArtist = <String, int>{}, byAlbum = <String, int>{};
  final hours = List.filled(24, 0);
  for (final interval in intervals) {
    final wall = interval.wallMs;
    if (wall <= 0) continue;
    final end = interval.endedAt;
    if (before != null && !end.isAfter(before)) continue;
    if (since != null && !end.isAfter(since)) {
      previous += wall;
      continue;
    }
    // A song that began before the period counts from its start only.
    final from = since != null && interval.startedAt.isBefore(since)
        ? since
        : interval.startedAt;
    final ms = end.difference(from).inMilliseconds.clamp(0, wall);
    if (ms <= 0) continue;
    total += ms;
    final day = interval.localDay;
    byDay[day] = (byDay[day] ?? 0) + ms;
    byTrack[interval.lessonId] = (byTrack[interval.lessonId] ?? 0) + ms;
    final local = interval.startedAt.toUtc().add(
      Duration(minutes: interval.offsetMinutes),
    );
    hours[local.hour] += ms;
    final track = tracks[interval.lessonId];
    if (track != null) {
      byArtist[track.artist] = (byArtist[track.artist] ?? 0) + ms;
      final album = musicAlbumKey(track.albumArtist, track.album);
      byAlbum[album] = (byAlbum[album] ?? 0) + ms;
    }
  }
  return MusicStats(
    totalMs: total,
    previousMs: previous,
    days: byDay,
    hours: hours,
    tracks: byTrack,
    artists: byArtist,
    albums: byAlbum,
  );
}

/// «Статистика музыки»: time, days, the most played songs, artists and
/// albums, hours of the day. Videos, courses and audiobooks stay out.
class MusicStatisticsPage extends StatefulWidget {
  final VideoRepository repository;

  /// Narrows it to these songs (a folder, an album, an artist); the title
  /// names them.
  final Set<String>? lessonIds;
  final String? title;
  final DateTime Function() now;
  const MusicStatisticsPage({
    super.key,
    required this.repository,
    this.lessonIds,
    this.title,
    this.now = DateTime.now,
  });
  @override
  State<MusicStatisticsPage> createState() => _MusicStatisticsPageState();
}

class _MusicStatisticsPageState extends State<MusicStatisticsPage> {
  int days = 30;
  List<VideoInterval> intervals = [];
  Map<String, MusicTrack> tracks = {};
  Map<String, MusicAlbum> albums = {};
  MusicStats? stats;

  /// Every day with music, for the calendar.
  Map<String, int> allDays = {};
  late DateTime calendarMonth;
  String? error;
  bool loading = true;
  final expanded = <String>{};

  @override
  void initState() {
    super.initState();
    final now = widget.now();
    calendarMonth = DateTime(now.year, now.month);
    _load();
  }

  Future<void> _load() async {
    setState(() => loading = true);
    try {
      final repository = widget.repository;
      final items = {
        for (final item in await repository.items()) item.id: item,
      };
      final songs = (await repository.lessons())
          .where(
            (song) =>
                song.isAudio &&
                (widget.lessonIds == null ||
                    widget.lessonIds!.contains(song.id)),
          )
          .toList();
      final tags = await MusicTagCache(repository.repository).load(songs);
      final next = <String, MusicTrack>{
        for (final song in songs)
          if (items[song.itemId] case final item?)
            song.id: MusicTrack.of(song, item, tags[song.id]),
      };
      final history = await repository.intervals(
        music: true,
        lessonIds: widget.lessonIds,
      );
      if (!mounted) return;
      setState(() {
        tracks = next;
        albums = {
          for (final album in musicAlbums(next.values)) album.key: album,
        };
        intervals = history;
        error = null;
        loading = false;
        _count();
        allDays = computeMusicStats(
          history,
          next,
          now: widget.now(),
          days: 0,
        ).days;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          error = 'Не удалось загрузить музыку: ${describeError(e)}';
          loading = false;
        });
      }
    }
  }

  void _count() => stats = computeMusicStats(
    intervals,
    tracks,
    now: widget.now(),
    days: days,
  );

  String get _periodLabel => days == 0 ? 'всё время' : '$days дней';

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final s = stats;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.title == null
              ? 'Статистика музыки'
              : 'Статистика · ${widget.title}',
        ),
      ),
      bottomNavigationBar: const AudioPlayerFooter(),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final period in [7, 30, 365, 0])
                        ChoiceChip(
                          key: ValueKey('music-stats-period:$period'),
                          label: Text(
                            period == 0 ? 'Всё время' : '$period дней',
                          ),
                          selected: days == period,
                          onSelected: (_) => setState(() {
                            days = period;
                            _count();
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (loading) const LinearProgressIndicator(),
                  if (error != null) Text(error!),
                  if (s != null) ...[
                    _hero(palette, s),
                    const SizedBox(height: 16),
                    _bars(palette, s),
                    const SizedBox(height: 16),
                    _top(
                      palette,
                      key: 'artists',
                      title: 'Исполнители',
                      values: s.artists,
                      label: (key) => key,
                    ),
                    const SizedBox(height: 16),
                    _top(
                      palette,
                      key: 'albums',
                      title: 'Альбомы',
                      values: s.albums,
                      label: (key) => switch (albums[key]) {
                        final album? => '${album.title} · ${album.artist}',
                        null => musicUnknownAlbum,
                      },
                    ),
                    const SizedBox(height: 16),
                    _top(
                      palette,
                      key: 'tracks',
                      title: 'Треки',
                      values: s.tracks,
                      label: (key) => switch (tracks[key]) {
                        final track? => '${track.title} · ${track.artist}',
                        null => 'Удалённый трек',
                      },
                    ),
                    const SizedBox(height: 16),
                    _hoursPanel(palette, s),
                    const SizedBox(height: 16),
                    _calendar(palette),
                  ],
                  if (!loading && s != null && s.totalMs == 0)
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        'За этот период прослушиваний пока нет.',
                        style: TextStyle(color: palette.muted),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    'Только музыка. Время видео, курсов и аудиокниг сюда не входит.',
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hero(ShelfPalette palette, MusicStats s) {
    final ink = palette.onAccent;
    final soft = ink.withValues(alpha: .72);
    Widget figure(String value, String label) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: AppFonts.title(ink, size: 20)),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 12, color: soft)),
      ],
    );
    return Material(
      key: const ValueKey('music-statistics-hero'),
      color: palette.accent,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'ВРЕМЯ С МУЗЫКОЙ · ${_periodLabel.toUpperCase()}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: .8,
                color: soft,
              ),
            ),
            const SizedBox(height: 6),
            Text(pepeTime(s.totalMs), style: AppFonts.title(ink, size: 34)),
            if (days > 0 && (s.totalMs > 0 || s.previousMs > 0))
              Text(
                s.previousMs == 0
                    ? 'В предыдущие $days дней музыки не было'
                    : '${s.totalMs >= s.previousMs ? '↑' : '↓'} '
                          '${((s.totalMs / s.previousMs - 1) * 100).abs().round()}% '
                          'к предыдущим $days дням',
                style: TextStyle(fontSize: 12.5, color: soft),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 24,
              runSpacing: 12,
              children: [
                figure('${s.activeDays}', 'Дней с музыкой'),
                figure('${s.tracks.length}', 'Разных треков'),
                figure('${s.artists.length}', 'Исполнителей'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Days of a short period, months of a long one.
  Widget _bars(ShelfPalette palette, MusicStats s) {
    final now = widget.now();
    final today = DateTime(now.year, now.month, now.day);
    if (days > 0 && days <= 30) {
      final range = [
        for (var i = days - 1; i >= 0; i--)
          DateTime(today.year, today.month, today.day - i),
      ];
      return PepePanel(
        title: 'По дням',
        child: PepeBars(
          key: const ValueKey('music-statistics-days'),
          values: [for (final day in range) s.days[videoDay(day)] ?? 0],
          tooltips: [
            for (final day in range)
              '${pepeDate(day)} · ${pepeTime(s.days[videoDay(day)] ?? 0)}',
          ],
          startLabel: pepeDate(range.first),
          endLabel: 'сегодня',
        ),
      );
    }
    final months = <DateTime>[];
    var first = DateTime(now.year, now.month - 11);
    if (days == 0 && s.days.isNotEmpty) {
      final earliest = s.days.keys
          .map(DateTime.tryParse)
          .whereType<DateTime>()
          .reduce((a, b) => a.isBefore(b) ? a : b);
      first = DateTime(earliest.year, earliest.month);
      // At most five years of bars.
      final limit = DateTime(now.year, now.month - 59);
      if (first.isBefore(limit)) first = limit;
    }
    for (
      var m = first;
      !m.isAfter(DateTime(now.year, now.month));
      m = DateTime(m.year, m.month + 1)
    ) {
      months.add(m);
    }
    int month(DateTime m) {
      var sum = 0;
      for (final e in s.days.entries) {
        final date = DateTime.tryParse(e.key);
        if (date != null && date.year == m.year && date.month == m.month) {
          sum += e.value;
        }
      }
      return sum;
    }

    final values = [for (final m in months) month(m)];
    return PepePanel(
      title: 'По месяцам',
      child: PepeBars(
        key: const ValueKey('music-statistics-months'),
        values: values,
        tooltips: [
          for (var i = 0; i < months.length; i++)
            '${pepeMonthNames[months[i].month - 1]} ${months[i].year} · '
                '${pepeTime(values[i])}',
        ],
        startLabel:
            '${pepeMonthNames[months.first.month - 1]} ${months.first.year}',
        endLabel: 'этот месяц',
      ),
    );
  }

  Widget _top(
    ShelfPalette palette, {
    required String key,
    required String title,
    required Map<String, int> values,
    required String Function(String key) label,
  }) {
    final rows = values.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = rows.isEmpty ? 1 : rows.first.value;
    final shown = expanded.contains(key) ? rows : rows.take(10).toList();
    return PepePanel(
      key: ValueKey('music-statistics-$key'),
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (rows.isEmpty)
            Text(
              'За этот период ничего не слушали.',
              style: TextStyle(color: palette.muted),
            ),
          for (final (i, row) in shown.indexed)
            PepeShareRow(
              key: ValueKey('music-statistics-$key:${row.key}'),
              leading: SizedBox(
                width: 24,
                child: Text('${i + 1}', style: TextStyle(color: palette.muted)),
              ),
              title: label(row.key),
              value: pepeTime(row.value),
              share: row.value / top,
            ),
          if (rows.length > shown.length)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => expanded.add(key)),
                child: Text('Показать все (${rows.length})'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _hoursPanel(ShelfPalette palette, MusicStats s) {
    final best = s.totalMs == 0
        ? null
        : s.hours.indexOf(s.hours.reduce((a, b) => a > b ? a : b));
    return PepePanel(
      title: 'Время суток',
      trailing: best == null
          ? null
          : Text(
              'чаще всего в $best:00',
              style: TextStyle(fontSize: 12, color: palette.muted),
            ),
      child: PepeBars(
        key: const ValueKey('music-statistics-hours'),
        values: s.hours,
        height: 100,
        tooltips: [
          for (var h = 0; h < 24; h++)
            '$h:00–${h + 1}:00 · ${pepeTime(s.hours[h])}',
        ],
        startLabel: '0:00',
        endLabel: '23:00',
      ),
    );
  }

  Widget _calendar(ShelfPalette palette) {
    return PepePanel(
      child: PepeMonthCalendar(
        month: calendarMonth,
        title:
            'Календарь · ${pepeMonthNames[calendarMonth.month - 1]} ${calendarMonth.year}',
        dayValue: (day) => allDays[videoDay(day)] ?? 0,
        describe: pepeTime,
        onPrevious: () => setState(
          () => calendarMonth = DateTime(
            calendarMonth.year,
            calendarMonth.month - 1,
          ),
        ),
        onNext: () => setState(
          () => calendarMonth = DateTime(
            calendarMonth.year,
            calendarMonth.month + 1,
          ),
        ),
      ),
    );
  }
}
