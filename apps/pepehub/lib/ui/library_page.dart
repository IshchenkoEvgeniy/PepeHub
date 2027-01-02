import 'catalog_search.dart';
import 'audio_mini_player.dart';
import 'app_theme.dart';
import 'app_preferences.dart';
import 'book_action_menu.dart';
import 'settings_page.dart';
import 'activity_page.dart';
import 'library_link_review.dart';
import 'pepe_widgets.dart';
import 'shelf_components.dart';
import 'folder_scan_panel.dart';
import 'shelf_book_details.dart';
import 'recommendations_page.dart';
import 'statistics_hub_page.dart';
import '../pets/ui/pets_section.dart';
import '../video/media_library.dart';
import '../library/library_backup.dart';
import '../video/video_library_page.dart';
import '../video/video_repository.dart';
import '../recommendations/recommendation_progress.dart';
import '../recommendations/recommendation_import.dart';
import '../recommendations/recommendation_library.dart';
import '../recommendations/recommendation_store.dart';
import 'recommendation_ai_panel.dart';
import '../audio/audio_roots.dart';
import 'book_folder_dialog.dart';
import '../audio/audio_library_repository.dart';
import '../audio/audio_library_sort.dart';
import 'audio_statistics_page.dart';
import 'audio_cover.dart';
import 'audio_finished_sheet.dart';
import 'drive_backup_section.dart';
import '../home_widgets/home_widget_data.dart';
import '../home_widgets/home_widget_service.dart';
import '../diagnostics/error_log.dart';
import '../video/media_work_page.dart';
import '../video/media_upcoming.dart';
import '../video/video_player_page.dart';
import '../video/video_session.dart';
import '../backup/drive_backup_service.dart';
import '../backup/google_drive.dart';
import '../backup/pepehub_backup.dart';

import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;

import 'dart:convert';

import '../media/android_book_files.dart';

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../data/repository.dart';
import '../audio/audio_folder.dart';
import '../audio/audio_import.dart' show naturalAudioOrder;
import '../audio/audio_merge.dart';
import '../export/markdown.dart';
import '../media/asset_store.dart';
import '../media/audio_controller.dart';
import '../media/library_folder_preference.dart';
import 'dialogs.dart';
import 'audio_page.dart';
import 'audio_import_dialog.dart';
import 'audio_catalog_dialog.dart';
import 'audio_roots_page.dart';
import '../reader/reader_page.dart';
import '../reader/book_formats.dart';
import '../reader/pdf_reader_page.dart';
import '../reader/reading_roots.dart';
import '../reader/reading_shelf_sources.dart';

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, LogicalKeyboardKey;

import '../reader/reading_book_actions.dart';
import '../audio/audio_book_actions.dart';
import '../reader/reading_book_visibility.dart';
import 'reading_roots_page.dart';
import 'hidden_deleted_page.dart';
import 'book_delete_dialog.dart';
import '../library/book_trash.dart';
import '../library/hidden_files.dart';
import '../library/shelf_status.dart';
import 'reading_statistics_page.dart';
import 'reading_book_page.dart';
import 'reading_plan_page.dart';
import '../reader/reading_library.dart';
import '../reader/reading_notes_page.dart';
import '../vocabulary/vocabulary_page.dart';
import '../vocabulary/vocabulary_repository.dart';
import '../reader/reading_collections.dart';
import '../library/library_service.dart';
import '../library/personal_library.dart';
import '../library/models.dart';
import '../library/library_features.dart';
import 'library_data_page.dart';
import 'library_card_actions.dart';
import 'library_card_picker.dart';
import 'library_work_page.dart';
import 'library_metadata_editor.dart';
import '../diagnostics/user_message.dart';

part 'library_page_batch.dart';
part 'library_page_book_menu.dart';
part 'library_page_filters.dart';
part 'library_page_library_actions.dart';
part 'library_page_series.dart';
part 'library_page_widgets.dart';

class LibraryPage extends StatefulWidget {
  final Repository repository;
  final AssetStore? assets;
  final AudioController? audio;
  final String? audioError;
  const LibraryPage({
    super.key,
    required this.repository,
    this.assets,
    this.audio,
    this.audioError,
  });
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  /// `setState` for the extensions in the part files of this library.
  void _update(VoidCallback fn) => setState(fn);

  final httpClient = http.Client();
  List<LibraryRecord> books = [];

  /// Unstarted audiobooks whose files all belong to a fuller shown book.
  Map<String, Set<String>> containedIn = {};
  ReadingShelfSources shelfSources = ReadingShelfSources([]);
  Map<String, Map<String, dynamic>> effectiveReadingInfo = {};
  List<LocalAsset> localAssets = [];
  Map<String, ({int? total, int? position, double speed})> audioSummaries = {};
  List<AudioRoot> roots = [];
  Map<String, String> statusOverrides = {};
  String? selectedRoot;
  String? pinnedRoot;
  final readingSearch = TextEditingController(),
      audioSearch = TextEditingController();
  final searchFocus = FocusNode();
  final searchKey = GlobalKey();
  TextEditingController get searchController =>
      reading ? readingSearch : audioSearch;
  String readingView = 'auto', audioView = 'auto';
  bool savingView = false;
  String get shelfView => reading ? readingView : audioView;

  /// «Группировать по сериям»: a switch over the list or the covers, as in
  /// «Библиотека», remembered per section.
  bool readingGroupSeries = false, audioGroupSeries = false;
  bool get groupSeries => reading ? readingGroupSeries : audioGroupSeries;
  bool _useCovers(double width) =>
      shelfView == 'covers' || shelfView == 'auto' && width >= 900;
  bool reading = false;
  bool metadataSection = false;
  bool recommendationsSection = false;
  bool statisticsSection = false;
  bool petsSection = false;
  bool videoSection = false;

  /// «Музыка»: the media page showing songs only.
  bool musicSection = false;
  late final videoLibrary = VideoRepository(widget.repository);
  MediaLibrary? _mediaLibrary;
  MediaLibrary get mediaLibrary =>
      _mediaLibrary ??= MediaLibrary(widget.repository, assets: widget.assets);
  late final recommendationLibrary = RecommendationLibrary(
    widget.repository,
    assets: widget.assets,
    client: httpClient,
  );
  RecommendationStore get recommendations => recommendationLibrary.store;

  /// Text shared to PepeHub, waiting for «Рекомендации» to write it down.
  final sharedText = ValueNotifier<String?>(null);

  /// The library as recommendations see it, rebuilt only when it reloads.
  Object? _lookupEntries;
  LibraryLookup? _lookup;
  LibraryLookup _recommendationLibrary() {
    final entries = personalLibrary.visibleEntries;
    if (!identical(entries, _lookupEntries) || _lookup == null) {
      _lookupEntries = entries;
      _lookup = libraryLookup([
        for (final e in entries)
          (
            title: e.item.title,
            authors: e.item.authors,
            status: libraryStatusesLocal[libraryStatus(e.item)] ?? '',
          ),
      ]);
    }
    return _lookup!;
  }

  /// What is being read and what is read, for the recommendations: every
  /// card, the file shelves' started books included, not only the library.
  Object? _progressEntries;
  ProgressLookup? _progress;
  ProgressLookup _recommendationProgress() {
    final entries = personalLibrary.entries;
    if (!identical(entries, _progressEntries) || _progress == null) {
      _progressEntries = entries;
      _progress = progressLookup([
        for (final e in entries)
          if (!isLibraryDeleted(e.item))
            (
              title: e.item.title,
              authors: e.item.authors,
              status: libraryStatus(e.item),
            ),
      ]);
    }
    return _progress!;
  }

  /// Files of the books written down, for the «Есть файл» mark.
  Future<FileLookup> _recommendationFiles() async {
    final assets = widget.assets;
    if (assets == null) return fileLookup(const []);
    return fileLookup([
      for (final audio in [false, true])
        ...await () async {
          final present = {
            for (final a in await assets.shelfAssets(audio: audio)) a.bookId,
          };
          return [
            for (final b in await widget.repository.shelfBooks(audio: audio))
              if (present.contains(b.id))
                (
                  title: '${b.payload?['title'] ?? ''}',
                  authors: strings(b.payload?['authors']).join(' '),
                  file: (bookId: b.id, audio: audio),
                ),
          ];
        }(),
    ]);
  }

