import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/repository.dart';
import '../diagnostics/user_message.dart';
import '../library/activity_store.dart';
import '../library/cover_sync.dart';
import '../library/library_backup.dart';
import '../library/library_features.dart';
import '../library/library_folder_storage.dart';
import '../library/library_repository.dart';
import '../library/models.dart';
import '../library/note_store.dart';
import '../library/metadata_values.dart';
import '../library/personal_library.dart';
import '../media/asset_store.dart';
import 'media_cover_frames.dart';
import 'media_episodes.dart';
import 'video_repository.dart' show mediaLinkPrefix;

/// Kinds of watched works. A series or an anime is kept a season per card;
/// seasons share a cycle (`series` + `pepehub_series_id`), like book volumes.
const mediaLibraryTypes = {
  'movie': 'Фильм',
  'series': 'Сериал',
  'anime': 'Аниме',
  'course': 'Курс',
};

/// Section names of [mediaLibraryTypes].
const mediaLibraryTypeTitles = {
  'movie': 'Фильмы',
  'series': 'Сериалы',
  'anime': 'Аниме',
  'course': 'Курсы',
};

/// Being watched now: a status of the media library only. The books'
/// library keeps outcomes alone; reading now is the files' tab.
const mediaWatchingStatus = 'watching';

/// Statuses kept in the media archive: what is being watched and the
/// outcomes, as the books' library has them.
const mediaArchiveStatuses = {
  mediaWatchingStatus: 'Смотрю',
  'finished': 'Просмотрено',
  'paused': 'Отложено',
  'abandoned': 'Брошено',
};

/// A season of a cycle not watched yet: part of the cycle, not an outcome.
const mediaUnwatchedStatus = 'unread';

/// «Хочу посмотреть»: the list of the third tab, outside the archive.
const mediaPlannedStatus = 'planned';

String mediaStatusLabel(String status) => switch (status) {
  mediaUnwatchedStatus => 'Не просмотрено',
  mediaPlannedStatus => 'Хочу посмотреть',
  _ => mediaArchiveStatuses[status] ?? status,
};

/// Who made it, as the card names the `author` field.
String mediaCreatorLabel(String type) => switch (type) {
  'movie' => 'Режиссёр',
  'anime' => 'Студия',
  'course' => 'Автор',
  _ => 'Создатели',
};

/// Unit of `total`/`progress`: a film's minutes, a season's episodes, a
/// course's lessons.
String mediaUnit(String type) => switch (type) {
  'movie' => 'minutes',
  'course' => 'lessons',
  _ => 'episodes',
};

String mediaUnitLabel(String type) => switch (mediaUnit(type)) {
  'minutes' => 'мин',
  'lessons' => 'уроков',
  _ => 'серий',
};

/// «Сезон 2» of a series or an anime, «Часть 2» of a film cycle.
String mediaPartLabel(String type, num index) {
  final number = index == index.roundToDouble() ? index.toInt() : index;
  return switch (type) {
    'series' || 'anime' => 'Сезон $number',
    'course' => 'Часть $number',
    _ => 'Часть $number',
  };
}

/// A card pinned to the top of the media library. The key the favourites
/// of earlier versions used: favourites became pins and keep their place
/// in the library folder.
const mediaPinnedKey = 'pepehub_favorite';

bool isMediaPinned(LibraryItem item) => item.values[mediaPinnedKey] == true;

String mediaStatus(LibraryItem item) => libraryStatus(item);
bool isMediaArchived(LibraryItem item) =>
    !isLibraryDeleted(item) &&
    mediaArchiveStatuses.containsKey(mediaStatus(item));
bool isMediaPlanned(LibraryItem item) =>
    !isLibraryDeleted(item) && mediaStatus(item) == mediaPlannedStatus;

/// Seasons of a cycle not watched yet, shown only inside their cycle.
bool isMediaUnwatchedPart(LibraryItem item) =>
    !isLibraryDeleted(item) &&
    mediaStatus(item) == mediaUnwatchedStatus &&
    '${item.value('series') ?? ''}'.trim().isNotEmpty;

int? mediaYear(LibraryItem item) {
  final value = int.tryParse('${item.values['year'] ?? ''}');
  return value != null && value > 1800 && value < 3000 ? value : null;
}

