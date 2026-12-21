import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../data/repository.dart';

/// OAuth clients of the PepeHub project in Google Cloud. They name the app,
/// not a user: every user signs in with an account of their own.
const googleAndroidClientId =
    '59149465037-lv9gbvr6g6luau17ekaloqnh316keemg.apps.googleusercontent.com';
const googleDesktopClientId =
    '59149465037-1funbktm8li09csc76a6gr73ei1a83ra.apps.googleusercontent.com';

/// Google does not treat an installed app's secret as a secret: it ships in
/// the program. Empty until the Desktop client's secret is set.
const googleDesktopClientSecret = '';

/// Only the files PepeHub itself creates; the rest of the Drive is unseen.
const googleDriveScope = 'https://www.googleapis.com/auth/drive.file';

/// Device-only: the sign-in never travels in a backup or the library folder.
const _refreshKey = 'google-drive-refresh-token';
const _emailKey = 'google-drive-account';

/// Set once Google granted access. Android does not always say which
/// account it was, so the email alone cannot tell who is signed in.
const _signedInKey = 'google-drive-signed-in';

/// The signed-in Google account and fresh access tokens for it.
abstract class GoogleAccount {
  /// Null on platforms where signing in is not available.
  static GoogleAccount? forPlatform(Repository repository) {
    if (kIsWeb) return null;
    if (Platform.isAndroid) return _AndroidGoogleAccount(repository);
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      return _DesktopGoogleAccount(repository);
    }
    return null;
  }

  final Repository repository;
  GoogleAccount(this.repository);

  /// Whether this build can sign in at all.
  bool get available => true;

  Future<String?> email() => repository.meta(_emailKey);

  /// Whether access was granted on this device and not withdrawn here.
  Future<bool> signedIn() async =>
      await repository.meta(_signedInKey) == '1' ||
      await repository.meta(_emailKey) != null;

  /// The account's address learnt some other way (from the Drive).
  Future<void> rememberEmail(String? email) => _remember(email);

  /// A token for the Drive. [interactive] may show Google's sign-in;
  /// otherwise null when the user is not signed in.
  Future<String?> token({bool interactive = false});

  Future<void> signOut();

  Future<void> _remember(String? email) async {
    await repository.setMeta(_signedInKey, '1');
    if (email != null && email.isNotEmpty) {
      await repository.setMeta(_emailKey, email);
    }
  }

  Future<void> _forget() async {
    for (final key in [_emailKey, _refreshKey, _signedInKey]) {
      await repository.db.customStatement('DELETE FROM metadata WHERE key=?', [
        key,
      ]);
    }
  }
}

/// The system account chooser of Google Play services.
class _AndroidGoogleAccount extends GoogleAccount {
  _AndroidGoogleAccount(super.repository);
  static const _channel = MethodChannel('app.pepehub/google-drive');

  @override
  Future<String?> token({bool interactive = false}) async {
    final result = await _channel.invokeMapMethod<String, Object?>('token', {
      'interactive': interactive,
    });
    if (result == null) return null;
    await _remember(result['email'] as String?);
    return result['token'] as String?;
  }

  @override
  Future<void> signOut() async {
    try {
      final current = await token();
      if (current != null) {
        // Withdraws PepeHub's access; the copies stay on the Drive.
        await http.post(
          Uri.https('oauth2.googleapis.com', '/revoke', {'token': current}),
        );
        await _channel.invokeMethod<void>('signOut', {'token': current});
      }
    } catch (_) {
      // Offline: forgotten here; access can be withdrawn in the account.
    } finally {
      await _forget();
    }
  }
}

/// Google's page in the browser; the answer comes back to a port on this
/// computer (loopback), the code is exchanged with PKCE.
class _DesktopGoogleAccount extends GoogleAccount {
  _DesktopGoogleAccount(super.repository, {http.Client? client})
    : _client = client ?? http.Client();
  final http.Client _client;
  String? _token;
  DateTime _expires = DateTime(0);

  @override
  bool get available => googleDesktopClientSecret.isNotEmpty;

  @override
  Future<String?> token({bool interactive = false}) async {
    if (_token != null && DateTime.now().isBefore(_expires)) return _token;
    final refresh = await repository.meta(_refreshKey);
    if (refresh != null) {
      final response = await _client.post(
        Uri.https('oauth2.googleapis.com', '/token'),
        body: {
          'client_id': googleDesktopClientId,
          'client_secret': googleDesktopClientSecret,
          'refresh_token': refresh,
          'grant_type': 'refresh_token',
        },
      );
      if (response.statusCode == 200) return _accept(response.body);
      // A revoked or expired grant: sign in again.
      if (response.statusCode == 400 || response.statusCode == 401) {
        await _forget();
      } else {
        throw GoogleDriveException('Google не ответил: ${response.statusCode}');
      }
    }
    if (!interactive) return null;
    if (!available) {
      throw const GoogleDriveException(
        'Вход в Google на компьютере ещё не настроен в этой сборке',
      );
    }
    return _signIn();
  }

