import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../data/repository.dart';
import '../diagnostics/user_message.dart';
import '../library/activity_store.dart';
import '../library/cover_download.dart';
import '../library/cover_sync.dart';
import '../library/library_backup.dart';
import '../library/library_folder_storage.dart';
import '../library/library_repository.dart';
import '../library/models.dart';
import '../library/note_store.dart';
import '../media/asset_store.dart';
import 'recommendation_cards.dart';
import 'recommendation_store.dart';

/// «Рекомендации» in the library folder: a subfolder of its own, like
/// «Медиа», which versions without it neither read nor clean up.
const recommendationFolderProfile = LibraryFolderProfile(
  subfolder: 'Рекомендации',
  ownsFolder: false,
  baselineKey: 'recommendations-storage-baseline-v1',
  chainKey: 'recommendations-storage-chain-v1',
  cleanupKey: 'recommendations-storage-cleanup-v1',
  revisionTable: 'recommendations_folder_revision_v1',
  triggerName: 'recommendations_folder',
  stores: [
    RecommendationStore.catalogKey,
    'obsidian-activity:${RecommendationStore.namespace}',
    'obsidian-notes:${RecommendationStore.namespace}',
  ],
  settingPrefixes: [],
  seriesLengthPrefix: 'recommendations-series-length:',
  trashRetentionKey: 'recommendations-trash-retention-days',
  nativeJournals: false,
  mediaTypes: {
    'book',
    'author',
    'series',
    recommendationFolderType,
    recommendationGenreType,
    recommendationWorksType,
  },
  shelves: {'book': 'Книги', 'author': 'Авторы', 'series': 'Серии'},
  trash: 'Корзина',
  seriesFallback: 'Серия',
  document: 'pepehub-recommendation',
  unnamedTypes: {
    recommendationFolderType,
    recommendationGenreType,
    recommendationWorksType,
  },
  newestWins: true,
  readme: '''# PepeHub: рекомендации

Книги/, Авторы/, Серии/ — записи «хочу почитать», по файлу на запись.
library.json и objects/ — служебный каталог и версии данных для обмена.
covers/<SHA-256>.png — сохранённые обложки.

Это часть папки PepeHub-library: синхронизируйте её целиком.
Изменяйте данные в PepeHub. Сами книги хранятся отдельно.
''',
);

LibraryBackup recommendationBackup(RecommendationLibrary library) =>
    LibraryBackup.catalog(
      library,
      profile: recommendationFolderProfile,
      format: 'pepehub-recommendations',
      fileStem: 'PepeHub-recommendations',
      folder: 'recommendation-backups',
      reload: library.reload,
      assets: library.assets,
    );

/// The recommendations with their covers, exchanged through the folder the
/// books' library chose.
class RecommendationLibrary extends ChangeNotifier
    implements LibraryFolderHost {
  @override
  final Repository local;
  final AssetStore? assets;
  final RecommendationStore store;

  /// Saves covers that are only links.
  final http.Client? client;
  RecommendationLibrary(this.local, {this.assets, this.client})
    : store = RecommendationStore(local) {
    store.covers = covers;
  }

  late final folderStorage = LibraryFolderStorage(
    this,
    profile: recommendationFolderProfile,
    portable: (_) => true,
  );

  @override
  LibraryRepository get repository => store.cards;
  @override
  ActivityStore? get history =>
      ActivityStore(local, RecommendationStore.namespace, catalog: repository);
  @override
  NoteStore? get notes =>
      NoteStore(local, RecommendationStore.namespace, catalog: repository);
  @override
  CoverSync? get covers => assets == null
      ? null
      : CoverSync.local(assets!, namespace: RecommendationStore.namespace);
  @override
  String? coverHash(LibraryItem item) =>
      CoverSync.referenceHash('${item.value('cover') ?? ''}');
  @override
  String? coverPath(LibraryItem item) => _path(item.value('cover'));

  String? _path(Object? reference) {
    final hash = CoverSync.referenceHash(reference);
    if (hash == null || covers == null) return null;
    final path = covers!.path(hash);
    return File(path).existsSync() ? path : null;
  }

  /// The kept cover of a record, or null.
  String? coverOf(RecommendedBook book) => _path(book.savedCover);

  bool _disposed = false;
  String? error;
  Future<void>? _reloading;

  /// The folder brought changes from another device.
  @override
  Future<void> loadCached() async {
    if (_disposed) return;
    await store.mergeRepeated();
    if (!_disposed) notifyListeners();
  }

  /// Exchanges the records with the library folder, when one is connected,
  /// then saves the covers that are only links.
  Future<void> reload() =>
      _reloading ??= _reload().whenComplete(() => _reloading = null);

  Future<void> _reload() async {
    if (_disposed) return;
    try {
      // Moves a shelf of an earlier version into the catalog first.
      await store.load();
      if (await folderStorage.synchronize()) await loadCached();
      error = null;
    } on LibraryFolderPending {
      // The folder is still receiving files; the next check retries.
    } catch (e) {
      error = 'Не удалось обновить папку библиотеки: ${describeError(e)}';
    }
    if (_disposed) return;
    notifyListeners();
    unawaited(fetchCovers());
  }

  // --- covers -------------------------------------------------------------

  final _failed = <String>{};
  Future<void>? _fetching;
  bool _again = false;

  /// Saves the covers that are only links.
  Future<void> fetchCovers() {
    _again = true;
    return _fetching ??= () async {
      try {
        while (_again && !_disposed) {
          _again = false;
          await _fetchCovers();
        }
      } catch (e) {
        debugPrint('Recommendation covers: ${describeError(e)}');
      } finally {
        _fetching = null;
      }
    }();
  }

  Future<void> _fetchCovers() async {
    if (client == null || covers == null) return;
    final books = (await store.load()).books;
    final found = <String, ({String url, String? cover})>{};
    Future<void> flush() async {
      if (found.isEmpty || _disposed) return;
      await store.attachCovers(Map.of(found));
      found.clear();
      if (!_disposed) notifyListeners();
    }

    for (final book in books) {
      if (_disposed) return;
      final url = book.catalog.coverUrl;
      if (url == null || _path(book.savedCover) != null) continue;
      if (await _save(url) case final cover?) {
        found[book.id] = (url: url, cover: cover);
        if (found.length >= 8) await flush();
      }
    }
    await flush();
  }

  /// Null when the picture cannot be had now; asked once per run.
  Future<String?> _save(String url) async {
    if (_failed.contains(url)) return null;
    try {
      final bytes = await downloadCover(client!, Uri.parse(url));
      return 'pepehub-cover:${await covers!.upload(bytes)}';
    } catch (_) {
      _failed.add(url);
      return null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    folderStorage.dispose();
    super.dispose();
  }
}
