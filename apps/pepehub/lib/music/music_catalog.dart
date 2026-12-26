import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/repository.dart';
import '../video/models.dart';
import 'music_tags.dart';

const musicUnknownArtist = 'Неизвестный исполнитель';
const musicUnknownAlbum = 'Без альбома';

/// A song as the artists and albums show it: what was edited in PepeHub or
/// learnt while playing wins over the file's tags; a folder names the album
/// its tags leave out.
class MusicTrack {
  final VideoLesson lesson;
  final VideoItem item;
  final String title, artist, album, albumArtist;
  final int? trackNumber, discNumber, year;
  const MusicTrack({
    required this.lesson,
    required this.item,
    required this.title,
    required this.artist,
    required this.album,
    required this.albumArtist,
    this.trackNumber,
    this.discNumber,
    this.year,
  });

  String? get coverPath => lesson.music?.coverPath;

  factory MusicTrack.of(VideoLesson lesson, VideoItem item, MusicTags? tags) {
    final edited = lesson.music;
    String pick(String? first, String? second) =>
        first?.trim().isNotEmpty == true
        ? first!.trim()
        : (second ?? '').trim();
    final artist = pick(edited?.artist, tags?.artist);
    final album = pick(edited?.album, tags?.album);
    final folder = item.kind == VideoItemKind.course ? item.title.trim() : '';
    return MusicTrack(
      lesson: lesson,
      item: item,
      // A title read while playing is already in the lesson.
      title: edited == null && (tags?.title.isNotEmpty ?? false)
          ? tags!.title
          : lesson.title,
      artist: artist.isEmpty ? musicUnknownArtist : artist,
      album: album.isNotEmpty
          ? album
          : folder.isNotEmpty
          ? folder
          : musicUnknownAlbum,
      albumArtist: pick(
        tags?.albumArtist,
        artist.isEmpty ? musicUnknownArtist : artist,
      ),
      trackNumber: edited?.trackNumber ?? tags?.trackNumber,
      discNumber: tags?.discNumber,
      year: tags?.year,
    );
  }
}

/// Songs of one album in disc and track order.
class MusicAlbum {
  final String title, artist;
  final List<MusicTrack> tracks;
  const MusicAlbum(this.title, this.artist, this.tracks);

  String get key => musicAlbumKey(artist, title);
  int? get year {
    for (final track in tracks) {
      if (track.year != null) return track.year;
    }
    return null;
  }

  String? get coverPath {
    for (final track in tracks) {
      if (track.coverPath != null) return track.coverPath;
    }
    return null;
  }

  int get durationMs =>
      tracks.fold(0, (sum, track) => sum + (track.lesson.durationMs ?? 0));
}

/// Albums and songs of one artist.
class MusicArtist {
  final String name;
  final List<MusicTrack> tracks;
  final List<MusicAlbum> albums;
  const MusicArtist(this.name, this.tracks, this.albums);

  String? get coverPath {
    for (final album in albums) {
      if (album.coverPath case final path?) return path;
    }
    return null;
  }
}

String musicAlbumKey(String artist, String album) =>
    '${artist.toLowerCase()}\u0000${album.toLowerCase()}';

int _compareTracks(MusicTrack a, MusicTrack b) {
  final disc = (a.discNumber ?? 1).compareTo(b.discNumber ?? 1);
  if (disc != 0) return disc;
  final number = (a.trackNumber ?? 1 << 30).compareTo(b.trackNumber ?? 1 << 30);
  if (number != 0) return number;
  final ordinal = a.lesson.ordinal.compareTo(b.lesson.ordinal);
  return ordinal != 0
      ? ordinal
      : a.title.toLowerCase().compareTo(b.title.toLowerCase());
}

int _compareNames(String a, String b) {
  // The unknown ones go last.
  final unknown = (a == musicUnknownArtist || a == musicUnknownAlbum ? 1 : 0)
      .compareTo(b == musicUnknownArtist || b == musicUnknownAlbum ? 1 : 0);
  return unknown != 0 ? unknown : a.toLowerCase().compareTo(b.toLowerCase());
}

/// Albums of [tracks], by album artist and title.
List<MusicAlbum> musicAlbums(Iterable<MusicTrack> tracks) {
  final groups = <String, List<MusicTrack>>{};
  for (final track in tracks) {
    (groups[musicAlbumKey(track.albumArtist, track.album)] ??= []).add(track);
  }
  return [
    for (final group in groups.values)
      MusicAlbum(
        group.first.album,
        group.first.albumArtist,
        List.unmodifiable(group..sort(_compareTracks)),
      ),
  ]..sort((a, b) {
    final title = _compareNames(a.title, b.title);
    return title != 0 ? title : _compareNames(a.artist, b.artist);
  });
}

/// Artists of [tracks], each with its albums; a song counts for the artist
/// that performs it, a compilation shows under each of its artists.
List<MusicArtist> musicArtists(Iterable<MusicTrack> tracks) {
  final groups = <String, List<MusicTrack>>{};
  for (final track in tracks) {
    (groups[track.artist.toLowerCase()] ??= []).add(track);
  }
  return [
    for (final group in groups.values)
      MusicArtist(
        group.first.artist,
        List.unmodifiable(group..sort(_compareTracks)),
        List.unmodifiable(
          musicAlbums(group)..sort((a, b) {
            final year = (a.year ?? 0).compareTo(b.year ?? 0);
            return year != 0 ? year : _compareNames(a.title, b.title);
          }),
        ),
      ),
  ]..sort((a, b) => _compareNames(a.name, b.name));
}

