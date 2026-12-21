import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/video/media_episode_alerts.dart';
import 'package:pepehub/video/media_library.dart';

void main() {
  test('one alert a series a day, from today on, none for abandoned', () {
    final now = DateTime(2026, 12, 21, 9);
    Map<String, dynamic> episodes(List<(int, String)> rows) => {
      'episodes': [
        for (final (n, d) in rows) {'n': n, 'd': d},
      ],
    };
    final dexter = mediaLibraryItem('series', {
      ...mediaDraftValues('series', status: 'paused'),
      'title': 'Сезон 2',
      'series': 'Декстер: Воскрешение',
      'seriesIndex': 2,
      ...episodes([(8, '2026-12-18'), (9, '2026-12-25'), (10, '2027-01-01')]),
    });
    final anime = mediaLibraryItem('anime', {
      ...mediaDraftValues('anime', status: 'paused'),
      'title': 'Аниме',
      ...episodes([(1, '2026-12-21'), (2, '2026-12-21')]),
    });
    final dropped = mediaLibraryItem('series', {
      ...mediaDraftValues('series', status: 'abandoned'),
      'title': 'Брошенный',
      ...episodes([(5, '2026-12-22')]),
    });
    final alerts = mediaEpisodeAlerts([dexter, anime, dropped], now: now);
    expect(
      [for (final a in alerts) (a.title, a.text, a.at)],
      [
        ('Аниме', 'Вышли серии 1, 2', DateTime(2026, 12, 21, 12)),
        (
          'Декстер: Воскрешение',
          'Вышла серия S2E9',
          DateTime(2026, 12, 25, 12),
        ),
        ('Декстер: Воскрешение', 'Вышла серия S2E10', DateTime(2027, 1, 1, 12)),
      ],
    );
    expect(alerts.map((a) => a.key).toSet(), hasLength(3));
  });
}
