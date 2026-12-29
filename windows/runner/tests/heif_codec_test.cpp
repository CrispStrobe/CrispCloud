#include "heif_codec.h"

#include <algorithm>
#include <array>
#include <cstring>
#include <fstream>
#include <iostream>
#include <iterator>

namespace {

bool IsError(const heif::ConversionResult& result, const char* code) {
  return result.error && std::strcmp(result.error, code) == 0;
}

bool HasExpectedDimensions(const heif::ConversionResult& result) {
  return !result.error && result.width == 8 && result.height == 6 &&
         result.source_width == 16 && result.source_height == 12 &&
         result.frame_count == 1;
}

}  // namespace

int main() {
  // Synthetic 8-bit, 16x12 gradient generated with ImageMagick.
  std::ifstream fixture("gradient.heic", std::ios::binary);
  std::vector<uint8_t> heic((std::istreambuf_iterator<char>(fixture)),
                            std::istreambuf_iterator<char>());
  if (heic.empty()) {
    std::cerr << "Could not read the HEIC test fixture.\n";
    return 1;
  }

  heif::ConversionOptions options{true, 90, 8, 8, 1000, 1000, 1024 * 1024, 128};
  const auto jpeg = heif::Convert(heic, options);
  if (IsError(jpeg, "unsupported")) {
    std::cout << "WIC HEIF/HEVC decoder unavailable.\n";
    return 77;
  }
  if (!HasExpectedDimensions(jpeg) || jpeg.bytes.size() < 4 ||
      jpeg.bytes[0] != 0xff || jpeg.bytes[1] != 0xd8 ||
      jpeg.bytes[jpeg.bytes.size() - 2] != 0xff || jpeg.bytes.back() != 0xd9) {
    std::cerr << "WIC did not produce the expected resized JPEG.\n";
    return 1;
  }

  options.jpeg = false;
  const auto png = heif::Convert(heic, options);
  constexpr std::array<uint8_t, 8> kPngSignature = {0x89, 'P',  'N',  'G',
                                                    0x0d, 0x0a, 0x1a, 0x0a};
  if (!HasExpectedDimensions(png) || png.bytes.size() < kPngSignature.size() ||
      !std::equal(kPngSignature.begin(), kPngSignature.end(),
                  png.bytes.begin())) {
    std::cerr << "WIC did not produce the expected resized PNG.\n";
    return 1;
  }

  options.max_output_bytes = 16;
  if (!IsError(heif::Convert(heic, options), "outputTooLarge")) {
    std::cerr << "WIC did not enforce the output byte limit.\n";
    return 1;
  }
  options.max_input_pixels = 191;
  if (!IsError(heif::Convert(heic, options), "inputDimensions")) {
    std::cerr << "WIC did not enforce the input pixel limit.\n";
    return 1;
  }
  return 0;
}