  Future<String?> _accept(String body) async {
    final data = jsonDecode(body) as Map<String, dynamic>;
    _token = data['access_token'] as String?;
    _expires = DateTime.now().add(
      Duration(seconds: ((data['expires_in'] as num?) ?? 3600).toInt() - 60),
    );
    if (data['refresh_token'] case final String refresh) {
      await repository.setMeta(_refreshKey, refresh);
    }
    if (data['id_token'] case final String id) {
      // The email is in the token's payload; it is only shown, not trusted.
      try {
        final payload = id.split('.')[1];
        final claims = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(payload))),
        ) as Map;
        await _remember(claims['email'] as String?);
      } catch (_) {}
    }
    return _token;
  }

  Future<String?> _signIn() async {
    final random = Random.secure();
    String randomText(int bytes) => base64Url
        .encode(List.generate(bytes, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    final verifier = randomText(48), state = randomText(16);
    final challenge = base64Url
        .encode(sha256.convert(ascii.encode(verifier)).bytes)
        .replaceAll('=', '');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirect = 'http://127.0.0.1:${server.port}';
    try {
      final opened = await launchUrl(
        Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
          'client_id': googleDesktopClientId,
          'redirect_uri': redirect,
          'response_type': 'code',
          'scope': 'openid email $googleDriveScope',
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
          'state': state,
          'access_type': 'offline',
          'prompt': 'consent',
        }),
        mode: LaunchMode.externalApplication,
      );
      if (!opened) {
        throw const GoogleDriveException('Не удалось открыть браузер');
      }
      final request = await server.first.timeout(const Duration(minutes: 5));
      final query = request.uri.queryParameters;
      final ok = query['state'] == state && query['code'] != null;
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write(
          '<!DOCTYPE html><meta charset="utf-8"><title>PepeHub</title>'
          '<body style="font-family:sans-serif;padding:3em">'
          '<h2>${ok ? 'Готово' : 'Вход не выполнен'}</h2>'
          '<p>${ok ? 'Можно вернуться в PepeHub.' : 'Закройте вкладку и попробуйте ещё раз.'}</p>',
        );
      await request.response.close();
      if (!ok) return null;
      final response = await _client.post(
        Uri.https('oauth2.googleapis.com', '/token'),
        body: {
          'client_id': googleDesktopClientId,
          'client_secret': googleDesktopClientSecret,
          'code': query['code'],
          'code_verifier': verifier,
          'redirect_uri': redirect,
          'grant_type': 'authorization_code',
        },
      );
      if (response.statusCode != 200) {
        throw GoogleDriveException(
          'Google не подтвердил вход: ${response.statusCode}',
        );
      }
      return await _accept(response.body);
    } on TimeoutException {
      return null;
    } finally {
      await server.close(force: true);
    }
  }

  @override
  Future<void> signOut() async {
    final refresh = await repository.meta(_refreshKey);
    _token = null;
    try {
      if (refresh != null) {
        await _client.post(
          Uri.https('oauth2.googleapis.com', '/revoke', {'token': refresh}),
        );
      }
    } catch (_) {
      // Offline: the grant is forgotten here and can be revoked in Google.
    } finally {
      await _forget();
    }
  }
}

class GoogleDriveException implements Exception {
  final String message;
  const GoogleDriveException(this.message);
  @override
  String toString() => message;
}

/// One backup on the Drive.
class DriveBackupFile {
  final String id, name;
  final int size;
  final DateTime createdAt;

  /// Who made it: «Телефон», «Компьютер»…, from the file's properties.
  final String device;

  /// The installation that made it: old copies are trimmed per device.
  final String deviceId;
  const DriveBackupFile({
    required this.id,
    required this.name,
    required this.size,
    required this.createdAt,
    required this.device,
    this.deviceId = '',
  });
}

/// The few Drive calls backups need, in one visible folder.
class GoogleDrive {
  static const folderName = 'PepeHub — резервные копии';
  static const _folderType = 'application/vnd.google-apps.folder';
  final Future<String?> Function() token;
  final http.Client client;
  GoogleDrive(this.token, {http.Client? client})
    : client = client ?? http.Client();

  String? _folder;

  Future<Map<String, String>> _headers([Map<String, String>? extra]) async {
    final value = await token();
    if (value == null) {
      throw const GoogleDriveException('Войдите в Google');
    }
    return {'Authorization': 'Bearer $value', ...?extra};
  }

  Never _fail(http.BaseResponse response, String what) {
    if (response.statusCode == 401) {
      throw const GoogleDriveException('Google попросил войти заново');
    }
    if (response.statusCode == 403) {
      throw const GoogleDriveException(
        'Google отказал в доступе: нет места на Диске или доступ отозван',
      );
    }
    throw GoogleDriveException('$what: ошибка ${response.statusCode}');
  }

  /// The signed-in account's address, as the Drive knows it.
  Future<String?> accountEmail() async {
    final response = await client.get(
      Uri.https('www.googleapis.com', '/drive/v3/about', {
        'fields': 'user(emailAddress)',
      }),
      headers: await _headers(),
    );
    if (response.statusCode != 200) return null;
    final user = (jsonDecode(utf8.decode(response.bodyBytes)) as Map)['user'];
    return user is Map ? user['emailAddress'] as String? : null;
  }

