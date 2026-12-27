import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_convert/enough_convert.dart';

/// Letters of single-byte Cyrillic encodings from 0x80 up.
final String _iso88595 = [
  for (var c = 0x80; c <= 0xA0; c++) String.fromCharCode(c),
  for (var c = 0x401; c <= 0x40C; c++) String.fromCharCode(c),
  '\u00AD\u040E\u040F',
  for (var c = 0x410; c <= 0x44F; c++) String.fromCharCode(c),
  '№',
  for (var c = 0x451; c <= 0x45C; c++) String.fromCharCode(c),
  '§ўџ',
].join();
final String _cp866 = [
  for (var c = 0x410; c <= 0x43F; c++) String.fromCharCode(c),
  '░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀',
  for (var c = 0x440; c <= 0x44F; c++) String.fromCharCode(c),
  'ЁёЄєЇїЎў°∙·√№¤■\u00A0',
].join();

String _singleByte(Uint8List bytes, String upper) => String.fromCharCodes([
  for (final b in bytes) b < 0x80 ? b : upper.codeUnitAt(b - 0x80),
]);

const _known = {
  'windows-1251',
  'cp1251',
  'windows-1252',
  'cp1252',
  'iso-8859-1',
  'iso8859-1',
  'latin1',
  'latin-1',
  'koi8-r',
  'koi8-u',
  'iso-8859-5',
  'iso8859-5',
  'cp866',
  'ibm866',
  'dos-866',
  'utf-8',
  'utf8',
  'us-ascii',
};

/// XML names its encoding for certain, so a guess would show a wrong text.
/// Plain text may only mention the word.
void checkXmlEncoding(Uint8List bytes) {
  final declared =
      RegExp(r'''^\s*<\?xml[^>]*?encoding\s*=\s*["']?([a-z0-9_-]+)''')
          .firstMatch(latin1.decode(bytes.take(1024).toList()).toLowerCase())
          ?.group(1);
  if (declared != null && !_known.contains(declared)) {
    throw FormatException(
      'Неподдерживаемая кодировка $declared. Сохраните книгу в UTF-8.',
    );
  }
}

/// Text of a book without a byte order mark, by its [declared] encoding.
String decodeDeclaredText(Uint8List bytes, String? declared) =>
    switch (declared) {
      'windows-1251' || 'cp1251' => const Windows1251Codec().decode(bytes),
      // Browsers read Latin-1 as Windows-1252: it only adds quotes and dashes.
      'windows-1252' ||
      'cp1252' ||
      'iso-8859-1' ||
      'iso8859-1' ||
      'latin1' ||
      'latin-1' => const Windows1252Codec().decode(bytes),
      'koi8-r' => const Koi8rCodec().decode(bytes),
      'koi8-u' => const Koi8uCodec().decode(bytes),
      'iso-8859-5' || 'iso8859-5' => _singleByte(bytes, _iso88595),
      'cp866' || 'ibm866' || 'dos-866' => _singleByte(bytes, _cp866),
      _ => _utf8OrCyrillic(bytes),
    };

/// A few broken bytes must not turn a UTF-8 book into Windows-1251 mojibake:
/// the encoding with more readable letters wins.
String _utf8OrCyrillic(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    final text = utf8.decode(bytes, allowMalformed: true);
    var broken = 0, good = 0;
    for (final unit in text.codeUnits) {
      if (unit == 0xFFFD) {
        broken++;
      } else if (unit > 0x7F) {
        good++;
      }
    }
    return broken * 4 <= good ? text : const Windows1251Codec().decode(bytes);
  }
}

final _controls = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f]');

/// Page breaks become line breaks and stray control characters are dropped;
/// a file made of them is not text.
String dropControlCharacters(String text) {
  if (!_controls.hasMatch(text)) return text;
  final strange = RegExp(r'[\x00-\x08\x0e-\x19\x1b-\x1f]')
      .allMatches(text)
      .length;
  if (text.contains('\x00') || strange * 100 > text.length) {
    throw const FormatException('Файл содержит двоичные данные');
  }
  return text.replaceAll(RegExp(r'[\x0b\x0c]'), '\n').replaceAll(_controls, '');
}
