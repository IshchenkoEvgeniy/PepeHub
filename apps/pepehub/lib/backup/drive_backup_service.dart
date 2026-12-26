import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/repository.dart';
import '../diagnostics/error_log.dart';
import 'google_drive.dart';
import 'pepehub_backup.dart';

/// How often copies go to the Drive: every N days, 0 by hand only.
const backupIntervalKey = 'backup-drive-interval-days';

/// How many copies of this device stay on the Drive.
const backupKeepKey = 'backup-drive-keep';
const _lastAtKey = 'backup-drive-last-at';
const _lastDigestKey = 'backup-drive-last-digest';
const _lastErrorKey = 'backup-drive-last-error';

const backupIntervalChoices = [1, 2, 3, 7, 14, 30];
const backupKeepChoices = [5, 10, 30, 60, 100];
const defaultBackupInterval = 1, defaultBackupKeep = 30;

String backupIntervalLabel(int days) => switch (days) {
  0 => 'Только вручную',
  1 => 'Каждый день',
  2 => 'Через день',
  7 => 'Раз в неделю',
  14 => 'Раз в две недели',
  30 => 'Раз в месяц',
  _ => 'Каждые $days дн.',
};

/// What the device is called in the list of copies.
String backupDeviceLabel() {
  if (kIsWeb) return 'Браузер';
  if (Platform.isAndroid) return 'Телефон';
  try {
    return 'Компьютер ${Platform.localHostname}';
  } catch (_) {
    return 'Компьютер';
  }
}

/// Copies of PepeHub on the user's Google Drive: on schedule when the app
/// is opened, by hand, and trimmed to the chosen number per device.
class DriveBackupService extends ChangeNotifier {
  final Repository repository;
  final GoogleAccount? account;

  /// Builds the backup of everything the app has open right now.
  final PepeHubBackup Function() backup;

  /// The Drive for a token source; replaced in tests.
  final GoogleDrive Function(Future<String?> Function() token) driveFor;
  DriveBackupService(
    this.repository, {
    required this.account,
    required this.backup,
    GoogleDrive Function(Future<String?> Function())? driveFor,
  }) : driveFor = driveFor ?? GoogleDrive.new;

  bool busy = false;
  String? progress;
  GoogleDrive? _drive;

  GoogleDrive _driveNow() => _drive ??= driveFor(() async => account?.token());

  Future<int> interval() async =>
      int.tryParse(await repository.meta(backupIntervalKey) ?? '') ??
      defaultBackupInterval;
  Future<int> keep() async =>
      int.tryParse(await repository.meta(backupKeepKey) ?? '') ??
      defaultBackupKeep;
  Future<DateTime?> lastAt() async =>
      DateTime.tryParse(await repository.meta(_lastAtKey) ?? '')?.toLocal();
  Future<String?> lastError() => repository.meta(_lastErrorKey);

  Future<void> setInterval(int days) async {
    await repository.setMeta(backupIntervalKey, '$days');
    notifyListeners();
  }

  Future<void> setKeep(int count) async {
    await repository.setMeta(backupKeepKey, '$count');
    notifyListeners();
  }

  /// Google's sign-in. True when access was granted; the address of the
  /// account is asked from the Drive when Google did not tell it.
  Future<bool> signIn() async {
    final token = await account?.token(interactive: true);
    if (token == null) return false;
    _drive = null;
    if (await account!.email() == null) {
      try {
        await account!.rememberEmail(await _driveNow().accountEmail());
      } catch (_) {
        // Shown as «Аккаунт Google» until it is known.
      }
    }
    await account!.rememberEmail(null);
    notifyListeners();
    return true;
  }

  Future<void> signOut() async {
    await account?.signOut();
    _drive = null;
    notifyListeners();
  }

  /// Called when the app opens or comes back: a copy when one is due and
  /// something changed. Silent: errors are kept for the settings page.
  Future<void> maybeRun({DateTime? now}) async {
    if (busy || account == null) return;
    final days = await interval();
    if (days <= 0) return;
    final last = await lastAt();
    final at = now ?? DateTime.now();
    // An hour of slack: «every day» at about the same time still counts.
    if (last != null &&
        at.difference(last) < Duration(days: days) - const Duration(hours: 1)) {
      return;
    }
    try {
      if (await account!.token() == null) return;
      await backupNow();
    } catch (_) {
      // Recorded by backupNow; the next opening tries again.
    }
  }

  /// Makes a copy and sends it to the Drive. Unless [force], nothing is
  /// sent when nothing changed since the last copy. Returns the new file.
  Future<DriveBackupFile?> backupNow({bool force = false}) async {
    if (busy) return null;
    busy = true;
    progress = 'Собираю копию…';
    notifyListeners();
    try {
      final device = backupDeviceLabel();
      final bytes = await backup().create(device: device);
      final digest = await compute(backupContentDigest, bytes);
      if (!force && digest == await repository.meta(_lastDigestKey)) {
        await repository.setMeta(
          _lastAtKey,
          DateTime.now().toUtc().toIso8601String(),
        );
        // What the Drive has is all there is.
        await _clearError();
        return null;
      }
      progress = 'Отправляю на Google Диск…';
      notifyListeners();
      final drive = _driveNow();
      final deviceId = await repository.deviceId();
      final file = await drive.upload(
        PepeHubBackup.fileName(device, DateTime.now()),
        bytes,
        device: device,
        deviceId: deviceId,
      );
      await repository.setMeta(_lastDigestKey, digest);
      await repository.setMeta(
        _lastAtKey,
        DateTime.now().toUtc().toIso8601String(),
      );
      await _clearError();
      progress = 'Убираю старые копии…';
      notifyListeners();
      try {
        await _trim(drive, deviceId);
      } catch (e, stack) {
        // The copy is safe; old ones go after the next one.
        ErrorLog.record(e, stack, context: 'Старые копии на Google Диске');
      }
      return file;
    } catch (e) {
      await repository.setMeta(_lastErrorKey, '$e');
      rethrow;
    } finally {
      busy = false;
      progress = null;
      notifyListeners();
    }
  }

  /// Copies of this device beyond the chosen number go to the Drive's
  /// trash, oldest first. Other devices keep theirs.
  Future<void> _trim(GoogleDrive drive, String deviceId) async {
    final limit = await keep();
    final mine = [
      for (final file in await drive.list())
        if (file.deviceId == deviceId) file,
    ];
    for (final old in mine.skip(limit)) {
      await drive.trash(old.id);
    }
  }

  Future<void> _clearError() => repository.db.customStatement(
    'DELETE FROM metadata WHERE key=?',
    [_lastErrorKey],
  );

  Future<List<DriveBackupFile>> list() => _driveNow().list();

  Future<PepeHubBackupPreview> open(DriveBackupFile file) async {
    final bytes = await _driveNow().download(file.id);
    return backup().inspect(bytes);
  }

  Future<void> trash(DriveBackupFile file) => _driveNow().trash(file.id);
}