String mediaOriginalTitle(LibraryItem item) =>
    '${item.values['originalTitle'] ?? ''}'.trim();

/// The film, season or course as its list row names it.
String mediaDisplayTitle(LibraryItem item) {
  final series = '${item.value('series') ?? ''}'.trim();
  final index = num.tryParse('${item.value('seriesIndex') ?? ''}');
  if (series.isNotEmpty && index != null) {
    final part = mediaPartLabel(item.mediaType, index);
    final title = item.title.trim();
    return title == series || title == part || title == 'Без названия'
        ? '$series · $part'
        : '$series · $part · $title';
  }
  return item.title;
}

/// The books' folder layout with a subfolder of its own: versions without
/// the media library neither reject these cards nor clean up their files.
const mediaFolderProfile = LibraryFolderProfile(
  subfolder: 'Медиа',
  ownsFolder: false,
  baselineKey: 'media-storage-baseline-v1',
  chainKey: 'media-storage-chain-v1',
  cleanupKey: 'media-storage-cleanup-v1',
  revisionTable: 'media_folder_revision_v1',
  triggerName: 'media_folder',
  stores: [
    MediaLibrary.storageKey,
    'obsidian-activity:${MediaLibrary.namespace}',
    'obsidian-notes:${MediaLibrary.namespace}',
  ],
  settingPrefixes: ['media-series-length:', 'media-year-goal:'],
  seriesLengthPrefix: 'media-series-length:',
  trashRetentionKey: 'media-trash-retention-days',
  nativeJournals: false,
  mediaTypes: {'movie', 'series', 'anime', 'course'},
  shelves: {
    'movie': 'Фильмы',
    'series': 'Сериалы',
    'anime': 'Аниме',
    'course': 'Курсы',
  },
  trash: 'Корзина',
  plannedShelf: 'Хочу посмотреть',
  seriesFallback: 'Цикл',
  document: 'pepehub-media',
  readme: _mediaReadme,
);

const _mediaReadme = '''# PepeHub Media Library

Фильмы/, Сериалы/, Аниме/, Курсы/ — просматриваемые, просмотренные, брошенные
и отложенные произведения; сезоны сериала лежат в папке его цикла.
Хочу посмотреть/ — список на будущее.
Корзина/ — удалённые карточки, пока они хранятся в корзине.
library.json и objects/ — служебный каталог и версии данных для обмена.
covers/<SHA-256>.png — сохранённые обложки.

Это часть папки PepeHub-library: синхронизируйте её целиком.
Изменяйте данные в PepeHub. Видеофайлы хранятся отдельно.
''';

/// A new card of [type]; the editor and the folder import fill [values].
LibraryItem mediaLibraryItem(
  String type,
  Map<String, dynamic> values, {
  String? id,
}) => personalLibraryItem(id ?? uuid.v4(), type, values);

/// The media library's backup archive, made and checked like the books'.
LibraryBackup mediaLibraryBackup(MediaLibrary media) => LibraryBackup.catalog(
  media,
  profile: mediaFolderProfile,
  format: 'pepehub-media',
  fileStem: 'PepeHub-media',
  folder: 'media-backups',
  reload: media.reload,
  assets: media.assets,
);

/// Values a new card starts with.
Map<String, dynamic> mediaDraftValues(
  String type, {
  String status = 'finished',
}) => {
  'title': '',
  'author': <String>[],
  'genre': <String>[],
  'status': status,
  'unit': mediaUnit(type),
  'notes': '',
  'pepehub_added_at': DateTime.now().toUtc().toIso8601String(),
};

/// Watched films, series and courses: an archive of outcomes like the books'
/// library, kept in its own catalog and its own part of the library folder.
/// Nothing enters it without an explicit action; files only prefill a card.
class MediaLibrary extends ChangeNotifier implements LibraryFolderHost {
  static const namespace = 'media';
  static const storageKey = 'media-catalog-v1';
  @override
  final Repository local;
  final AssetStore? assets;

  /// Cards by cycle, seasons in order: made once per change of the cards.
  Map<String, List<LibraryEntry>>? _cycleIndex;
  MediaLibrary(this.local, {this.assets});

