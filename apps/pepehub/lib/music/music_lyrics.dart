import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../data/repository.dart';
import '../video/models.dart';
import 'music_tags.dart';

/// One line of lyrics; [timeMs] is null in plain text.
class MusicLyricLine {
  final int? timeMs;
  final String text;
  const MusicLyricLine(this.text, {this.timeMs});
}

/// Lyrics as lines; synced ones carry a time for each line.
class MusicLyrics {
  final List<MusicLyricLine> lines;
  final bool synced;
  const MusicLyrics(this.lines, {this.synced = false});

  bool get isEmpty => lines.every((line) => line.text.trim().isEmpty);

  /// The line sung at [positionMs]: the last one that has started.
  int lineAt(int positionMs) {
    if (!synced) return -1;
    var found = -1;
    for (var i = 0; i < lines.length; i++) {
      final time = lines[i].timeMs;
      if (time == null) continue;
      if (time > positionMs) break;
      found = i;
    }
    return found;
  }
}

final _stamp = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
final _tag = RegExp(r'^\[([a-zA-Z#]+):(.*)\]\s*$');

/// LRC (`[01:23.45]text`, several stamps a line, `[offset:…]`) or plain
/// text, one line per line.
MusicLyrics parseMusicLyrics(String text) {
  final clean = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  var offset = 0;
  final timed = <MusicLyricLine>[];
  final plain = <MusicLyricLine>[];
  for (final raw in clean.split('\n')) {
    final line = raw.trimRight();
    final stamps = _stamp.allMatches(line).toList();
    if (stamps.isNotEmpty && stamps.first.start == 0) {
      var end = 0;
      final times = <int>[];
      for (final m in stamps) {
        if (m.start != end) break;
        end = m.end;
        final fraction = m.group(3) ?? '0';
        final ms = switch (fraction.length) {
          1 => int.parse(fraction) * 100,
          2 => int.parse(fraction) * 10,
          _ => int.parse(fraction),
        };
        times.add(
          (int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!)) * 1000 + ms,
        );
      }
      final words = line.substring(end).trim();
      for (final time in times) {
        timed.add(MusicLyricLine(words, timeMs: time));
      }
      continue;
    }
    final tag = _tag.firstMatch(line);
    if (tag != null) {
      if (tag.group(1)!.toLowerCase() == 'offset') {
        offset = int.tryParse(tag.group(2)!.trim()) ?? 0;
      }
      continue;
    }
    plain.add(MusicLyricLine(line.trim()));
  }
  if (timed.isNotEmpty) {
    timed.sort((a, b) => a.timeMs!.compareTo(b.timeMs!));
    // A positive offset shows lines earlier.
    return MusicLyrics([
      for (final line in timed)
        MusicLyricLine(
          line.text,
          timeMs: (line.timeMs! - offset).clamp(0, 1 << 31),
        ),
    ], synced: true);
  }
  while (plain.isNotEmpty && plain.first.text.isEmpty) {
    plain.removeAt(0);
  }
  while (plain.isNotEmpty && plain.last.text.isEmpty) {
    plain.removeLast();
  }
  return MusicLyrics(plain);
}

/// Where lyrics came from, as the panel names it.
enum MusicLyricsSource {
  file('Файл рядом с песней'),
  tags('Теги файла'),
  online('LRCLIB'),
  manual('Добавлено вручную');

  final String label;
  const MusicLyricsSource(this.label);
}

class MusicLyricsText {
  final String text;
  final MusicLyricsSource source;
  const MusicLyricsText(this.text, this.source);
  MusicLyrics get lyrics => parseMusicLyrics(text);
}

/// Lyrics found or added for a song, kept on this device for its version:
/// files differ between devices, and the library folder stays small.
class MusicLyricsStore {
  final Repository repository;
  MusicLyricsStore(this.repository);

  static const prefix = 'music-lyrics:';

  /// Maximum size of kept lyrics.
  static const maxChars = 100000;