  /// The backups folder, created on first use.
  Future<String> folder() async {
    if (_folder case final id?) return id;
    final found = await client.get(
      Uri.https('www.googleapis.com', '/drive/v3/files', {
        'q': "mimeType='$_folderType' and name='$folderName' and trashed=false",
        'fields': 'files(id)',
        'spaces': 'drive',
      }),
      headers: await _headers(),
    );
    if (found.statusCode != 200) _fail(found, 'Папка на Диске');
    final files =
        (jsonDecode(utf8.decode(found.bodyBytes)) as Map)['files'] as List;
    if (files.isNotEmpty) return _folder = (files.first as Map)['id'] as String;
    final created = await client.post(
      Uri.https('www.googleapis.com', '/drive/v3/files', {'fields': 'id'}),
      headers: await _headers({'Content-Type': 'application/json'}),
      body: jsonEncode({'name': folderName, 'mimeType': _folderType}),
    );
    if (created.statusCode != 200) _fail(created, 'Папка на Диске');
    return _folder =
        (jsonDecode(utf8.decode(created.bodyBytes)) as Map)['id'] as String;
  }

  /// Backups in the folder, newest first.
  Future<List<DriveBackupFile>> list() async {
    final parent = await folder();
    final result = <DriveBackupFile>[];
    String? page;
    do {
      final response = await client.get(
        Uri.https('www.googleapis.com', '/drive/v3/files', {
          'q': "'$parent' in parents and trashed=false",
          'fields':
              'nextPageToken,files(id,name,size,createdTime,appProperties)',
          'orderBy': 'createdTime desc',
          'pageSize': '200',
          'pageToken': ?page,
        }),
        headers: await _headers(),
      );
      if (response.statusCode != 200) _fail(response, 'Список копий');
      final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
      for (final raw in data['files'] as List) {
        final file = raw as Map;
        final name = '${file['name']}';
        if (!name.endsWith('.zip')) continue;
        result.add(
          DriveBackupFile(
            id: file['id'] as String,
            name: name,
            size: int.tryParse('${file['size']}') ?? 0,
            createdAt:
                DateTime.tryParse('${file['createdTime']}')?.toLocal() ??
                DateTime(0),
            device: '${(file['appProperties'] as Map?)?['device'] ?? ''}',
            deviceId: '${(file['appProperties'] as Map?)?['deviceId'] ?? ''}',
          ),
        );
      }
      page = data['nextPageToken'] as String?;
    } while (page != null);
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return result;
  }

  /// Uploads [bytes] in one resumable session, so a large copy is sent
  /// without a size limit of a simple upload.
  Future<DriveBackupFile> upload(
    String name,
    Uint8List bytes, {
    required String device,
    required String deviceId,
  }) async {
    final parent = await folder();
    final start = await client.post(
      Uri.https('www.googleapis.com', '/upload/drive/v3/files', {
        'uploadType': 'resumable',
        'fields': 'id,name,size,createdTime',
      }),
      headers: await _headers({
        'Content-Type': 'application/json; charset=UTF-8',
        'X-Upload-Content-Type': 'application/zip',
        'X-Upload-Content-Length': '${bytes.length}',
      }),
      body: jsonEncode({
        'name': name,
        'parents': [parent],
        'mimeType': 'application/zip',
        'appProperties': {
          'device': device,
          'deviceId': deviceId,
          'format': 'pepehub-backup',
        },
      }),
    );
    final session = start.headers['location'];
    if (start.statusCode != 200 || session == null) {
      _fail(start, 'Загрузка копии');
    }
    final sent = await client.put(
      Uri.parse(session),
      headers: {'Content-Type': 'application/zip'},
      body: bytes,
    );
    if (sent.statusCode != 200 && sent.statusCode != 201) {
      _fail(sent, 'Загрузка копии');
    }
    final data = jsonDecode(utf8.decode(sent.bodyBytes)) as Map;
    return DriveBackupFile(
      id: data['id'] as String,
      name: '${data['name']}',
      size: int.tryParse('${data['size']}') ?? bytes.length,
      createdAt:
          DateTime.tryParse('${data['createdTime']}')?.toLocal() ??
          DateTime.now(),
      device: device,
      deviceId: deviceId,
    );
  }

  Future<Uint8List> download(String id) async {
    final response = await client.get(
      Uri.https('www.googleapis.com', '/drive/v3/files/$id', {'alt': 'media'}),
      headers: await _headers(),
    );
    if (response.statusCode != 200) _fail(response, 'Скачивание копии');
    return response.bodyBytes;
  }

  /// Into the Drive's trash: an extra copy removed by mistake can still be
  /// brought back there for 30 days.
  Future<void> trash(String id) async {
    final response = await client.patch(
      Uri.https('www.googleapis.com', '/drive/v3/files/$id'),
      headers: await _headers({'Content-Type': 'application/json'}),
      body: jsonEncode({'trashed': true}),
    );
    if (response.statusCode != 200) _fail(response, 'Удаление копии');
  }
}