  /// Video files of the «Файлы» tab, for covers from a frame. Set by the
  /// media section; null where it was not opened.
  MediaVideoFiles? videoFiles;

  late final folderStorage = LibraryFolderStorage(
    this,
    profile: mediaFolderProfile,
    portable: (_) => true,
  );

  @override
  LibraryRepository get repository =>
      LibraryRepository(local, namespace, storageKey: storageKey);
  @override
  ActivityStore? get history =>
      ActivityStore(local, namespace, catalog: repository);
  @override
  NoteStore? get notes => NoteStore(local, namespace, catalog: repository);
  @override
  CoverSync? get covers =>
      assets == null ? null : CoverSync.local(assets!, namespace: namespace);

  @override
  String? coverHash(LibraryItem item) =>
      CoverSync.referenceHash('${item.value('cover') ?? ''}');

  @override
  String? coverPath(LibraryItem item) {
    final hash = coverHash(item);
    if (hash == null || covers == null) return null;
    final path = covers!.path(hash);
    return File(path).existsSync() ? path : null;
  }

  List<LibraryEntry> _entries = const [];
  Map<String, LibraryEntry> _byId = const {};
  List<LibraryEntry> get entries => _entries;
  LibraryEntry? byId(String id) => _byId[id];

  List<LibraryEntry> _archive = const [], _planned = const [];
  List<LibraryEntry> _trash = const [];

  /// Outcomes and unwatched seasons: the library tab. The same list until
  /// the cards change, so that screens can keep what they made from it.
  List<LibraryEntry> get archive => _archive;
  List<LibraryEntry> get planned => _planned;
  List<LibraryEntry> get trash => _trash;

