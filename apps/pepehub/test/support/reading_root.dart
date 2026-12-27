import 'dart:io';

import 'package:drift/native.dart';
import 'package:pepehub/audio/audio_folder.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';
import 'package:pepehub/reader/reading_roots.dart';

/// One device with its own database that reads books from [folder].
class ReadingDevice {
  final Directory folder, _data;
  final AppDatabase db;
  late final Repository repo = Repository(db);
  late final AssetStore assets = AssetStore(repo, _data);
  late final ReadingRoots roots = ReadingRoots(assets);
  ReadingDevice._(this.folder, this._data, this.db);

  static Future<ReadingDevice> open(Directory folder) async => ReadingDevice._(
    folder,
    await Directory.systemTemp.createTemp('reading-device-'),
    AppDatabase(NativeDatabase.memory()),
  );

  /// Connects the folder, or checks it again.
  Future<ReadingRoot> scan() async => roots.connect(
    await scanAudioFolder(folder.path, books: true),
    skipUnreadable: true,
  );

  Future<LocalAsset> book(String filename) async =>
      (await assets.list()).singleWhere((a) => a.filename == filename);

  Future<void> close() async {
    await db.close();
    await _data.delete(recursive: true);
  }
}

Future<void> withReadingFolder(
  Future<void> Function(Directory folder) body,
) async {
  final folder = await Directory.systemTemp.createTemp('reading-folder-');
  try {
    await body(folder);
  } finally {
    await folder.delete(recursive: true);
  }
}

Map<String, dynamic> readingSession(
  String id,
  LocalAsset book, {
  DateTime? start,
  int minutes = 10,
}) {
  final from = start ?? DateTime(2026, 5, 1, 10);
  return {
    'id': id,
    'bookId': book.bookId,
    'hash': book.hash,
    'startedAt': from.toUtc().toIso8601String(),
    'endedAt': from.add(Duration(minutes: minutes)).toUtc().toIso8601String(),
    'position': 1,
    'spans': <Object?>[],
    'events': <Object?>[],
    'closed': true,
  };
}
