import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/video/media_online.dart';
import 'package:pepehub/video/video_episode_numbers.dart';

void main() {
  group('videoEpisodeNumber', () {
    test('reads season and episode from common file names', () {
      expect(
        videoEpisodeNumber('Gold Rush S09E14 IPTV 1080i [by Vaidelot]'),
        const VideoEpisodeNumber(14, season: 9),
      );
      expect(
        videoEpisodeNumber('dark.s01.e05.1080p'),
        const VideoEpisodeNumber(5, season: 1),
      );
      expect(
        videoEpisodeNumber('Dark 2x07 WEB'),
        const VideoEpisodeNumber(7, season: 2),
      );
      expect(videoEpisodeNumber('Серия 12'), const VideoEpisodeNumber(12));
      expect(videoEpisodeNumber('12 серия'), const VideoEpisodeNumber(12));
      expect(videoEpisodeNumber('Episode.03'), const VideoEpisodeNumber(3));
    });

    test('takes no numbers from resolutions, codecs or years', () {
      expect(videoEpisodeNumber('Фильм 1920x1080 x265'), isNull);
      expect(videoEpisodeNumber('Начало 2010 BDRip E-AC3'), isNull);
      expect(videoEpisodeNumber('The 4400'), isNull);
      expect(videoEpisodeNumber(''), isNull);
    });

    test('a folder needs every file numbered and no number twice', () {
      expect(videoEpisodeNumbers(['Show S09E14', 'Show S09E15']), [14, 15]);
      expect(videoEpisodeNumbers(['Show S09E14', 'Extras']), isNull);
      expect(videoEpisodeNumbers(['Show S01E01', 'Show S02E01']), isNull);
    });
  });

  group('MediaOnlineFranchise.numbers', () {
    MediaOnlinePart part(String id, {bool main = true}) => MediaOnlinePart(
      MediaOnlineHit(source: 'tmdb', id: id, type: 'movie', title: id),
      main: main,
    );

    test('a main part left out keeps its number', () {
      final homecoming = part('1'),
          farFromHome = part('2'),
          noWayHome = part('3'),
          special = part('s', main: false),
          brandNewDay = part('4');
      final franchise = MediaOnlineFranchise('Человек-паук', [
        homecoming,
        farFromHome,
        special,
        noWayHome,
        brandNewDay,
      ]);
      expect(franchise.numbers([farFromHome, noWayHome, brandNewDay]), {
        farFromHome: 2,
        noWayHome: 3,
        brandNewDay: 4,
      });
      // A side story counts only when it is chosen.
      expect(franchise.numbers([farFromHome, special, brandNewDay]), {
        farFromHome: 2,
        special: 3,
        brandNewDay: 5,
      });
    });
  });

  test('a streaming premiere up to a week earlier wins', () {
    // Paramount+ on Friday, Showtime on Sunday.
    expect(mediaEarlierPremiere('2026-12-27', '2026-12-25'), '2026-12-25');
    expect(mediaEarlierPremiere('2026-12-27', null), '2026-12-27');
    expect(mediaEarlierPremiere(null, '2026-12-25'), '2026-12-25');
    // Later, or too far apart to be the same episode: the date stays.
    expect(mediaEarlierPremiere('2026-12-25', '2026-12-27'), '2026-12-25');
    expect(mediaEarlierPremiere('2026-12-27', '2026-11-27'), '2026-12-27');
  });
}
