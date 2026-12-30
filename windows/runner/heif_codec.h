#ifndef RUNNER_HEIF_CODEC_H_
#define RUNNER_HEIF_CODEC_H_

#include <cstddef>
#include <cstdint>
#include <vector>

namespace heif {

enum class InputFormat { heif, jpeg, png };

struct ConversionOptions {
  bool jpeg;
  int quality;
  uint32_t max_width;
  uint32_t max_height;
  int64_t max_input_pixels;
  int64_t max_output_pixels;
  size_t max_output_bytes;
  uint32_t max_dimension;
  InputFormat input_format = InputFormat::heif;
};

struct ConversionResult {
  const char* error = "invalid";
  std::vector<uint8_t> bytes;
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t source_width = 0;
  uint32_t source_height = 0;
  uint32_t frame_count = 0;
};

ConversionResult Convert(std::vector<uint8_t>& input,
                         const ConversionOptions& options);

}  // namespace heif

#endif  // RUNNER_HEIF_CODEC_H_
