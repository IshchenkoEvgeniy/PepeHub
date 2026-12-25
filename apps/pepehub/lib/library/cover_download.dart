import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Downloads a cover picture: HTTPS only, at most three redirects and 16 MiB.
Future<Uint8List> downloadCover(http.Client client, Uri uri) async {
  const timeout = Duration(seconds: 20);
  // Author.Today shrinks the picture by the address: take the original.
  if (uri.host == 'cm.author.today') {
    uri = Uri(scheme: uri.scheme, host: uri.host, path: uri.path);
  }
  final data = BytesBuilder(copy: false);
  for (var redirect = 0; ; redirect++) {
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty || redirect > 3) {
      throw StateError('Небезопасный адрес обложки');
    }
    final response = await client
        .send(http.Request('GET', uri)..followRedirects = false)
        .timeout(timeout);
    if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
      await response.stream.listen((_) {}).cancel();
      uri = uri.resolve(response.headers['location'] ?? '');
      continue;
    }
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > 16777216) {
      await response.stream.listen((_) {}).cancel();
      throw StateError('Не удалось скачать обложку');
    }
    await for (final chunk in response.stream.timeout(timeout)) {
      data.add(chunk);
      if (data.length > 16777216) throw StateError('Обложка больше 16 МиБ');
    }
    return data.takeBytes();
  }
}
