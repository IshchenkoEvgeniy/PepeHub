import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import '../data/repository.dart';
import '../diagnostics/error_log.dart';
import '../diagnostics/user_message.dart';
import '../storage/folder_files.dart';
import 'pepehome_export.dart';

/// The running service; set by the app, null in tests that do not need it.
final pepeHomeExportService = ValueNotifier<PepeHomeExportService?>(null);

/// Keeps one file with this device's reading and listening time in the folder
/// PepeHome reads. Off until the user chooses the folder.
class PepeHomeExportService extends ChangeNotifier {
  final Repository repository;
  final String deviceName;
  final DateTime Function() now;

  /// Saves what the player has not written yet.
  final Future<void> Function()? flush;
  PepeHomeExportService(
    this.repository, {
    required this.deviceName,
    this.flush,
    this.now = DateTime.now,
  });

  static const _folderKey = 'pepehome-export-folder';
  static const _digestKey = 'pepehome-export-digest';
  static const _atKey = 'pepehome-export-at';

  /// Hash of the file as it was written: a file that differs was damaged or
  /// rolled back.
  static const _fileKey = 'pepehome-export-file';

  String? folder, error;
  DateTime? lastAt;
  bool busy = false;
  bool _disposed = false;
  AppLifecycleListener? _lifecycle;
  Timer? _first, _timer;

  Future<void> start() async {
    folder = await repository.meta(_folderKey);
    lastAt = DateTime.tryParse(await repository.meta(_atKey) ?? '')?.toLocal();
    _watch();
    _changed();
  }

  void _watch() {
    if (_disposed || folder == null || _lifecycle != null) return;
    _lifecycle = AppLifecycleListener(onHide: () => unawaited(exportNow()));
    _first = Timer(const Duration(seconds: 20), () => unawaited(exportNow()));
    _timer = Timer.periodic(
      const Duration(minutes: 10),
      (_) => unawaited(exportNow()),
    );
  }

  void _unwatch() {
    _lifecycle?.dispose();
    _lifecycle = null;
    _first?.cancel();
    _timer?.cancel();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _unwatch();
    super.dispose();
  }

  /// Uses [root] from now on and writes the first file.
  Future<void> connect(String root) async {
    if (await folderFileSystem(root).hash('library.json') != null) {
      throw StateError(
        'Это папка библиотеки PepeHub. Выберите для PepeHome отдельную папку',
      );
    }
    await repository.setMeta(_folderKey, root);
    folder = root;
    _watch();
    await exportNow(force: true);
  }

  /// Stops writing. The file already in the folder stays.
  Future<void> disconnect() async {
    _unwatch();
    folder = error = null;
    await repository.db.customStatement(
      'DELETE FROM metadata WHERE key IN (?,?,?,?)',
      [_folderKey, _digestKey, _atKey, _fileKey],
    );
    lastAt = null;
    _changed();
  }

  /// Writes the file when the time changed, once a day even when it did not
  /// (a fresh file without a day means «не читал», an old one «нет данных»),
  /// and when the file is gone. True when it was written.
  ///
  /// A call during a write is carried out after it: the write may have read
  /// the time before the last session, or be for the previous folder.
  Future<bool> exportNow({bool force = false}) {
    final running = _running;
    if (running == null) {
      return _running = _export(force).whenComplete(() => _running = null);
    }
    _forceNext |= force;
    return _next ??= running.then((_) {
      final forced = _forceNext;
      _next = null;
      _forceNext = false;
      return exportNow(force: forced);
    });
  }

  Future<bool>? _running, _next;
  bool _forceNext = false;

  Future<bool> _export(bool force) async {
    final root = folder;
    if (root == null || _disposed) return false;
    busy = true;
    _changed();
    try {
      await flush?.call();
      final device = sha256
          .convert(utf8.encode(await repository.deviceId()))
          .toString()
          .substring(0, 16);
      final body = await buildPepeHomeExport(repository);
      final digest = await Isolate.run(
        () => sha256.convert(utf8.encode(jsonEncode(body))).toString(),
      );
      final files = folderFileSystem(root), name = 'pepehub-$device.json';
      final present = await files.hash(name);
      final at = now(), last = lastAt;
      if (!force &&
          present != null &&
          present == await repository.meta(_fileKey) &&
          digest == await repository.meta(_digestKey) &&
          last != null &&
          DateTime(last.year, last.month, last.day) ==
              DateTime(at.year, at.month, at.day)) {
        error = null;
        return false;
      }
      final header = {
        'format': 'pepehome-source',
        'version': 1,
        'source': 'pepehub',
        'deviceId': device,
        'deviceName': deviceName,
        'generatedAt': at.toUtc().toIso8601String(),
      };
      final bytes = await Isolate.run(
        () => utf8.encode(jsonEncode({...header, ...body})),
      );
      await _write(files, name, bytes, present);
      // Another folder was chosen meanwhile: it has no file yet.
      if (folder != root) return false;
      await repository.setMeta(_fileKey, sha256.convert(bytes).toString());
      await repository.setMeta(_digestKey, digest);
      await repository.setMeta(_atKey, at.toUtc().toIso8601String());
      lastAt = at;
      error = null;
      return true;
    } catch (e, stack) {
      error = describeError(e);
      ErrorLog.record(e, stack, context: 'Данные для PepeHome');
      return false;
    } finally {
      busy = false;
      _changed();
    }
  }

  static Future<void> _write(
    FolderFileSystem files,
    String name,
    Uint8List bytes,
    String? expected,
  ) async {
    final stage = await files.stage(
      FolderFileEntry(
        path: name,
        hash: sha256.convert(bytes).toString(),
        bytes: bytes.length,
        clock: const {'00000000-0000-4000-8000-000000000001': 1},
      ),
    );
    try {
      await stage.prepare();
      await stage.reset();
      for (var at = 0; at < bytes.length; at += folderChunkSize) {
        await stage.append(
          at,
          bytes.sublist(at, (at + folderChunkSize).clamp(0, bytes.length)),
        );
      }
      await stage.publish(expected);
    } finally {
      await stage.discard();
    }
  }
}
