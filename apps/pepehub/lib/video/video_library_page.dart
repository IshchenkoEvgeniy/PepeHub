import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../ui/dialogs.dart';

import '../media/audio_controller.dart';
import '../ui/pepe_widgets.dart';
import '../ui/shelf_components.dart';
import 'models.dart';
import 'video_import.dart';
import 'video_player_page.dart';
import 'video_repository.dart';
import 'video_statistics_page.dart';
import 'media_statistics_page.dart';
import 'video_folder_sync.dart';
import 'video_folder_dialog.dart';
import 'video_session.dart';
import 'video_discovery.dart' show videoFolderSection;
import 'video_discovery_page.dart';
import 'video_discovery_scan.dart';
import 'video_playlists.dart';
import 'video_thumbnails.dart';
import 'video_auto_discovery.dart';
import 'video_course_page.dart';
import 'video_media_actions.dart';
import 'video_media_views.dart';
import 'video_covers.dart';
import 'video_media_status.dart';
import 'video_media_tools.dart';
import 'media_cover_frames.dart';
import 'media_library.dart';
import 'media_library_import.dart';
import 'media_library_page.dart';
import 'media_series_dialog.dart';
import 'media_work_page.dart';
import '../audio/audio_import.dart' show naturalAudioOrder;
import '../vocabulary/vocabulary_page.dart';
import '../vocabulary/vocabulary_repository.dart';
import '../music/music_browse.dart';
import '../music/music_catalog.dart';
import '../music/music_statistics_page.dart';
import '../music/music_tags.dart';
import '../diagnostics/user_message.dart';

class VideoLibraryPage extends StatefulWidget {
  final VideoRepository repository;
  final ShelfNavigation navigation;
  final AudioController? audio;
  final VideoFilePicker chooseFiles;
  final VideoDiscoveryScanner discoveryScanner;
  final VideoSourceChecker sourceChecker;
  final VideoThumbnails? thumbnails;
  final VideoFileDeleter deleter;
  final VideoCovers? covers;

  /// Watched works and the «Хочу посмотреть» list; without it the page
  /// shows files only.
  final MediaLibrary? mediaLibrary;

  /// The «Музыка» section: songs by folder, artist and album. Otherwise the
  /// page is «Медиа» and shows videos and courses.
  final bool music;

  /// Reads the tags of songs for artists and albums; tests replace it.
  final Future<MusicTags?> Function(VideoLesson) readTags;
  const VideoLibraryPage({
    super.key,
    required this.repository,
    required this.navigation,
    this.audio,
    this.chooseFiles = pickVideoFiles,
    this.discoveryScanner = const PlatformVideoDiscoveryScanner(),
    this.sourceChecker = const PlatformVideoSourceChecker(),
    this.thumbnails,
    this.deleter = const PlatformVideoFileDeleter(),
    this.covers,
    this.mediaLibrary,
    this.music = false,
    this.readTags = readLessonTags,
  });
  @override
  State<VideoLibraryPage> createState() => _VideoLibraryPageState();
}

/// Orders of the media list, saved between launches.
const videoSortLabels = {
  'recent': 'Недавно смотрели',
  'added': 'Недавно добавленные',
  'added-old': 'Давно добавленные',
  'title': 'По названию А–Я',
  'title-desc': 'По названию Я–А',
  'duration': 'Сначала длинные',
};

class _VideoLibraryPageState extends State<VideoLibraryPage> {
  List<VideoItem> items = [];
  List<VideoLesson> lessons = [];
  Map<String, VideoProgress> progress = {};
  List<VideoPlaylist> playlists = [];
  bool loading = true, busy = false, favorites = false;
  String query = '', mediaFilter = 'video';

  /// `list`, `folders`, `playlists` or `courses`; music has `artists` and
  /// `albums` instead of folders and courses.
  String groupBy = 'list';

  String get _grouping => groupBy;

  /// Where the grouping is remembered: each section keeps its own.
  String get _groupingKey => widget.music ? 'music-grouping' : 'media-grouping';

  /// Tags of the songs read from their files, by lesson ID (music only).
  Map<String, MusicTags?> _tags = {};
  MusicTagScanner? _scanner;

  /// Songs with artist and album, rebuilt when lessons or tags change.
  List<MusicTrack>? _tracks;
  List<MusicTrack> get _musicTracks => _tracks ??= [
    for (final item in items)
      for (final lesson in _byItem[item.id] ?? const <VideoLesson>[])
        if (lesson.isAudio) MusicTrack.of(lesson, item, _tags[lesson.id]),
  ];

  /// A key of [videoSortLabels].
  String sortBy = 'recent';

  /// A key of [videoViewLabels].
  String view = 'list';

  /// Keys of [videoStatusLabels] and [videoLengthLabels].
  String statusFilter = 'all', lengthFilter = 'all';

  /// [VideoContinueEntry.hideKey]s the user took off the shelf.
  Set<String> hiddenContinue = {};
  VideoCovers get _covers => widget.covers ?? VideoCovers.instance;

  /// Selected items; selection mode while not empty.
  final selected = <String>{};

  /// Files chosen one by one in the plain list, by lesson ID.
  final selectedFiles = <String>{};
  void _clearSelection() {
    selected.clear();
    selectedFiles.clear();
  }

  Map<String, VideoLearningState> learning = {};
  bool get selecting => selected.isNotEmpty || selectedFiles.isNotEmpty;
  Map<String, List<VideoLesson>> _byItem = {};
  bool _filterLoaded = false;
  String? error;
  int _request = 0;
  bool _background = false;
  late final AppLifecycleListener _lifecycle;

  /// `files`, `library` or `planned`.
  String tab = 'files';
  final _libraryView = GlobalKey<MediaLibraryViewState>(),
      _plannedView = GlobalKey<MediaLibraryViewState>();
  @override
  void initState() {
    super.initState();
    widget.repository.repository.externalChanges.addListener(_load);
    widget.mediaLibrary?.videoFiles ??= MediaVideoFiles(widget.repository);
    _lifecycle = AppLifecycleListener(onResume: _upkeep);
    if (!widget.music) widget.thumbnails?.onUnreadable = _unreadable;
    _load().then((_) => _upkeep());
  }

  /// Files that did not open, hidden from the list; see [_BrokenRow].
  List<VideoLesson> _broken = const [];
  Timer? _brokenReload;

  /// A preview found a file no decoder opens: it leaves the list.
  void _unreadable(VideoLesson lesson) {
    unawaited(
      widget.repository
          .markUnplayable(lesson)
          .then((_) {
            _brokenReload?.cancel();
            _brokenReload = Timer(const Duration(seconds: 2), () {
              if (mounted) _load();
            });
          })
          .catchError((Object _) {}),
    );
  }

  Timer? _searchDelay;

  /// A large list is rebuilt when the typing pauses, not on every letter.
  void _search(String value) {
    _searchDelay?.cancel();
    void apply() {
      if (mounted) setState(() => query = value.trim());
    }

    if (lessons.length < 1000) return apply();
    _searchDelay = Timer(const Duration(milliseconds: 200), apply);
  }

  @override
  void dispose() {
    _searchDelay?.cancel();
    _brokenReload?.cancel();
    if (widget.thumbnails?.onUnreadable == _unreadable) {
      widget.thumbnails?.onUnreadable = null;
    }
    _lifecycle.dispose();
    _scanner?.dispose();
    widget.repository.repository.externalChanges.removeListener(_load);
    super.dispose();
  }

  /// Music: the tags read before, then the files not read yet, in the
  /// background. Artists and albums fill in as batches arrive.
  Future<void> _readTags() async {
    if (!widget.music || !mounted) return;
    final scanner = _scanner ??= MusicTagScanner(
      MusicTagCache(widget.repository.repository),
      read: widget.readTags,
    );
    final songs = [
      for (final lesson in lessons)
        if (lesson.isAudio) lesson,
    ];
    try {
      final known = await scanner.cache.load(songs);
      if (!mounted) return;
      setState(() {
        _tags = known;
        _tracks = null;
      });
      await scanner.scan(
        songs,
        known,
        onBatch: (read) {
          if (!mounted) return;
          setState(() {
            _tags = {..._tags, ...read};
            _tracks = null;
          });
        },
      );
    } catch (_) {
      // Tags are optional: songs keep their folder and file names.
    }
  }

