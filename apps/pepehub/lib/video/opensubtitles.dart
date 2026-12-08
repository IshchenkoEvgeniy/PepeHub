import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'models.dart';
import 'video_subtitle_import.dart';
import 'video_subtitles.dart';

/// Device-local: the key is a credential and never enters the library
/// folder, a backup or another device.
const openSubtitlesKeyKey = 'opensubtitles-api-key';

/// Languages last searched, e.g. `ru,en`. Device-local.
const openSubtitlesLanguagesKey = 'opensubtitles-languages';

/// Makes the HTTP client of the subtitle search; tests replace it.
http.Client Function() openSubtitlesHttpClient = http.Client.new;

/// Languages offered first: ISO 639-1 codes OpenSubtitles uses.
const openSubtitlesLanguages = {
  'ru': 'Русский',
  'en': 'English',
  'uk': 'Українська',
  'de': 'Deutsch',
  'fr': 'Français',
  'es': 'Español',
  'it': 'Italiano',
  'ja': '日本語',
  'ko': '한국어',
  'zh-cn': '中文',
};

class OpenSubtitlesException implements Exception {
  final String message;
  const OpenSubtitlesException(this.message);
  @override
  String toString() => message;
}

/// One subtitle file found.
class OpenSubtitlesHit {
  final int fileId;
  final String fileName, release, language, title;
  final int downloads;

  /// Made for this very file: its hash matched.
  final bool hashMatch;
  final bool hearingImpaired, machineTranslated;
  final int? season, episode, year;
  const OpenSubtitlesHit({
    required this.fileId,
    required this.fileName,
    required this.language,
    this.release = '',
    this.title = '',
    this.downloads = 0,
    this.hashMatch = false,
    this.hearingImpaired = false,
    this.machineTranslated = false,
    this.season,
    this.episode,
    this.year,
  });
}

/// What to search for, guessed from a video's file name:
/// «The.Expanse.S02E05.1080p.mkv» → «The Expanse», season 2, episode 5.
class OpenSubtitlesQuery {
  final String text;
  final int? season, episode;
  const OpenSubtitlesQuery(this.text, {this.season, this.episode});

  factory OpenSubtitlesQuery.guess(String name) {
    var base = p.basenameWithoutExtension(name.trim());
    if (base.isEmpty) base = name.trim();
    final marker = RegExp(
      r'[Ss](\d{1,2})[ ._-]?[Ee](\d{1,3})|(\d{1,2})x(\d{2,3})',
    ).firstMatch(base);
    int? season, episode;
    var title = base;
    if (marker != null) {
      season = int.tryParse(marker.group(1) ?? marker.group(3) ?? '');
      episode = int.tryParse(marker.group(2) ?? marker.group(4) ?? '');
      title = base.substring(0, marker.start);
    } else {
      // Stop at the year or the first technical word.
      final cut = RegExp(
        r'[ ._(\[-](19\d\d|20\d\d|2160p|1080p|720p|480p|web-?dl|webrip|bluray|bdrip|hdrip|dvdrip|x264|x265|hevc)\b',
        caseSensitive: false,
      ).firstMatch(base);
      if (cut != null && cut.start > 0) title = base.substring(0, cut.start);
    }
    title = title
        .replaceAll(RegExp(r'[._]+'), ' ')
        .replaceAll(RegExp(r'\s*[-–(\[]\s*$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return OpenSubtitlesQuery(
      title.isEmpty ? base : title,
      season: season,
      episode: episode,
    );
  }
}

/// The OpenSubtitles hash of a local file: its size plus the 64-bit
/// little-endian words of its first and last 64 KiB. Null for streams,
/// document URIs and files under 128 KiB.
Future<String?> openSubtitlesHash(VideoLesson lesson) async {
  if (lesson.isRemote || lesson.source.startsWith('content:')) return null;
  try {
    final path = lesson.source.startsWith('file:')
        ? File.fromUri(Uri.parse(lesson.source)).path
        : lesson.source;
    return await openSubtitlesFileHash(path);
  } catch (_) {
    return null;
  }
}

Future<String?> openSubtitlesFileHash(String path) async {
  const chunk = 64 * 1024;
  final file = await File(path).open();
  try {
    final size = await file.length();
    if (size < chunk * 2) return null;
    // Sums wrap at 64 bits; two 32-bit halves keep it exact on every
    // platform, the web included.
    var low = size & 0xFFFFFFFF, high = (size ~/ 0x100000000) & 0xFFFFFFFF;
    void add(Uint8List bytes) {
      final data = ByteData.sublistView(bytes);
      for (var i = 0; i + 8 <= bytes.length; i += 8) {
        low += data.getUint32(i, Endian.little);
        high += data.getUint32(i + 4, Endian.little) + (low >> 32);
        low &= 0xFFFFFFFF;
        high &= 0xFFFFFFFF;
      }
    }

    add(await file.read(chunk));
    await file.setPosition(size - chunk);
    add(await file.read(chunk));
    return high.toRadixString(16).padLeft(8, '0') +
        low.toRadixString(16).padLeft(8, '0');
  } finally {
    await file.close();
  }
}

/// The OpenSubtitles.com REST API with the user's own key.
class OpenSubtitlesClient {
  final http.Client client;
  final String apiKey;
  final Duration timeout;
  OpenSubtitlesClient(
    this.client,
    this.apiKey, {
    this.timeout = const Duration(seconds: 20),
  });

