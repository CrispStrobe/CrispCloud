#ifndef RUNNER_HEIF_CONVERSION_H_
#define RUNNER_HEIF_CONVERSION_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

#include <memory>

class HeifConversionChannel {
 public:
  static constexpr UINT kResultMessage = WM_APP + 20;

  HeifConversionChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~HeifConversionChannel();
  void DeliverResult();

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

#endif  // RUNNER_HEIF_CONVERSION_H_
