import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/music/music_catalog.dart';
import 'package:pepehub/music/music_effects.dart';
import 'package:pepehub/music/music_lyrics.dart';
import 'package:pepehub/music/music_metadata.dart';
import 'package:pepehub/music/music_statistics_page.dart';
import 'package:pepehub/music/music_tags.dart';
import 'package:pepehub/ui/shelf_components.dart';
import 'package:pepehub/video/models.dart';
import 'package:pepehub/video/opensubtitles.dart';
import 'package:pepehub/video/video_import.dart';
import 'package:pepehub/video/video_library_page.dart';
import 'package:pepehub/video/video_player_page.dart';
import 'package:pepehub/video/video_repository.dart';

List<int> _be32(int v) => [v >> 24 & 255, v >> 16 & 255, v >> 8 & 255, v & 255];
List<int> _le32(int v) => [v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255];
List<int> _sync32(int v) => [
  v >> 21 & 127,
  v >> 14 & 127,
  v >> 7 & 127,
  v & 127,
];

List<int> _id3Frame(String id, List<int> body) => [
  ...ascii.encode(id),
  ..._be32(body.length),
  0,
  0,
  ...body,
];

/// An MP3 with an ID3v2.3 tag in front of a few audio bytes.
Uint8List _mp3({
  required List<int> title,
  int encoding = 3,
  String artist = 'Кино',
  String lyrics = '[00:01.00]Первая\n[00:05.50]Вторая',
}) {
  final frames = [
    ..._id3Frame('TIT2', [encoding, ...title]),
    ..._id3Frame('TPE1', [3, ...utf8.encode(artist)]),
    ..._id3Frame('TALB', [3, ...utf8.encode('Группа крови')]),
    ..._id3Frame('TRCK', [0, ...ascii.encode('3/11')]),
    ..._id3Frame('TYER', [0, ...ascii.encode('1988')]),
    ..._id3Frame('USLT', [
      3,
      ...ascii.encode('rus'),
      0,
      ...utf8.encode(lyrics),
    ]),
  ];
  return Uint8List.fromList([
    ...ascii.encode('ID3'),
    3,
    0,
    0,
    ..._sync32(frames.length),
    ...frames,
    ...List.filled(64, 0xFF),
  ]);
}

Uint8List _flac() {
  final entries = [
    'TITLE=Звезда по имени Солнце',
    'ARTIST=Кино',
    'ALBUM=Звезда по имени Солнце',
    'TRACKNUMBER=1',
    'DATE=1989-01-01',
  ].map(utf8.encode).toList();
  final body = [
    ..._le32(6),
    ...ascii.encode('vendor'),
    ..._le32(entries.length),
    for (final entry in entries) ...[..._le32(entry.length), ...entry],
  ];
  return Uint8List.fromList([
    ...ascii.encode('fLaC'),
    0x80 | 4,
    body.length >> 16 & 255,
    body.length >> 8 & 255,
    body.length & 255,
    ...body,
  ]);
}

List<int> _atom(String type, List<int> body) => [
  ..._be32(body.length + 8),
  ...latin1.encode(type),
  ...body,
];

List<int> _data(List<int> payload, {int type = 1}) =>
    _atom('data', [0, 0, 0, type, 0, 0, 0, 0, ...payload]);

Uint8List _m4a() => Uint8List.fromList([
  ..._atom('ftyp', ascii.encode('M4A \u0000\u0000\u0000\u0000')),
  ..._atom('mdat', List.filled(32, 0)),
  ..._atom(
    'moov',
    _atom(
      'udta',
      _atom('meta', [
        0,
        0,
        0,
        0,
        ..._atom('ilst', [
          ..._atom('©nam', _data(utf8.encode('Hey Jude'))),
          ..._atom('©ART', _data(utf8.encode('The Beatles'))),
          ..._atom('©alb', _data(utf8.encode('1'))),
          ..._atom('trkn', _data([0, 0, 0, 21, 0, 27, 0, 0], type: 0)),
        ]),
      ]),
    ),
  ),
]);

