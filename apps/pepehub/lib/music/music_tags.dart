import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:enough_convert/enough_convert.dart';
import 'package:flutter/services.dart';

import '../video/models.dart';

/// Tags of a music file that the list and the lyrics need. Empty strings
/// for what the file does not say.
class MusicTags {
  final String title, artist, albumArtist, album, lyrics;
  final int? trackNumber, discNumber, year;
  const MusicTags({
    this.title = '',
    this.artist = '',
    this.albumArtist = '',
    this.album = '',
    this.lyrics = '',
    this.trackNumber,
    this.discNumber,
    this.year,
  });

  bool get isEmpty =>
      title.isEmpty &&
      artist.isEmpty &&
      albumArtist.isEmpty &&
      album.isEmpty &&
      trackNumber == null;

  /// Compact form for the device-local cache; lyrics stay out of it.
  Map<String, Object> toJson() => {
    if (title.isNotEmpty) 't': title,
    if (artist.isNotEmpty) 'a': artist,
    if (albumArtist.isNotEmpty) 'aa': albumArtist,
    if (album.isNotEmpty) 'al': album,
    'n': ?trackNumber,
    'd': ?discNumber,
    'y': ?year,
  };

  factory MusicTags.fromJson(Map value) {
    String text(Object? v) => v is String ? v : '';
    int? number(Object? v) => v is num ? v.toInt() : null;
    return MusicTags(
      title: text(value['t']),
      artist: text(value['a']),
      albumArtist: text(value['aa']),
      album: text(value['al']),
      trackNumber: number(value['n']),
      discNumber: number(value['d']),
      year: number(value['y']),
    );
  }
}

/// Tags of [lesson]'s file: Android's own reader for a document URI, the
/// file's own frames for a local path. Null for a stream or a file without
/// tags; throws when the file could not be read.
Future<MusicTags?> readLessonTags(VideoLesson lesson) async {
  if (lesson.isRemote) return null;
  try {
    if (lesson.source.startsWith('content:')) {
      final values = await const MethodChannel('app.pepehub/audio_folder')
          .invokeMapMethod<String, dynamic>('metadata', {'uri': lesson.source});
      if (values == null) return null;
      String text(String key) => _clip('${values[key] ?? ''}', 500);
      return MusicTags(
        title: text('title'),
        artist: text('author'),
        albumArtist: text('albumArtist'),
        album: text('album'),
        trackNumber: _number('${values['track'] ?? ''}'),
        discNumber: _number('${values['disc'] ?? ''}'),
        year: _year('${values['year'] ?? values['date'] ?? ''}'),
      );
    }
    final path = lesson.source.startsWith('file:')
        ? File.fromUri(Uri.parse(lesson.source)).path
        : lesson.source;
    return await readMusicTagsFile(path);
  } on FileSystemException {
    rethrow;
  } on PlatformException {
    rethrow;
  } catch (_) {
    return null;
  }
}

String _clip(String value, int max) =>
    String.fromCharCodes(value.trim().runes.take(max));

/// «3/12» → 3.
int? _number(String value) {
  final number = int.tryParse(value.split('/').first.trim());
  return number != null && number > 0 && number <= 100000 ? number : null;
}

int? _year(String value) {
  final match = RegExp(r'(1[89]\d\d|2\d\d\d)').firstMatch(value);
  return match == null ? null : int.parse(match.group(1)!);
}

/// Reads ID3v2/ID3v1 (MP3 and others), FLAC and Ogg comments and MP4
/// atoms. Only the tag areas are read; audio is skipped with seeks.
Future<MusicTags?> readMusicTagsFile(String path) async {
  final file = await File(path).open();
  try {
    final length = await file.length();
    if (length < 12) return null;
    final head = await file.read(12);
    final magic = String.fromCharCodes(head.take(4));
    final Map<String, String> fields;
    if (magic == 'fLaC') {
      fields = await _flac(file, length);
    } else if (magic == 'OggS') {
      fields = await _ogg(file, length);
    } else if (String.fromCharCodes(head.sublist(4, 8)) == 'ftyp') {
      fields = await _mp4(file, length);
    } else {
      fields = {};
      if (String.fromCharCodes(head.take(3)) == 'ID3') {
        fields.addAll(await _id3v2(file, length, head));
      }
      if (fields.isEmpty || !fields.containsKey('artist')) {
        for (final e in (await _id3v1(file, length)).entries) {
          fields.putIfAbsent(e.key, () => e.value);
        }
      }
    }
    if (fields.isEmpty) return null;
    String text(String key, [int max = 500]) => _clip(fields[key] ?? '', max);
    return MusicTags(
      title: text('title', 300),
      artist: text('artist'),
      albumArtist: text('albumartist'),
      album: text('album'),
      lyrics: text('lyrics', 100000),
      trackNumber: _number(fields['track'] ?? ''),
      discNumber: _number(fields['disc'] ?? ''),
      year: _year(fields['year'] ?? ''),
    );
  } finally {
    await file.close();
  }
}

