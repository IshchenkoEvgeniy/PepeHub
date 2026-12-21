#ifndef RUNNER_OCR_H_
#define RUNNER_OCR_H_

#include <string>

// Text recognition with the recogniser built into Windows (Windows.Media.Ocr).
// Built as its own library: C++/WinRT needs exceptions, which the runner's
// standard settings turn off.
namespace pepehub_ocr {

// Whether Windows can read text in |language| (a BCP-47 tag such as "ru"),
// or at least in one of the user's languages.
bool Available(const std::wstring& language);

// Reads the image at |path|. Blocks: call it on a worker thread, never on the
// window's thread. Returns false with a UTF-8 |error| on failure; |text| is
// UTF-8, one recognised line per line.
bool Recognize(const std::wstring& path, const std::wstring& language,
               std::string& text, std::string& error);

}  // namespace pepehub_ocr

#endif  // RUNNER_OCR_H_