VideoLesson _song(
  String id,
  String item, {
  String title = 'Track',
  int ordinal = 0,
  MusicMetadata? music,
  String version = 'v1',
  String? source,
}) => VideoLesson(
  id: id,
  itemId: item,
  title: title,
  module: '',
  source: source ?? '$id.mp3',
  mediaVersion: version,
  ordinal: ordinal,
  audio: true,
  music: music,
);

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('pepehub-music-features-');
  });
  tearDown(() => root.delete(recursive: true));

  group('tags', () {
    test('ID3v2: title, artist, album, number, year and lyrics', () async {
      final file = File('${root.path}/song.mp3')
        ..writeAsBytesSync(_mp3(title: utf8.encode('Группа крови')));
      final tags = (await readMusicTagsFile(file.path))!;
      expect(tags.title, 'Группа крови');
      expect(tags.artist, 'Кино');
      expect(tags.album, 'Группа крови');
      expect(tags.trackNumber, 3);
      expect(tags.year, 1988);
      expect(parseMusicLyrics(tags.lyrics).synced, isTrue);
    });

    test('«Latin-1» that is really Windows-1251 reads as Cyrillic', () async {
      // «Привет» in Windows-1251, declared as ISO-8859-1.
      final file = File('${root.path}/cp1251.mp3')
        ..writeAsBytesSync(
          _mp3(title: [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2], encoding: 0),
        );
      expect((await readMusicTagsFile(file.path))!.title, 'Привет');
    });

    test('FLAC comments and MP4 atoms', () async {
      final flac = File('${root.path}/song.flac')..writeAsBytesSync(_flac());
      final a = (await readMusicTagsFile(flac.path))!;
      expect(a.title, 'Звезда по имени Солнце');
      expect(a.artist, 'Кино');
      expect(a.trackNumber, 1);
      expect(a.year, 1989);
      final m4a = File('${root.path}/song.m4a')..writeAsBytesSync(_m4a());
      final b = (await readMusicTagsFile(m4a.path))!;
      expect(b.title, 'Hey Jude');
      expect(b.artist, 'The Beatles');
      expect(b.album, '1');
      expect(b.trackNumber, 21);
    });

    test('a file without tags or a damaged one reads as none', () async {
      final empty = File('${root.path}/none.mp3')
        ..writeAsBytesSync(List.filled(400, 0));
      expect(await readMusicTagsFile(empty.path), isNull);
      final broken = File('${root.path}/broken.mp3')
        ..writeAsBytesSync([
          ...ascii.encode('ID3'),
          3,
          0,
          0,
          127,
          127,
          127,
          127,
        ]);
      expect(await readMusicTagsFile(broken.path), isNull);
    });
  });

  group('catalog', () {
    const folder = VideoItem(
      id: 'f',
      title: 'Группа крови',
      kind: VideoItemKind.course,
    );
    const single = VideoItem(
      id: 's',
      title: 'Песня',
      kind: VideoItemKind.video,
    );

    test('edited details win over tags; a folder names a missing album', () {
      final edited = MusicTrack.of(
        _song('a', 'f', music: const MusicMetadata(artist: 'Виктор Цой')),
        folder,
        const MusicTags(artist: 'Кино', album: 'Звезда', title: 'Тег'),
      );
      expect(edited.artist, 'Виктор Цой');
      expect(edited.album, 'Звезда');
      // Played once: the lesson title is already the tag's.
      expect(edited.title, 'Track');
      final fresh = MusicTrack.of(
        _song('b', 'f'),
        folder,
        const MusicTags(title: 'Из тегов'),
      );
      expect(fresh.title, 'Из тегов');
      expect(fresh.artist, musicUnknownArtist);
      expect(fresh.album, 'Группа крови');
      expect(
        MusicTrack.of(_song('c', 's'), single, null).album,
        musicUnknownAlbum,
      );
    });

    test('artists with albums by year; albums by album artist in order', () {
      MusicTrack track(
        String id,
        String artist,
        String album,
        int number, {
        int? year,
        String? albumArtist,
      }) => MusicTrack.of(
        _song(id, 'f', title: id),
        folder,
        MusicTags(
          artist: artist,
          album: album,
          trackNumber: number,
          year: year,
          albumArtist: albumArtist ?? '',
        ),
      );
      final tracks = [
        track('b2', 'Кино', 'Группа крови', 2, year: 1988),
        track('b1', 'Кино', 'Группа крови', 1, year: 1988),
        track('a1', 'Кино', '45', 1, year: 1982),
        track('x1', 'Аквариум', 'Сборник', 1, albumArtist: 'Разные'),
        track('x2', 'Кино', 'Сборник', 2, albumArtist: 'Разные'),
        MusicTrack.of(_song('u', 'f'), single, null),
      ];
      final artists = musicArtists(tracks);
      expect(artists.map((a) => a.name), [
        'Аквариум',
        'Кино',
        musicUnknownArtist,
      ]);
      final kino = artists[1];
      expect(kino.albums.map((a) => a.title), [
        'Сборник',
        '45',
        'Группа крови',
      ]);
      expect(kino.tracks, hasLength(4));
      final albums = musicAlbums(tracks);
      final blood = albums.firstWhere((a) => a.title == 'Группа крови');
      expect(blood.tracks.map((t) => t.lesson.id), ['b1', 'b2']);
      expect(blood.year, 1988);
      // A compilation is one album, under its album artist.
      expect(
        albums.where((a) => a.title == 'Сборник').single.tracks,
        hasLength(2),
      );
      expect(albums.last.title, musicUnknownAlbum);
    });

    test('tags are cached per version and read only once', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final cache = MusicTagCache(Repository(db));
      final songs = [_song('a', 'f'), _song('b', 'f'), _song('c', 'g')];
      final reads = <String>[];
      final scanner = MusicTagScanner(
        cache,
        read: (lesson) async {
          reads.add(lesson.id);
          return lesson.id == 'c' ? null : MusicTags(artist: 'A ${lesson.id}');
        },
      );
      addTearDown(scanner.dispose);
      final batches = <Map<String, MusicTags?>>[];
      expect(await scanner.scan(songs, const {}, onBatch: batches.add), isTrue);
      expect(reads, ['a', 'b', 'c']);
      expect(batches.expand((b) => b.keys), containsAll(['a', 'b', 'c']));
      final known = await cache.load(songs);
      expect(known['a']!.artist, 'A a');
      expect(known.containsKey('c'), isTrue);
      expect(known['c'], isNull);
      reads.clear();
      expect(await scanner.scan(songs, known), isFalse);
      expect(reads, isEmpty);
      // A new version of the file is read again.
      final changed = [_song('a', 'f', version: 'v2'), songs[1], songs[2]];
      final again = await cache.load(changed);
      expect(again.containsKey('a'), isFalse);
      await scanner.scan(changed, again);
      expect(reads, ['a']);
    });
  });

  group('lyrics', () {
    test('LRC with several stamps a line and an offset; plain text', () {
      final lyrics = parseMusicLyrics(
        '[ar:Кино]\n[offset:500]\n[00:10.00][00:30.00]Припев\n'
        '[00:01.5]Начало\n[00:20.123]Куплет\n',
      );
      expect(lyrics.synced, isTrue);
      expect(lyrics.lines.map((l) => l.text), [
        'Начало',
        'Припев',
        'Куплет',
        'Припев',
      ]);
      expect(lyrics.lines.map((l) => l.timeMs), [1000, 9500, 19623, 29500]);
      expect(lyrics.lineAt(0), -1);
      expect(lyrics.lineAt(9600), 1);
      expect(lyrics.lineAt(60000), 3);
      final plain = parseMusicLyrics('\n\nОдна строка\n\nДругая\n');
      expect(plain.synced, isFalse);
      expect(plain.lines.map((l) => l.text), ['Одна строка', '', 'Другая']);
      expect(plain.lineAt(1000), -1);
    });

    test('kept lyrics, a .lrc next to the song, then its tags', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = MusicLyricsStore(Repository(db));
      final mp3 = File('${root.path}/song.mp3')
        ..writeAsBytesSync(
          _mp3(title: utf8.encode('Песня'), lyrics: 'Из тегов'),
        );
      final song = _song('a', 'f', source: mp3.path);
      var found = await findMusicLyrics(song, store);
      expect(found!.source, MusicLyricsSource.tags);
      expect(found.text, 'Из тегов');
      File('${root.path}/song.lrc').writeAsStringSync('[00:01.00]Рядом');
      found = await findMusicLyrics(song, store);
      expect(found!.source, MusicLyricsSource.file);
      expect(found.lyrics.synced, isTrue);
      await store.save(
        song,
        const MusicLyricsText('Свой текст', MusicLyricsSource.manual),
      );
      found = await findMusicLyrics(song, store);
      expect(found!.source, MusicLyricsSource.manual);
      // Kept text belongs to this version of the file.
      expect(await store.read(_song('a', 'f', version: 'v2')), isNull);
      await store.clear(song);
      expect(
        (await findMusicLyrics(song, store))!.source,
        MusicLyricsSource.file,
      );
    });

    test(
      'LRCLIB: the exact song first, then a search near its length',
      () async {
        final requests = <Uri>[];
        final client = LrcLibClient(
          MockClient((request) async {
            requests.add(request.url);
            if (request.url.path == '/api/get') return http.Response('', 404);
            return http.Response(
              jsonEncode([
                {'duration': 300, 'syncedLyrics': '[00:01.00]Далёкая'},
                {'duration': 241, 'plainLyrics': 'Простая'},
                {'duration': 240, 'syncedLyrics': '[00:01.00]Та самая'},
              ]),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );
        final text = await client.find(
          artist: 'Кино',
          title: 'Кукушка',
          durationMs: 240500,
        );
        expect(text, '[00:01.00]Та самая');
        expect(requests.first.queryParameters['duration'], '241');
        expect(requests.last.path, '/api/search');
        expect(
          LrcLibClient(
            MockClient((_) async => http.Response('server down', 503)),
          ).find(artist: 'A', title: 'B'),
          throwsA(isA<MusicLyricsException>()),
        );
      },
    );
  });

  test('sound: equalizer bands become one mpv filter; settings survive', () {
    expect(const MusicAudioEffects().audioFilter, '');
    final bass = MusicAudioEffects(
      equalizer: true,
      gains: musicEqualizerPresets['Басы']!,
    );
    expect(bass.preset, 'Басы');
    expect(
      bass.audioFilter,
      startsWith('lavfi=[equalizer=f=31:t=o:w=1:g=6.0,'),
    );
    expect(bass.audioFilter, isNot(contains('f=1000')));
    final restored = MusicAudioEffects.fromJson({
      'replayGain': 'album',
      'preampDb': 40,
      'equalizer': true,
      'gains': [99, -99, 0, 0, 0, 0, 0, 0, 0, 0],
    });
    expect(restored.replayGain, MusicReplayGain.album);
    expect(restored.preampDb, 15);
    expect(restored.gains.take(2), [12, -12]);
    expect(
      MusicAudioEffects.fromJson({
        'gains': [1, 2],
      }).gains,
      hasLength(10),
    );
    expect(
      MusicAudioEffects.fromJson(jsonDecode(jsonEncode(bass.toJson()))),
      bass,
    );
  });

  test('statistics: period, previous period, hours, artists and albums', () {
    final now = DateTime(2026, 12, 8, 20);
    VideoInterval interval(String lesson, DateTime start, int minutes) =>
        VideoInterval(
          id: '$lesson-$start',
          sessionId: 's',
          lessonId: lesson,
          mediaVersion: 'v1',
          mode: VideoActivityMode.audio,
          startedAt: start.toUtc(),
          offsetMinutes: start.timeZoneOffset.inMinutes,
          startMs: 0,
          endMs: minutes * 60000,
          wallMs: minutes * 60000,
          speed: 1,
        );
    const folder = VideoItem(
      id: 'f',
      title: 'Альбом',
      kind: VideoItemKind.course,
    );
    final tracks = {
      'a': MusicTrack.of(
        _song('a', 'f'),
        folder,
        const MusicTags(artist: 'Кино', album: 'Группа крови'),
      ),
      'b': MusicTrack.of(
        _song('b', 'f'),
        folder,
        const MusicTags(artist: 'Аквариум', album: 'Радио Африка'),
      ),
    };
    final stats = computeMusicStats(
      [
        interval('a', DateTime(2026, 12, 8, 9), 30),
        interval('a', DateTime(2026, 12, 7, 9), 10),
        interval('b', DateTime(2026, 12, 6, 22), 20),
        // Before the week: the previous period.
        interval('b', DateTime(2026, 11, 28, 12), 15),
        // Older than both.
        interval('b', DateTime(2026, 10, 1, 12), 60),
      ],
      tracks,
      now: now,
      days: 7,
    );
    expect(stats.totalMs, 60 * 60000);
    expect(stats.previousMs, 15 * 60000);
    expect(stats.activeDays, 3);
    expect(stats.hours[9], 40 * 60000);
    expect(stats.hours[22], 20 * 60000);
    expect(stats.artists, {'Кино': 40 * 60000, 'Аквариум': 20 * 60000});
    expect(stats.albums[musicAlbumKey('Кино', 'Группа крови')], 40 * 60000);
    expect(computeMusicStats(const [], tracks, now: now, days: 0).totalMs, 0);
  });

  group('OpenSubtitles', () {
    test('a query from the file name', () {
      final episode = OpenSubtitlesQuery.guess(
        'The.Expanse.S02E05.1080p.WEB-DL.mkv',
      );
      expect(episode.text, 'The Expanse');
      expect(episode.season, 2);
      expect(episode.episode, 5);
      final film = OpenSubtitlesQuery.guess('Dune.Part.Two.2024.2160p.mkv');
      expect(film.text, 'Dune Part Two');
      expect(film.season, isNull);
      expect(OpenSubtitlesQuery.guess('Тьма 1x03.avi').episode, 3);
    });

    test('the file hash is size plus the 64-bit words of both ends', () async {
      final bytes = Uint8List(200000);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = (i * 31 + 7) & 255;
      }
      final file = File('${root.path}/movie.mkv')..writeAsBytesSync(bytes);
      final mask = (BigInt.one << 64) - BigInt.one;
      var expected = BigInt.from(bytes.length);
      final data = ByteData.sublistView(bytes);
      for (final start in [0, bytes.length - 65536]) {
        for (var i = 0; i < 65536; i += 8) {
          expected =
              (expected +
                  (BigInt.from(data.getUint32(start + i + 4, Endian.little)) <<
                      32) +
                  BigInt.from(data.getUint32(start + i, Endian.little))) &
              mask;
        }
      }
      expect(
        await openSubtitlesFileHash(file.path),
        expected.toRadixString(16).padLeft(16, '0'),
      );
      final small = File('${root.path}/small.mkv')..writeAsBytesSync([1, 2, 3]);
      expect(await openSubtitlesFileHash(small.path), isNull);
    });

    test('searches with the key, matches first; downloads the file', () async {
      final seen = <http.BaseRequest>[];
      final client = OpenSubtitlesClient(
        MockClient((request) async {
          seen.add(request);
          if (request.url.path == '/api/v1/subtitles') {
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'attributes': {
                      'language': 'en',
                      'download_count': 900,
                      'release': 'Popular',
                      'files': [
                        {'file_id': 1, 'file_name': 'popular.srt'},
                      ],
                    },
                  },
                  {
                    'attributes': {
                      'language': 'ru',
                      'download_count': 5,
                      'moviehash_match': true,
                      'release': 'Exact',
                      'feature_details': {
                        'title': 'The Expanse',
                        'season_number': 2,
                        'episode_number': 5,
                      },
                      'files': [
                        {'file_id': 2, 'file_name': 'exact.srt'},
                      ],
                    },
                  },
                ],
              }),
              200,
            );
          }
          if (request.url.path == '/api/v1/download') {
            expect(jsonDecode(request.body)['file_id'], 2);
            return http.Response(
              jsonEncode({
                'link': 'https://dl.example.org/exact',
                'file_name': 'exact',
                'remaining': 4,
              }),
              200,
            );
          }
          return http.Response('1\n00:00:01,000 --> 00:00:02,000\nHi\n', 200);
        }),
        'secret',
      );
      final hits = await client.search(
        const OpenSubtitlesQuery('The Expanse', season: 2, episode: 5),
        languages: ['ru', 'en'],
        hash: '0123456789abcdef',
      );
      expect(hits.map((h) => h.release), ['Exact', 'Popular']);
      expect(hits.first.hashMatch, isTrue);
      final search = seen.first.url;
      expect(search.queryParameters['languages'], 'en,ru');
      expect(search.queryParameters['moviehash'], '0123456789abcdef');
      expect(search.queryParameters['season_number'], '2');
      expect(seen.first.headers['Api-Key'], 'secret');
      final (file, remaining) = await client.download(hits.first);
      expect(file.name, 'exact.srt');
      expect(utf8.decode(file.bytes), contains('Hi'));
      expect(remaining, 4);
      expect(
        OpenSubtitlesClient(
          MockClient((_) async => http.Response('{}', 406)),
          'secret',
        ).download(hits.first),
        throwsA(
          isA<OpenSubtitlesException>().having(
            (e) => e.message,
            'message',
            contains('Лимит'),
          ),
        ),
      );
      expect(
        OpenSubtitlesClient(
          MockClient((_) async => http.Response('', 200)),
          '',
        ).search(const OpenSubtitlesQuery('x'), languages: ['en']),
        throwsA(isA<OpenSubtitlesException>()),
      );
    });
  });

  test('a saved bottom bar gets «Музыка» right after «Медиа»', () {
    final restored = PepeNavLayout.fromJson({
      'order': ['books', 'audio', 'video', 'library', 'settings'],
      'bar': ['books', 'video'],
    })!;
    final order = restored.order;
    expect(
      order.indexOf(PepeNavItem.music),
      order.indexOf(PepeNavItem.video) + 1,
    );
    expect(restored.bar, [
      PepeNavItem.books,
      PepeNavItem.video,
      PepeNavItem.music,
    ]);
    final hidden = PepeNavLayout.fromJson({
      'order': ['books', 'video'],
      'bar': ['books'],
    })!;
    expect(hidden.more, contains(PepeNavItem.music));
    // A layout that already knows it is left alone.
    final known = PepeNavLayout.fromJson({
      'order': ['music', 'books', 'video'],
      'bar': ['books'],
    })!;
    expect(known.order.first, PepeNavItem.music);
    expect(known.bar, [PepeNavItem.books]);
  });

  testWidgets('the music section: artists and albums from tags, playing one', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = AppDatabase(NativeDatabase.memory());
    final videos = VideoRepository(Repository(db));
    await videos.addSources(
      title: 'Film',
      sources: [const VideoSourceDraft('film.mp4', 'Film')],
    );
    await videos.addSources(
      title: 'Кино 88',
      sources: const [
        VideoSourceDraft('blood.mp3', 'blood'),
        VideoSourceDraft('legend.mp3', 'legend'),
        VideoSourceDraft('aqua.mp3', 'aqua'),
      ],
    );
    final tags = {
      'blood': const MusicTags(
        title: 'Группа крови',
        artist: 'Кино',
        album: 'Группа крови',
        trackNumber: 1,
      ),
      'legend': const MusicTags(
        title: 'Легенда',
        artist: 'Кино',
        album: 'Группа крови',
        trackNumber: 2,
      ),
      'aqua': const MusicTags(title: 'Город', artist: 'Аквариум'),
    };
    PepeSection? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: VideoLibraryPage(
          repository: videos,
          music: true,
          readTags: (lesson) async => tags[lesson.title],
          navigation: ShelfNavigation(
            current: PepeSection.music,
            onSelect: (section) => opened = section,
            onSettings: () {},
          ),
          chooseFiles: ({bool folder = false}) async =>
              const VideoImportSelection('Clips', [
                VideoSourceDraft('clip.mp4', 'Clip'),
              ]),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.text('Музыка'), findsWidgets);
    expect(find.text('Film'), findsNothing);
    expect(find.text('Кино 88'), findsOneWidget);
    // The video section's tabs stay there.
    expect(find.byKey(const ValueKey('media-tab:library')), findsNothing);

    await tester.tap(find.text('Исполнители'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-artist:Кино')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-artist:Аквариум')), findsOneWidget);
    expect(await videos.repository.meta('music-grouping'), 'artists');

    await tester.enterText(find.byType(TextField).first, 'аквар');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-artist:Кино')), findsNothing);
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Альбомы'));
    await tester.pumpAndSettle();
    expect(find.text('Группа крови'), findsOneWidget);
    expect(
      find.text('Кино 88'),
      findsOneWidget,
      reason: 'folder names an album',
    );
    await tester.tap(find.text('Группа крови'));
    await tester.pumpAndSettle();
    expect(find.text('Легенда'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Группа крови').last).dy,
      lessThan(tester.getTopLeft(find.text('Легенда')).dy),
    );
    expect(tester.takeException(), isNull);

    // A video added here goes to «Медиа», with a way there.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Добавить медиа'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить файлы'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Подключить'));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const ValueKey('media-added-elsewhere')), findsOneWidget);
    await tester.tap(find.text('Открыть'));
    expect(opened, PepeSection.video);
    expect(find.byType(VideoPlayerPage), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await db.close();
  });
}