  Future<void> _openRecommendationFile(ShelfFile file) async {
    final assets = widget.assets;
    if (assets == null) return;
    final found = file.audio
        ? await assets.audioTracks(file.bookId, firstOnly: true)
        : await assets.localBookAssets(file.bookId, firstOnly: true);
    if (!mounted) return;
    if (found.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Файл этой книги не найден')),
      );
      return;
    }
    await (file.audio ? _openAudio(found.first) : _openReader(found.first));
  }

  /// Copies of everything on the user's Google Drive.
  late final driveBackups = DriveBackupService(
    widget.repository,
    account: GoogleAccount.forPlatform(widget.repository),
    backup: () => PepeHubBackup(
      widget.repository,
      library: LibraryBackup(personalLibrary),
      media: mediaLibraryBackup(mediaLibrary),
      recommendations: recommendationBackup(recommendationLibrary),
      assets: widget.assets,
    ),
  );
  AppLifecycleListener? _backupLifecycle;
  Timer? _backupTimer;
  late final personalLibrary = LibraryService(
    widget.repository,
    httpClient,
    assets: widget.assets,
  );
  String statusFilter = 'all';
  Set<String> deletedReadingBooks = {};

  /// Books of this section in «Скрытые и недоступные» (hidden, missing file,
  /// no file) plus the trash.
  int unavailableCount = 0;
  static bool _trashPurged = false;
  String query = '',
      filter = 'all',
      message = 'Изменения сохраняются на этом устройстве';
  bool busy = false, loading = true;
  bool indexing = false, favoritesOnly = false;
  final Set<String> selectedBooks = {};

  /// Selection mode can be on with nothing picked yet: «Выбрать книги»
  /// enters it empty, and a long press on a card enters it with that card.
  bool selecting = false;

  /// Series opened in the «Серии» view, by lower-case name.
  final Set<String> expandedSeries = {};

  /// Bumped when library cards change: their series feed the shelf order.
  int _libraryRevision = 0;
  bool get selectionMode => selecting || selectedBooks.isNotEmpty;
  void _clearSelection() {
    selectedBooks.clear();
    selecting = false;
  }

  String readingSort = 'title';
  String audioSort = 'title';
  bool readingSortReverse = false, audioSortReverse = false;
  bool get sortReverse => reading ? readingSortReverse : audioSortReverse;

  /// Characters per minute measured for each book, and over all books.
  Map<String, double> readingRates = {};
  double? overallReadingRate;
  Map<String, DateTime> audioRecent = {};
  Map<String, Map<String, dynamic>> audioPrefs = {},
      audioCollections = {},
      audioSourcePaths = {};
  Map<String, Map<String, dynamic>> get bookPrefs =>
      reading ? readingPrefs : audioPrefs;
  Map<String, Map<String, dynamic>> get collections =>
      reading ? readingCollections : audioCollections;
  String? collectionFilter;
  Map<String, Map<String, dynamic>> readingIndex = {},
      readingPositions = {},
      readingPrefs = {},
      readingCollections = {},
      readingSourcePaths = {};
  late final readingLibrary = ReadingLibrary(widget.repository);
  @override
  void initState() {
    super.initState();
    widget.repository.externalChanges.addListener(_remoteChanged);
    activeFolderScan.addListener(_folderScanChanged);
    folderScanOutcome.addListener(_folderScanFinished);
    personalLibrary.addListener(_libraryChanged);
    widget.audio?.bookFinished.addListener(_audioBookFinished);
    driveBackupService.value = driveBackups;
    // A copy when one is due: on opening and on coming back to the app.
    _backupLifecycle = AppLifecycleListener(
      onResume: () => unawaited(driveBackups.maybeRun()),
    );
    _backupTimer = Timer(
      const Duration(seconds: 20),
      () => unawaited(driveBackups.maybeRun()),
    );
    // A book finished while this page was closed is offered now.
    WidgetsBinding.instance.addPostFrameCallback((_) => _audioBookFinished());
    _initialize();
  }

  /// The player heard an audiobook to its end: offer to rate it and add it
  /// to the library, once.
  void _audioBookFinished() {
    final audio = widget.audio;
    final id = audio?.bookFinished.value;
    if (audio == null || id == null || !mounted) return;
    audio.bookFinished.value = null;
    unawaited(_offerFinishedAudioBook(id, audio));
  }

  void _libraryChanged() {
    _libraryRevision++;
    if (mounted) setState(() {});
    if (_remoteRefresh == null &&
        !personalLibrary.loading &&
        mounted &&
        !metadataSection &&
        !recommendationsSection &&
        !statisticsSection &&
        !petsSection &&
        !videoSection &&
        !musicSection) {
      unawaited(_reload());
    }
  }

  Future<void> _loadPersonalLibrary() async {
    // Local migration only. Old connection settings never start network traffic.
    try {
      await widget.repository.setMeta('obsidian-library-enabled', 'false');
      await personalLibrary.reload();
    } catch (e) {
      if (mounted) {
        setState(
          () => personalLibrary.error =
              'Не удалось загрузить библиотеку: ${describeError(e)}',
        );
      }
    }
  }

  Future<void> _initialize() async {
    var section = await startupSection(widget.repository);
    // Music left «Медиа» for a section of its own: whoever was listening
    // there opens «Музыка» once.
    if (section == 'video' &&
        await widget.repository.meta('media-section') == 'music') {
      section = 'music';
      await widget.repository.setMeta('media-section', 'video');
    }
    await PepeNavLayout.load(widget.repository);
    if (!mounted) return;
    reading = section == 'reading';
    metadataSection = section == 'metadata';
    recommendationsSection = section == 'recommendations';
    statisticsSection = section == 'statistics';
    petsSection = section == 'pets';
    videoSection = section == 'video';
    musicSection = section == 'music';
    recommendationCoverPath = recommendationLibrary.coverOf;
    // The folder is chosen by the books' library, so that one goes first.
    unawaited(
      _loadPersonalLibrary().then((_) {
        if (mounted) return recommendationLibrary.reload();
      }),
    );
    await _reload(restoreDefault: true);
    if (mounted && Platform.isAndroid && widget.assets != null) {
      incomingBooks = AndroidBookFiles(
        onFile: _receiveBook,
        onText: _receiveText,
        onError: (error) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Не удалось открыть полученную книгу: ${describeError(error)}',
                ),
              ),
            );
          }
        },
      )..start();
    }
    if (mounted && Platform.isAndroid) _startHomeWidgets();
  }

  Future<void> _switchSection(bool next, {bool closeDrawer = true}) async {
    if (closeDrawer) Navigator.pop(context);
    if (busy ||
        loading ||
        (!metadataSection &&
            !recommendationsSection &&
            !statisticsSection &&
            !petsSection &&
            !videoSection &&
            !musicSection &&
            reading == next)) {
      return;
    }
    setState(() {
      metadataSection = false;
      recommendationsSection = false;
      statisticsSection = false;
      petsSection = false;
      videoSection = false;
      musicSection = false;
      reading = next;
      _clearSelection();
      books = [];
      containedIn = {};
      roots = [];
      selectedRoot = null;
      _searchDebounce?.cancel();
      query = searchController.text;
      filter = statusFilter = 'all';
      favoritesOnly = false;
      collectionFilter = null;
      loading = true;
    });
    await widget.repository.setMeta(
      'library-section',
      next ? 'reading' : 'audio',
    );
    await _reload(restoreDefault: true);
  }

  @override
  void dispose() {
    widget.audio?.bookFinished.removeListener(_audioBookFinished);
    _backupLifecycle?.dispose();
    _backupTimer?.cancel();
    if (driveBackupService.value == driveBackups) {
      driveBackupService.value = null;
    }
    driveBackups.dispose();
    _mediaLibrary?.dispose();
    if (recommendationCoverPath == recommendationLibrary.coverOf) {
      recommendationCoverPath = null;
    }
    recommendationLibrary.dispose();
    sharedText.dispose();
    widget.repository.externalChanges.removeListener(_remoteChanged);
    activeFolderScan.removeListener(_folderScanChanged);
    folderScanOutcome.removeListener(_folderScanFinished);
    _searchDebounce?.cancel();
    readingSearch.dispose();
    audioSearch.dispose();
    searchFocus.dispose();
    incomingBooks?.dispose();
    homeWidgets?.dispose();
    personalLibrary.removeListener(_libraryChanged);
    personalLibrary.dispose();
    httpClient.close();
    super.dispose();
  }

  void _folderScanChanged() {
    if (mounted) setState(() {});
  }

  /// A folder scan the user left running has ended: report it here.
  void _folderScanFinished() {
    final outcome = folderScanOutcome.value;
    if (outcome == null || !mounted) return;
    folderScanOutcome.value = null;
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        // Flutter keeps snack bars with an action until dismissed.
        persist: false,
        content: Text(outcome.message),
        backgroundColor: outcome.failed ? scheme.error : null,
        action: outcome.failed && widget.assets != null
            ? SnackBarAction(label: 'Папки', onPressed: _manageRoots)
            : null,
      ),
    );
    unawaited(_reload());
  }

  Future<void>? _remoteRefresh;
  bool _remoteAgain = false;
  Future<void> _remoteChanged() {
    if (!mounted) return Future<void>.value();
    _remoteAgain = true;
    return _remoteRefresh ??= _drainRemoteRefresh();
  }

  Future<void> _drainRemoteRefresh() async {
    try {
      do {
        _remoteAgain = false;
        // Service notifications still repaint the archive, but the file shelf
        // is refreshed once after metadata updates have committed.
        await personalLibrary.reload();
        if (mounted) await _reload();
      } while (_remoteAgain && mounted);
    } catch (e) {
      if (mounted) {
        setState(
          () => personalLibrary.error =
              'Не удалось обновить библиотеку: ${describeError(e)}',
        );
      }
    } finally {
      _remoteRefresh = null;
    }
  }

  AndroidBookFiles? incomingBooks;

  /// Android home screen widgets.
  HomeWidgetService? homeWidgets;
  bool _audioPageOpen = false;
  final openReaderHashes = <String>{};

  /// Text shared from another application: an answer goes to the window that
  /// asked for it, anything else is written down in «Рекомендации».
  Future<void> _receiveText(String text) async {
    if (!mounted || AiInbox.deliver(text)) return;
    await _writeDown(text);
  }

  /// Opens a new recommendation, started with [text].
  Future<void> _writeDown(String text) async {
    // Something is open, perhaps a card with unsaved edits: leave it be and
    // write the text down on top of it.
    if (Navigator.of(context).canPop()) {
      final incoming = ValueNotifier<String?>(text);
      // Not awaited: the next shared file must not wait for this page.
      unawaited(
        Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => RecommendationsPage(
              store: recommendations,
              host: recommendationLibrary,
              onCompleted: _archiveRecommendation,
              shared: incoming,
            ),
          ),
        ),
      );
      return;
    }
    setState(() {
      recommendationsSection = true;
      reading = false;
      metadataSection = false;
      statisticsSection = false;
      petsSection = false;
      videoSection = false;
      musicSection = false;
    });
    await widget.repository.setMeta('library-section', 'recommendations');
    if (mounted) sharedText.value = text;
  }

  Future<void> _receiveBook(AndroidBookSource source) async {
    if (!mounted || widget.assets == null) return;
    setState(() => message = 'Открытие полученной книги…');
    final asset = await widget.assets!.addBook(
      source.file,
      persistent: source.persistent,
    );
    if (!mounted) return;
    if (openReaderHashes.contains(asset.hash)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Эта книга уже открыта. К предыдущему экрану можно вернуться кнопкой «Назад».',
          ),
        ),
      );
      return;
    }
    setState(() {
      reading = true;
      metadataSection = false;
      recommendationsSection = false;
      statisticsSection = false;
      petsSection = false;
      videoSection = false;
      musicSection = false;
      selectedRoot = collectionFilter = null;
      favoritesOnly = false;
      query = '';
      readingSearch.clear();
      _searchDebounce?.cancel();
      filter = statusFilter = 'all';
    });
    await widget.repository.setMeta('library-section', 'reading');
    // Do not hold the native intent queue or staging file until the reader closes.
    unawaited(_openReader(asset));
    await _reload();
  }

  Map<String, String> _coverVersions = {};
  Future<void>? _pdfModeMigration;
  Future<void>? _shelfReload;
  bool _reloadAgain = false, _restoreRoot = false;
  Future<void> _reload({bool restoreDefault = false}) {
    _reloadAgain = true;
    _restoreRoot |= restoreDefault;
    return _shelfReload ??= _drainShelfReload();
  }

  Future<void> _drainShelfReload() async {
    try {
      do {
        _reloadAgain = false;
        final restore = _restoreRoot;
        _restoreRoot = false;
        await _reloadOnce(restoreDefault: restore);
      } while (_reloadAgain && mounted);
    } finally {
      _shelfReload = null;
    }
  }

  Future<void> _reloadOnce({bool restoreDefault = false}) async {
    final readingSection = reading;

    try {
      if (!_trashPurged) {
        _trashPurged = true;
        await BookTrash(widget.repository).purgeExpired();
      }
      final repo = widget.repository;
      final assets = widget.assets;
      // Independent reads start together: the database isolate runs them
      // back to back instead of idling between sequential round trips.
      final hiddenFuture = hiddenFiles(repo);
      final trashFuture = BookTrash(repo).list();
      final coverFuture = repo.metadataPrefixes([
        'audio-cover:',
        'audio-cover-hidden:',
      ]);
      final booksFuture = repo.shelfBooks(audio: !readingSection);
      final deletedFuture = readingSection
          ? ReadingBookVisibility(repo).deletedIds()
          : Future.value(<String>{});
      final flagsFuture = repo.metadataPrefixes(
        readingSection
            ? [Repository.removedShelfBookPrefix, 'reading-library-hidden:']
            : [
                Repository.removedShelfBookPrefix,
                'audio-status-override:',
                'audio-library-superseded:',
                'audio-library-hidden:',
                'audio-user-hidden:',
              ],
      );
      final filesFuture =
          assets?.shelfAssets(audio: !readingSection) ??
          Future.value(<LocalAsset>[]);
      final rootsFuture = assets == null
          ? Future.value(<AudioRoot>[])
          : readingSection
          ? ReadingRoots(assets).list().then(
              (list) => list
                  .map(
                    (r) => AudioRoot(r.key, {
                      'root': r.path,
                      'title': r.title,
                      'bookIds': r.availableIds,
                    }),
                  )
                  .toList(),
            )
          : AudioRoots(assets).list();
      final defaultRootFuture = LibraryFolderPreference(
        repo,
        reading: readingSection,
      ).load();
      final containedFuture = readingSection
          ? Future.value(const <(String, String)>[])
          : AudioLibraryRepository(repo.db).containedBooks();
      final summaryFuture = readingSection
          ? Future.value(
              <String, ({int? total, int? position, double speed})>{},
            )
          : AudioLibraryRepository(repo.db).bookSummaries();
      // Attaches handlers to every read at once and rethrows the first error.
      await Future.wait<Object?>([
        hiddenFuture,
        trashFuture,
        coverFuture,
        booksFuture,
        deletedFuture,
        flagsFuture,
        filesFuture,
        rootsFuture,
        defaultRootFuture,
        summaryFuture,
        containedFuture,
      ]);
      // File-less cards are counted on the shelf (see _statusCounts).
      final unavailable =
          (await hiddenFuture)
              .where((f) => f.audio != readingSection && f.tab != 2)
              .length +
          (await trashFuture).where((f) => f.audio != readingSection).length;
      final coverMetadata = await coverFuture;
      final allBooks = await booksFuture;
      final b = <LibraryRecord>[];
      final deleted = await deletedFuture;
      final overrides = <String, String>{};
      final flags = await flagsFuture;
      for (final book in allBooks) {
        if (flags['${Repository.removedShelfBookPrefix}${book.id}'] == '1') {
          continue;
        }
        if ((book.payload!['format'] != 'audio') != readingSection) continue;
        if (readingSection) {
          if (deleted.contains(book.id) ||
              flags['reading-library-hidden:${book.id}'] != '1') {
            b.add(book);
          }
          continue;
        }
        final override = flags['audio-status-override:${book.id}'];
        if (override != null) overrides[book.id] = override;
        if (flags['audio-library-superseded:${book.id}'] != '1' &&
            flags['audio-user-hidden:${book.id}'] != '1' &&
            flags['audio-library-hidden:${book.id}'] != '1') {
          b.add(book);
        }
      }
      // The same files connected twice (an overlapping folder, another
      // grouping mode, a card from another device) must not show up as both
      // the whole book and its unstarted parts. Only hidden on the shelf (see
      // _redundant): the part's card and data stay, and it returns if the
      // whole book goes away.
      final shownIds = {for (final book in b) book.id};
      final wholes = <String, Set<String>>{};
      for (final (part, whole) in await containedFuture) {
        if (shownIds.contains(whole) && shownIds.contains(part)) {
          (wholes[part] ??= {}).add(whole);
        }
      }
      final files = await filesFuture;
      final sources = ReadingShelfSources(files);
      final rootList = await rootsFuture;
      final defaultRoot = await defaultRootFuture;
      final summary = await summaryFuture;
      if (readingSection) {
        try {
          await (_pdfModeMigration ??= migrateLegacyPdfMode(repo));
        } catch (_) {
          /* The listing below tolerates the legacy value anyway. */
        }
        final positionsFuture = readingLibrary.entries('reader:');
        final indexFuture = positionsFuture.then(readingLibrary.shelfIndex);
        final prefsFuture = readingLibrary.entries('reading-book:');
        final sourcePathsFuture = readingLibrary.entries(
          'reading-source-path:',
        );
        final groupsFuture = readingLibrary.entries('reading-collection:');
        final datesFuture = readingLibrary.entries('reading-dates:');
        final orderFuture = repo.meta('reading-sort');
        final reverseFuture = repo.meta('reading-sort-reverse');
        final viewFuture = repo.meta('reading-shelf-view');
        final groupFuture = repo.meta('reading-shelf-group-series');
        // Time estimates are optional; the shelf still lists books.
        final speedsFuture = readingLibrary
            .speedSamples()
            .then<Map<String, ({int ms, int chars})>>(
              (value) => value,
              onError: (Object _) => <String, ({int ms, int chars})>{},
            );
        await Future.wait<Object?>([
          positionsFuture,
          indexFuture,
          prefsFuture,
          sourcePathsFuture,
          groupsFuture,
          datesFuture,
          orderFuture,
          reverseFuture,
          viewFuture,
          groupFuture,
          speedsFuture,
        ]);
        final positions = await positionsFuture;
        final index = await indexFuture;
        final prefs = await prefsFuture;
        final sourcePaths = await sourcePathsFuture;
        final groups = await groupsFuture;
        final dates = await datesFuture;
        final order = await orderFuture ?? 'title';
        final reverse = await reverseFuture;
        final view = await viewFuture;
        final group = await groupFuture;
        final speeds = await speedsFuture;
        if (mounted && reading == readingSection) {
          effectiveReadingInfo = {
            for (final book in b)
              book.id: ReadingLibrary.effective(
                index[sources.first(book.id)?.hash] ?? {},
                prefs[book.id] ?? {},
                dates[book.id] ?? {},
              ),
          };
          var totalMs = 0, totalChars = 0;
          readingRates = {};
          for (final MapEntry(:key, :value) in speeds.entries) {
            totalMs += value.ms;
            totalChars += value.chars;
            final rate = readingRate(value.ms, value.chars);
            if (rate != null) readingRates[key] = rate;
          }
          overallReadingRate = readingRate(totalMs, totalChars);
          readingSortReverse = reverse == '1';
          readingIndex = index;
          readingPositions = positions;
          readingPrefs = prefs;
          readingSourcePaths = sourcePaths;
          readingCollections = groups;
          readingSort = order;
          readingView = _storedShelfView(view);
          readingGroupSeries = _storedShelfGrouping(view, group);
          if (!groups.containsKey(collectionFilter)) collectionFilter = null;
        }
      } else {
        final prefsFuture = readingLibrary.entries('audio-book:');
        final groupsFuture = readingLibrary.entries('audio-collection:');
        final sourcePathsFuture = readingLibrary.entries('audio-source-path:');
        final orderFuture = repo.meta('audio-sort');
        final reverseFuture = repo.meta('audio-sort-reverse');
        final viewFuture = repo.meta('audio-shelf-view');
        final groupFuture = repo.meta('audio-shelf-group-series');
        final recentFuture = AudioLibraryRepository(repo.db).lastPlayed();
        await Future.wait<Object?>([
          prefsFuture,
          groupsFuture,
          sourcePathsFuture,
          orderFuture,
          reverseFuture,
          viewFuture,
          groupFuture,
          recentFuture,
        ]);
        final prefs = await prefsFuture;
        final groups = await groupsFuture;
        final sourcePaths = await sourcePathsFuture;
        final order = await orderFuture ?? 'title';
        final reverse = await reverseFuture;
        final view = await viewFuture;
        final group = await groupFuture;
        final recent = await recentFuture;
        if (mounted && reading == readingSection) {
          audioPrefs = prefs;
          audioCollections = groups;
          audioSourcePaths = sourcePaths;
          audioSort = order;
          audioSortReverse = reverse == '1';
          audioView = _storedShelfView(view);
          audioGroupSeries = _storedShelfGrouping(view, group);
          audioRecent = recent;
          if (!groups.containsKey(collectionFilter)) collectionFilter = null;
        }
      }
      if (mounted && reading == readingSection) {
        setState(() {
          _coverVersions = {
            for (final book in b)
              book.id:
                  '${coverMetadata['audio-cover:${book.id}'] ?? ''}:${coverMetadata['audio-cover-hidden:${book.id}'] ?? ''}',
          };
          books = b;
          containedIn = wholes;
          deletedReadingBooks = deleted;
          unavailableCount = unavailable;
          statusOverrides = overrides;
          roots = rootList;
          pinnedRoot = defaultRoot;
          if (restoreDefault ||
              selectedRoot != null &&
                  !roots.any((r) => r.key == selectedRoot)) {
            selectedRoot = roots.any((r) => r.key == defaultRoot)
                ? defaultRoot
                : null;
          }
          localAssets = files;
          shelfSources = sources;
          audioSummaries = summary;
          loading = false;
        });
      }
      if (readingSection &&
          mounted &&
          reading &&
          !indexing &&
          widget.assets != null) {
        final ids = b
            .where((b) => !deleted.contains(b.id))
            .map((b) => b.id)
            .toSet();
        final missing = files
            .where(
              (a) =>
                  ids.contains(a.bookId) &&
                  !_indexTried.contains(a.hash) &&
                  ReadingLibrary.needsIndex(readingIndex[a.hash], a.filename),
            )
            .toList();
        if (missing.isNotEmpty) _indexBooks(missing);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          message = 'Ошибка чтения: ${describeError(e)}';
          loading = false;
        });
      }
    }
  }

  /// Contents already looked at since the shelf was opened or its folders were
  /// checked, so an unreadable file is not tried in a loop.
  final _indexTried = <String>{};

  Future<void> _indexBooks(List<LocalAsset> files) async {
    setState(() => indexing = true);
    // Covers appear in portions, without waiting for the whole queue.
    final sinceShown = Stopwatch()..start();
    try {
      for (final file in files) {
        if (!mounted) break;
        _indexTried.add(file.hash);
        await readingLibrary.index(widget.assets!, file);
        if (sinceShown.elapsed > const Duration(seconds: 5) && mounted) {
          await _reload();
          sinceShown.reset();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => message = 'Ошибка индексирования: ${describeError(e)}');
      }
    } finally {
      if (mounted) setState(() => indexing = false);
    }
    // Also picks up the books added while these were being read.
    if (mounted) await _reload();
  }

  Map<String, dynamic> _textInfo(LibraryRecord b) {
    return effectiveReadingInfo[b.id] ?? {};
  }

  Map<String, dynamic> _textPosition(LibraryRecord b) {
    final asset = shelfSources.first(b.id);
    return readingPositions[asset?.hash] ?? {};
  }

  String _sourcePath(LibraryRecord book) =>
      readingSourcePaths[book.id]?['relativePath'] as String? ??
      shelfSources.first(book.id)?.filename ??
      '';

  static final _filenamePrefix = RegExp(r'^\s*(\d+(?:[._-]\d+)*[.)]?)\s+');
  static final _titlePrefix = RegExp(r'^\s*\d+[.)\s]');
  String _title(LibraryRecord b) {
    if (!reading) return b.title;
    final title = _textInfo(b)['title'] as String? ?? b.title;
    if ((readingPrefs[b.id]?['overrides'] as Map?)?['title'] != null) {
      return title;
    }
    final filename = p.posix.basename(_sourcePath(b));
    final prefix = _filenamePrefix.firstMatch(filename)?.group(1);
    if (prefix == null || _titlePrefix.hasMatch(title)) {
      return title;
    }
    return '$prefix $title';
  }

  String _readingOrderKey(LibraryRecord b) {
    final path = _sourcePath(b);
    return path.isEmpty ? _title(b) : path;
  }

  String _authors(LibraryRecord b) =>
      ((reading ? _textInfo(b)['authors'] : null) as List? ??
              b.payload!['authors'] as List)
          .join(', ');
  double _fraction(LibraryRecord b) =>
      readingFraction(_textInfo(b), _textPosition(b));

  /// ISO date the book was finished, or '' (sorts after any date).
  String _finishedKey(LibraryRecord b) =>
      _status(b) == 'finished' ? '${_textInfo(b)['finishedAt'] ?? ''}' : '';

  /// Text length in characters; a PDF is estimated from its page count.
  int? _textLength(LibraryRecord b) {
    final length = (_textInfo(b)['length'] as num?)?.toInt() ?? 0;
    if (length > 0) return length;
    final pages = (_textInfo(b)['pdfPages'] as num?)?.toInt() ?? 0;
    return pages > 0 ? pages * 1800 : null;
  }

  String? _textRemaining(LibraryRecord b) {
    if (_status(b) == 'finished') return null;
    final length = (_textInfo(b)['length'] as num?)?.toInt() ?? 0;
    return textRemainingLabel(
      length: length,
      fraction: _fraction(b),
      rate: readingRates[b.id] ?? overallReadingRate,
    );
  }

  String? _lastOpened(LibraryRecord b) =>
      lastOpenedLabel(_textPosition(b)['updatedAt'], DateTime.now());

  Future<void> _allNotes() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ReadingNotesPage(
          repository: widget.repository,
          // From another section (the bar's «Заметки») every book's notes.
          bookIds: reading ? books.map((b) => b.id).toSet() : null,
          onOpen: (note) async {
            if (deletedReadingBooks.contains(note.bookId)) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Файл книги удалён. Добавьте тот же файл, чтобы открыть заметку в тексте.',
                  ),
                ),
              );
              return;
            }
            final asset = localAssets
                .where((a) => a.bookId == note.bookId && a.hash == note.hash)
                .firstOrNull;
            if (asset == null) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Подключите файл этой книги.')),
              );
              return;
            }
            await _openReader(asset, note: note);
          },
        ),
      ),
    );
  }

  Future<void> _pinFolder() => _action(() async {
    final next = selectedRoot == pinnedRoot ? null : selectedRoot;
    await LibraryFolderPreference(
      widget.repository,
      reading: reading,
    ).set(next);
    if (!mounted) return;
    setState(() => pinnedRoot = next);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          next == null
              ? 'По умолчанию будет открываться вся библиотека'
              : 'Эта папка будет открываться по умолчанию',
        ),
      ),
    );
  });

  Future<void> _action(Future<void> Function() work) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await work();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(readingBookActionMessage(e))));
      }
    } finally {
      await _reload();
      if (mounted) setState(() => busy = false);
    }
  }

  void _toggleBook(String id) => setState(() {
    if (!selectedBooks.add(id)) selectedBooks.remove(id);
  });

  Future<void> _openUnavailable() async {
    if (widget.assets == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => HiddenDeletedPage(
          library: personalLibrary,
          initialMedia: reading ? 'book' : 'audio',
        ),
      ),
    );
    if (mounted) await _reload();
  }

  Future<void> _addBook() async {
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => AddBookDialog(audioOnly: !reading),
    );
    if (result != null) {
      await _action(
        () => widget.repository.addBook(
          result['title']!,
          result['author']!,
          result['format']!,
        ),
      );
    }
  }

  Future<void> _manageRoots() => _action(() async {
    if (!reading) await widget.audio?.stop();
    if (!mounted) return;
    final picked = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => reading
            ? ReadingRootsPage(assets: widget.assets!)
            : AudioRootsPage(assets: widget.assets!),
      ),
    );
    // A folder tapped on the folders screen opens the shelf filtered by it.
    if (picked != null) {
      await _reload();
      if (mounted && roots.any((r) => r.key == picked)) {
        setState(() => selectedRoot = picked);
      }
    }
  });

  /// [card]: a card without a file, which takes the chosen one.
  Future<void> _importBook({LibraryRecord? card}) => _action(() async {
    const mimeTypes = [
      'application/epub+zip',
      'application/pdf',
      'application/rtf',
      'text/rtf',
      'text/plain',
      'text/markdown',
      'text/html',
      'application/xml',
      'text/xml',
      'application/x-fictionbook+xml',
      'application/zip',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'application/octet-stream',
    ];
    if (Platform.isAndroid) {
      final source = await pickAndroidBook(mimeTypes);
      if (source == null || !mounted) return;
      final asset = await widget.assets!.addBook(
        source.file,
        persistent: source.persistent,
        card: card?.id,
      );
      if (mounted) await _openReader(asset);
      return;
    }
    final file = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(
          label: 'Книги: EPUB, FB2, TXT, Markdown, HTML, DOCX, RTF, PDF',
          extensions: bookExtensions,
          mimeTypes: mimeTypes,
        ),
      ],
    );
    if (file == null) return;
    final asset = await widget.assets!.addBook(file, card: card?.id);
    if (mounted) await _openReader(asset);
  });

  Future<void> _openReader(LocalAsset asset, {ReadingNote? note}) async {
    if (!openReaderHashes.add(asset.hash)) return;
    try {
      await _showReader(asset, note: note);
    } finally {
      openReaderHashes.remove(asset.hash);
    }
  }

  Future<void> _showReader(LocalAsset asset, {ReadingNote? note}) async {
    await widget.audio?.pause();
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => bookFormat(asset.filename) == 'pdf'
            ? PdfReaderPage(
                assets: widget.assets,
                repository: widget.repository,
                asset: asset,
                initialNote: note,
              )
            : ReaderPage(
                repository: widget.repository,
                asset: asset,
                initialNote: note,
              ),
      ),
    );
    await _reload();
  }

  Future<void> _importAudio({bool folder = false}) async {
    LocalAsset? imported;
    await _action(() async {
      final selectedFolder = folder ? await pickAudioFolder() : null;
      if (folder && selectedFolder == null) return;
      if (selectedFolder != null) {
        if (!mounted) return;
        await widget.audio?.stop();
        if (!mounted) return;
        final count = await showDialog<int>(
          context: context,
          barrierDismissible: false,
          builder: (_) => AudioCatalogDialog(
            folder: selectedFolder,
            assets: widget.assets!,
          ),
        );
        if (count != null && mounted) {
          setState(
            () => message =
                'Подключено книг: $count. Аудиофайлы остаются в исходных папках.',
          );
        }
        return;
      }
      final files =
          selectedFolder?.files ??
          await openFiles(
            acceptedTypeGroups: [
              const XTypeGroup(
                label: 'Аудиокниги',
                extensions: audioExtensions,
                mimeTypes: ['audio/*', 'application/ogg'],
              ),
            ],
          );
      if (!mounted) return;
      if (files.isEmpty) {
        if (folder) throw StateError('В папке нет поддерживаемых аудиофайлов');
        return;
      }
      imported = await showDialog<LocalAsset>(
        context: context,
        barrierDismissible: false,
        builder: (_) => AudioImportDialog(
          files: files,
          assets: widget.assets!,
          initialTitle: selectedFolder?.title,
          sourceRoot: selectedFolder?.root,
        ),
      );
      if (imported == null) return;
      if (mounted) {
        setState(
          () => message = folder
              ? 'Папка подключена. Файлы воспроизводятся без копирования.'
              : 'Аудиокнига скопирована в локальную библиотеку',
        );
      }
    });
    if (imported != null && mounted && widget.audio != null) {
      await _openAudio(imported!);
    }
  }

  Future<void> _openAudio(LocalAsset asset, {bool play = false}) async {
    final book = await widget.repository.record(asset.bookId);
    if (book == null || !mounted || widget.audio == null) return;
    await _action(() => widget.audio!.open(asset, book.title));
    if (!mounted) return;
    if (play && widget.audio!.current?.bookId == asset.bookId) {
      unawaited(widget.audio!.play());
    }
    if (_audioPageOpen) return;
    _audioPageOpen = true;
    try {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => AudioPage(controller: widget.audio!)),
      );
    } finally {
      _audioPageOpen = false;
    }
    await _reload();
  }

  Future<void> _reconnectAudio(LibraryRecord book) => _action(() async {
    final folder = await pickAudioFolder();
    if (folder == null) return;
    await widget.audio?.stop();
    await widget.assets!.connectAudioFolder(
      folder.files,
      root: folder.root!,
      title: book.title,
      replaceBookId: book.id,
    );
    if (mounted) {
      setState(
        () => message = 'Папка подключена заново. Порядок и позиция сохранены.',
      );
    }
  });

  Future<void> _addSession(LibraryRecord book) async {
    final session = await showDialog<({int minutes, DateTime? start})>(
      context: context,
      builder: (_) => const SessionDialog(),
    );
    if (session != null) {
      await _action(
        () => widget.repository.addSession(
          book,
          session.minutes,
          start: session.start,
        ),
      );
    }
  }

  Future<void> _export() => _action(() async {
    final sessions = (await widget.repository.records('session'))
        .where((s) => s.payload?['kind'] == (reading ? 'reading' : 'listening'))
        .toList();
    final text = exportMarkdown(books, sessions);
    if (Platform.isAndroid) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Экспорт Markdown'),
          content: SizedBox(
            width: 600,
            height: dialogBodyHeight(context, 400),
            child: SingleChildScrollView(child: SelectableText(text)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      );
      return;
    }
    final location = await getSaveLocation(
      suggestedName: 'PepeHub Library.md',
      acceptedTypeGroups: [
        const XTypeGroup(label: 'Markdown', extensions: ['md']),
      ],
    );
    if (location != null) {
      await XFile.fromData(
        utf8.encode(text),
        mimeType: 'text/markdown',
      ).saveTo(location.path);
      if (mounted) setState(() => message = 'Markdown экспортирован');
    }
  });
  Future<void> _metadataSection({bool closeDrawer = true}) async {
    if (closeDrawer) Navigator.pop(context);
    if (busy || loading) return;
    setState(() {
      metadataSection = true;
      recommendationsSection = false;
      statisticsSection = false;
      petsSection = false;
      videoSection = false;
      musicSection = false;
      _clearSelection();
    });
    await widget.repository.setMeta('library-section', 'metadata');
    await personalLibrary.reload();
  }

  PepeSection get _section => petsSection
      ? PepeSection.pets
      : videoSection
      ? PepeSection.video
      : musicSection
      ? PepeSection.music
      : statisticsSection
      ? PepeSection.statistics
      : recommendationsSection
      ? PepeSection.recommendations
      : metadataSection
      ? PepeSection.library
      : reading
      ? PepeSection.books
      : PepeSection.audio;

  ShelfNavigation get _navigation => ShelfNavigation(
    current: _section,
    enabled: !busy && !loading,
    onSettings: _appSettings,
    onSelect: _selectSection,
    onOpen: _openNavigationPage,
  );

  void _openNavigationPage(PepeNavItem item) {
    if (busy || loading) return;
    switch (item) {
      case PepeNavItem.notes:
        unawaited(_allNotes());
      case PepeNavItem.vocabulary:
        unawaited(
          Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => VocabularyPage(
                repository: VocabularyRepository(widget.repository),
              ),
            ),
          ),
        );
      default:
        break;
    }
  }

  Future<void> _selectSection(PepeSection section) async {
    if (busy || loading) return;
    switch (section) {
      case PepeSection.books:
        await _switchSection(true, closeDrawer: false);
      case PepeSection.audio:
        await _switchSection(false, closeDrawer: false);
      case PepeSection.video || PepeSection.music:
        final music = section == PepeSection.music;
        setState(() {
          videoSection = !music;
          musicSection = music;
          metadataSection = false;
          recommendationsSection = false;
          statisticsSection = false;
          petsSection = false;
          _clearSelection();
        });
        await widget.repository.setMeta(
          'library-section',
          music ? 'music' : 'video',
        );
      case PepeSection.library:
        await _metadataSection(closeDrawer: false);
      case PepeSection.recommendations:
        setState(() {
          recommendationsSection = true;
          videoSection = false;
          musicSection = false;
          metadataSection = false;
          statisticsSection = false;
          petsSection = false;
          _clearSelection();
        });
        await widget.repository.setMeta('library-section', 'recommendations');
      case PepeSection.statistics:
        setState(() {
          statisticsSection = true;
          petsSection = false;
          videoSection = false;
          musicSection = false;
          recommendationsSection = false;
          metadataSection = false;
          _clearSelection();
        });
        await widget.repository.setMeta('library-section', 'statistics');
      case PepeSection.pets:
        setState(() {
          petsSection = true;
          statisticsSection = false;
          videoSection = false;
          musicSection = false;
          recommendationsSection = false;
          metadataSection = false;
          _clearSelection();
        });
        await widget.repository.setMeta('library-section', 'pets');
    }
  }

  void _journal() => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => ActivityPage(library: personalLibrary)),
  );
  void _appSettings() => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => SettingsPage(library: personalLibrary)),
  );

  Future<void> _openLibraryData() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => LibraryDataPage(library: personalLibrary),
    ),
  );

  Future<void> _focusSearch() async {
    final field = searchKey.currentContext;
    if (field != null) {
      await Scrollable.ensureVisible(
        field,
        duration: const Duration(milliseconds: 180),
        alignment: .1,
      );
    }
    if (mounted) searchFocus.requestFocus();
  }

  void _searchChanged(String value) {
    _searchDebounce?.cancel();
    final section = reading;
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      if (mounted &&
          reading == section &&
          !metadataSection &&
          !recommendationsSection &&
          !statisticsSection &&
          !petsSection &&
          !videoSection &&
          !musicSection) {
        setState(() => query = value);
      }
    });
  }

  /// The former «Серии» view opens as the list grouped by series.
  static String _storedShelfView(String? view) =>
      const ['list', 'covers'].contains(view)
      ? view!
      : view == 'series'
      ? 'list'
      : 'auto';

  static bool _storedShelfGrouping(String? view, String? group) =>
      group == null ? view == 'series' : group == '1';

  Future<void> _setShelfGrouping(bool value) async {
    if (busy || savingView) return;
    final section = reading;
    void apply(bool on) {
      if (section) {
        readingGroupSeries = on;
      } else {
        audioGroupSeries = on;
      }
    }

    setState(() {
      savingView = true;
      apply(value);
    });
    try {
      await widget.repository.setMeta(
        '${section ? 'reading' : 'audio'}-shelf-group-series',
        value ? '1' : '0',
      );
    } catch (e) {
      if (mounted) {
        setState(() => apply(!value));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Не удалось сохранить группировку: ${describeError(e)}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => savingView = false);
    }
  }

  Future<void> _setShelfView(String value) async {
    if (busy || savingView) return;
    final section = reading;
    setState(() => savingView = true);
    try {
      await widget.repository.setMeta(
        '${section ? 'reading' : 'audio'}-shelf-view',
        value,
      );
      if (mounted) {
        setState(() {
          if (section) {
            readingView = value;
          } else {
            audioView = value;
          }
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Не удалось сохранить вид полки: ${describeError(e)}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => savingView = false);
    }
  }

  /// Filters other than the status tabs and the search text.
  int get _activeFilterCount => [
    selectedRoot != null,
    reading && filter != 'all',
    collectionFilter != null,
    favoritesOnly,
  ].where((active) => active).length;

  void _resetFilters() => setState(() {
    selectedRoot = null;
    filter = 'all';
    collectionFilter = null;
    favoritesOnly = false;
  });

  Future<void> _setSortReverse(bool value) async {
    final key = reading ? 'reading-sort-reverse' : 'audio-sort-reverse';
    await _action(() => widget.repository.setMeta(key, value ? '1' : '0'));
  }

  Widget _shelfToolbar() {
    final count = _activeFilterCount;
    final sort = reading ? readingSort : audioSort;
    final orders = {
      'added': 'Недавно добавленные',
      'title': 'По названию',
      'author': 'По автору',
      'series': 'По серии',
      'progress': 'По прогрессу',
      'recent': reading ? 'Недавно открытые' : 'Недавняя активность',
      if (reading) 'finished': 'По дате прочтения',
      if (reading) 'length': 'Сначала короткие',
      if (reading) 'length-desc': 'Сначала длинные',
      if (!reading) 'duration': 'Сначала короткие',
      if (!reading) 'duration-desc': 'Сначала длинные',
    };
    // On a phone everything fits one row, leaving the room to the books.
    final narrow = MediaQuery.sizeOf(context).width < 480;
    return Wrap(
      spacing: narrow ? 2 : 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Badge(
          isLabelVisible: count > 0,
          label: Text('$count'),
          child: narrow
              ? IconButton(
                  key: const ValueKey('shelf-filters'),
                  tooltip: 'Фильтры',
                  visualDensity: VisualDensity.compact,
                  onPressed: busy ? null : _showFilters,
                  icon: const Icon(Icons.filter_alt_outlined),
                )
              : OutlinedButton.icon(
                  key: const ValueKey('shelf-filters'),
                  onPressed: busy ? null : _showFilters,
                  icon: const Icon(Icons.filter_alt_outlined, size: 18),
                  label: const Text('Фильтры'),
                ),
        ),
        PopupMenuButton<String>(
          tooltip: reading ? 'Сортировка книг' : 'Сортировка аудиокниг',
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          icon: const Icon(Icons.sort),
          onSelected: (v) async {
            if (v == 'reverse') {
              await _setSortReverse(!sortReverse);
              return;
            }
            final key = reading ? 'reading-sort' : 'audio-sort';
            await _action(() => widget.repository.setMeta(key, v));
          },
          itemBuilder: (_) => [
            for (final e in orders.entries)
              CheckedPopupMenuItem(
                value: e.key,
                checked: sort == e.key,
                child: Text(e.value),
              ),
            const PopupMenuDivider(),
            CheckedPopupMenuItem(
              key: const ValueKey('sort-reverse'),
              value: 'reverse',
              checked: sortReverse,
              child: const Text('Обратный порядок'),
            ),
          ],
        ),
        _viewChoices(),
        IconButton(
          key: const ValueKey('shelf-select'),
          tooltip: reading ? 'Выбрать книги' : 'Выбрать аудиокниги',
          visualDensity: VisualDensity.compact,
          isSelected: selectionMode,
          onPressed: busy
              ? null
              : () => setState(() {
                  if (selectionMode) {
                    _clearSelection();
                  } else {
                    selecting = true;
                  }
                }),
          icon: const Icon(Icons.checklist),
        ),
        IconButton(
          key: const ValueKey('shelf-refresh'),
          tooltip: 'Проверить папки на новые и удалённые файлы',
          visualDensity: VisualDensity.compact,
          onPressed:
              busy || widget.assets == null || activeFolderScan.value != null
              ? null
              : _refreshFolders,
          icon: const Icon(Icons.sync),
        ),
      ],
    );
  }

  /// A part is left out of «Вся библиотека» when its whole book is shown, and
  /// out of a folder when that folder also holds the whole book; a folder that
  /// only holds the parts still lists them.
  bool _redundant(LibraryRecord book, Set<String>? rootIds) {
    final wholes = containedIn[book.id];
    if (wholes == null) return false;
    return rootIds == null || wholes.any(rootIds.contains);
  }

  List<Object?>? _visibleInputs;
  List<LibraryRecord> _visibleCache = [];
  Timer? _searchDebounce;
  List<LibraryRecord> _visibleBooks() {
    final inputs = <Object?>[
      books,
      roots,
      selectedRoot,
      reading,
      statusFilter,
      filter,
      favoritesOnly,
      collectionFilter,
      query,
      readingSort,
      audioSort,
      readingSortReverse,
      audioSortReverse,
      bookPrefs,
      containedIn,
      audioSummaries,
      audioRecent,
      audioSourcePaths,
      readingSourcePaths,
      readingPositions,
      effectiveReadingInfo,
      shelfSources,
      deletedReadingBooks,
      statusOverrides,
      _libraryRevision,
    ];
    if (listEquals(inputs, _visibleInputs)) return _visibleCache;
    final rootIds = selectedRoot == null
        ? null
        : roots
              .where((r) => r.key == selectedRoot)
              .firstOrNull
              ?.bookIds
              .toSet();
    final terms = catalogSearchTerms(query);
    final visible = books
        .where(
          (b) =>
              (rootIds == null || rootIds.contains(b.id)) &&
              !_redundant(b, rootIds) &&
              // Missing and file-less books live in «Скрытые и недоступные».
              (!reading || !deletedReadingBooks.contains(b.id)) &&
              (statusFilter == 'all' || _status(b) == statusFilter) &&
              (filter == 'all' ||
                  (filter == 'books'
                      ? b.payload!['format'] != 'audio'
                      : b.payload!['format'] == filter)) &&
              (!favoritesOnly || bookPrefs[b.id]?['favorite'] == true) &&
              (collectionFilter == null ||
                  (bookPrefs[b.id]?['collections'] as List? ?? []).contains(
                    collectionFilter,
                  )) &&
              matchesCatalogSearch(
                '${_title(b)} ${_authors(b)} ${_seriesOf(b)?.name ?? ''}',
                terms,
              ),
        )
        .toList();
    if (reading) {
      visible.sort((a, b) {
        // Books without a finish date or an indexed size stay last whichever
        // direction is chosen.
        final missing = switch (readingSort) {
          'finished' => (_finishedKey(a).isEmpty, _finishedKey(b).isEmpty),
          'length' ||
          'length-desc' => (_textLength(a) == null, _textLength(b) == null),
          _ => (false, false),
        };
        if (missing.$1 != missing.$2) return missing.$1 ? 1 : -1;
        var result = missing.$1
            ? 0
            : switch (readingSort) {
                'added' => (b.localOrder ?? 0).compareTo(a.localOrder ?? 0),
                'author' => naturalAudioOrder(_authors(a), _authors(b)),
                'series' => _compareSeries(a, b),
                'progress' => _fraction(b).compareTo(_fraction(a)),
                'recent' => '${_textPosition(b)['updatedAt'] ?? ''}'.compareTo(
                  '${_textPosition(a)['updatedAt'] ?? ''}',
                ),
                'finished' => _finishedKey(b).compareTo(_finishedKey(a)),
                'length' => _textLength(a)!.compareTo(_textLength(b)!),
                'length-desc' => _textLength(b)!.compareTo(_textLength(a)!),
                _ => naturalAudioOrder(
                  _readingOrderKey(a),
                  _readingOrderKey(b),
                ),
              };
        if (result != 0) return readingSortReverse ? -result : result;
        return naturalAudioOrder(_title(a), _title(b));
      });
    }
    if (!reading) {
      visible.sort((a, b) {
        if (audioSort == 'series') {
          final bySeries = _compareSeries(a, b);
          if (bySeries != 0) return bySeries;
        }
        if (audioSort == 'title') {
          final pathA = audioSourcePaths[a.id]?['relativePath'] as String?;
          final pathB = audioSourcePaths[b.id]?['relativePath'] as String?;
          if (pathA != null && pathB != null) {
            final byPath = naturalAudioOrder(pathA, pathB);
            if (byPath != 0) return byPath;
          }
        }
        return compareAudioBooks(
          a,
          b,
          order: audioSort,
          summaries: audioSummaries,
          recent: audioRecent,
        );
      });
      if (audioSortReverse) {
        final reversed = visible.reversed.toList();
        visible
          ..clear()
          ..addAll(reversed);
      }
    }
    _visibleInputs = inputs;
    return _visibleCache = visible;
  }

  @override
  Widget build(BuildContext context) {
    PepeRoot.navigation = _navigation;
    if (petsSection) {
      return PetsSection(
        repository: widget.repository,
        navigation: _navigation,
      );
    }
    if (videoSection || musicSection) {
      return VideoLibraryPage(
        // Each section is a page of its own with its own state.
        key: ValueKey(musicSection ? 'music-section' : 'media-section'),
        repository: videoLibrary,
        navigation: _navigation,
        audio: widget.audio,
        mediaLibrary: mediaLibrary,
        music: musicSection,
      );
    }
    if (statisticsSection) {
      return StatisticsHubPage(
        repository: widget.repository,
        library: personalLibrary,
        audio: widget.audio,
        navigation: _navigation,
        onJournal: _journal,
      );
    }
    if (recommendationsSection) {
      return RecommendationsPage(
        store: recommendations,
        navigation: _navigation,
        onCompleted: _archiveRecommendation,
        library: _recommendationLibrary(),
        progress: _recommendationProgress(),
        files: _recommendationFiles,
        onOpenFile: _openRecommendationFile,
        host: recommendationLibrary,
        shared: sharedText,
      );
    }
    if (metadataSection) {
      return LibraryArchivePage(
        service: personalLibrary,
        navigation: _navigation,
        onSettings: () => unawaited(_openLibraryData()),
      );
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _focusSearch,
      },
      child: Focus(autofocus: true, child: _fileShelf(context)),
    );
  }

  Widget _fileShelf(BuildContext context) {
    final liveCount = books
        .where((b) => !deletedReadingBooks.contains(b.id))
        .length;
    final visible = _visibleBooks();
    // Every match is listed in the same order with or without filters: a
    // "now reading" card above would pull started books out of the list only
    // while no filter is set, so the shelf looked different per folder.
    final listed = visible;
    return ShelfShell(
      title: selectionMode
          ? 'Выбрано: ${selectedBooks.length}'
          : reading
          ? 'Книги'
          : 'Аудиокниги',
      navigation: _navigation,
      bottomNavigationBar: AudioMiniPlayer(controller: widget.audio),
      actions: selectionMode
          ? [
              IconButton(
                tooltip: 'Выбрать все видимые',
                onPressed: () => setState(
                  () => selectedBooks.addAll(visible.map((book) => book.id)),
                ),
                icon: const Icon(Icons.select_all),
              ),
              PopupMenuButton<String>(
                tooltip: 'Действия с выбранными',
                enabled: selectedBooks.isNotEmpty,
                onSelected: _batchBooks,
                itemBuilder: (_) => [
                  if (!reading &&
                      selectedBooks.length > 1 &&
                      widget.assets != null)
                    const PopupMenuItem(
                      value: 'merge',
                      child: Text('Объединить в аудиокнигу'),
                    ),
                  const PopupMenuItem(
                    value: 'favorite',
                    child: Text('Добавить в избранное'),
                  ),
                  const PopupMenuItem(
                    value: 'collection',
                    child: Text('Добавить в коллекцию…'),
                  ),
                  const PopupMenuDivider(),
                  const PopupMenuItem(
                    value: 'planned',
                    child: Text('Статус: В планах'),
                  ),
                  PopupMenuItem(
                    value: 'active',
                    child: Text(reading ? 'Статус: Читаю' : 'Статус: Слушаю'),
                  ),
                  const PopupMenuItem(
                    value: 'paused',
                    child: Text('Статус: Отложена'),
                  ),
                  const PopupMenuItem(
                    value: 'abandoned',
                    child: Text('Статус: Брошена'),
                  ),
                  const PopupMenuItem(
                    value: 'finished',
                    child: Text('Статус: Завершена'),
                  ),
                  if (widget.assets != null) ...const [
                    PopupMenuDivider(),
                    PopupMenuItem(value: 'hide', child: Text('Скрыть с полки')),
                    PopupMenuItem(value: 'delete', child: Text('Удалить…')),
                  ],
                ],
              ),
              IconButton(
                tooltip: 'Отменить выбор',
                onPressed: () => setState(_clearSelection),
                icon: const Icon(Icons.close),
              ),
            ]
          : [
              if (reading)
                IconButton(
                  key: const ValueKey('shelf-notes'),
                  tooltip: 'Все заметки',
                  onPressed: _allNotes,
                  icon: const Icon(Icons.edit_note),
                ),
              IconButton(
                tooltip: 'Папки библиотеки',
                onPressed: busy || widget.assets == null ? null : _manageRoots,
                icon: const Icon(Icons.folder_open),
              ),
              IconButton(
                tooltip: reading
                    ? 'Статистика чтения'
                    : 'Статистика прослушивания',
                icon: const Icon(Icons.bar_chart),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => reading
                        ? ReadingStatisticsPage(
                            repository: widget.repository,
                            library: personalLibrary,
                          )
                        : AudioStatisticsPage(
                            repository: widget.repository,
                            controller: widget.audio,
                            library: personalLibrary,
                          ),
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Добавить',
                icon: const Icon(Icons.add),
                onSelected: (value) {
                  if (value == 'new') _addBook();
                  if (value == 'folder') {
                    if (reading) {
                      _manageRoots();
                    } else {
                      _importAudio(folder: true);
                    }
                  }
                  if (value == 'audio') _importAudio();
                  if (value == 'book') _importBook();
                  if (value == 'export') _export();
                  if (value == 'hidden') _openUnavailable();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'folder',
                    child: Text(
                      reading
                          ? 'Подключить папку книг…'
                          : 'Подключить папку аудиокниг…',
                    ),
                  ),
                  if (reading)
                    const PopupMenuItem(
                      value: 'book',
                      child: Text('Открыть файл…'),
                    ),
                  if (!reading)
                    const PopupMenuItem(
                      value: 'audio',
                      child: Text('Добавить аудиофайлы…'),
                    ),
                  const PopupMenuItem(
                    value: 'new',
                    child: Text('Новая карточка без файла'),
                  ),
                  const PopupMenuDivider(),
                  const PopupMenuItem(
                    value: 'hidden',
                    child: Text('Скрытые и недоступные'),
                  ),
                  PopupMenuItem(
                    value: 'export',
                    child: Text('Экспорт Markdown'),
                  ),
                ],
              ),
              const SizedBox(width: 12),
            ],
      body: SafeArea(
        child: Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1480),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _statusTabs(),
                        // A folder scan continues after its screen closes.
                        if (activeFolderScan.value case final scan?) ...[
                          const SizedBox(height: 12),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 820),
                            child: FolderScanPanel(progress: scan),
                          ),
                        ],
                        if (unavailableCount > 0 && widget.assets != null)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              key: const ValueKey('open-unavailable'),
                              onPressed: _openUnavailable,
                              icon: const Icon(
                                Icons.visibility_off_outlined,
                                size: 18,
                              ),
                              label: Text(
                                'Скрытые и корзина: $unavailableCount',
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (message.startsWith('Ошибка')) Text(message),
                        // Nothing to look through on an empty shelf.
                        if (books.isNotEmpty ||
                            roots.isNotEmpty ||
                            loading) ...[
                          const SizedBox(height: 8),
                          TextField(
                            key: searchKey,
                            controller: searchController,
                            focusNode: searchFocus,
                            onChanged: _searchChanged,
                            decoration: InputDecoration(
                              hintText: 'Название, автор или серия',
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: searchController.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: 'Очистить поиск',
                                      icon: const Icon(Icons.close),
                                      onPressed: () {
                                        _searchDebounce?.cancel();
                                        searchController.clear();
                                        setState(() => query = '');
                                        searchFocus.requestFocus();
                                      },
                                    ),
                              filled: true,
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (reading && indexing)
                            const LinearProgressIndicator(),
                          _shelfToolbar(),
                          ..._activeFilters(),
                        ],
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),
                if (loading)
                  const SliverToBoxAdapter(
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (visible.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(40),
                      child: Column(
                        children: [
                          const Icon(
                            Icons.bookmarks_outlined,
                            size: 52,
                            color: Color(0xff779083),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            liveCount == 0
                                ? 'Начните с первой книги'
                                : 'Ничего не найдено',
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (!reading && widget.audioError != null)
                            Text(
                              widget.audioError!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          const SizedBox(height: 8),
                          Text(
                            liveCount == 0
                                ? reading
                                      ? 'Подключите папку с книгами или добавьте один файл.'
                                      : 'Подключите папку с аудиокнигами или добавьте файлы.'
                                : 'Попробуйте изменить поиск или фильтр.',
                            textAlign: TextAlign.center,
                          ),
                          if (books.isEmpty) ...[
                            const SizedBox(height: 20),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton.icon(
                                  key: const ValueKey('empty-folder'),
                                  onPressed: busy || widget.assets == null
                                      ? null
                                      : reading
                                      ? _manageRoots
                                      : () => _importAudio(folder: true),
                                  icon: const Icon(Icons.folder_open),
                                  label: const Text('Подключить папку'),
                                ),
                                OutlinedButton.icon(
                                  key: const ValueKey('empty-file'),
                                  onPressed: busy || widget.assets == null
                                      ? null
                                      : reading
                                      ? _importBook
                                      : _importAudio,
                                  icon: const Icon(Icons.note_add_outlined),
                                  label: Text(
                                    reading
                                        ? 'Добавить файл'
                                        : 'Добавить файлы',
                                  ),
                                ),
                                TextButton(
                                  onPressed: busy ? null : _addBook,
                                  child: const Text('Новая карточка без файла'),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  // Both display modes build only visible shelf rows/tiles.
                  sliver: SliverLayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.crossAxisExtent;
                      final covers = _useCovers(width);
                      if (groupSeries && !covers) {
                        return _seriesSliver(listed);
                      }
                      if (!covers) {
                        return SliverList.builder(
                          itemCount: listed.length,
                          itemBuilder: (_, i) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _bookCard(listed[i]),
                          ),
                        );
                      }
                      final gap = width < 600 ? 12.0 : 18.0;
                      final columns = width < 300
                          ? 1
                          : (width / 210).floor().clamp(width < 900 ? 2 : 4, 8);
                      final scale =
                          MediaQuery.textScalerOf(context).scale(14) / 14;
                      final tile = (width - gap * (columns - 1)) / columns;
                      final rows = groupSeries ? _seriesRows(listed) : null;
                      return SliverGrid.builder(
                        itemCount: rows?.length ?? listed.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          crossAxisSpacing: gap,
                          mainAxisSpacing: gap,
                          mainAxisExtent:
                              tile * (reading ? 1.5 : 1) +
                              (reading ? 160 : 184) * scale,
                        ),
                        itemBuilder: (_, i) => rows == null
                            ? _bookTile(listed[i], tile)
                            : switch (rows[i]) {
                                _SeriesRow row => _seriesTile(row, tile),
                                _BookRow(:final book) => _bookTile(book, tile),
                              },
                      );
                    },
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 40)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _status(LibraryRecord book) {
    if (book.payload!['format'] != 'audio') {
      return textShelfStatus(
        manual:
            (readingPrefs[book.id]?['overrides'] as Map?)?['status'] as String?,
        stored: book.payload!['status'] as String,
        fraction: _fraction(book),
      );
    }
    if (statusOverrides.containsKey(book.id)) return statusOverrides[book.id]!;
    final status = book.payload!['status'] as String;
    if (['finished', 'paused', 'abandoned'].contains(status)) return status;
    return (audioSummaries[book.id]?.position ?? 0) > 0 ? 'active' : status;
  }

  /// Checks the connected folders for new, changed and removed files in the
  /// background: the shelf stays usable, the scan panel shows progress and
  /// can cancel, and the result is reported when it ends. Only files that
  /// changed since the last check are read again.
  Future<void> _refreshFolders() async {
    final assets = widget.assets;
    if (assets == null || activeFolderScan.value != null) return;
    final readingSection = reading;
    final progress = FolderScanProgress('Проверка папок');
    activeFolderScan.value = progress;
    FolderScanOutcome outcome;
    try {
      var added = 0, missing = 0, errors = 0, checked = 0;
      final failed = <String>[];
      if (readingSection) {
        final store = ReadingRoots(assets);
        final all = await store.list();
        final list = all.where((r) => r.key == selectedRoot).toList();
        final roots = list.isEmpty ? all : list;
        final result = await store.refreshEach(roots, progress: progress);
        checked = result.checked;
        added = result.added;
        missing = result.missing;
        errors = result.errors;
        failed.addAll(result.failed);
        _indexTried.clear();
      } else {
        final store = AudioRoots(assets);
        final all = await store.list();
        final list = all.where((r) => r.key == selectedRoot).toList();
        final roots = list.isEmpty ? all : list;
        for (final (index, root) in roots.indexed) {
          progress.update(
            title: roots.length == 1
                ? 'Проверка «${root.title}»'
                : 'Папка ${index + 1} из ${roots.length}: ${root.title}',
          );
          try {
            final result = await store.refresh(root, progress: progress);
            checked++;
            added += result.added;
            missing += result.missing;
            errors += result.errors;
          } on FolderScanCancelled {
            rethrow;
          } catch (e) {
            failed.add('«${root.title}»: ${describeError(e)}');
          }
        }
      }
      final changes = [
        if (added > 0) 'новых: $added',
        if (missing > 0) 'пропало: $missing',
        if (errors > 0) 'не прочитано: $errors',
      ].join(', ');
      outcome = failed.isNotEmpty
          ? FolderScanOutcome(
              '${failed.join('\n')}\nОстальные папки проверены: $checked'
              '${changes.isEmpty ? '' : ' ($changes)'}',
              failed: true,
            )
          : FolderScanOutcome(
              checked == 0
                  ? 'Папки не подключены. Подключите их в «Папки библиотеки».'
                  : changes.isEmpty
                  ? 'Изменений нет'
                  : 'Папки проверены: $changes',
            );
    } on FolderScanCancelled {
      outcome = const FolderScanOutcome(
        'Проверка отменена. Библиотека не изменилась.',
      );
    } catch (e) {
      outcome = FolderScanOutcome(
        'Не удалось проверить папки: ${describeError(e)}',
        failed: true,
      );
    } finally {
      activeFolderScan.value = null;
    }
    if (!mounted) return;
    await _reload();
    // Reported through the shared outcome so it looks like other scans.
    folderScanOutcome.value = outcome;
  }

  void _checkBookClosed(String id) {
    if (localAssets.any(
      (asset) => asset.bookId == id && openReaderHashes.contains(asset.hash),
    )) {
      throw StateError('Сначала закройте эту книгу');
    }
  }

  /// Cover of a shelf book, or a placeholder in its place.
  Widget _shelfCover(LibraryRecord book) {
    final audio = book.payload!['format'] == 'audio';
    final scheme = Theme.of(context).colorScheme;
    return audio && widget.assets != null
        ? AudioCover(
            key: ValueKey('${book.id}:${_coverVersions[book.id]}'),
            assets: widget.assets!,
            bookId: book.id,
          )
        : !audio && _textInfo(book)['cover'] != null
        ? Image.file(
            File(_textInfo(book)['cover'] as String),
            fit: BoxFit.cover,
            cacheWidth: 160,
            errorBuilder: (_, _, _) => const Icon(Icons.menu_book, size: 28),
          )
        : ColoredBox(
            color: scheme.surfaceContainerHighest,
            child: Icon(
              audio ? Icons.headphones_outlined : Icons.auto_stories_outlined,
              size: 28,
              color: scheme.primary,
            ),
          );
  }

  Widget _bookCard(LibraryRecord book) {
    final audio = book.payload!['format'] == 'audio';
    final asset = shelfSources.first(book.id);
    final summary = audioSummaries[book.id];
    final selected = widget.audio?.current?.bookId == book.id;
    final scheme = Theme.of(context).colorScheme;
    final status = _status(book);
    final deleted = !audio && deletedReadingBooks.contains(book.id);
    final fraction = !audio
        ? _fraction(book)
        : summary?.total == null ||
              summary!.total! <= 0 ||
              summary.position == null
        ? null
        : (summary.position! / summary.total!).clamp(0.0, 1.0);
    final details = audio
        ? ''
        : [_textRemaining(book), _lastOpened(book)].nonNulls.join(' · ');
    return Material(
      key: ValueKey('book-card:${book.id}'),
      color: selected ? scheme.primaryContainer : scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onLongPress: busy ? null : () => _toggleBook(book.id),
        onTap: busy
            ? null
            : selectionMode
            ? () => _toggleBook(book.id)
            : deleted
            ? () => _deletedBookInfo(book)
            : asset == null
            ? () => _bookSource(book)
            : () => audio ? _openAudio(asset) : _openReader(asset),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 54,
                height: 81,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Stack(
                    children: [
                      Positioned.fill(child: _shelfCover(book)),
                      if (selectionMode)
                        Positioned(
                          top: 0,
                          left: 0,
                          child: Checkbox(
                            value: selectedBooks.contains(book.id),
                            onChanged: busy
                                ? null
                                : (_) => _toggleBook(book.id),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${bookPrefs[book.id]?['favorite'] == true ? '★ ' : ''}${_title(book)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.book(scheme.onSurface, size: 17),
                    ),
                    if (_authors(book).isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          _authors(book),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (_seriesLabel(book) case final series
                        when series.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          series,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10, color: scheme.primary),
                        ),
                      ),
                    if (!audio && asset == null)
                      const Text(
                        'Файл не подключён на этом устройстве',
                        style: TextStyle(fontSize: 11),
                      ),
                    const SizedBox(height: 9),
                    Wrap(
                      spacing: 12,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ShelfStatus(
                          deleted ? 'deleted' : status,
                          activeLabel: reading ? 'Читаю' : 'Слушаю',
                          finishedLabel: 'Завершена',
                        ),
                        if (audio || asset != null || (fraction ?? 0) > 0)
                          Text(
                            !audio
                                ? '${formatLabel(book.payload!['format'] as String?)} · ${((fraction ?? 0) * 100).toStringAsFixed(1)}%'
                                : fraction == null
                                ? 'Аудиокнига'
                                : '${(fraction * 100).round()}% прослушано',
                            style: TextStyle(
                              fontSize: 10,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                    if (audio && audioRemainingLabel(summary) != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          audioRemainingLabel(summary)!,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (!audio && !deleted && details.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          details,
                          key: ValueKey('book-details:${book.id}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (fraction != null) ...[
                      const SizedBox(height: 9),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: fraction,
                          minHeight: 3,
                          color: status == 'finished'
                              ? scheme.onSurfaceVariant
                              : scheme.primary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              _bookMenuButton(book),
            ],
          ),
        ),
      ),
    );
  }

  List<Object?>? _countInputs;
  Map<String, int> _counts = {};
  Map<String, int> _statusCounts() {
    final inputs = <Object?>[
      books,
      reading,
      deletedReadingBooks,
      shelfSources,
      statusOverrides,
      readingPrefs,
      containedIn,
    ];
    if (listEquals(inputs, _countInputs)) return _counts;
    final counts = <String, int>{};
    void add(String key) => counts[key] = (counts[key] ?? 0) + 1;
    for (final book in books) {
      if (_redundant(book, null)) continue;
      if (deletedReadingBooks.contains(book.id)) {
        add('deleted');
      } else {
        add('all');
        add(_status(book));
      }
    }
    _countInputs = inputs;
    return _counts = counts;
  }

  Widget _statusTabs() {
    final colors = PepeColors.of(context);
    final counts = _statusCounts();
    int count(String key) => counts[key] ?? 0;
    final labels = {
      'all': 'Все',
      'active': reading ? 'Читаю' : 'Слушаю',
      'planned': 'В планах',
      'paused': 'Отложены',
      'abandoned': 'Брошены',
      'finished': 'Завершены',
    };
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.line)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final entry in labels.entries)
              Semantics(
                button: true,
                selected: statusFilter == entry.key,
                child: InkWell(
                  key: ValueKey('status-tab:${entry.key}'),
                  onTap: () => setState(() {
                    statusFilter = entry.key;
                    _clearSelection();
                  }),
                  child: Container(
                    height: 46,
                    margin: const EdgeInsets.only(right: 22),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          width: 3,
                          color: statusFilter == entry.key
                              ? colors.accent
                              : Colors.transparent,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          entry.value,
                          style: TextStyle(
                            fontFamily: AppFonts.display,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            letterSpacing: .3,
                            color: statusFilter == entry.key
                                ? colors.accent
                                : colors.muted,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${count(entry.key)}',
                          style: TextStyle(
                            fontSize: 13,
                            color: statusFilter == entry.key
                                ? colors.accent
                                : colors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _coverPlaceholder(bool audio, PepeColors colors) => ColoredBox(
    color: colors.raised,
    child: Center(
      child: Icon(
        audio ? Icons.headphones_outlined : Icons.auto_stories_outlined,
        size: 34,
        color: colors.muted,
      ),
    ),
  );

  /// Cover tile used on wide windows.
  Widget _bookTile(LibraryRecord book, double width) {
    final audio = book.payload!['format'] == 'audio';
    final asset = shelfSources.first(book.id);
    final summary = audioSummaries[book.id];
    final playing = widget.audio?.current?.bookId == book.id;
    final colors = PepeColors.of(context);
    final status = _status(book);
    final deleted = !audio && deletedReadingBooks.contains(book.id);
    final total = summary?.total, position = summary?.position;
    final double? fraction = !audio
        ? _fraction(book).clamp(0.0, 1.0)
        : total == null || position == null || total <= 0
        ? null
        : (position / total).clamp(0.0, 1.0);
    final cover = _textInfo(book)['cover'];
    return Material(
      key: ValueKey('book-card:${book.id}'),
      color: playing
          ? Color.lerp(colors.surface, colors.accent, .18)
          : colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onLongPress: busy ? null : () => _toggleBook(book.id),
        onTap: busy
            ? null
            : selectionMode
            ? () => _toggleBook(book.id)
            : deleted
            ? () => _deletedBookInfo(book)
            : asset == null
            ? () => _bookSource(book)
            : () => audio ? _openAudio(asset) : _openReader(asset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: width * (audio ? 1 : 1.5),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  audio && widget.assets != null
                      ? AudioCover(
                          key: ValueKey(
                            'tile:${book.id}:${_coverVersions[book.id]}',
                          ),
                          assets: widget.assets!,
                          bookId: book.id,
                        )
                      : !audio && cover != null
                      ? Image.file(
                          File(cover as String),
                          fit: BoxFit.cover,
                          cacheWidth: (width * 2).round(),
                          errorBuilder: (_, _, _) =>
                              _coverPlaceholder(audio, colors),
                        )
                      : _coverPlaceholder(audio, colors),
                  if (selectionMode)
                    Positioned(
                      top: 4,
                      left: 4,
                      child: Checkbox(
                        value: selectedBooks.contains(book.id),
                        onChanged: busy ? null : (_) => _toggleBook(book.id),
                      ),
                    ),
                  if (fraction != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: fraction,
                        minHeight: 4,
                        color: status == 'finished'
                            ? colors.muted
                            : colors.accent,
                        backgroundColor: Colors.black.withValues(alpha: .4),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 2, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${bookPrefs[book.id]?['favorite'] == true ? '★ ' : ''}${_title(book)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.book(colors.text, size: 15),
                    ),
                    if (_authors(book).isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          _authors(book),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: colors.muted),
                        ),
                      ),
                    if (audio && audioRemainingLabel(summary) != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          audioRemainingLabel(summary)!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: colors.muted),
                        ),
                      ),
                    if (!audio && !deleted && _textRemaining(book) != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          _textRemaining(book)!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: colors.muted),
                        ),
                      ),
                    const Spacer(),
                    Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: ShelfStatus(
                                  deleted ? 'deleted' : status,
                                  activeLabel: reading ? 'Читаю' : 'Слушаю',
                                  finishedLabel: 'Завершена',
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                fraction == null
                                    ? (audio
                                          ? 'Аудио'
                                          : formatLabel(
                                              book.payload!['format']
                                                  as String?,
                                            ))
                                    : '${(fraction * 100).round()}%',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colors.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _bookMenuButton(book),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