/// Tags read from the files, kept on this device only: another device
/// reads its own files. One entry per folder of songs.
class MusicTagCache {
  final Repository repository;
  MusicTagCache(this.repository);

  static const prefix = 'music-tags:';

  /// Lesson ID → tags (null: the file has none) for the files of
  /// [lessons] that were read at their current version.
  Future<Map<String, MusicTags?>> load(Iterable<VideoLesson> lessons) async {
    final rows = await repository.metadataPrefixes([prefix]);
    final stored = <String, Map>{};
    for (final raw in rows.values) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            if (entry.value is Map) stored['${entry.key}'] = entry.value as Map;
          }
        }
      } catch (_) {
        // A damaged entry is read again.
      }
    }
    return {
      for (final lesson in lessons)
        // A row without tags or the mark is of an older version, which saved
        // a failure to read the same way. Names it mixed two alphabets in
        // («Beyoncй») are read again too.
        if (stored[lesson.id] case final row?
            when row['v'] == lesson.mediaVersion &&
                (row['l'] == 1 || !_mixed(row['x'])) &&
                (row['x'] is Map || row['none'] == true))
          lesson.id: row['x'] is Map
              ? MusicTags.fromJson(row['x'] as Map)
              : null,
    };
  }

  static final _mixedWord = RegExp('[A-Za-z][А-Яа-яЁё]|[А-Яа-яЁё][A-Za-z]');
  static bool _mixed(Object? tags) =>
      tags is Map &&
      tags.values.any((v) => v is String && _mixedWord.hasMatch(v));

  /// Saves what was read for the files of one folder.
  Future<void> save(String itemId, Map<VideoLesson, MusicTags?> read) async {
    if (read.isEmpty) return;
    Map current = {};
    try {
      final raw = await repository.meta('$prefix$itemId');
      if (raw != null) current = jsonDecode(raw) as Map;
    } catch (_) {
      current = {};
    }
    final next = {
      ...current,
      for (final MapEntry(key: lesson, value: tags) in read.entries)
        lesson.id: {
          'v': lesson.mediaVersion,
          'l': 1,
          if (tags != null && !tags.isEmpty)
            'x': tags.toJson()
          else
            'none': true,
        },
    };
    await repository.setMeta('$prefix$itemId', jsonEncode(next));
  }
}

/// Reads the tags of files not read yet, a few at a time. One scan runs at
/// once; [progress] tells how far it is.
class MusicTagScanner {
  final MusicTagCache cache;
  final Future<MusicTags?> Function(VideoLesson) read;
  MusicTagScanner(this.cache, {this.read = readLessonTags});

  final progress = ValueNotifier<(int, int)?>(null);
  Future<bool>? _running;
  bool _cancelled = false, _disposed = false;

  /// Files that could not be read: asked again by the next scanner, not on
  /// every update of the list.
  final _failed = <(String, String)>{};

  /// Reads [lessons] missing from [known]; calls [onBatch] after each saved
  /// batch. True when something new was read.
  Future<bool> scan(
    List<VideoLesson> lessons,
    Map<String, MusicTags?> known, {
    void Function(Map<String, MusicTags?> read)? onBatch,
  }) => _running ??= _scan(lessons, known, onBatch).whenComplete(() {
    _running = null;
    if (!_disposed) progress.value = null;
  });

  Future<bool> _scan(
    List<VideoLesson> lessons,
    Map<String, MusicTags?> known,
    void Function(Map<String, MusicTags?> read)? onBatch,
  ) async {
    final missing = [
      for (final lesson in lessons)
        if (lesson.isAudio &&
            lesson.available &&
            !lesson.isRemote &&
            !known.containsKey(lesson.id) &&
            !_failed.contains((lesson.id, lesson.mediaVersion)))
          lesson,
    ];
    if (missing.isEmpty) return false;
    _cancelled = false;
    var done = 0, found = false;
    final batch = <String, Map<VideoLesson, MusicTags?>>{};
    Future<void> flush() async {
      final read = <String, MusicTags?>{};
      for (final entry in batch.entries) {
        await cache.save(entry.key, entry.value);
        for (final MapEntry(key: lesson, value: tags) in entry.value.entries) {
          read[lesson.id] = tags;
        }
      }
      batch.clear();
      if (read.isNotEmpty) onBatch?.call(read);
    }

    if (_disposed) return false;
    progress.value = (0, missing.length);
    for (final lesson in missing) {
      if (_cancelled) break;
      try {
        final tags = await read(lesson);
        (batch[lesson.itemId] ??= {})[lesson] = tags;
        found = true;
      } catch (_) {
        _failed.add((lesson.id, lesson.mediaVersion));
      }
      done++;
      if (_disposed) break;
      progress.value = (done, missing.length);
      if (done % 40 == 0) {
        await flush();
        // Lets the interface draw between batches.
        await Future<void>.delayed(Duration.zero);
      }
    }
    await flush();
    return found;
  }

  void cancel() => _cancelled = true;

  void dispose() {
    _cancelled = true;
    _disposed = true;
    progress.dispose();
  }
}
