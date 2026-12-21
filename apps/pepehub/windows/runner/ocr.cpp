#include "ocr.h"

#include <windows.h>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>

#include <algorithm>

namespace {

using winrt::Windows::Globalization::Language;
using winrt::Windows::Graphics::Imaging::BitmapAlphaMode;
using winrt::Windows::Graphics::Imaging::BitmapDecoder;
using winrt::Windows::Graphics::Imaging::BitmapInterpolationMode;
using winrt::Windows::Graphics::Imaging::BitmapPixelFormat;
using winrt::Windows::Graphics::Imaging::BitmapTransform;
using winrt::Windows::Graphics::Imaging::ColorManagementMode;
using winrt::Windows::Graphics::Imaging::ExifOrientationMode;
using winrt::Windows::Media::Ocr::OcrEngine;
using winrt::Windows::Storage::FileAccessMode;
using winrt::Windows::Storage::StorageFile;

std::string Utf8(std::wstring_view value) {
  if (value.empty()) return {};
  const int size = WideCharToMultiByte(CP_UTF8, 0, value.data(),
                                       static_cast<int>(value.size()), nullptr,
                                       0, nullptr, nullptr);
  std::string out(size, '\0');
  WideCharToMultiByte(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                      out.data(), size, nullptr, nullptr);
  return out;
}

OcrEngine Engine(const std::wstring& language) {
  const Language wanted{winrt::hstring{language}};
  if (OcrEngine::IsLanguageSupported(wanted)) {
    return OcrEngine::TryCreateFromLanguage(wanted);
  }
  return OcrEngine::TryCreateFromUserProfileLanguages();
}

}  // namespace

namespace pepehub_ocr {

bool Available(const std::wstring& language) {
  try {
    return Engine(language) != nullptr;
  } catch (...) {
    return false;
  }
}

bool Recognize(const std::wstring& path, const std::wstring& language,
               std::string& text, std::string& error) {
  bool ok = false;
  winrt::init_apartment(winrt::apartment_type::multi_threaded);
  try {
    const OcrEngine engine = Engine(language);
    if (!engine) {
      error = "В Windows не установлен язык распознавания текста";
    } else {
      const StorageFile file =
          StorageFile::GetFileFromPathAsync(winrt::hstring{path}).get();
      const auto stream = file.OpenAsync(FileAccessMode::Read).get();
      const BitmapDecoder decoder = BitmapDecoder::CreateAsync(stream).get();
      const double width = decoder.OrientedPixelWidth();
      const double height = decoder.OrientedPixelHeight();
      const double limit = OcrEngine::MaxImageDimension();
      // Small screenshot text reads better enlarged; a long scroll capture
      // has to shrink to fit the recogniser's limit.
      double scale = width < 1600 ? std::min(3.0, 1600.0 / width) : 1.0;
      scale = std::min({scale, limit / width, limit / height});
      BitmapTransform transform;
      transform.InterpolationMode(BitmapInterpolationMode::Fant);
      transform.ScaledWidth(static_cast<uint32_t>(width * scale));
      transform.ScaledHeight(static_cast<uint32_t>(height * scale));
      const auto bitmap =
          decoder
              .GetSoftwareBitmapAsync(BitmapPixelFormat::Bgra8,
                                      BitmapAlphaMode::Premultiplied, transform,
                                      ExifOrientationMode::RespectExifOrientation,
                                      ColorManagementMode::DoNotColorManage)
              .get();
      const auto result = engine.RecognizeAsync(bitmap).get();
      std::wstring lines;
      for (const auto& line : result.Lines()) {
        lines += line.Text();
        lines += L"\n";
      }
      text = Utf8(lines);
      ok = true;
    }
  } catch (const winrt::hresult_error& e) {
    error = Utf8(e.message());
    if (error.empty()) error = "Не удалось прочитать изображение";
  } catch (...) {
    error = "Не удалось прочитать изображение";
  }
  winrt::uninit_apartment();
  return ok;
}

}  // namespace pepehub_ocr
