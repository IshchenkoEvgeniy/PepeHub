import 'dart:io';

import 'package:flutter/services.dart';

/// Reads the text of a screenshot on the device: Windows' own recogniser on
/// a computer, the bundled recogniser on Android. Nothing leaves the device.
class TextRecognition {
  static const _channel = MethodChannel('app.pepehub/ocr');

  /// Whether this platform can read screenshots at all.
  static Future<bool> available() async {
    if (!Platform.isWindows && !Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('available') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// The text of the image at [path], line by line, read as Russian (and
  /// Latin letters where they occur).
  static Future<String> recognize(String path) async {
    try {
      final text = await _channel.invokeMethod<String>('recognize', {
        'path': path,
        'language': 'ru',
      });
      return text ?? '';
    } on MissingPluginException {
      throw StateError('Распознавание текста на этом устройстве недоступно');
    } on PlatformException catch (e) {
      throw StateError(e.message ?? 'Не удалось распознать текст');
    }
  }
}
