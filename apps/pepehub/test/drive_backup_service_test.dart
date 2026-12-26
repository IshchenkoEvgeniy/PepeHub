import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pepehub/backup/drive_backup_service.dart';
import 'package:pepehub/backup/google_drive.dart';
import 'package:pepehub/backup/pepehub_backup.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/media/asset_store.dart';

class _Account extends GoogleAccount {
  _Account(super.repository);
  bool granted = true;
  @override
  Future<String?> token({bool interactive = false}) async {
    if (interactive) granted = true;
    return granted ? 'token' : null;
  }

  @override
  Future<void> signOut() async => granted = false;
}

/// The part of the Drive API backups use, in memory.
http.Response _json(Object? data, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

class _FakeDrive {
  final files = <String, Map<String, dynamic>>{};
  final contents = <String, List<int>>{};
  var _next = 0;
  int uploads = 0;

  Future<http.Response> handle(http.Request request) async {
    expect(request.headers['Authorization'] ?? 'session', isNotEmpty);
    final path = request.url.path;
    if (request.method == 'GET' && path == '/drive/v3/about') {
      return _json({
        'user': {'emailAddress': 'reader@example.test'},
      });
    }
    if (request.method == 'GET' && path == '/drive/v3/files') {
      final q = request.url.queryParameters['q']!;
      final found = files.values.where((f) {
        if (f['trashed'] == true) return false;
        if (q.contains('mimeType=')) return f['mimeType'] != 'application/zip';
        return f['mimeType'] == 'application/zip';
      }).toList();
      return _json({'files': found});
    }
    if (request.method == 'POST' && path == '/drive/v3/files') {
      final id = 'folder${_next++}';
      files[id] = {...jsonDecode(request.body) as Map, 'id': id};
      return _json({'id': id});
    }
    if (request.method == 'POST' && path == '/upload/drive/v3/files') {
      final id = 'file${_next++}';
      files[id] = {
        ...jsonDecode(request.body) as Map,
        'id': id,
        'createdTime': DateTime.utc(2026, 1, 1, 0, 0, _next).toIso8601String(),
      };
      return http.Response(
        '',
        200,
        headers: {'location': 'https://upload.test/session/$id'},
      );
    }
    if (request.method == 'PUT' && request.url.host == 'upload.test') {
      final id = request.url.pathSegments.last;
      files[id]!['size'] = '${request.bodyBytes.length}';
      contents[id] = request.bodyBytes;
      uploads++;
      return _json(files[id]);
    }
    if (request.method == 'GET' &&
        request.url.queryParameters['alt'] == 'media') {
      return http.Response.bytes(contents[request.url.pathSegments.last]!, 200);
    }
    if (request.method == 'PATCH') {
      files[request.url.pathSegments.last]!['trashed'] = true;
      return http.Response('{}', 200);
    }
    return http.Response('unexpected ${request.method} $path', 500);
  }

  List<Map<String, dynamic>> get live => [
    for (final f in files.values)
      if (f['mimeType'] == 'application/zip' && f['trashed'] != true) f,
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('copies go to the Drive on schedule, only when something changed, '
      'and old ones of this device are trimmed', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final local = Repository(db);
    final root = await Directory.systemTemp.createTemp('drive-backup-');
    addTearDown(() => root.delete(recursive: true));
    final drive = _FakeDrive();
    final client = MockClient(drive.handle);
    // A copy made by another device stays whatever this one keeps.
    drive.files['other'] = {
      'id': 'other',
      'name': 'PepeHub-backup-other.zip',
      'mimeType': 'application/zip',
      'createdTime': '2025-01-01T00:00:00Z',
      'appProperties': {'device': 'Компьютер', 'deviceId': 'pc'},
    };
    final service = DriveBackupService(
      local,
      account: _Account(local),
      backup: () => PepeHubBackup(local, assets: AssetStore(local, root)),
      driveFor: (token) => GoogleDrive(token, client: client),
    );
    addTearDown(service.dispose);
    await service.setKeep(2);

    final start = DateTime(2026, 12, 21, 10);
    await service.maybeRun(now: start);
    expect(drive.uploads, 1);
    // The same day: not due yet.
    await service.maybeRun(now: start.add(const Duration(hours: 3)));
    expect(drive.uploads, 1);
    // Due, but nothing changed: nothing is sent.
    await service.maybeRun(now: start.add(const Duration(days: 2)));
    expect(drive.uploads, 1);

    for (var i = 0; i < 3; i++) {
      await local.setMeta('reading-note:n$i', '{"text":"$i"}');
      await service.backupNow();
    }
    expect(drive.uploads, 4);
    final mine = drive.live.where(
      (f) => (f['appProperties'] as Map)['deviceId'] != 'pc',
    );
    expect(mine, hasLength(2));
    expect(drive.live.map((f) => f['id']), contains('other'));
    expect(await service.lastError(), isNull);

    final listed = await service.list();
    expect(listed, hasLength(3));
    final preview = await service.open(listed.first);
    expect(preview.sections, contains(PepeHubBackupSection.notes));
  });

  test('a sent copy is no failure when old ones could not be removed, and a '
      'past failure goes once all is saved', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final local = Repository(db);
    final root = await Directory.systemTemp.createTemp('drive-backup-');
    addTearDown(() => root.delete(recursive: true));
    final drive = _FakeDrive();
    var online = true, trimming = true;
    final client = MockClient((request) async {
      if (!online) throw http.ClientException('offline');
      if (!trimming && request.method == 'PATCH') {
        throw http.ClientException('offline');
      }
      return drive.handle(request);
    });
    final service = DriveBackupService(
      local,
      account: _Account(local),
      backup: () => PepeHubBackup(local, assets: AssetStore(local, root)),
      driveFor: (token) => GoogleDrive(token, client: client),
    );
    addTearDown(service.dispose);
    await service.setKeep(1);
    await service.backupNow();
    trimming = false;
    await local.setMeta('reading-note:n', '{"text":"1"}');
    expect(await service.backupNow(), isNotNull);
    expect(await service.lastError(), isNull);

    online = false;
    await expectLater(service.backupNow(force: true), throwsA(anything));
    expect(await service.lastError(), isNotNull);
    online = true;
    // Nothing changed since the copy that was sent.
    expect(await service.backupNow(), isNull);
    expect(await service.lastError(), isNull);
  });

  test('signing in counts even when Google does not say the address; the '
      'Drive tells it', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final local = Repository(db);
    final drive = _FakeDrive();
    final client = MockClient(drive.handle);
    final account = _Account(local)..granted = false;
    final service = DriveBackupService(
      local,
      account: account,
      backup: () => PepeHubBackup(local),
      driveFor: (token) => GoogleDrive(token, client: client),
    );
    addTearDown(service.dispose);
    expect(await account.signedIn(), isFalse);
    expect(await service.signIn(), isTrue);
    expect(await account.signedIn(), isTrue);
    expect(await account.email(), 'reader@example.test');
  });
}