  /// Plays songs of an artist or an album as one queue.
  Future<void> _playTracks(
    List<MusicTrack> tracks,
    int index, {
    required String id,
    required String title,
  }) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => VideoPlayerPage(
          repository: widget.repository,
          // Songs keep their own progress and statistics in their folders.
          item: VideoItem(id: id, title: title, kind: VideoItemKind.course),
          lessons: [for (final track in tracks) track.lesson],
          initialIndex: index,
          beforePlaying: widget.audio?.pause,
        ),
      ),
    );
    if (mounted) await _load();
  }

  /// Files added in one section that belong to the other: says where they
  /// went, with a way there.
  void _addedElsewhere(bool audio) {
    if (audio == widget.music || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const ValueKey('media-added-elsewhere'),
          persist: false,
          content: Text(
            audio
                ? 'Музыка добавлена в раздел «Музыка»'
                : 'Видео добавлено в раздел «Медиа»',
          ),
          action: SnackBarAction(
            label: 'Открыть',
            onPressed: () => widget.navigation.onSelect(
              audio ? PepeSection.music : PepeSection.video,
            ),
          ),
        ),
      );
  }

  /// Hides deleted files and, when turned on, adds new videos by itself.
  /// Runs on opening and on returning to the app; errors stay quiet.
  Future<void> _upkeep() async {
    if (_background || !mounted) return;
    _background = true;
    try {
      try {
        final changed = await VideoAutoDiscovery.checkSources(
          widget.repository,
          widget.sourceChecker,
        );
        if (changed > 0 && mounted) await _load();
      } catch (_) {
        /* The next opening checks again. */
      }
      // Automatic search looks for videos: «Медиа» runs it.
      if (!mounted || widget.music) return;
      final found = await VideoAutoDiscovery.search(
        widget.repository,
        widget.discoveryScanner,
      );
      if (found == null || found.files == 0 || !mounted) return;
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Автопоиск добавил видео: ${found.files} '
              '(${found.groups == 1 ? 'в одну группу' : 'групп: ${found.groups}'})',
            ),
          ),
        );
    } catch (_) {
      /* Background search reports nothing; the search page shows errors. */
    } finally {
      _background = false;
    }
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      if (!_filterLoaded) {
        mediaFilter = widget.music ? 'music' : 'video';
        final savedTab = await widget.repository.repository.meta('media-tab');
        if (!widget.music &&
            widget.mediaLibrary != null &&
            const ['library', 'planned'].contains(savedTab)) {
          tab = savedTab!;
        }
        final savedGroup = await widget.repository.repository.meta(
          _groupingKey,
        );
        if ((widget.music
                ? const ['artists', 'albums', 'playlists']
                : const ['folders', 'playlists', 'courses'])
            .contains(savedGroup)) {
          groupBy = savedGroup!;
        }
        final savedSort = await widget.repository.repository.meta('media-sort');
        if (videoSortLabels.containsKey(savedSort)) sortBy = savedSort!;
        final savedView = await widget.repository.repository.meta('media-view');
        if (videoViewLabels.containsKey(savedView)) view = savedView!;
        final meta = widget.repository.repository;
        final savedStatus = await meta.meta('media-status-filter');
        if (videoStatusLabels.containsKey(savedStatus)) {
          statusFilter = savedStatus!;
        }
        final savedLength = await meta.meta('media-length-filter');
        if (videoLengthLabels.containsKey(savedLength)) {
          lengthFilter = savedLength!;
        }
        try {
          final hidden = jsonDecode(await meta.meta('continue-hidden') ?? '[]');
          hiddenContinue = {
            for (final key in hidden as List)
              if (key is String) key,
          };
        } catch (_) {
          hiddenContinue = {};
        }
        try {
          await _covers.ready();
        } catch (_) {
          // Without the app folder own covers are not shown.
        }
        _filterLoaded = true;
      }
      final nextItems = await widget.repository.items();
      // Deleted files are not listed; an item without files disappears.
      final nextLessons = await widget.repository.lessons(hideMissing: true);
      final nextProgress = await widget.repository.allProgress();
      final nextPlaylists = await widget.repository.playlists();
      final nextLearning = await widget.repository.allLearningStates();
      final unplayable = await widget.repository.unplayable(nextLessons);
      if (!mounted || request != _request) return;
      final byItem = <String, List<VideoLesson>>{};
      final broken = <VideoLesson>[];
      for (final lesson in nextLessons) {
        if (unplayable.contains(lesson.id)) {
          broken.add(lesson);
        } else {
          (byItem[lesson.itemId] ??= []).add(lesson);
        }
      }
      setState(() {
        items = nextItems;
        lessons = nextLessons;
        _byItem = byItem;
        _broken = broken;
        playlists = nextPlaylists;
        progress = nextProgress;
        learning = nextLearning;
        selected.retainAll({for (final item in nextItems) item.id});
        selectedFiles.retainAll({for (final lesson in nextLessons) lesson.id});
        loading = false;
        error = null;
        _tracks = null;
      });
      unawaited(_readTags());
    } catch (e) {
      if (mounted && request == _request) {
        setState(() {
          loading = false;
          error = 'Не удалось открыть медиатеку: ${describeError(e)}';
        });
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(e))));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _pick(bool folder) => _run(() async {
    final selection = await widget.chooseFiles(folder: folder);
    if (selection == null || !mounted) return;
    final existing = selection.root == null
        ? null
        : (await widget.repository.items())
              .where((item) => item.root == selection.root)
              .firstOrNull;
    if (!mounted) return;
    if (existing != null) {
      if (!mounted) return;
      final session = VideoSessionScope.read(context);
      if (session?.item?.id == existing.id) await session!.close();
      final preview = await previewVideoFolder(
        widget.repository,
        existing,
        selection,
      );
      if (!mounted) return;
      await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => VideoFolderRefreshDialog(preview: preview),
      );
      if (mounted) await _load();
      return;
    }
    if (selection.sources.isEmpty) {
      throw StateError('В выбранной папке нет поддерживаемых видео или аудио');
    }
    final confirmed = await showDialog<VideoImportSelection>(
      context: context,
      builder: (_) => _VideoImportDialog(selection: selection),
    );
    if (confirmed == null) return;
    await widget.repository.addSources(
      title: confirmed.title,
      sources: confirmed.sources,
      root: confirmed.root,
      course: confirmed.course,
    );
    await _load();
    // A mixed folder shows in both sections; only one of a kind goes away.
    if (confirmed.sources.every((source) => source.isAudio)) {
      _addedElsewhere(true);
    } else if (confirmed.sources.every((source) => !source.isAudio)) {
      _addedElsewhere(false);
    }
  });

  Future<void> _addLink() => _run(() async {
    final draft = await showDialog<VideoSourceDraft>(
      context: context,
      builder: (_) => const _VideoLinkDialog(),
    );
    if (draft == null) return;
    await widget.repository.addSources(title: draft.title, sources: [draft]);
    await _load();
    _addedElsewhere(draft.isAudio);
  });

  VideoProgress? _recent(VideoItem item) {
    VideoProgress? recent;
    for (final lesson in _sectionLessons(item)) {
      final saved = progress[lesson.id];
      if (saved != null &&
          saved.mediaVersion == lesson.mediaVersion &&
          (recent == null || saved.updatedAt.isAfter(recent.updatedAt))) {
        recent = saved;
      }
    }
    return recent;
  }

  // Lessons are indexed by item once per load: the list stays linear in
  // size with thousands of videos.
  Iterable<VideoLesson> _sectionLessons(VideoItem item) =>
      (_byItem[item.id] ?? const <VideoLesson>[]).where(
        (lesson) => lesson.isAudio == (mediaFilter == 'music'),
      );

  Future<void> _discover() async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => VideoDiscoveryPage(
          repository: widget.repository,
          scanner: widget.discoveryScanner,
        ),
      ),
    );
    if (!mounted) return;
    await _load();
  }

  Future<void> _setGroupBy(String value) async {
    setState(() => groupBy = value);
    await widget.repository.repository.setMeta(_groupingKey, value);
  }

  Future<void> _setSortBy(String value) async {
    setState(() => sortBy = value);
    await widget.repository.repository.setMeta('media-sort', value);
  }

  Future<void> _setFilter(String value) async {
    final [kind, key] = value.split(':');
    setState(() {
      if (kind == 'status') statusFilter = key;
      if (kind == 'length') lengthFilter = key;
    });
    await widget.repository.repository.setMeta(
      kind == 'status' ? 'media-status-filter' : 'media-length-filter',
      key,
    );
  }

  int _total(VideoItem item) =>
      _sectionLessons(item)
          .fold(0, (sum, lesson) => sum + (lesson.durationMs ?? 0));

  bool _isNew(VideoItem item) {
    if (item.newLessons.isEmpty) return false;
    // A big folder found at once marks hundreds of files.
    final marked = item.newLessons.toSet();
    return _sectionLessons(item).any((l) => marked.contains(l.id));
  }

  bool _passes(VideoItem item) {
    if (!videoLengthMatches(lengthFilter, _total(item))) return false;
    if (mediaFilter == 'music') return true;
    return switch (statusFilter) {
      'new' => _isNew(item),
      'fresh' || 'started' || 'done' =>
        videoItemState(_sectionLessons(item), progress, learning).name ==
            statusFilter,
      _ => true,
    };
  }

  Future<void> _hideContinue(VideoContinueEntry entry) async {
    final next = [...hiddenContinue, entry.hideKey];
    setState(() => hiddenContinue = next.toSet());
    await widget.repository.repository.setMeta(
      'continue-hidden',
      jsonEncode(next.length > 200 ? next.sublist(next.length - 200) : next),
    );
  }

  Future<void> _continue(VideoContinueEntry entry) => _run(() async {
    final own = _sectionLessons(entry.item).toList();
    final index = own.indexWhere((lesson) => lesson.id == entry.lesson.id);
    if (index < 0) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => VideoPlayerPage(
          repository: widget.repository,
          item: entry.item,
          lessons: own,
          initialIndex: index,
          beforePlaying: widget.audio?.pause,
        ),
      ),
    );
    if (entry.item.newLessons.isNotEmpty) {
      await widget.repository.clearNew(entry.item.id);
    }
    if (mounted) await _load();
    unawaited(_offerLibrary(entry.item));
  });

  Widget _continueShelf(
    BuildContext context,
    List<VideoContinueEntry> entries,
  ) {
    final palette = ShelfPalette.of(context);
    final text = MediaQuery.textScalerOf(context).scale(1);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Продолжить просмотр',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 176 * 9 / 16 + 52 * text,
            child: ListView.separated(
              key: const ValueKey('continue-shelf'),
              scrollDirection: Axis.horizontal,
              itemCount: entries.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                final entry = entries[i];
                final duration = entry.lesson.durationMs;
                final position = entry.progress?.positionMs;
                final course = entry.item.kind == VideoItemKind.course;
                return SizedBox(
                  width: 176,
                  child: InkWell(
                    key: ValueKey('continue:${entry.item.id}'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: busy ? null : () => _continue(entry),
                    onLongPress: () async {
                      final hide = await showModalBottomSheet<bool>(
                        context: context,
                        showDragHandle: true,
                        builder: (sheet) => SafeArea(
                          child: ListTile(
                            leading: const Icon(Icons.visibility_off_outlined),
                            title: const Text('Убрать из «Продолжить»'),
                            subtitle: const Text(
                              'Вернётся, когда посмотрите дальше',
                            ),
                            onTap: () => Navigator.pop(sheet, true),
                          ),
                        ),
                      );
                      if (hide == true) await _hideContinue(entry);
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        VideoThumbnail(
                          lesson: entry.lesson,
                          thumbnails: widget.thumbnails,
                          width: 176,
                          image: course ? null : _covers.file(entry.item.cover),
                          label: position == null
                              ? 'Дальше'
                              : duration != null && duration > position
                              ? 'ещё ${pepeTime(duration - position)}'
                              : pepeTime(position),
                        ),
                        if (position != null &&
                            duration != null &&
                            duration > 0)
                          LinearProgressIndicator(
                            value: (position / duration).clamp(0, 1),
                            minHeight: 3,
                          ),
                        const SizedBox(height: 4),
                        Text(
                          entry.item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        if (course)
                          Text(
                            entry.lesson.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.muted,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openTool(String tool) async {
    final music = mediaFilter == 'music';
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => switch (tool) {
          'duplicates' => VideoDuplicatesPage(
            repository: widget.repository,
            deleter: widget.deleter,
            music: music,
          ),
          'storage' => VideoStoragePage(
            repository: widget.repository,
            deleter: widget.deleter,
            music: music,
          ),
          _ => VideoTrashPage(repository: widget.repository),
        },
      ),
    );
    if (mounted) await _load();
  }

  /// The order of [items] is the order they were added.
  int Function(VideoItem, VideoItem) _comparator() {
    int byTitle(VideoItem a, VideoItem b) =>
        naturalAudioOrder(a.title.toLowerCase(), b.title.toLowerCase());
    switch (sortBy) {
      case 'added' || 'added-old':
        final added = {for (var i = 0; i < items.length; i++) items[i].id: i};
        final sign = sortBy == 'added' ? -1 : 1;
        return (a, b) => sign * added[a.id]!.compareTo(added[b.id]!);
      case 'title':
        return byTitle;
      case 'title-desc':
        return (a, b) => byTitle(b, a);
      case 'duration':
        final total = <String, int>{};
        int length(VideoItem item) => total.putIfAbsent(
          item.id,
          () =>
              _sectionLessons(item)
                  .fold(0, (sum, lesson) => sum + (lesson.durationMs ?? 0)),
        );
        return (a, b) {
          final order = length(b).compareTo(length(a));
          return order != 0 ? order : byTitle(a, b);
        };
      default:
        final recent = <String, DateTime?>{};
        return (a, b) {
          final aTime = recent.putIfAbsent(a.id, () => _recent(a)?.updatedAt),
              bTime = recent.putIfAbsent(b.id, () => _recent(b)?.updatedAt);
          if (aTime != null && bTime != null) return bTime.compareTo(aTime);
          if (aTime != null) return -1;
          if (bTime != null) return 1;
          return byTitle(a, b);
        };
    }
  }

  /// The lesson whose frame stands for an item in the list.
  VideoLesson? _cover(VideoItem item) {
    VideoLesson? first;
    for (final lesson in _sectionLessons(item)) {
      if (lesson.available && VideoThumbnails.supports(lesson)) return lesson;
      first ??= lesson;
    }
    return first;
  }

  Future<void> _createPlaylist() => _run(() async {
    final title = await askPlaylistTitle(context);
    if (title == null) return;
    final playlist = await widget.repository.createPlaylist(
      title,
      section: mediaFilter,
    );
    await _load();
    if (mounted) await _openPlaylist(playlist);
  });

  Future<void> _openPlaylist(VideoPlaylist playlist) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => VideoPlaylistPage(
          repository: widget.repository,
          playlist: playlist,
          audio: widget.audio,
        ),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _setView(String value) async {
    setState(() => view = value);
    await widget.repository.repository.setMeta('media-view', value);
  }

  /// Rows of the media list: items, playlists and section headers.
  List<Object> _rows(
    List<VideoItem> visible,
    List<VideoPlaylist> sectionPlaylists,
  ) {
    final grouping = _grouping;
    if (grouping == 'courses') {
      return [
        for (final item in visible)
          if (item.isCourse) item,
      ];
    }
    if (grouping == 'folders') {
      final sections = <String, List<VideoItem>>{};
      for (final item in visible) {
        (sections[_folderOf(item)] ??= []).add(item);
      }
      int rank(String name) => name == 'Ссылки' || name == 'Другие' ? 1 : 0;
      int byName(String a, String b) =>
          naturalAudioOrder(a.toLowerCase(), b.toLowerCase());
      // Folders follow the chosen order too: by name, by total length, or
      // by their first item in that order (the newest, the latest watched).
      final itemOrder = _comparator();
      final total = <String, int>{};
      int length(String name) => total.putIfAbsent(
        name,
        () => sections[name]!.fold(
          0,
          (sum, item) =>
              sum +
              _sectionLessons(item)
                  .fold(0, (sum, lesson) => sum + (lesson.durationMs ?? 0)),
        ),
      );
      final names = sections.keys.toList()
        ..sort((a, b) {
          final order = rank(a).compareTo(rank(b));
          if (order != 0) return order;
          final chosen = switch (sortBy) {
            'title' => byName(a, b),
            'title-desc' => byName(b, a),
            'duration' => length(b).compareTo(length(a)),
            _ => itemOrder(sections[a]!.first, sections[b]!.first),
          };
          return chosen != 0 ? chosen : byName(a, b);
        });
      return [
        for (final name in names) ...[
          _SectionHeader(name, sections[name]!.length, Icons.folder_outlined),
          ...sections[name]!,
        ],
      ];
    }
    if (grouping == 'playlists') {
      final listed = <String>{
        for (final playlist in playlists)
          if (playlist.section == mediaFilter) ...playlist.entries,
      };
      final rest = [
        for (final item in visible)
          if (!_sectionLessons(item).any((l) => listed.contains(l.id))) item,
      ];
      return [
        _SectionHeader(
          'Плейлисты',
          sectionPlaylists.length,
          Icons.playlist_play,
          action: _createPlaylist,
        ),
        ...sectionPlaylists,
        if (rest.isNotEmpty)
          _SectionHeader('Вне плейлистов', rest.length, Icons.inbox_outlined),
        ...rest,
      ];
    }
    if (mediaFilter == 'music') return visible;
    // The plain list shows files, not folders: each video of a folder is a
    // row of its own. Courses stay whole.
    return [
      for (final item in visible)
        if (item.kind == VideoItemKind.course && !item.isCourse)
          for (final (i, lesson) in _sectionLessons(item).indexed)
            _FileRow(item, lesson, i)
        else
          item,
    ];
  }

  Future<void> _openBroken() async {
    final titles = {for (final item in items) item.id: item.title};
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _BrokenFilesPage(
          files: _broken,
          folders: titles,
          restore: (ids) => widget.repository.clearUnplayable(ids),
        ),
      ),
    );
    if (mounted) await _load();
  }

  Widget _fileTile(BuildContext context, _FileRow row) {
    final lesson = row.lesson;
    final saved = progress[lesson.id];
    final watched =
        learning['${lesson.id}:${lesson.mediaVersion}']?.manualCompletedAt !=
        null;
    return VideoMediaTile(
      key: ValueKey('media-file:${lesson.id}'),
      view: view,
      title: lesson.title,
      subtitle: [
        row.item.title,
        if (watched) 'Просмотрено',
        if (!watched &&
            saved?.mediaVersion == lesson.mediaVersion &&
            saved!.positionMs > 0)
          'позиция ${pepeTime(saved.positionMs)}',
        if (!lesson.available) 'Файл недоступен',
      ].join(' · '),
      cover: lesson,
      thumbnails: widget.thumbnails,
      icon: Icons.ondemand_video,
      tag: row.item.newLessons.contains(lesson.id) ? 'Новое' : null,
      badge: lesson.durationMs == null ? null : pepeTime(lesson.durationMs!),
      dimmed: !lesson.available,
      selected: selecting
          ? selected.contains(row.item.id) || selectedFiles.contains(lesson.id)
          : null,
      onTap: busy
          ? null
          : selecting
          ? () => _toggleFile(row)
          : () => _open(row.item, lesson: lesson),
      onLongPress: busy ? null : () => _toggleFile(row),
      trailing: selecting
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: ValueKey('media-file-folder:${lesson.id}'),
                  tooltip: 'Открыть папку «${row.item.title}»',
                  onPressed: busy ? null : () => _open(row.item),
                  icon: const Icon(Icons.folder_open_outlined),
                ),
                // The folder's own actions: to the library, rename, merge…
                PopupMenuButton<String>(
                  key: ValueKey('media-file-menu:${lesson.id}'),
                  tooltip: 'Действия с папкой',
                  enabled: !busy,
                  padding: EdgeInsets.zero,
                  iconColor: ShelfPalette.of(context).muted,
                  onSelected: (action) => _itemAction(action, [row.item]),
                  itemBuilder: (_) => _itemMenu([row.item]),
                ),
              ],
            ),
    );
  }

  String _folderOf(VideoItem item) => videoFolderSection(
    item.folder,
    course: item.kind == VideoItemKind.course,
    root: item.root,
    firstSource: _byItem[item.id]?.firstOrNull?.source,
  );

  /// One file of the plain list; its folder is chosen by the folder's menu.
  void _toggleFile(_FileRow row) => setState(() {
    if (selected.remove(row.item.id)) {
      // Chosen as a whole: now all of it but this file.
      selectedFiles.addAll(_sectionLessons(row.item).map((l) => l.id));
      selectedFiles.remove(row.lesson.id);
    } else if (!selectedFiles.remove(row.lesson.id)) {
      selectedFiles.add(row.lesson.id);
    }
  });

  void _toggle(VideoItem item) => setState(() {
    if (!selected.remove(item.id)) selected.add(item.id);
  });

  List<VideoItem> _chosen(List<VideoItem> visible) => [
    for (final item in visible)
      if (selected.contains(item.id)) item,
  ];

  bool _watched(VideoItem item) {
    final own = _sectionLessons(item).toList();
    return own.isNotEmpty &&
        own.every(
          (lesson) =>
              learning['${lesson.id}:${lesson.mediaVersion}']
                  ?.manualCompletedAt !=
              null,
        );
  }

  String _what(List<VideoItem> chosen) {
    final music = mediaFilter == 'music';
    if (chosen.length == 1) return '«${chosen.single.title}»';
    // Music folders are playlists; video folders are named «курсы» only
    // when the user marked them so.
    final groups = chosen
        .where((i) => music ? i.kind == VideoItemKind.course : i.isCourse)
        .length;
    if (groups == chosen.length) {
      return mediaCount(chosen.length, music: music, courses: true);
    }
    return chosen.every((i) => i.kind == VideoItemKind.video)
        ? mediaCount(chosen.length, music: music)
        : '${chosen.length} медиа';
  }

  /// One action for one item (its menu) or for the selection: whole items
  /// and [single] files.
  Future<void> _itemAction(
    String action,
    List<VideoItem> chosen, {
    List<VideoLesson> single = const [],
  }) async {
    if (chosen.isEmpty && single.isEmpty) return;
    final files = [
      for (final item in chosen) ..._sectionLessons(item),
      ...single,
    ];
    final what = single.isEmpty
        ? _what(chosen)
        : files.length == 1
        ? '«${files.single.title}»'
        : mediaCount(files.length, music: mediaFilter == 'music');
    switch (action) {
      case 'rename':
        final item = chosen.single;
        final title = await askMediaTitle(
          context,
          title: 'Переименовать',
          initial: item.title,
        );
        if (title == null || !mounted) return;
        await _run(() async {
          await widget.repository.renameItem(item.id, title);
          // A single video's file carries the same name in the player.
          final own = _sectionLessons(item).toList();
          if (item.kind == VideoItemKind.video && own.length == 1) {
            await widget.repository.renameLesson(own.single.id, title);
          }
          await _load();
        });
      case 'details':
        await showMediaDetails(
          context,
          widget.repository,
          title: single.isEmpty && chosen.length == 1
              ? chosen.single.title
              : what,
          lessons: files,
          progress: progress,
        );
      case 'playlist':
        await addLessonsToPlaylist(context, widget.repository, files);
        if (mounted) setState(_clearSelection);
        if (mounted) await _load();
      case 'favorite' || 'unfavorite':
        await _run(() async {
          for (final item in chosen) {
            await widget.repository.setFavorite(item, action == 'favorite');
          }
          _clearSelection();
          await _load();
        });
      case 'watched' || 'unwatched':
        await _run(() async {
          final changed = await setLessonsWatched(
            widget.repository,
            files,
            action == 'watched',
          );
          _clearSelection();
          await _load();
          if (mounted && changed > 0) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text(
                    action == 'watched'
                        ? 'Отмечено просмотренным: $what'
                        : 'Отметка снята: $what',
                  ),
                ),
              );
          }
        });
      case 'course' || 'uncourse':
        final course = action == 'course';
        await _run(() async {
          for (final item in chosen) {
            await widget.repository.setCourse(item.id, course);
          }
          _clearSelection();
          await _load();
          if (mounted) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text(
                    course
                        ? 'Добавлено в «Курсы»: $what'
                        : 'Убрано из «Курсов»: $what',
                  ),
                ),
              );
          }
        });
      case 'merge':
        final title = await askMediaTitle(
          context,
          title: 'Объединить в одну подборку',
          initial: chosen.first.title,
        );
        if (title == null || !mounted) return;
        await _run(() async {
          await widget.repository.mergeIntoCourse(
            title: title,
            itemIds: [for (final item in chosen) item.id],
          );
          _clearSelection();
          await _load();
          if (mounted) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text('Подборка «$title»: файлов ${files.length}'),
                ),
              );
          }
        });
      case 'to-library' || 'to-planned':
        await _toLibrary(chosen.single, planned: action == 'to-planned');
      case 'select':
        setState(() => selected.add(chosen.single.id));
      case 'cover':
        if (await chooseMediaCover(
              context,
              widget.repository,
              chosen.single,
              covers: _covers,
            ) &&
            mounted) {
          await _load();
        }
      case 'skip':
        final item = chosen.single;
        final current = await widget.repository.skipSettings(item.id);
        if (!mounted) return;
        final value = await askSkipSettings(
          context,
          introMs: current.introMs,
          outroMs: current.outroMs,
        );
        if (value == null) return;
        await _run(
          () => widget.repository.saveSkipSettings(
            item.id,
            introMs: value.introMs,
            outroMs: value.outroMs,
          ),
        );
      case 'remove':
        if (await removeFromMediaLibrary(
          context,
          widget.repository,
          // A folder with music beside its videos loses only what this
          // section shows of it.
          items: [
            for (final item in chosen)
              if (!_mixed(item)) item,
          ],
          lessons: [
            for (final item in chosen)
              if (_mixed(item)) ..._sectionLessons(item),
            ...single,
          ],
          what: what,
        )) {
          _clearSelection();
          if (mounted) await _load();
        }
      case 'delete':
        await deleteMediaFiles(
          context,
          widget.repository,
          files,
          what: what,
          deleter: widget.deleter,
        );
        _clearSelection();
        if (mounted) await _load();
    }
  }

  bool _mixed(VideoItem item) => (_byItem[item.id] ?? const <VideoLesson>[])
      .any((lesson) => lesson.isAudio != (mediaFilter == 'music'));

  /// What can be done with single files of the plain list.
  List<PopupMenuEntry<String>> _fileMenu(List<VideoLesson> files) {
    final watched = files.every(
      (lesson) =>
          learning['${lesson.id}:${lesson.mediaVersion}']?.manualCompletedAt !=
          null,
    );
    return [
      const PopupMenuItem(value: 'details', child: Text('Сведения')),
      PopupMenuItem(
        value: watched ? 'unwatched' : 'watched',
        child: Text(
          watched ? 'Снять отметку «Просмотрено»' : 'Отметить просмотренным',
        ),
      ),
      const PopupMenuItem(value: 'playlist', child: Text('В плейлист…')),
      const PopupMenuDivider(),
      const PopupMenuItem(value: 'remove', child: Text('Убрать из медиатеки…')),
      const PopupMenuItem(
        value: 'delete',
        child: Text('Удалить с устройства…'),
      ),
    ];
  }

  List<PopupMenuEntry<String>> _itemMenu(List<VideoItem> chosen) {
    final single = chosen.length == 1;
    final music = mediaFilter == 'music';
    final favorite = chosen.every((item) => item.favorite);
    final watched = chosen.every(_watched);
    // Only folders can be courses; a single video stays a video.
    final folders = chosen.every((i) => i.kind == VideoItemKind.course);
    final courses = chosen.every((item) => item.isCourse);
    // Grouped as: open/inspect, mark, organise, appearance, then removal.
    return [
      if (single && !selecting)
        const PopupMenuItem(value: 'select', child: Text('Выбрать')),
      const PopupMenuItem(value: 'details', child: Text('Сведения')),
      if (!music)
        PopupMenuItem(
          value: watched ? 'unwatched' : 'watched',
          child: Text(
            watched ? 'Снять отметку «Просмотрено»' : 'Отметить просмотренным',
          ),
        ),
      if (!single)
        PopupMenuItem(
          value: favorite ? 'unfavorite' : 'favorite',
          child: Text(favorite ? 'Убрать из избранного' : 'В избранное'),
        ),
      const PopupMenuDivider(),
      if (single && !music && widget.mediaLibrary != null) ...[
        const PopupMenuItem(value: 'to-library', child: Text('В библиотеку…')),
        const PopupMenuItem(
          value: 'to-planned',
          child: Text('Хочу посмотреть'),
        ),
      ],
      const PopupMenuItem(value: 'playlist', child: Text('В плейлист…')),
      if (!music && folders)
        PopupMenuItem(
          value: courses ? 'uncourse' : 'course',
          child: Text(courses ? 'Убрать из курсов' : 'Сделать курсом'),
        ),
      if (!single && !music)
        const PopupMenuItem(value: 'merge', child: Text('Объединить…')),
      if (single)
        const PopupMenuItem(value: 'rename', child: Text('Переименовать…')),
      if (single && !music)
        const PopupMenuItem(value: 'cover', child: Text('Обложка…')),
      if (single && !music && chosen.single.kind == VideoItemKind.course)
        const PopupMenuItem(value: 'skip', child: Text('Пропуск заставки…')),
      const PopupMenuDivider(),
      const PopupMenuItem(value: 'remove', child: Text('Убрать из медиатеки…')),
      const PopupMenuItem(
        value: 'delete',
        child: Text('Удалить с устройства…'),
      ),
    ];
  }

  Widget _itemTile(BuildContext context, VideoItem item) {
    final palette = ShelfPalette.of(context);
    final music = mediaFilter == 'music';
    final own = _sectionLessons(item).toList();
    final cover = _cover(item);
    final recent = _recent(item);
    final several = item.kind == VideoItemKind.course;
    final kind = music
        ? (several ? 'Плейлист · треков: ${own.length}' : 'Музыка')
        : item.isCourse
        ? 'Курс · ${videoLessonCount(own.length)}'
        : several
        ? 'Папка · ${own.length} видео'
        : 'Видео';
    final subtitle = [
      kind,
      if (_watched(item)) 'Просмотрено',
      if (recent != null && recent.positionMs > 0)
        view == 'list'
            ? '\nПоследняя позиция: ${pepeTime(recent.positionMs)}'
            : 'позиция ${pepeTime(recent.positionMs)}',
    ].join(' · ').replaceAll(' · \n', '\n');
    return VideoMediaTile(
      key: ValueKey('media-item:${item.id}'),
      view: view,
      title: item.title,
      subtitle: subtitle,
      cover: cover,
      frame: !music,
      thumbnails: widget.thumbnails,
      image: music ? null : _covers.file(item.cover),
      tag: _isNew(item) ? 'Новое' : null,
      icon: music
          ? Icons.music_note_outlined
          : item.isCourse
          ? Icons.school_outlined
          : several
          ? Icons.video_library_outlined
          : Icons.ondemand_video,
      badge: several
          ? (music ? '${own.length} тр.' : '${own.length} видео')
          : cover?.durationMs == null
          ? null
          : pepeTime(cover!.durationMs!),
      selected: selecting ? selected.contains(item.id) : null,
      onTap: busy
          ? null
          : selecting
          ? () => _toggle(item)
          : () => _open(item),
      onLongPress: busy ? null : () => _toggle(item),
      trailing: selecting
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (view == 'list' || view == 'cards')
                  IconButton(
                    tooltip: item.favorite
                        ? 'Убрать из избранного'
                        : 'В избранное',
                    onPressed: busy
                        ? null
                        : () => _run(() async {
                            await widget.repository.setFavorite(
                              item,
                              !item.favorite,
                            );
                            await _load();
                          }),
                    icon: Icon(item.favorite ? Icons.star : Icons.star_border),
                  )
                else if (item.favorite)
                  Icon(Icons.star, size: 16, color: palette.accent),
                PopupMenuButton<String>(
                  key: ValueKey('media-item-menu:${item.id}'),
                  tooltip: 'Действия',
                  enabled: !busy,
                  padding: EdgeInsets.zero,
                  iconColor: palette.muted,
                  onSelected: (action) => _itemAction(action, [item]),
                  itemBuilder: (_) => _itemMenu([item]),
                ),
              ],
            ),
    );
  }

  /// Opens [item]: a course or a folder its page, a video the player.
  /// [lesson]: plays that file of a folder.
  Future<void> _open(VideoItem item, {VideoLesson? lesson}) => _run(() async {
    final own = _sectionLessons(item).toList();
    if (own.isEmpty) return;
    if (lesson == null &&
        item.kind == VideoItemKind.course &&
        !own.every((lesson) => lesson.isAudio)) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => VideoCoursePage(
            repository: widget.repository,
            item: item,
            audio: widget.audio,
            thumbnails: widget.thumbnails,
            deleter: widget.deleter,
            covers: _covers,
          ),
        ),
      );
    } else {
      final savedQueue = own.every((lesson) => lesson.isAudio)
          ? await widget.repository.musicQueue(item.id)
          : null;
      final remembered = own.indexWhere(
        (lesson) => lesson.available && lesson.id == savedQueue?['current'],
      );
      final recent = own.indexWhere(
        (lesson) => lesson.available && lesson.id == _recent(item)?.lessonId,
      );
      final first = own.indexWhere((lesson) => lesson.available);
      final chosen = lesson == null
          ? -1
          : own.indexWhere((l) => l.id == lesson.id && l.available);
      if (lesson != null && chosen < 0) {
        throw StateError('Файл недоступен. Обновите или переподключите папку.');
      }
      if (first < 0) {
        throw StateError(
          'Нет доступных источников. Обновите или переподключите папку.',
        );
      }
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => VideoPlayerPage(
            repository: widget.repository,
            item: item,
            lessons: own,
            initialIndex: chosen >= 0
                ? chosen
                : remembered >= 0
                ? remembered
                : recent >= 0
                ? recent
                : first,
            beforePlaying: widget.audio?.pause,
          ),
        ),
      );
    }
    if (item.newLessons.isNotEmpty) {
      await widget.repository.clearNew(item.id);
    }
    if (mounted) await _load();
    unawaited(_offerLibrary(item));
  });

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final needle = query.toLowerCase();
    final visible = items.where((item) {
      if (favorites && !item.favorite) return false;
      final own = _sectionLessons(item);
      if (own.isEmpty) return false;
      if (!_passes(item)) return false;
      return query.isEmpty ||
          item.title.toLowerCase().contains(needle) ||
          own.any(
            (lesson) =>
                '${lesson.title} ${lesson.music?.artist ?? ''} ${lesson.music?.album ?? ''} '
                        '${_tags[lesson.id]?.artist ?? ''} ${_tags[lesson.id]?.album ?? ''}'
                    .toLowerCase()
                    .contains(needle),
          );
    }).toList()..sort(_comparator());
    // Artists and albums of the music section, narrowed like the list.
    final browsing =
        widget.music && (_grouping == 'artists' || _grouping == 'albums');
    final shownTracks = browsing
        ? [
            for (final track in _musicTracks)
              if ((!favorites || track.item.favorite) &&
                  (query.isEmpty ||
                      '${track.title} ${track.artist} ${track.album} ${track.item.title}'
                          .toLowerCase()
                          .contains(needle)))
                track,
          ]
        : const <MusicTrack>[];
    final artists = browsing && _grouping == 'artists'
        ? musicArtists(shownTracks)
        : const <MusicArtist>[];
    final albums = browsing && _grouping == 'albums'
        ? musicAlbums(shownTracks)
        : const <MusicAlbum>[];
    final filtered =
        statusFilter != 'all' && mediaFilter != 'music' ||
        lengthFilter != 'all';
    final sectionPlaylists = [
      for (final playlist in playlists)
        if (playlist.section == mediaFilter &&
            !favorites &&
            !filtered &&
            (query.isEmpty || playlist.title.toLowerCase().contains(needle)))
          playlist,
    ];
    final rows = [
      ..._rows(visible, sectionPlaylists),
      if (mediaFilter == 'video' &&
          _broken.isNotEmpty &&
          query.isEmpty &&
          !selecting)
        _BrokenRow(_broken.length),
    ];
    // Nothing of this section at all, not merely nothing matching.
    final sectionEmpty = !items.any((item) => _sectionLessons(item).isNotEmpty);
    final chosen = _chosen(visible);
    final fileRows = rows.whereType<_FileRow>().toList();
    final chosenFiles = [
      for (final row in fileRows)
        if (selectedFiles.contains(row.lesson.id) &&
            !selected.contains(row.item.id))
          row.lesson,
    ];
    // In the plain list files are counted, elsewhere folders.
    final whole = [
      for (final item in visible)
        if (fileRows.isEmpty ||
            item.kind == VideoItemKind.video ||
            item.isCourse)
          item,
    ];
    final wholeIds = {for (final item in whole) item.id};
    final chosenCount =
        chosen.where((item) => wholeIds.contains(item.id)).length +
        fileRows
            .where(
              (row) =>
                  selected.contains(row.item.id) ||
                  selectedFiles.contains(row.lesson.id),
            )
            .length;
    final selectable = whole.length + fileRows.length;
    final continueEntries =
        mediaFilter == 'video' &&
            query.isEmpty &&
            !selecting &&
            !favorites &&
            !filtered
        ? videoContinueEntries(
            items: items,
            lessonsByItem: _byItem,
            progress: progress,
            learning: learning,
            hidden: hiddenContinue,
          )
        : const <VideoContinueEntry>[];
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selecting) setState(_clearSelection);
      },
      child: ShelfShell(
        title: widget.music ? 'Музыка' : 'Медиа',
        navigation: widget.navigation,
        // Secondary pages first, the main action — adding media — last.
        actions: tab != 'files'
            ? [
                IconButton(
                  key: const ValueKey('media-statistics'),
                  tooltip: 'Статистика библиотеки',
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => MediaStatisticsPage(
                        library: widget.mediaLibrary!,
                        fileStatistics: (_) =>
                            VideoStatisticsPage(repository: widget.repository),
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.bar_chart),
                ),
                const SizedBox(width: 4),
                _addCardButton(context),
                const SizedBox(width: 4),
              ]
            : [
                IconButton(
                  tooltip: mediaFilter == 'music'
                      ? 'Статистика музыки'
                      : 'Статистика видео',
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => mediaFilter == 'music'
                          ? MusicStatisticsPage(repository: widget.repository)
                          : VideoStatisticsPage(repository: widget.repository),
                    ),
                  ),
                  icon: const Icon(Icons.bar_chart),
                ),
                if (!widget.music)
                  IconButton(
                    tooltip: 'Словарь Anki',
                    icon: const Icon(Icons.style_outlined),
                    onPressed: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => VocabularyPage(
                          repository: VocabularyRepository(
                            widget.repository.repository,
                          ),
                        ),
                      ),
                    ),
                  ),
                PopupMenuButton<String>(
                  key: const ValueKey('media-tools'),
                  tooltip: 'Обслуживание медиатеки',
                  icon: const Icon(Icons.cleaning_services_outlined),
                  onSelected: _openTool,
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'duplicates',
                      child: ListTile(
                        leading: Icon(Icons.file_copy_outlined),
                        title: Text('Повторяющиеся файлы'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'storage',
                      child: ListTile(
                        leading: Icon(Icons.sd_storage_outlined),
                        title: Text('Место на устройстве'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'trash',
                      child: ListTile(
                        leading: Icon(Icons.delete_sweep_outlined),
                        title: Text('Корзина'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 4),
                _addMenu(context),
                const SizedBox(width: 4),
              ],
        body: Column(
          children: [
            if (widget.mediaLibrary != null && !widget.music && !selecting)
              _tabs(context),
            if (tab != 'files')
              Expanded(
                child: MediaLibraryView(
                  key: tab == 'library' ? _libraryView : _plannedView,
                  library: widget.mediaLibrary!,
                  planned: tab == 'planned',
                  openFiles: _openLinked,
                ),
              ),
            if (tab == 'files' && selecting)
              VideoSelectionBar(
                count: chosenCount,
                total: selectable,
                onClose: () => setState(_clearSelection),
                onSelectAll: () => setState(() {
                  final all = chosenCount == selectable;
                  _clearSelection();
                  if (!all) {
                    selected.addAll(wholeIds);
                    selectedFiles.addAll(fileRows.map((row) => row.lesson.id));
                  }
                }),
                actions: [
                  IconButton(
                    tooltip: 'В плейлист',
                    onPressed: busy
                        ? null
                        : () => _itemAction(
                            'playlist',
                            chosen,
                            single: chosenFiles,
                          ),
                    icon: const Icon(Icons.playlist_add),
                  ),
                  PopupMenuButton<String>(
                    key: const ValueKey('selection-menu'),
                    tooltip: 'Ещё',
                    enabled: !busy && chosenCount > 0,
                    onSelected: (action) =>
                        _itemAction(action, chosen, single: chosenFiles),
                    itemBuilder: (_) => chosenFiles.isEmpty
                        ? _itemMenu(chosen)
                        : _fileMenu([
                            for (final item in chosen) ..._sectionLessons(item),
                            ...chosenFiles,
                          ]),
                  ),
                ],
              ),
            if (tab == 'files')
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      sliver: SliverList.list(
                        children: [
                          TextField(
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: widget.music
                                  ? 'Песня, исполнитель или альбом'
                                  : 'Поиск в медиа',
                            ),
                            onChanged: _search,
                          ),
                          if (continueEntries.isNotEmpty)
                            _continueShelf(context, continueEntries),
                          const SizedBox(height: 12),
                          _groupingButton(context),
                          if (_scanner != null)
                            ValueListenableBuilder<(int, int)?>(
                              valueListenable: _scanner!.progress,
                              builder: (_, progress, _) => progress == null
                                  ? const SizedBox.shrink()
                                  : Padding(
                                      key: const ValueKey('music-tag-scan'),
                                      padding: const EdgeInsets.only(top: 8),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          LinearProgressIndicator(
                                            value: progress.$2 == 0
                                                ? null
                                                : progress.$1 / progress.$2,
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            'Читаю теги исполнителей и альбомов: '
                                            '${progress.$1} из ${progress.$2}',
                                            style: TextStyle(
                                              color: palette.muted,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                            ),
                          const SizedBox(height: 4),
                          // How the list is narrowed and laid out sits right
                          // above it, next to what it currently shows.
                          Row(
                            children: [
                              Expanded(
                                child: ValueListenableBuilder<bool>(
                                  valueListenable: VideoAutoDiscovery.searching,
                                  builder: (_, searching, _) => Text(
                                    [
                                      if (browsing && _grouping == 'artists')
                                        '${artists.length} исполнителей'
                                      else if (browsing)
                                        musicAlbumsLabel(albums.length)
                                      else
                                        '${visible.length} в библиотеке',
                                      if (!browsing)
                                        videoSortLabels[sortBy]!.toLowerCase(),
                                      if (statusFilter != 'all' &&
                                          mediaFilter != 'music')
                                        videoStatusLabels[statusFilter]!
                                            .toLowerCase(),
                                      if (lengthFilter != 'all')
                                        videoLengthLabels[lengthFilter]!
                                            .toLowerCase(),
                                      if (favorites) 'избранное',
                                      if (searching && !widget.music)
                                        'ищу новые видео…',
                                    ].join(' · '),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: palette.muted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ),
                              PopupMenuButton<String>(
                                key: const ValueKey('media-filter'),
                                tooltip: 'Фильтр',
                                icon: Icon(
                                  filtered
                                      ? Icons.filter_alt
                                      : Icons.filter_alt_outlined,
                                  color: filtered ? palette.accent : null,
                                ),
                                onSelected: _setFilter,
                                itemBuilder: (_) => [
                                  if (mediaFilter != 'music') ...[
                                    for (final entry
                                        in videoStatusLabels.entries)
                                      CheckedPopupMenuItem(
                                        value: 'status:${entry.key}',
                                        checked: entry.key == statusFilter,
                                        child: Text(entry.value),
                                      ),
                                    const PopupMenuDivider(),
                                  ],
                                  for (final entry in videoLengthLabels.entries)
                                    CheckedPopupMenuItem(
                                      value: 'length:${entry.key}',
                                      checked: entry.key == lengthFilter,
                                      child: Text(entry.value),
                                    ),
                                ],
                              ),
                              IconButton(
                                tooltip: favorites
                                    ? 'Показать все медиа'
                                    : 'Избранное',
                                isSelected: favorites,
                                selectedIcon: Icon(
                                  Icons.star,
                                  color: palette.accent,
                                ),
                                icon: const Icon(Icons.star_border),
                                onPressed: () =>
                                    setState(() => favorites = !favorites),
                              ),
                              PopupMenuButton<String>(
                                key: const ValueKey('media-sort'),
                                tooltip:
                                    'Сортировка: ${videoSortLabels[sortBy]}',
                                icon: const Icon(Icons.sort),
                                initialValue: sortBy,
                                onSelected: _setSortBy,
                                itemBuilder: (_) => [
                                  for (final entry in videoSortLabels.entries)
                                    CheckedPopupMenuItem(
                                      value: entry.key,
                                      checked: entry.key == sortBy,
                                      child: Text(entry.value),
                                    ),
                                ],
                              ),
                              VideoViewButton(view: view, onSelected: _setView),
                            ],
                          ),
                          if (loading) const LinearProgressIndicator(),
                          if (error != null)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(error!),
                                  TextButton(
                                    onPressed: _load,
                                    child: const Text('Повторить'),
                                  ),
                                ],
                              ),
                            ),
                          if (!loading && sectionEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 36),
                              child: ShelfPanel(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  children: [
                                    Icon(
                                      widget.music
                                          ? Icons.library_music
                                          : Icons.perm_media,
                                      size: 48,
                                      color: palette.accent,
                                    ),
                                    const SizedBox(height: 16),
                                    Text(
                                      widget.music
                                          ? 'Добавьте музыку'
                                          : 'Добавьте видео',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge,
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      widget.music
                                          ? 'Подключите папку с музыкой, добавьте файлы или прямую ссылку. Песни читаются из исходных файлов; исполнители и альбомы берутся из тегов.'
                                          : 'Добавьте файлы, подключите папку с уроками или фильмами либо укажите прямую ссылку. Медиа читаются из исходных файлов.',
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 16),
                                    if (widget.music)
                                      FilledButton.icon(
                                        key: const ValueKey(
                                          'music-empty-folder',
                                        ),
                                        onPressed: busy
                                            ? null
                                            : () => _pick(true),
                                        icon: const Icon(Icons.folder_open),
                                        label: const Text('Подключить папку'),
                                      )
                                    else
                                      FilledButton.icon(
                                        onPressed: busy ? null : _discover,
                                        icon: const Icon(Icons.manage_search),
                                        label: const Text(
                                          'Найти видео автоматически',
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          if (!loading &&
                              !sectionEmpty &&
                              (browsing
                                  ? artists.isEmpty && albums.isEmpty
                                  : rows.isEmpty))
                            Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                _grouping == 'courses' &&
                                        query.isEmpty &&
                                        !favorites &&
                                        !filtered
                                    ? 'Курсов пока нет. Откройте меню папки (⋮) '
                                          'и выберите «Сделать курсом».'
                                    : 'По выбранным условиям ничего не найдено.',
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (browsing && _grouping == 'artists')
                      musicArtistsSliver(
                        artists,
                        onOpen: (artist) => Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => MusicArtistPage(
                              artist: artist,
                              play: _playTracks,
                            ),
                          ),
                        ),
                      )
                    else if (browsing)
                      musicAlbumsSliver(
                        albums,
                        onOpen: (album) => Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                MusicAlbumPage(album: album, play: _playTracks),
                          ),
                        ),
                      )
                    else
                      ...videoMediaSlivers(
                        rows: rows,
                        view: view,
                        isTile: (row) => row is VideoItem || row is _FileRow,
                        build: (context, row) {
                          return switch (row) {
                            _SectionHeader() => _header(context, row),
                            VideoPlaylist() => _playlistTile(context, row),
                            _FileRow() => _fileTile(context, row),
                            _BrokenRow() => ListTile(
                              key: const ValueKey('media-broken'),
                              leading: const Icon(Icons.broken_image_outlined),
                              title: Text('Не открываются: ${row.count}'),
                              subtitle: const Text(
                                'Файлы, которые не удалось прочитать, '
                                'скрыты из списка',
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _openBroken,
                            ),
                            _ => _itemTile(context, row as VideoItem),
                          };
                        },
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The main action of the page: a labelled button on wide screens, a
  /// filled icon on phones.
  Widget _addMenu(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    void noop() {}
    return PopupMenuButton<String>(
      key: const ValueKey('media-add'),
      tooltip: 'Добавить медиа',
      enabled: !busy,
      onSelected: (action) {
        if (action == 'discover') _discover();
        if (action == 'files') _pick(false);
        if (action == 'folder') _pick(true);
        if (action == 'link') _addLink();
      },
      itemBuilder: (_) => const [
        PopupMenuItem(
          value: 'discover',
          child: ListTile(
            leading: Icon(Icons.manage_search),
            title: Text('Найти видео автоматически'),
          ),
        ),
        PopupMenuItem(
          value: 'files',
          child: ListTile(
            leading: Icon(Icons.library_music_outlined),
            title: Text('Добавить файлы'),
          ),
        ),
        PopupMenuItem(
          value: 'folder',
          child: ListTile(
            leading: Icon(Icons.folder_open),
            title: Text('Подключить папку'),
          ),
        ),
        PopupMenuItem(
          value: 'link',
          child: ListTile(
            leading: Icon(Icons.link),
            title: Text('Добавить ссылку'),
          ),
        ),
      ],
      // The menu button takes the tap; the inner button only draws.
      child: IgnorePointer(
        child: wide
            ? FilledButton.tonalIcon(
                onPressed: busy ? null : noop,
                icon: const Icon(Icons.add),
                label: const Text('Добавить'),
              )
            : IconButton.filledTonal(
                onPressed: busy ? null : noop,
                icon: const Icon(Icons.add),
              ),
      ),
    );
  }

  /// Ways to group the list. Phones show the names only, so four fit.
  Widget _groupingButton(BuildContext context) {
    final icons = MediaQuery.sizeOf(context).width >= 600;
    ButtonSegment<String> segment(String value, IconData icon, String label) =>
        ButtonSegment(
          value: value,
          icon: icons ? Icon(icon) : null,
          label: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label, maxLines: 1, softWrap: false),
          ),
        );
    return SegmentedButton<String>(
      key: const ValueKey('media-grouping'),
      showSelectedIcon: false,
      style: icons
          ? null
          : SegmentedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              visualDensity: VisualDensity.compact,
            ),
      segments: [
        segment(
          'list',
          Icons.view_list_outlined,
          widget.music ? 'Папки' : 'Список',
        ),
        if (widget.music) ...[
          segment('artists', Icons.person_outline, 'Исполнители'),
          segment('albums', Icons.album_outlined, 'Альбомы'),
        ] else
          segment('folders', Icons.folder_outlined, 'Папки'),
        segment('playlists', Icons.playlist_play, 'Плейлисты'),
        if (!widget.music) segment('courses', Icons.school_outlined, 'Курсы'),
      ],
      selected: {_grouping},
      onSelectionChanged: (value) => _setGroupBy(value.single),
    );
  }

  /// Files, the library of watched works and the list to watch.
  Widget _tabs(BuildContext context) {
    final palette = ShelfPalette.of(context);
    // Phones keep the names whole; icons only where there is room.
    final icons = MediaQuery.sizeOf(context).width >= 600;
    Widget tabButton(String value, IconData icon, String label) {
      final active = tab == value;
      return Expanded(
        child: InkWell(
          key: ValueKey('media-tab:$value'),
          onTap: () async {
            if (tab == value) return;
            setState(() => tab = value);
            await widget.repository.repository.setMeta('media-tab', value);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: active ? palette.accent : palette.line,
                  width: active ? 2 : 1,
                ),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icons) ...[
                  Icon(
                    icon,
                    size: 18,
                    color: active ? palette.accent : palette.muted,
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      color: active ? palette.text : palette.muted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          tabButton('files', Icons.perm_media_outlined, 'Файлы'),
          tabButton('library', Icons.video_library_outlined, 'Библиотека'),
          tabButton('planned', Icons.bookmark_border, 'Хочу посмотреть'),
        ],
      ),
    );
  }

  /// «Добавить» of the library tabs: a new card.
  Widget _addCardButton(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    void add() =>
        (tab == 'planned' ? _plannedView : _libraryView).currentState?.add();
    return wide
        ? FilledButton.tonalIcon(
            key: const ValueKey('media-library-add'),
            onPressed: add,
            icon: const Icon(Icons.add),
            label: const Text('Добавить'),
          )
        : IconButton.filledTonal(
            key: const ValueKey('media-library-add'),
            tooltip: 'Добавить',
            onPressed: add,
            icon: const Icon(Icons.add),
          );
  }

  /// «Открыть файлы» of a library card: the item it was made from.
  Future<void> _openLinked(MediaLibraryLink link) async {
    final item = items.where((item) => item.id == link.itemId).firstOrNull;
    if (item == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Файлов этой карточки нет на устройстве')),
      );
      return;
    }
    Navigator.of(context).popUntil((route) => route.isFirst);
    await _open(item);
  }

  /// Cards from the files of [item]: the editor for one, a season list for
  /// several. Nothing is saved without the user's confirmation.
  Future<void> _toLibrary(VideoItem item, {bool planned = false}) async {
    final library = widget.mediaLibrary;
    if (library == null) return;
    final proposals = await mediaLibraryProposals(
      widget.repository,
      library,
      item,
      status: planned ? mediaPlannedStatus : null,
      covers: _covers,
    );
    if (!mounted || proposals.isEmpty) return;
    // A series goes into a series of the library: the series gives the
    // details, the files only the seasons.
    if (proposals.first.item.mediaType == 'series') {
      final plans = await showDialog<List<MediaSeasonPlan>>(
        context: context,
        builder: (_) => MediaSeriesDialog(
          library: library,
          folderTitle: item.title,
          proposals: proposals,
          planned: planned,
        ),
      );
      if (plans == null || plans.isEmpty) return;
      await _run(() async {
        await library.saveAll([for (final plan in plans) plan.item]);
        for (final plan in plans) {
          await library.setLink(plan.item.id, plan.proposal.link);
        }
      });
      final series = '${plans.first.item.value('series')}';
      _addedSnack(
        planned,
        plans.length == 1
            ? '«$series», ${mediaPartLabel(plans.first.item.mediaType, plans.first.season).toLowerCase()}'
            : '«$series»: сезонов ${plans.length}',
      );
      return;
    }
    final saved = await openMediaEditor(
      context,
      library,
      proposals.first.item,
      isNew: true,
      link: proposals.first.link,
    );
    if (saved != null) {
      await library.setLink(saved.id, proposals.first.link);
      _addedSnack(planned, '«${mediaDisplayTitle(saved)}»');
    }
  }

  void _addedSnack(bool planned, String what) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          persist: false,
          content: Text(
            planned
                ? 'Добавлено в «Хочу посмотреть»: $what'
                : 'Добавлено в библиотеку: $what',
          ),
          action: SnackBarAction(
            label: 'Открыть',
            onPressed: () async {
              setState(() => tab = planned ? 'planned' : 'library');
              await widget.repository.repository.setMeta('media-tab', tab);
            },
          ),
        ),
      );
  }

  /// After watching: a film or a season watched through and not yet in the
  /// library is offered once. The library never fills itself.
  Future<void> _offerLibrary(VideoItem item) async {
    final library = widget.mediaLibrary;
    if (library == null || mediaFilter == 'music' || !mounted) return;
    try {
      final linked = await library.linksByItem();
      final proposals = await mediaLibraryProposals(
        widget.repository,
        library,
        item,
      );
      final cards = linked[item.id] ?? const <String>{};
      final seasons = <String?>{
        for (final id in cards) (await library.link(id))?.season,
      };
      final ready = proposals.where(
        (p) => p.watched && !seasons.contains(p.link.season),
      );
      final offer = ready.firstOrNull;
      if (offer == null || !mounted) return;
      final key =
          'media-library-offer:${item.id}:${offer.link.season ?? 'whole'}';
      final meta = widget.repository.repository;
      if (await meta.meta(key) != null || !mounted) return;
      await meta.setMeta(key, '1');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            persist: false,
            duration: const Duration(seconds: 8),
            content: Text(
              'Досмотрено: «${mediaDisplayTitle(offer.item)}». Добавить в библиотеку?',
            ),
            action: SnackBarAction(
              label: 'Добавить',
              onPressed: () => _toLibrary(item),
            ),
          ),
        );
    } catch (_) {
      // The offer is a convenience: watching never fails because of it.
    }
  }

  Widget _header(BuildContext context, _SectionHeader row) {
    final palette = ShelfPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 2),
      child: Row(
        children: [
          Icon(row.icon, size: 18, color: palette.muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              row.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          Text('${row.count}', style: TextStyle(color: palette.muted)),
          if (row.action != null)
            IconButton(
              tooltip: 'Создать плейлист',
              onPressed: busy ? null : row.action,
              icon: const Icon(Icons.playlist_add),
            ),
        ],
      ),
    );
  }

  Widget _playlistTile(BuildContext context, VideoPlaylist row) {
    final palette = ShelfPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: ShelfPanel(
        child: ListTile(
          key: ValueKey('media-playlist:${row.id}'),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 6,
          ),
          leading: Icon(Icons.playlist_play, color: palette.accent),
          title: Text(row.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text('Плейлист · файлов: ${row.entries.length}'),
          trailing: const Icon(Icons.chevron_right),
          onTap: busy || selecting ? null : () => _openPlaylist(row),
        ),
      ),
    );
  }
}

class _VideoLinkDialog extends StatefulWidget {
  const _VideoLinkDialog();
  @override
  State<_VideoLinkDialog> createState() => _VideoLinkDialogState();
}

class _VideoLinkDialogState extends State<_VideoLinkDialog> {
  final form = GlobalKey<FormState>();
  final title = TextEditingController(), url = TextEditingController();
  bool audio = false;
  @override
  void dispose() {
    title.dispose();
    url.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Добавить ссылку на медиа'),
    content: SizedBox(
      width: 480,
      child: Form(
        key: form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Музыка / аудио'),
                subtitle: const Text(
                  'Включите для аудиоссылок без расширения файла',
                ),
                value: audio,
                onChanged: (value) => setState(() => audio = value),
              ),
              TextFormField(
                controller: title,
                autofocus: true,
                maxLength: 300,
                decoration: const InputDecoration(labelText: 'Название'),
                validator: (value) =>
                    value?.trim().isEmpty != false ? 'Введите название' : null,
              ),
              TextFormField(
                controller: url,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Прямая HTTP(S)-ссылка',
                  hintText: 'https://…/track.mp3 или lesson.mp4',
                ),
                validator: (value) {
                  try {
                    validateVideoUrl(value ?? '');
                    return null;
                  } catch (_) {
                    return 'Нужна прямая HTTP(S)-ссылка';
                  }
                },
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(
              context,
              VideoSourceDraft(
                validateVideoUrl(url.text),
                title.text.trim(),
                audio: audio,
              ),
            );
          }
        },
        child: const Text('Добавить'),
      ),
    ],
  );
}

