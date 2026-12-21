import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/ui/third_party_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the bundled recogniser and fonts are listed with their licenses',
    () async {
      registerThirdPartyLicenses();
      final entries = await LicenseRegistry.licenses.toList();
      final packages = {for (final e in entries) ...e.packages};
      expect(packages, contains('Tesseract OCR (Android)'));
      expect(packages, contains('Leptonica (Android)'));
      expect(packages, contains('Шрифт Manrope'));
      final tesseract = entries.firstWhere(
        (e) => e.packages.contains('Tesseract OCR (Android)'),
      );
      expect(
        tesseract.paragraphs.map((p) => p.text).join('\n'),
        contains('Apache License'),
      );
    },
  );
}