  static const _base = 'api.opensubtitles.com';
  // The service asks applications to name themselves and a version.
  static const _userAgent = 'PepeHub v1';

  Future<Object?> _send(String method, Uri uri, {Object? body}) async {
    if (apiKey.trim().isEmpty) {
      throw const OpenSubtitlesException(
        'Добавьте свой ключ API OpenSubtitles (значок ключа)',
      );
    }
    final request = http.Request(method, uri)
      ..followRedirects = true
      ..maxRedirects = 3
      ..headers.addAll({
        'Api-Key': apiKey.trim(),
        'User-Agent': _userAgent,
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json',
      });
    if (body != null) request.body = jsonEncode(body);
    try {
      final response = await client.send(request).timeout(timeout);
      final bytes = await _read(response.stream, 4 * 1024 * 1024);
      if (response.statusCode != 200) {
        throw OpenSubtitlesException(switch (response.statusCode) {
          401 || 403 => 'Ключ API OpenSubtitles не подошёл. Проверьте его.',
          406 =>
            'Лимит скачиваний OpenSubtitles на сегодня исчерпан. '
                'Он обновится через сутки.',
          429 => 'Слишком много запросов. Повторите через минуту.',
          _ => 'OpenSubtitles недоступен (HTTP ${response.statusCode})',
        });
      }
      return jsonDecode(utf8.decode(bytes));
    } on TimeoutException {
      throw const OpenSubtitlesException('OpenSubtitles не ответил вовремя');
    } on FormatException {
      throw const OpenSubtitlesException(
        'OpenSubtitles прислал непонятный ответ',
      );
    } on http.ClientException {
      throw const OpenSubtitlesException(
        'Нет связи с OpenSubtitles. Проверьте интернет.',
      );
    }
  }

