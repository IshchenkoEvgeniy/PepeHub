import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show instantiateImageCodec;

import 'package:ffi/ffi.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../diagnostics/user_message.dart';
import '../library/cover_download.dart';
import '../media/android_book_files.dart' show bookFilesChannel;
import 'pepe_widgets.dart';
import 'shelf_components.dart';

/// Picture search in the user's browser.
Uri coverSearchUri(String query, {String word = 'обложка'}) => Uri.https(
  'www.google.com',
  '/search',
  {'tbm': 'isch', 'q': '${query.trim()} $word'},
);

/// A copied link of a picture: the address itself, a `data:` picture, or the
/// address inside a link of a picture search. Null for any other text.
({Uri? uri, Uint8List? bytes})? copiedPicture(String text) {
  text = text.trim();
  if (text.startsWith('data:image/')) {
    try {
      return (uri: null, bytes: UriData.parse(text).contentAsBytes());
    } on FormatException {
      return null;
    }
  }
  if (text.contains(RegExp(r'\s')) || text.length > 4096) return null;
  var uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) return null;
  final Map<String, String> query;
  try {
    query = uri.queryParameters;
  } on FormatException {
    return null;
  }
  // Google and Yandex put the picture's address into their own link.
  final inner = query['imgurl'] ?? query['img_url'];
  if (inner != null) uri = Uri.tryParse(inner);
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme == 'http') uri = uri.replace(scheme: 'https');
  return uri.scheme == 'https' ? (uri: uri, bytes: null) : null;
}

/// A bitmap from the Windows clipboard has no file header: adds one.
Uint8List bitmapFile(Uint8List dib) {
  final data = ByteData.sublistView(dib);
  final header = data.getUint32(0, Endian.little);
  final depth = data.getUint16(14, Endian.little);
  final compression = data.getUint32(16, Endian.little);
  final used = data.getUint32(32, Endian.little);
  final palette = used > 0
      ? used
      : depth <= 8
      ? 1 << depth
      : 0;
  // Three colour masks follow a plain header with BI_BITFIELDS.
  final masks = header == 40 && compression == 3 ? 12 : 0;
  final result = BytesBuilder(copy: false)
    ..add(
      (ByteData(14)
            ..setUint8(0, 0x42)
            ..setUint8(1, 0x4d)
            ..setUint32(2, dib.length + 14, Endian.little)
            ..setUint32(10, 14 + header + masks + palette * 4, Endian.little))
          .buffer
          .asUint8List(),
    )
    ..add(dib);
  return result.takeBytes();
}

const _largest = 64 * 1024 * 1024;

Uint8List? _windowsPicture() {
  final user = DynamicLibrary.open('user32.dll');
  final kernel = DynamicLibrary.open('kernel32.dll');
  final open = user.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
    'OpenClipboard',
  );
  final close = user.lookupFunction<Int32 Function(), int Function()>(
    'CloseClipboard',
  );
  final get = user
      .lookupFunction<
        Pointer<Void> Function(Uint32),
        Pointer<Void> Function(int)
      >('GetClipboardData');
  final register = user
      .lookupFunction<
        Uint32 Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('RegisterClipboardFormatW');
  final lock = kernel
      .lookupFunction<
        Pointer<Uint8> Function(Pointer<Void>),
        Pointer<Uint8> Function(Pointer<Void>)
      >('GlobalLock');
  final unlock = kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('GlobalUnlock');
  final size = kernel
      .lookupFunction<
        IntPtr Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('GlobalSize');
  final name = 'PNG'.toNativeUtf16();
  final png = register(name);
  malloc.free(name);
  if (open(0) == 0) return null;
  try {
    // Browsers put a PNG beside the bitmap (CF_DIB is 8).
    for (final format in [png, 8]) {
      final handle = get(format);
      if (handle == nullptr) continue;
      final length = size(handle);
      if (length < 40 || length > _largest) continue;
      final memory = lock(handle);
      if (memory == nullptr) continue;
      try {
        final bytes = Uint8List.fromList(memory.asTypedList(length));
        return format == 8 ? bitmapFile(bytes) : bytes;
      } finally {
        unlock(handle);
      }
    }
  } finally {
    close();
  }
  return null;
}

/// The picture in the clipboard, or null.
Future<Uint8List?> clipboardPicture() async {
  if (Platform.isWindows) return _windowsPicture();
  if (Platform.isAndroid) {
    return bookFilesChannel.invokeMethod<Uint8List>('clipboardImage');
  }
  return null;
}

