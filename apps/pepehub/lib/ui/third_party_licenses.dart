import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Licenses of what PepeHub bundles beyond Dart packages (those Flutter lists
/// on its own): the screenshot recogniser on Android and the fonts.
void registerThirdPartyLicenses() {
  LicenseRegistry.addLicense(() async* {
    Future<LicenseEntry> entry(List<String> packages, String asset) async =>
        LicenseEntryWithLineBreaks(
          packages,
          await rootBundle.loadString(asset),
        );

    yield await entry([
      'Tesseract OCR (Android)',
      'Tesseract4Android (Android)',
      'tessdata_fast: rus, eng (Android)',
    ], 'assets/licenses/apache-2.0.txt');
    yield await entry(['Leptonica (Android)'], 'assets/licenses/leptonica.txt');
    yield await entry([
      'libjpeg-turbo (Android)',
    ], 'assets/licenses/libjpeg-turbo.txt');
    yield await entry(['libpng (Android)'], 'assets/licenses/libpng.txt');
    for (final font in const [
      'CormorantGaramond',
      'Literata',
      'Lora',
      'Manrope',
      'Merriweather',
      'NotoSerif',
      'Onest',
      'OpenSans',
      'Oswald',
      'PTSans',
      'PTSerif',
      'Roboto',
    ]) {
      yield await entry(['Шрифт $font'], 'assets/fonts/$font-OFL.txt');
    }
  });
}