  Future<Uint8List> _read(Stream<List<int>> stream, int limit) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in stream.timeout(timeout)) {
      bytes.add(chunk);
      if (bytes.length > limit) {
        throw const OpenSubtitlesException('Слишком большой ответ');
      }
    }
    return bytes.takeBytes();
  }

  /// Subtitles by [hash] of the file and by [query]; those made for this
  /// file come first, then the most downloaded.
  Future<List<OpenSubtitlesHit>> search(
    OpenSubtitlesQuery query, {
    required List<String> languages,
    String? hash,
  }) async {
    if (query.text.trim().isEmpty && hash == null) return const [];
    // Parameters in alphabetical order, as the API asks.
    final parameters = <String, String>{
      if (query.episode != null) 'episode_number': '${query.episode}',
      if (languages.isNotEmpty) 'languages': ([...languages]..sort()).join(','),
      'moviehash': ?hash,
      if (query.text.trim().isNotEmpty)
        'query': query.text.trim().toLowerCase(),
      if (query.season != null) 'season_number': '${query.season}',
    };
    final data = await _send(
      'GET',
      Uri.https(_base, '/api/v1/subtitles', parameters),
    );
    final rows = data is Map && data['data'] is List
        ? data['data'] as List
        : [];
    final hits = <OpenSubtitlesHit>[];
    for (final row in rows) {
      if (row is! Map || row['attributes'] is! Map) continue;
      final a = row['attributes'] as Map;
      final files = a['files'];
      if (files is! List || files.isEmpty || files.first is! Map) continue;
      final file = files.first as Map;
      final id = file['file_id'];
      if (id is! num) continue;
      final feature = a['feature_details'] is Map
          ? a['feature_details'] as Map
          : const {};
      int? number(Object? v) => v is num ? v.toInt() : null;
      hits.add(
        OpenSubtitlesHit(
          fileId: id.toInt(),
          fileName: '${file['file_name'] ?? 'subtitles.srt'}',
          language: '${a['language'] ?? ''}',
          release: '${a['release'] ?? ''}'.trim(),
          title: '${feature['title'] ?? feature['movie_name'] ?? ''}'.trim(),
          downloads: number(a['download_count']) ?? 0,
          hashMatch: a['moviehash_match'] == true,
          hearingImpaired: a['hearing_impaired'] == true,
          machineTranslated:
              a['machine_translated'] == true || a['ai_translated'] == true,
          season: number(feature['season_number']),
          episode: number(feature['episode_number']),
          year: number(feature['year']),
        ),
      );
    }
    hits.sort((a, b) {
      final match = (b.hashMatch ? 1 : 0).compareTo(a.hashMatch ? 1 : 0);
      if (match != 0) return match;
      final machine = (a.machineTranslated ? 1 : 0).compareTo(
        b.machineTranslated ? 1 : 0,
      );
      return machine != 0 ? machine : b.downloads.compareTo(a.downloads);
    });
    return hits;
  }

  /// Downloads one file: OpenSubtitles gives a link valid for a few hours,
  /// counted against the daily limit of the key.
  Future<(VideoSubtitleFile, int?)> download(OpenSubtitlesHit hit) async {
    final data = await _send(
      'POST',
      Uri.https(_base, '/api/v1/download'),
      body: {'file_id': hit.fileId, 'sub_format': 'srt'},
    );
    if (data is! Map || data['link'] is! String) {
      throw const OpenSubtitlesException(
        'OpenSubtitles не выдал ссылку на файл',
      );
    }
    final link = Uri.tryParse(data['link'] as String);
    if (link == null || link.scheme != 'https') {
      throw const OpenSubtitlesException('Непонятная ссылка на файл');
    }
    try {
      final response = await client
          .send(
            http.Request('GET', link)
              ..headers['User-Agent'] = _userAgent
              ..maxRedirects = 3,
          )
          .timeout(timeout);
      if (response.statusCode != 200) {
        await response.stream.listen((_) {}).cancel();
        throw OpenSubtitlesException(
          'Не удалось скачать файл (HTTP ${response.statusCode})',
        );
      }
      final bytes = await _read(response.stream, maxVideoSubtitleBytes);
      var name = '${data['file_name'] ?? hit.fileName}'.trim();
      if (name.isEmpty) name = 'subtitles.srt';
      if (!RegExp(
        r'\.(srt|vtt|ass|ssa)$',
        caseSensitive: false,
      ).hasMatch(name)) {
        name = '$name.srt';
      }
      final remaining = data['remaining'];
      return (
        VideoSubtitleFile(name, bytes),
        remaining is num ? remaining.toInt() : null,
      );
    } on TimeoutException {
      throw const OpenSubtitlesException('Файл не скачался вовремя');
    } on http.ClientException {
      throw const OpenSubtitlesException(
        'Нет связи с OpenSubtitles. Проверьте интернет.',
      );
    }
  }
}