int _be(List<int> b) => b.fold(0, (v, n) => (v << 8) | n);
int _le(List<int> b) => b.reversed.fold(0, (v, n) => (v << 8) | n);
int _sync(List<int> b) => b.fold(0, (v, n) => (v << 7) | (n & 127));

/// Latin-1 text that is really Windows-1251, as Russian tags often are.
/// A Russian word is made of high bytes alone; «Beyoncé» has one among
/// Latin letters.
String _latin(List<int> bytes) {
  if (bytes.every((b) => b < 0x80)) return String.fromCharCodes(bytes);
  var russian = 0, accented = 0, plain = 0, marked = 0;
  for (final b in [...bytes, 0x20]) {
    if (b >= 0x80) {
      marked++;
    } else if (b >= 0x41 && b <= 0x5A || b >= 0x61 && b <= 0x7A) {
      plain++;
    } else {
      if (plain == 0) {
        russian += marked;
      } else {
        accented += marked;
      }
      plain = marked = 0;
    }
  }
  if (accented > russian) return latin1.decode(bytes);
  final high = bytes.where((b) => b >= 0x80).toList();
  final cyrillic = high.where((b) => b >= 0xC0 || b == 0xA8 || b == 0xB8);
  if (cyrillic.length >= high.length * .8) {
    return const Windows1251Codec(allowInvalid: true).decode(bytes);
  }
  return latin1.decode(bytes);
}

String _utf16(List<int> bytes, {bool? bigEndian}) {
  var start = 0;
  var big = bigEndian ?? false;
  if (bigEndian == null && bytes.length >= 2) {
    if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
      big = true;
      start = 2;
    } else if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
      start = 2;
    }
  }
  final units = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    units.add(
      big ? (bytes[i] << 8) | bytes[i + 1] : bytes[i] | (bytes[i + 1] << 8),
    );
  }
  return String.fromCharCodes(units);
}

String _id3Text(int encoding, List<int> bytes) {
  final text = switch (encoding) {
    1 => _utf16(bytes),
    2 => _utf16(bytes, bigEndian: true),
    3 => utf8.decode(bytes, allowMalformed: true),
    _ => _latin(bytes),
  };
  // Several values are separated by NUL.
  return text
      .split('\u0000')
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .join(', ');
}

/// Index after the NUL that ends a string of [encoding] from [start].
int _id3End(List<int> body, int start, int encoding) {
  if (encoding == 1 || encoding == 2) {
    var i = start;
    while (i + 1 < body.length && !(body[i] == 0 && body[i + 1] == 0)) {
      i += 2;
    }
    return i + 2;
  }
  final end = body.indexOf(0, start);
  return end < 0 ? body.length : end + 1;
}