/// Finds a cover in the browser: opens a picture search, takes the picture
/// or its link from the clipboard and shows it before it is chosen.
class WebCoverPanel extends StatefulWidget {
  final String Function() query;

  /// What is looked for: a book's «обложка», a film's «постер».
  final String word;
  final http.Client client;
  final Future<void> Function(Uint8List bytes) onChosen;
  final Future<Uint8List?> Function() picture;
  const WebCoverPanel({
    super.key,
    required this.query,
    required this.client,
    required this.onChosen,
    this.word = 'обложка',
    this.picture = clipboardPicture,
  });

  @override
  State<WebCoverPanel> createState() => _WebCoverPanelState();
}

class _WebCoverPanelState extends State<WebCoverPanel>
    with AutomaticKeepAliveClientMixin {
  // Scrolled away, the panel still waits for what is brought back.
  @override
  bool get wantKeepAlive => true;

  late final AppLifecycleListener _lifecycle;
  Uint8List? candidate;
  bool searched = false, busy = false, failed = false;
  String message =
      'Откроется поиск картинок в браузере. Удерживайте картинку или нажмите правой кнопкой, выберите «Копировать изображение» и вернитесь сюда.';

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (!searched) return;
        // Android gives the clipboard only to a window in focus.
        Timer(const Duration(milliseconds: 400), () {
          if (mounted && searched) unawaited(_paste(quiet: true));
        });
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _fail(String text) {
    if (mounted) {
      setState(() {
        message = text;
        failed = true;
      });
    }
  }

  Future<void> _search() async {
    final query = widget.query().trim();
    if (query.isEmpty) return _fail('Введите название');
    try {
      if (!await launchUrl(
        coverSearchUri(query, word: widget.word),
        mode: LaunchMode.externalApplication,
      )) {
        throw StateError('Не удалось открыть браузер');
      }
      searched = true;
    } catch (e) {
      _fail(describeError(e));
    }
  }

  Future<void> _paste({bool quiet = false}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      var bytes = await widget.picture();
      if (bytes == null) {
        final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
        final copied = copiedPicture(text ?? '');
        if (copied == null) {
          if (!quiet) {
            _fail('В буфере нет картинки или ссылки на неё.');
          }
          return;
        }
        bytes = copied.bytes ?? await downloadCover(widget.client, copied.uri!);
      }
      await _offer(bytes);
    } catch (e) {
      if (!quiet) _fail(describeError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _file() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Изображения',
            extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
            mimeTypes: ['image/*'],
          ),
        ],
      );
      if (file != null) await _offer(await file.readAsBytes());
    } catch (e) {
      _fail(describeError(e));
    }
  }

  Future<void> _offer(Uint8List bytes) async {
    try {
      final codec = await instantiateImageCodec(bytes, targetWidth: 32);
      codec.dispose();
    } catch (_) {
      final page = utf8
          .decode(bytes.take(200).toList(), allowMalformed: true)
          .trimLeft()
          .startsWith('<');
      throw StateError(
        page
            ? 'Ссылка ведёт на страницу, а не на картинку. Скопируйте само изображение.'
            : 'Не удалось прочитать картинку',
      );
    }
    if (!mounted) return;
    setState(() {
      candidate = bytes;
      failed = false;
      searched = false;
    });
  }

  Future<void> _choose() async {
    setState(() => busy = true);
    try {
      await widget.onChosen(candidate!);
    } catch (e) {
      _fail(describeError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final palette = ShelfPalette.of(context);
    return PepePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (candidate == null || failed)
            Text(
              message,
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: failed
                    ? Theme.of(context).colorScheme.error
                    : palette.muted,
              ),
            ),
          if (candidate != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Image.memory(
                    candidate!,
                    width: 80,
                    height: 120,
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('web-cover-choose'),
                    onPressed: busy ? null : _choose,
                    child: const Text('Поставить эту обложку'),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const ValueKey('web-cover-search'),
                onPressed: busy ? null : _search,
                icon: const Icon(Icons.image_search, size: 18),
                label: const Text('Найти в браузере'),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey('web-cover-paste'),
                onPressed: busy ? null : _paste,
                icon: const Icon(Icons.content_paste_go, size: 18),
                label: const Text('Вставить'),
              ),
              TextButton(
                onPressed: busy ? null : _file,
                child: const Text('Из файла'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