  Future<MusicLyricsText?> read(VideoLesson lesson) async {
    try {
      final raw = await repository.meta('$prefix${lesson.id}');
      if (raw == null) return null;
      final data = jsonDecode(raw) as Map;
      if (data['v'] != lesson.mediaVersion || data['text'] is! String) {
        return null;
      }
      return MusicLyricsText(
        data['text'] as String,
        MusicLyricsSource.values
                .where((s) => s.name == data['source'])
                .firstOrNull ??
            MusicLyricsSource.manual,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> save(VideoLesson lesson, MusicLyricsText value) {
    final text = value.text.trim();
    if (text.isEmpty) throw ArgumentError('Текст пустой');
    if (text.length > maxChars) {
      throw ArgumentError('Текст длиннее 100 000 знаков');
    }
    return repository.setMeta(
      '$prefix${lesson.id}',
      jsonEncode({
        'v': lesson.mediaVersion,
        'text': text,
        'source': value.source.name,
      }),
    );
  }

  /// Forgets the kept lyrics; the next look starts from the files again.
  Future<void> clear(VideoLesson lesson) => repository.db.customStatement(
    'DELETE FROM metadata WHERE key=?',
    ['$prefix${lesson.id}'],
  );
}

/// A `.lrc` or `.txt` next to a local song with the same name.
Future<String?> sidecarLyrics(VideoLesson lesson) async {
  if (lesson.isRemote || lesson.source.startsWith('content:')) return null;
  try {
    final path = lesson.source.startsWith('file:')
        ? File.fromUri(Uri.parse(lesson.source)).path
        : lesson.source;
    final base = p.withoutExtension(path);
    for (final extension in ['.lrc', '.LRC', '.txt', '.TXT']) {
      final file = File('$base$extension');
      if (!await file.exists()) continue;
      if (await file.length() > 512 * 1024) continue;
      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true);
      if (text.trim().isNotEmpty) return text.replaceFirst('﻿', '');
    }
  } catch (_) {
    // A missing or unreadable file only means no lyrics from it.
  }
  return null;
}

/// Lyrics of [lesson] without the internet: kept ones, a file next to the
/// song, its tags, or the decoder's tags ([embedded], for files Android
/// opens through a document URI).
Future<MusicLyricsText?> findMusicLyrics(
  VideoLesson lesson,
  MusicLyricsStore store, {
  Future<String?> Function()? embedded,
  Future<MusicTags?> Function(String path) readFile = readMusicTagsFile,
}) async {
  final kept = await store.read(lesson);
  if (kept != null) return kept;
  final sidecar = await sidecarLyrics(lesson);
  if (sidecar != null) return MusicLyricsText(sidecar, MusicLyricsSource.file);
  if (!lesson.isRemote && !lesson.source.startsWith('content:')) {
    try {
      final path = lesson.source.startsWith('file:')
          ? File.fromUri(Uri.parse(lesson.source)).path
          : lesson.source;
      final tags = await readFile(path);
      if (tags != null && tags.lyrics.trim().isNotEmpty) {
        return MusicLyricsText(tags.lyrics, MusicLyricsSource.tags);
      }
    } catch (_) {
      // Tags are optional.
    }
  }
  try {
    final text = await embedded?.call();
    if (text != null && text.trim().isNotEmpty) {
      return MusicLyricsText(text, MusicLyricsSource.tags);
    }
  } catch (_) {
    // The decoder may not know any.
  }
  return null;
}

/// Makes the HTTP client of the lyrics search; tests replace it.
http.Client Function() musicLyricsHttpClient = http.Client.new;

class MusicLyricsException implements Exception {
  final String message;
  const MusicLyricsException(this.message);
  @override
  String toString() => message;
}

/// LRCLIB (lrclib.net): a free open catalog of lyrics, synced ones
/// included. Only the artist, title, album and length of the song go out.
class LrcLibClient {
  final http.Client client;
  final Duration timeout;
  LrcLibClient(this.client, {this.timeout = const Duration(seconds: 15)});

  static const _userAgent =
      'PepeHub (+https://github.com/IshchenkoEvgeniy/PepeHub)';

  Future<Object?> _json(Uri uri) async {
    final request = http.Request(
      'GET',
      uri,
    )..headers.addAll({'User-Agent': _userAgent, 'Accept': 'application/json'});
    try {
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode == 404) {
        await response.stream.listen((_) {}).cancel();
        return null;
      }
      if (response.statusCode != 200) {
        await response.stream.listen((_) {}).cancel();
        throw MusicLyricsException(
          response.statusCode == 429
              ? 'Слишком много запросов. Повторите через минуту.'
              : 'LRCLIB недоступен (HTTP ${response.statusCode})',
        );
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(timeout)) {
        bytes.add(chunk);
        if (bytes.length > 4 * 1024 * 1024) {
          throw const MusicLyricsException('Слишком большой ответ LRCLIB');
        }
      }
      return jsonDecode(utf8.decode(bytes.takeBytes()));
    } on TimeoutException {
      throw const MusicLyricsException('LRCLIB не ответил вовремя');
    } on FormatException {
      throw const MusicLyricsException('LRCLIB прислал непонятный ответ');
    } on http.ClientException {
      throw const MusicLyricsException(
        'Нет связи с LRCLIB. Проверьте интернет.',
      );
    }
  }

  static String? _pick(Object? row) {
    if (row is! Map || row['instrumental'] == true) return null;
    final synced = row['syncedLyrics'];
    if (synced is String && synced.trim().isNotEmpty) return synced;
    final plain = row['plainLyrics'];
    return plain is String && plain.trim().isNotEmpty ? plain : null;
  }

  /// The song by its exact details first, then a search by artist and
  /// title. Synced lyrics are preferred. Null when nothing is found.
  Future<String?> find({
    required String artist,
    required String title,
    String album = '',
    int? durationMs,
  }) async {
    if (title.trim().isEmpty) {
      throw const MusicLyricsException('У трека нет названия для поиска');
    }
    if (artist.trim().isNotEmpty) {
      final exact = await _json(
        Uri.https('lrclib.net', '/api/get', {
          'artist_name': artist.trim(),
          'track_name': title.trim(),
          if (album.trim().isNotEmpty) 'album_name': album.trim(),
          if (durationMs != null && durationMs > 0)
            'duration': '${(durationMs / 1000).round()}',
        }),
      );
      final found = _pick(exact);
      if (found != null) return found;
    }
    final rows = await _json(
      Uri.https('lrclib.net', '/api/search', {
        'track_name': title.trim(),
        if (artist.trim().isNotEmpty) 'artist_name': artist.trim(),
      }),
    );
    if (rows is! List) return null;
    // Synced first, then those closest in length.
    final candidates = [
      for (final row in rows)
        if (_pick(row) != null) row as Map,
    ];
    int distance(Map row) {
      final seconds = row['duration'];
      if (durationMs == null || seconds is! num) return 1 << 20;
      return ((seconds * 1000) - durationMs).abs().round();
    }

    candidates.sort((a, b) {
      final synced = (b['syncedLyrics'] is String ? 1 : 0).compareTo(
        a['syncedLyrics'] is String ? 1 : 0,
      );
      return synced != 0 ? synced : distance(a).compareTo(distance(b));
    });
    for (final row in candidates) {
      // More than 10 seconds off is another recording.
      if (durationMs != null &&
          distance(row) > 10000 &&
          distance(row) < 1 << 20) {
        continue;
      }
      return _pick(row);
    }
    return null;
  }
}