Future<Map<String, String>> _id3v2(
  RandomAccessFile file,
  int length,
  List<int> head,
) async {
  final version = head[3];
  if (version < 2 || version > 4) return {};
  final flags = head[5];
  final size = _sync(head.sublist(6, 10));
  if (size <= 0 || size > 32 * 1024 * 1024 || size + 10 > length) return {};
  await file.setPosition(10);
  var bytes = await file.read(size);
  // Whole-tag unsynchronisation: FF 00 stands for FF.
  if (flags & 0x80 != 0 && version < 4) {
    final clean = <int>[];
    for (var i = 0; i < bytes.length; i++) {
      clean.add(bytes[i]);
      if (bytes[i] == 0xFF && i + 1 < bytes.length && bytes[i + 1] == 0) i++;
    }
    bytes = Uint8List.fromList(clean);
  }
  var offset = 0;
  if (flags & 0x40 != 0 && version >= 3 && bytes.length >= 4) {
    final extended = version == 4
        ? _sync(bytes.sublist(0, 4))
        : _be(bytes.sublist(0, 4)) + 4;
    offset = extended.clamp(0, bytes.length);
  }
  final short = version == 2;
  final header = short ? 6 : 10;
  const names = {
    'TIT2': 'title',
    'TT2': 'title',
    'TPE1': 'artist',
    'TP1': 'artist',
    'TPE2': 'albumartist',
    'TP2': 'albumartist',
    'TALB': 'album',
    'TAL': 'album',
    'TRCK': 'track',
    'TRK': 'track',
    'TPOS': 'disc',
    'TPA': 'disc',
    'TYER': 'year',
    'TYE': 'year',
    'TDRC': 'year',
  };
  final fields = <String, String>{};
  while (offset + header <= bytes.length) {
    final idLength = short ? 3 : 4;
    final name = String.fromCharCodes(bytes.sublist(offset, offset + idLength));
    if (name.codeUnits.every((c) => c == 0)) break;
    final count = short
        ? _be(bytes.sublist(offset + 3, offset + 6))
        : version == 4
        ? _sync(bytes.sublist(offset + 4, offset + 8))
        : _be(bytes.sublist(offset + 4, offset + 8));
    if (count <= 0 || offset + header + count > bytes.length) break;
    final compressed =
        !short &&
        (version == 4
            ? bytes[offset + 9] & 0x0C != 0
            : bytes[offset + 9] & 0xC0 != 0);
    final body = bytes.sublist(offset + header, offset + header + count);
    offset += header + count;
    if (compressed || body.isEmpty) continue;
    final key = names[name];
    if (key != null) {
      fields.putIfAbsent(key, () => _id3Text(body[0], body.sublist(1)));
    } else if ((name == 'USLT' || name == 'ULT') && body.length > 4) {
      final encoding = body[0];
      final start = _id3End(body, 4, encoding);
      if (start < body.length) {
        final text = switch (encoding) {
          1 => _utf16(body.sublist(start)),
          2 => _utf16(body.sublist(start), bigEndian: true),
          3 => utf8.decode(body.sublist(start), allowMalformed: true),
          _ => _latin(body.sublist(start)),
        }.replaceAll('\u0000', '').trim();
        if (text.isNotEmpty) fields.putIfAbsent('lyrics', () => text);
      }
    }
  }
  fields.removeWhere((_, value) => value.isEmpty);
  return fields;
}

Future<Map<String, String>> _id3v1(RandomAccessFile file, int length) async {
  if (length < 128) return {};
  await file.setPosition(length - 128);
  final tag = await file.read(128);
  if (tag.length != 128 || String.fromCharCodes(tag.take(3)) != 'TAG') {
    return {};
  }
  String text(int from, int to) {
    final raw = tag.sublist(from, to);
    final end = raw.indexOf(0);
    return _latin(end < 0 ? raw : raw.sublist(0, end)).trim();
  }

  return {
    'title': text(3, 33),
    'artist': text(33, 63),
    'album': text(63, 93),
    'year': text(93, 97),
    if (tag[125] == 0 && tag[126] != 0) 'track': '${tag[126]}',
  }..removeWhere((_, value) => value.isEmpty);
}

/// Vorbis comments: `KEY=value` entries of FLAC and Ogg.
Map<String, String> _vorbis(List<int> body) {
  final fields = <String, String>{};
  if (body.length < 8) return fields;
  var at = 4 + _le(body.sublist(0, 4));
  if (at + 4 > body.length) return fields;
  final count = _le(body.sublist(at, at + 4));
  at += 4;
  const names = {
    'TITLE': 'title',
    'ARTIST': 'artist',
    'ALBUMARTIST': 'albumartist',
    'ALBUM ARTIST': 'albumartist',
    'ALBUM': 'album',
    'TRACKNUMBER': 'track',
    'DISCNUMBER': 'disc',
    'DATE': 'year',
    'YEAR': 'year',
    'LYRICS': 'lyrics',
    'UNSYNCEDLYRICS': 'lyrics',
  };
  for (var i = 0; i < count && i < 10000 && at + 4 <= body.length; i++) {
    final size = _le(body.sublist(at, at + 4));
    at += 4;
    if (size < 0 || at + size > body.length) break;
    final entry = utf8.decode(
      body.sublist(at, at + size),
      allowMalformed: true,
    );
    at += size;
    final split = entry.indexOf('=');
    if (split <= 0) continue;
    final key = names[entry.substring(0, split).toUpperCase()];
    final value = entry.substring(split + 1).trim();
    if (key == null || value.isEmpty) continue;
    fields[key] = fields.containsKey(key) && key == 'artist'
        ? '${fields[key]}, $value'
        : fields[key] ?? value;
  }
  return fields;
}