  String? error;
  bool _disposed = false;
  Future<void>? _reloading;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  Future<void> loadCached() async {
    if (_disposed) return;
    final values = await repository.entries();
    if (_disposed) return;
    final titled = [
      for (final e in values.values)
        (mediaDisplayTitle(e.item).toLowerCase(), e),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    _entries = List.unmodifiable([for (final (_, e) in titled) e]);
    _archive = List.unmodifiable([
      for (final e in _entries)
        if (isMediaArchived(e.item) || isMediaUnwatchedPart(e.item)) e,
    ]);
    _planned = List.unmodifiable([
      for (final e in _entries)
        if (isMediaPlanned(e.item)) e,
    ]);
    _trash = List.unmodifiable([
      for (final e in _entries)
        if (isLibraryDeleted(e.item)) e,
    ]);
    _byId = Map.unmodifiable(values);
    _cycleIndex = null;
    _notify();
  }

  /// Reads the working copy, then exchanges it with the library folder when
  /// the books' library has one connected.
  Future<void> reload() =>
      _reloading ??= _reload().whenComplete(() => _reloading = null);

  Future<void> _reload() async {
    await loadCached();
    try {
      await folderStorage.synchronize();
      error = null;
    } on LibraryFolderPending {
      // The folder is still receiving files; the next check retries.
    } catch (e) {
      error = 'Не удалось обновить папку библиотеки: ${describeError(e)}';
    }
    await loadCached();
  }

  /// With [base], the card as its editor was opened, only what differs from
  /// it is written: the card may have changed meanwhile, here or in the
  /// library folder.
  Future<LibraryItem> save(LibraryItem item, {LibraryItem? base}) async {
    final values = {
      ...item.values,
      'pepehub_added_at':
          item.values['pepehub_added_at'] ??
          DateTime.now().toUtc().toIso8601String(),
    };
    _check(item.mediaType, values);
    var saved = personalLibraryItem(item.id, item.mediaType, values);
    await repository.mutate((cards) async {
      final live = cards[item.id]?.item;
      if (base != null && live != null) {
        saved = personalLibraryItem(item.id, item.mediaType, {
          ...live.values,
          for (final e in values.entries)
            if (!_sameField(e.key, e.value, base.values[e.key])) e.key: e.value,
        });
      }
      cards[item.id] = LibraryEntry(saved);
    });
    await loadCached();
    return saved;
  }

  /// An editor turns an absent value into an empty one: that is no change.
  static bool _sameField(String key, Object? a, Object? b) {
    bool blank(Object? v) =>
        v == null ||
        v is String && v.trim().isEmpty ||
        v is Iterable && v.isEmpty ||
        key == 'rereadCount' && v == 0;
    return blank(a) && blank(b) || sameMetadataValue(a, b);
  }

  /// Several cards in one write, for the seasons of a folder.
  Future<void> saveAll(List<LibraryItem> items) async {
    await repository.mutate((cards) async {
      for (final item in items) {
        final values = {
          ...item.values,
          'pepehub_added_at':
              item.values['pepehub_added_at'] ??
              DateTime.now().toUtc().toIso8601String(),
        };
        _check(item.mediaType, values);
        cards[item.id] = LibraryEntry(
          personalLibraryItem(item.id, item.mediaType, values),
        );
      }
    });
    await loadCached();
  }

  static void _check(String type, Map<String, dynamic> values) {
    if (!mediaLibraryTypes.containsKey(type)) {
      throw ArgumentError('Неизвестный тип: $type');
    }
    final title = '${values['title'] ?? ''}'.trim();
    final series = '${values['series'] ?? ''}'.trim();
    if (title.isEmpty && series.isEmpty) {
      throw ArgumentError('Введите название');
    }
    if (title.length > 300 || series.length > 300) {
      throw ArgumentError('Название: до 300 знаков');
    }
  }

  /// Writes several cards at once, each changed as it is by now; cards that
  /// are gone are skipped.
  Future<void> editAll(
    Map<String, Map<String, dynamic> Function(LibraryItem)> changes,
  ) => _update(changes.keys, (item) => changes[item.id]!(item));

  Future<void> _update(
    Iterable<String> ids,
    Map<String, dynamic> Function(LibraryItem) change,
  ) async {
    final selected = ids.toSet();
    await repository.mutate((cards) async {
      for (final id in selected) {
        final card = cards[id];
        if (card == null) continue;
        cards[id] = LibraryEntry(
          personalLibraryItem(id, card.item.mediaType, {
            ...card.item.values,
            ...change(card.item),
          }),
        );
      }
    });
    await loadCached();
  }

  /// Writes [change] of card [id] as it is now; nothing when it is gone.
  Future<LibraryItem?> edit(
    String id,
    Map<String, dynamic> Function(LibraryItem) change,
  ) async {
    await _update([id], change);
    return byId(id)?.item;
  }

  /// A finished work gets today as its end date unless it has one; watching
  /// a finished work again is counted by [rewatch]. Returns the values the
  /// cards had, for [undoStatus].
  Future<Map<String, Map<String, dynamic>>> setStatus(
    Iterable<String> ids,
    String status,
  ) async {
    final before = <String, Map<String, dynamic>>{};
    await _update(ids, (item) {
      final today = _today();
      final changes = {
        'status': status,
        if (status == 'finished' &&
            '${item.value('endDate') ?? ''}'.trim().isEmpty)
          'endDate': today,
        // Watched: every episode of it.
        if (status == 'finished' && item.mediaType != 'movie')
          if (num.tryParse('${item.value('total') ?? ''}') case final total?
              when total > 0)
            'progress': total,
        if (status != mediaPlannedStatus &&
            status != mediaUnwatchedStatus &&
            '${item.value('startDate') ?? ''}'.trim().isEmpty)
          'startDate': item.value('endDate') ?? today,
        // Not watched: nothing of it is.
        if (status == mediaUnwatchedStatus) ...{
          'progress': null,
          mediaWatchedEpisodesKey: null,
          'startDate': null,
          'endDate': null,
        },
      };
      before[item.id] = {for (final key in changes.keys) key: item.values[key]};
      return changes;
    });
    return before;
  }

  /// Takes back [setStatus]; what was changed after it stays.
  Future<void> undoStatus(Map<String, Map<String, dynamic>> before) =>
      _update(before.keys, (item) => before[item.id]!);

  /// Watched once more: the counter grows and the latest date moves.
  Future<void> rewatch(String id) => _update([id], (item) {
    final previous = '${item.value('endDate') ?? ''}'.trim();
    final dates = [
      ...metadataStrings(item.values['pepehub_previous_end_dates']),
      if (previous.isNotEmpty) previous,
    ];
    return {
      'status': 'finished',
      'rereadCount': libraryRereads(item) + 1,
      'endDate': _today(),
      'pepehub_previous_end_dates': dates,
    };
  });

  /// Your rating of several cards at once; null clears it.
  Future<void> setRating(Iterable<String> ids, num? rating) =>
      _update(ids, (_) => {'rating': rating});

  /// The rating of a whole series, kept in every card of its cycle; null
  /// clears it. Ratings of its seasons stay.
  Future<void> setCycleRating(String key, num? rating) => _update([
    for (final e in cycle(key)) e.item.id,
  ], (_) => {mediaSeriesRatingKey: rating});

  /// [watched] are the watched episodes of season [id]: its count, ticked
  /// numbers and outcome follow. [seen] are the ones the screen showed as
  /// watched: only the difference is applied, so a tick made meanwhile
  /// stays. Returns the change, for «Вернуть».
  Future<MediaEpisodeEdit?> markEpisodes(
    String id,
    Set<int> watched, {
    Set<int>? seen,
    DateTime? now,
  }) => _episodes(id, now, (item) {
    if (seen == null) return watched;
    return mediaWatchedEpisodeSet(
      item,
      now: now,
    ).union(watched.difference(seen)).difference(seen.difference(watched));
  });

  /// Ticks the next episode of season [id]; null when there is none.
  Future<MediaEpisodeEdit?> addEpisode(String id, {DateTime? now}) =>
      _episodes(id, now, (item) {
        final next = mediaNextEpisode(item, now: now);
        return next == null
            ? null
            : {...mediaWatchedEpisodeSet(item, now: now), next};
      });

  Future<MediaEpisodeEdit?> _episodes(
    String id,
    DateTime? now,
    Set<int>? Function(LibraryItem) watched,
  ) async {
    MediaEpisodeEdit? edit;
    await _update([id], (item) {
      final next = watched(item);
      if (next == null) return const {};
      final changes = mediaEpisodeChanges(item, next, now: now);
      final had = mediaWatchedEpisodeSet(item, now: now);
      edit = MediaEpisodeEdit(
        before: {for (final key in changes.keys) key: item.values[key]},
        after: changes,
        added: next.difference(had),
        removed: had.difference(next),
      );
      return changes;
    });
    return edit;
  }

  /// Takes back [edit] of season [id]. Episodes ticked after it and
  /// everything else changed since stay.
  Future<void> undoEpisodes(String id, MediaEpisodeEdit edit) =>
      _update([id], (item) {
        final untouched = edit.after.entries.every(
          (e) => _sameField(e.key, e.value, item.values[e.key]),
        );
        if (untouched) return edit.before;
        return mediaEpisodeChanges(
          item,
          mediaWatchedEpisodeSet(item)
              .difference(edit.added)
              .union(edit.removed),
        );
      });

  /// Pins cards to the top of the list or unpins them. A series or a
  /// franchise is pinned through all its cards.
  Future<void> setPinned(Iterable<String> ids, bool value) =>
      _update(ids, (_) => {mediaPinnedKey: value ? true : null});

  /// The cards pinned with [item]: a season pins its whole series.
  List<String> pinGroup(LibraryItem item) =>
      '${item.value('series') ?? ''}'.trim().isEmpty
      ? [item.id]
      : [for (final e in cycle(librarySeriesKey(item))) e.item.id];

  Future<void> delete(Iterable<String> ids) => _update(ids, (_) {
    return {'pepehub_deleted_at': DateTime.now().toUtc().toIso8601String()};
  });

  Future<void> restore(Iterable<String> ids) =>
      _update(ids, (_) => {'pepehub_deleted_at': null});

  /// Removes cards for good, with covers no other card uses.
  Future<void> purge(Iterable<String> ids) async {
    final selected = ids.toSet();
    final covers = <String>{};
    await repository.mutate((cards) async {
      for (final id in selected) {
        final card = cards.remove(id);
        if (card != null) {
          final hash = coverHash(card.item);
          if (hash != null) covers.add(hash);
        }
      }
      final used = {for (final card in cards.values) ?coverHash(card.item)};
      covers.removeAll(used);
    });
    for (final id in selected) {
      await local.db.customStatement('DELETE FROM metadata WHERE key=?', [
        '$_linkPrefix$id',
      ]);
    }
    for (final hash in covers) {
      await this.covers?.discardCached(hash);
    }
    await loadCached();
  }

  /// Cards of one cycle, seasons in order.
  List<LibraryEntry> cycle(String key) => _cycles[key] ?? const [];

  Map<String, List<LibraryEntry>> get _cycles => _cycleIndex ??= {
    for (final group in groupLibrarySeries([
      for (final e in _entries)
        if (!isLibraryDeleted(e.item)) e,
    ]))
      group.key: List.unmodifiable(group.entries),
  };

  /// Series and other cycles of the library, by name.
  List<MediaCycle> get cycles =>
      [for (final key in _cycles.keys) ?cycleByKey(key)]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  MediaCycle? cycleByKey(String key) {
    final parts = cycle(key);
    if (parts.isEmpty) return null;
    final first = parts.first.item;
    final name = '${first.value('series') ?? ''}'.trim();
    return name.isEmpty ? null : MediaCycle(key, name, first.mediaType, parts);
  }

  /// What every season of a cycle shares: its type, name and ID, creators,
  /// genres, original title, country and cover. A new season starts with
  /// these; the newest card that has a value supplies it.
  Map<String, dynamic> cycleDefaults(String key) {
    final parts = cycle(key);
    if (parts.isEmpty) return const {};
    final newest = [...parts]
      ..sort((a, b) => b.item.modifiedAt.compareTo(a.item.modifiedAt));
    Object? shared(Object? Function(LibraryItem) read) {
      for (final entry in newest) {
        final value = read(entry.item);
        if (value is List
            ? value.isNotEmpty
            : '${value ?? ''}'.trim().isNotEmpty) {
          return value;
        }
      }
      return null;
    }

    final first = parts.first.item;
    return {
      'series': '${first.value('series')}'.trim(),
      'pepehub_series_id': first.values['pepehub_series_id'],
      'author': shared((item) => item.value('author')) ?? <String>[],
      'genre': shared((item) => item.value('genre')) ?? <String>[],
      'originalTitle': ?shared((item) => item.values['originalTitle']),
      'country': ?shared((item) => item.values['country']),
      'cover': ?shared((item) => item.value('cover')),
      'pepehub_franchise': ?newest
          .where((e) => mediaFranchiseId(e.item) != null)
          .firstOrNull
          ?.item
          .values['pepehub_franchise'],
    };
  }

  /// Shared details of a whole cycle, written into every season at once:
  /// a series is described once. A new [type] is that of the cycle's
  /// seasons; a film among them stays a film.
  Future<void> updateCycle(
    String key, {
    required String type,
    required Map<String, dynamic> values,
  }) async {
    final parts = cycle(key);
    if (parts.isEmpty) return;
    final ids = {for (final e in parts) e.item.id};
    final from = parts.first.item.mediaType;
    final name = '${values['series'] ?? ''}'.trim();
    if (name.isEmpty || name.length > 300) {
      throw ArgumentError('Название: от 1 до 300 знаков');
    }
    if (!mediaLibraryTypes.containsKey(type)) {
      throw ArgumentError('Неизвестный тип: $type');
    }
    await repository.mutate((cards) async {
      for (final id in ids) {
        final card = cards[id];
        if (card == null) continue;
        final own = card.item.mediaType == from ? type : card.item.mediaType;
        cards[id] = LibraryEntry(
          personalLibraryItem(id, own, {
            ...card.item.values,
            ...values,
            'unit': mediaUnit(own),
          }),
        );
      }
    });
    await loadCached();
  }

  /// Puts cards into a franchise — `{'id', 'name'}` — or takes them out of
  /// it (null). A franchise groups several series and films: «Декстер»
  /// and «Декстер: Новая кровь».
  Future<void> setFranchise(
    Iterable<String> ids,
    Map<String, String>? franchise,
  ) => _update(ids, (_) => {'pepehub_franchise': franchise});

  /// Every card of the franchise [id], the deleted ones aside.
  List<LibraryEntry> franchise(String id) => [
    for (final e in _entries)
      if (!isLibraryDeleted(e.item) && mediaFranchiseId(e.item) == id) e,
  ];

  /// Franchises of the library: ID to name.
  Map<String, String> get franchises => {
    for (final e in _entries)
      if (!isLibraryDeleted(e.item))
        ?mediaFranchiseId(e.item): mediaFranchiseName(e.item),
  };

  /// Values of their own for several cards, and new cards, in one write:
  /// the seasons of a series filled from an online catalog.
  Future<void> updateParts(
    Map<String, Map<String, dynamic>> byId, {
    List<LibraryItem> added = const [],
  }) async {
    if (byId.isEmpty && added.isEmpty) return;
    await repository.mutate((cards) async {
      for (final entry in byId.entries) {
        final card = cards[entry.key];
        if (card == null) continue;
        final values = {...card.item.values, ...entry.value};
        _check(card.item.mediaType, values);
        cards[entry.key] = LibraryEntry(
          personalLibraryItem(entry.key, card.item.mediaType, values),
        );
      }
      for (final item in added) {
        final values = {
          ...item.values,
          'pepehub_added_at':
              item.values['pepehub_added_at'] ??
              DateTime.now().toUtc().toIso8601String(),
        };
        _check(item.mediaType, values);
        cards[item.id] = LibraryEntry(
          personalLibraryItem(item.id, item.mediaType, values),
        );
      }
    });
    await loadCached();
  }

  // --- links to media files on this device ---------------------------------

  static const _linkPrefix = mediaLinkPrefix;

  /// Video item (and season) whose files this card was made from. Device
  /// local: another device has other files and other IDs.
  Future<MediaLibraryLink?> link(String cardId) async {
    final raw = await local.meta('$_linkPrefix$cardId');
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map;
      return MediaLibraryLink(
        data['item'] as String,
        season: data['season'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> setLink(String cardId, MediaLibraryLink link) => local.setMeta(
    '$_linkPrefix$cardId',
    jsonEncode({'item': link.itemId, 'season': ?link.season}),
  );

  /// Card IDs linked to each video item, for «В библиотеке» marks.
  Future<Map<String, Set<String>>> linksByItem() async {
    final rows = await local.metadataPrefixes([_linkPrefix]);
    final result = <String, Set<String>>{};
    for (final row in rows.entries) {
      try {
        final item = (jsonDecode(row.value) as Map)['item'] as String;
        final id = row.key.substring(_linkPrefix.length);
        if (_byId[id] case final card? when !isLibraryDeleted(card.item)) {
          (result[item] ??= {}).add(id);
        }
      } catch (_) {
        // A damaged link only loses the shortcut.
      }
    }
    return result;
  }

  static String _today() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _disposed = true;
    folderStorage.dispose();
    super.dispose();
  }
}

class MediaLibraryLink {
  final String itemId;

  /// Module of the season inside the item («Сезон 2»), if the card is one.
  final String? season;
  const MediaLibraryLink(this.itemId, {this.season});
}

/// A series (or a cycle of films or courses) in the library.
class MediaCycle {
  final String key, name, type;
  final List<LibraryEntry> entries;
  const MediaCycle(this.key, this.name, this.type, this.entries);

  /// Season numbers of its cards.
  Set<num> get parts => {
    for (final e in entries)
      ?num.tryParse('${e.item.value('seriesIndex') ?? ''}'),
  };

  /// The card of season [index], if the cycle has one.
  LibraryEntry? part(num index) => entries
      .where(
        (e) => num.tryParse('${e.item.value('seriesIndex') ?? ''}') == index,
      )
      .firstOrNull;
}

/// The franchise a card belongs to: several series and films under one
/// name. Null outside one.
String? mediaFranchiseId(LibraryItem item) {
  final value = item.values['pepehub_franchise'];
  return value is Map && value['id'] is String && value['id'] != ''
      ? value['id'] as String
      : null;
}

String mediaFranchiseName(LibraryItem item) {
  final value = item.values['pepehub_franchise'];
  return value is Map ? '${value['name'] ?? ''}'.trim() : '';
}

/// «Декстер: Новая кровь» → «декстер»: what titles of one franchise share.
String mediaFranchiseStem(String title) => title
    .split(RegExp(r'\s*[:(\[—–]\s*|\s+-\s+|\.\s+'))
    .first
    .trim()
    .toLowerCase();