class _VideoImportDialog extends StatefulWidget {
  final VideoImportSelection selection;
  const _VideoImportDialog({required this.selection});
  @override
  State<_VideoImportDialog> createState() => _VideoImportDialogState();
}

class _VideoImportDialogState extends State<_VideoImportDialog> {
  late final title = TextEditingController(text: widget.selection.title);
  late final sources = [...widget.selection.sources];
  String? error;

  /// Files split into sections usually make a course.
  late bool course = widget.selection.sources.any((s) => s.module.isNotEmpty);
  bool get _several => sources.length > 1 || widget.selection.root != null;
  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      sources.every((source) => source.isAudio)
          ? 'Проверить музыку и порядок треков'
          : 'Проверить медиа и порядок файлов',
    ),
    content: SizedBox(
      width: 600,
      height: dialogBodyHeight(context, 400),
      child: Column(
        children: [
          TextField(
            controller: title,
            maxLength: 300,
            decoration: InputDecoration(
              labelText: sources.every((source) => source.isAudio)
                  ? (sources.length > 1 || widget.selection.root != null
                        ? 'Название плейлиста'
                        : 'Название трека')
                  : (sources.length > 1 || widget.selection.root != null
                        ? (course
                              ? 'Название курса'
                              : widget.selection.root != null
                              ? 'Название папки'
                              : 'Название подборки')
                        : 'Название видео'),
              errorText: error,
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ReorderableListView.builder(
              // Scrolls with the files: a phone keyboard leaves little room.
              header: _several && !sources.every((source) => source.isAudio)
                  ? SwitchListTile(
                      key: const ValueKey('import-course'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Учебный курс'),
                      subtitle: const Text(
                        'Будет в списке «Курсы»: уроки, разделы и прогресс курса',
                      ),
                      value: course,
                      onChanged: (value) => setState(() => course = value),
                    )
                  : null,
              itemCount: sources.length,
              onReorderItem: (oldIndex, newIndex) => setState(() {
                sources.insert(newIndex, sources.removeAt(oldIndex));
              }),
              itemBuilder: (_, i) => ListTile(
                key: ValueKey(sources[i].source),
                leading: Text('${i + 1}'),
                title: Text(sources[i].title),
                subtitle: sources[i].module.isEmpty
                    ? null
                    : Text(sources[i].module),
              ),
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () {
          if (title.text.trim().isEmpty) {
            setState(() => error = 'Введите название');
            return;
          }
          Navigator.pop(
            context,
            VideoImportSelection(
              title.text.trim(),
              sources,
              root: widget.selection.root,
              course: course && _several,
            ),
          );
        },
        child: const Text('Подключить'),
      ),
    ],
  );
}

class _SectionHeader {
  final String title;
  final int count;
  final IconData icon;
  final VoidCallback? action;
  const _SectionHeader(this.title, this.count, this.icon, {this.action});
}

/// One video of a folder in the plain list.
class _FileRow {
  final VideoItem item;
  final VideoLesson lesson;
  final int index;
  const _FileRow(this.item, this.lesson, this.index);
}

/// «Не открываются: N» at the end of the list.
class _BrokenRow {
  final int count;
  const _BrokenRow(this.count);
}

/// Files hidden because they would not open: a broken or unfinished
/// download. Returning one shows it in the list again; a changed file
/// returns by itself.
class _BrokenFilesPage extends StatefulWidget {
  final List<VideoLesson> files;
  final Map<String, String> folders;
  final Future<void> Function(Iterable<String> ids) restore;
  const _BrokenFilesPage({
    required this.files,
    required this.folders,
    required this.restore,
  });
  @override
  State<_BrokenFilesPage> createState() => _BrokenFilesPageState();
}

class _BrokenFilesPageState extends State<_BrokenFilesPage> {
  late final files = [...widget.files];

  Future<void> _restore(List<VideoLesson> chosen) async {
    await widget.restore(chosen.map((f) => f.id));
    if (!mounted) return;
    setState(() => files.removeWhere(chosen.contains));
    if (files.isEmpty) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Не открываются'),
        actions: [
          if (files.length > 1)
            TextButton(
              key: const ValueKey('media-broken-restore-all'),
              onPressed: () => _restore([...files]),
              child: const Text('Вернуть все'),
            ),
        ],
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              'Плеер или превью не смогли прочитать эти файлы: обычно это '
              'недокачанные или повреждённые видео. Они скрыты из списка, '
              'файлы на устройстве не тронуты. Изменившийся файл вернётся '
              'в список сам.',
              style: TextStyle(color: palette.muted),
            ),
          ),
          for (final file in files)
            ListTile(
              key: ValueKey('media-broken:${file.id}'),
              leading: const Icon(Icons.broken_image_outlined),
              title: Text(file.title),
              subtitle: Text(widget.folders[file.itemId] ?? ''),
              trailing: TextButton(
                onPressed: () => _restore([file]),
                child: const Text('Вернуть'),
              ),
            ),
        ],
      ),
    );
  }
}