Future<Map<String, String>> _flac(RandomAccessFile file, int length) async {
  var at = 4;
  for (var blocks = 0; at + 4 <= length && blocks < 10000; blocks++) {
    await file.setPosition(at);
    final block = await file.read(4);
    if (block.length != 4) break;
    final size = _be(block.sublist(1)), type = block[0] & 0x7f;
    if (at + 4 + size > length) break;
    if (type == 4) {
      if (size > 32 * 1024 * 1024) break;
      return _vorbis(await file.read(size));
    }
    if (block[0] & 0x80 != 0) break;
    at += 4 + size;
  }
  return {};
}

/// The comment header of Vorbis or Opus: the packets of the first pages.
Future<Map<String, String>> _ogg(RandomAccessFile file, int length) async {
  final data = BytesBuilder(copy: false);
  var at = 0;
  for (var page = 0; page < 64 && at + 27 <= length; page++) {
    await file.setPosition(at);
    final header = await file.read(27);
    if (header.length < 27 || String.fromCharCodes(header.take(4)) != 'OggS') {
      break;
    }
    final segments = header[26];
    final table = await file.read(segments);
    final size = table.fold<int>(0, (sum, n) => sum + n);
    data.add(await file.read(size));
    at += 27 + segments + size;
    if (data.length > 4 * 1024 * 1024) break;
    final bytes = data.toBytes();
    for (final marker in ['\u0003vorbis', 'OpusTags']) {
      final start = _find(bytes, ascii.encode(marker));
      if (start < 0) continue;
      final body = bytes.sublist(start + marker.length);
      // The header can span pages: wait until it parses whole.
      final fields = _vorbis(body);
      if (fields.isNotEmpty || page > 8) return fields;
    }
  }
  return {};
}

int _find(List<int> bytes, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= bytes.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (bytes[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

/// MP4/M4A: moov → udta → meta → ilst, read atom by atom.
Future<Map<String, String>> _mp4(RandomAccessFile file, int length) async {
  Future<List<(String, int, int)>> atoms(int start, int end) async {
    final result = <(String, int, int)>[];
    var at = start;
    while (at + 8 <= end && result.length < 4096) {
      await file.setPosition(at);
      final header = await file.read(8);
      if (header.length < 8) break;
      var size = _be(header.sublist(0, 4));
      var body = at + 8;
      if (size == 1) {
        final large = await file.read(8);
        if (large.length < 8) break;
        size = _be(large);
        body = at + 16;
      } else if (size == 0) {
        size = end - at;
      }
      if (size < 8 || at + size > end) break;
      result.add((String.fromCharCodes(header.sublist(4, 8)), body, at + size));
      at += size;
    }
    return result;
  }

  Future<(int, int)?> child(int start, int end, String name) async {
    for (final (type, from, to) in await atoms(start, end)) {
      if (type == name) return (from, to);
    }
    return null;
  }

  final moov = await child(0, length, 'moov');
  if (moov == null) return {};
  final udta = await child(moov.$1, moov.$2, 'udta');
  if (udta == null) return {};
  final meta = await child(udta.$1, udta.$2, 'meta');
  if (meta == null) return {};
  // meta is a full box: version and flags come first.
  final ilst = await child(meta.$1 + 4, meta.$2, 'ilst');
  if (ilst == null) return {};
  const names = {
    '©nam': 'title',
    '©ART': 'artist',
    'aART': 'albumartist',
    '©alb': 'album',
    '©day': 'year',
    '©lyr': 'lyrics',
    'trkn': 'track',
    'disk': 'disc',
  };
  final fields = <String, String>{};
  for (final (type, from, to) in await atoms(ilst.$1, ilst.$2)) {
    // Atom types are bytes: «©» is 0xA9, read as U+00A9.
    final key = names[type];
    if (key == null) continue;
    final data = await child(from, to, 'data');
    if (data == null || data.$2 - data.$1 < 8) continue;
    final size = data.$2 - data.$1 - 8;
    if (size <= 0 || size > 1024 * 1024) continue;
    await file.setPosition(data.$1 + 8);
    final payload = await file.read(size);
    if (key == 'track' || key == 'disc') {
      if (payload.length >= 4) {
        final number = _be(payload.sublist(2, 4));
        if (number > 0) fields[key] = '$number';
      }
    } else {
      final text = utf8.decode(payload, allowMalformed: true).trim();
      if (text.isNotEmpty) fields[key] = text;
    }
  }
  return fields;
}
