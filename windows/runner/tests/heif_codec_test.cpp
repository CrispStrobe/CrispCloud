#include "heif_codec.h"

#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <cstdlib>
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

std::vector<uint8_t> ReadFixture(const char* name) {
  std::ifstream file(name, std::ios::binary);
  return {std::istreambuf_iterator<char>(file),
          std::istreambuf_iterator<char>()};
}

bool IsPng(const std::vector<uint8_t>& bytes) {
  constexpr std::array<uint8_t, 8> kSignature = {0x89, 'P',  'N',  'G',
                                                 0x0d, 0x0a, 0x1a, 0x0a};
  return bytes.size() >= kSignature.size() &&
         std::equal(kSignature.begin(), kSignature.end(), bytes.begin());
}

bool ReadPixel(std::vector<uint8_t>& bytes, std::array<BYTE, 4>& pixel,
               INT x = 0, INT y = 0) {
  using Microsoft::WRL::ComPtr;
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICStream> stream;
  ComPtr<IWICBitmapDecoder> decoder;
  ComPtr<IWICBitmapFrameDecode> frame;
  ComPtr<IWICFormatConverter> convert;
  const WICRect sample{x, y, 1, 1};
  return SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                    CLSCTX_INPROC_SERVER,
                                    IID_PPV_ARGS(&factory))) &&
         SUCCEEDED(factory->CreateStream(&stream)) &&
         SUCCEEDED(stream->InitializeFromMemory(
             bytes.data(), static_cast<DWORD>(bytes.size()))) &&
         SUCCEEDED(factory->CreateDecoderFromStream(
             stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand,
             &decoder)) &&
         SUCCEEDED(decoder->GetFrame(0, &frame)) &&
         SUCCEEDED(factory->CreateFormatConverter(&convert)) &&
         SUCCEEDED(convert->Initialize(
             frame.Get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone,
             nullptr, 0, WICBitmapPaletteTypeCustom)) &&
         SUCCEEDED(convert->CopyPixels(&sample, 4, 4, pixel.data()));
}

bool TestEdits(std::vector<uint8_t>& input, heif::ConversionOptions options) {
  options.jpeg = false;
  options.max_width = 0;
  options.max_height = 0;
  options.quarter_turns = 2;
  options.flip_horizontal = true;
  options.flip_vertical = true;
  options.allow_upscale = true;
  options.brightness = 0.8;
  options.contrast = 1.2;
  options.saturation = 0.5;
  auto edited = heif::Convert(input, options);
  std::array<BYTE, 4> amber{};
  std::array<BYTE, 4> transparent{};
  if (edited.error || edited.width != 12 || edited.height != 16 ||
      edited.source_width != 12 || edited.source_height != 16 ||
      !ReadPixel(edited.bytes, amber, 11, 15) || std::abs(amber[0] - 89) > 2 ||
      std::abs(amber[1] - 118) > 2 || std::abs(amber[2] - 166) > 2 ||
      amber[3] != 255 || !ReadPixel(edited.bytes, transparent, 11, 0) ||
      transparent[3] != 0) {
    std::cerr << "EXIF composition, rotation, flips, or color edits failed.\n";
    return false;
  }
  options.flip_vertical = false;
  auto mirrored = heif::Convert(input, options);
  if (mirrored.error || !ReadPixel(mirrored.bytes, transparent, 11, 15) ||
      transparent[3] != 0 || !ReadPixel(mirrored.bytes, amber, 11, 0) ||
      std::abs(amber[2] - 166) > 2 || amber[3] != 255) {
    std::cerr << "Horizontal flip did not use the final coordinates.\n";
    return false;
  }

  options.max_height = 24;
  options.allow_upscale = false;
  const auto original = heif::Convert(input, options);
  options.allow_upscale = true;
  const auto enlarged = heif::Convert(input, options);
  options.max_height = 0;
  options.max_width = 24;
  const auto wider = heif::Convert(input, options);
  if (original.error || original.width != 12 || original.height != 16 ||
      enlarged.error || enlarged.width != 18 || enlarged.height != 24 ||
      wider.error || wider.width != 24 || wider.height != 32) {
    std::cerr << "Single-axis resize or the enlargement opt-in failed.\n";
    return false;
  }
  options.max_output_pixels = 767;
  if (!IsError(heif::Convert(input, options), "outputTooLarge")) {
    std::cerr << "Enlargement exceeded the output pixel budget.\n";
    return false;
  }
  options.max_output_pixels = 1000;
  options.max_dimension = 31;
  if (!IsError(heif::Convert(input, options), "outputTooLarge")) {
    std::cerr << "Enlargement exceeded the dimension budget.\n";
    return false;
  }
  return true;
}

bool TestMirroredExif(heif::ConversionOptions options) {
  options.jpeg = false;
  options.max_width = 0;
  options.max_height = 0;
  auto transpose = ReadFixture("orientation-5.png");
  auto transverse = ReadFixture("orientation-7.png");
  auto exif5 = heif::Convert(transpose, options);
  auto exif7 = heif::Convert(transverse, options);
  std::array<BYTE, 4> amber5{};
  std::array<BYTE, 4> amber7{};
  const std::array<BYTE, 4> expected{40, 100, 200, 255};
  if (exif5.error || exif7.error || exif5.width != 12 || exif5.height != 16 ||
      exif7.width != 12 || exif7.height != 16 ||
      !ReadPixel(exif5.bytes, amber5, 0, 15) ||
      !ReadPixel(exif7.bytes, amber7, 11, 0) || amber5 != expected ||
      amber7 != expected) {
    std::cerr << "EXIF orientations 5 and 7 did not mirror before rotating.\n";
    return false;
  }
  return true;
}

int TestRaster() {
  // Synthetic 16x12 images with EXIF orientation 6. The PNG has a clear left
  // half.
  auto input = ReadFixture("oriented.jpg");
  heif::ConversionOptions options{
      false, 90, 8, 8, 1000, 1000, 1024 * 1024, 128, heif::InputFormat::jpeg};
  const auto oriented = [](const heif::ConversionResult& result) {
    return !result.error && result.width == 6 && result.height == 8 &&
           result.source_width == 12 && result.source_height == 16 &&
           result.frame_count == 1;
  };
  if (!oriented(heif::Convert(input, options))) {
    std::cerr << "JPEG EXIF orientation or resizing failed.\n";
    return 1;
  }

  input = ReadFixture("oriented-transparent.png");
  options.input_format = heif::InputFormat::png;
  auto png = heif::Convert(input, options);
  options.jpeg = true;
  auto jpeg = heif::Convert(input, options);
  if (!oriented(png) || !oriented(jpeg)) {
    std::cerr << "PNG EXIF orientation or resizing failed.\n";
    return 1;
  }
  if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return 1;
  std::array<BYTE, 4> transparent{};
  std::array<BYTE, 4> white{};
  const bool valid = ReadPixel(png.bytes, transparent) && transparent[3] == 0 &&
                     ReadPixel(jpeg.bytes, white) && white[0] >= 245 &&
                     white[1] >= 245 && white[2] >= 245 && white[3] == 255;
  const bool edits_valid =
      valid && TestEdits(input, options) && TestMirroredExif(options);
  CoUninitialize();
  if (!valid) {
    std::cerr << "PNG opacity or JPEG white compositing failed.\n";
    return 1;
  }
  return edits_valid ? 0 : 1;
}

int TestHeif() {
  // Synthetic 8-bit, 16x12 gradient generated with ImageMagick.
  auto heic = ReadFixture("gradient.heic");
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
  if (!HasExpectedDimensions(png) || !IsPng(png.bytes)) {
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

int TestLargePng(const char* filename) {
  constexpr size_t kMiB = 1024 * 1024;
  constexpr uint32_t kWidth = 8000;
  constexpr uint32_t kHeight = 6000;
  auto input = ReadFixture(filename);
  if (input.size() <= 32 * kMiB || input.size() > 64 * kMiB || !IsPng(input)) {
    std::cerr << "Expected the generated PNG fixture between 32 and 64 MiB.\n";
    return 1;
  }
  heif::ConversionOptions options{false,      90,       0,
                                  0,          64000000, 64000000,
                                  256 * kMiB, 32768,    heif::InputFormat::png};
  options.quarter_turns = 2;
  options.flip_horizontal = true;
  options.brightness = 0.9;
  const auto output = heif::Convert(input, options);
  if (output.error) {
    std::cerr << "Large PNG conversion failed: " << output.error << '\n';
    return 1;
  }
  // The IHDR starts with the big-endian width (8000) and height (6000).
  constexpr std::array<uint8_t, 12> kHeader = {
      'I', 'H', 'D', 'R', 0, 0, 0x1f, 0x40, 0, 0, 0x17, 0x70};
  if (output.bytes.size() <= 32 * kMiB ||
      output.bytes.size() > options.max_output_bytes || !IsPng(output.bytes) ||
      !std::equal(kHeader.begin(), kHeader.end(), output.bytes.begin() + 12) ||
      output.width != kWidth || output.height != kHeight ||
      output.source_width != kWidth || output.source_height != kHeight ||
      output.frame_count != 1) {
    std::cerr << "Expected a full-resolution PNG over 32 MiB.\n";
    return 1;
  }
  options.preview = true;
  options.quarter_turns = 1;
  const auto preview = heif::Convert(input, options);
  if (preview.error || preview.width != 384 || preview.height != 512 ||
      preview.export_width != kHeight || preview.export_height != kWidth) {
    std::cerr << "Expected a 384x512 preview of a 6000x8000 export.\n";
    return 1;
  }
  std::cout << "Converted " << input.size() << " input bytes to "
            << output.bytes.size() << " PNG bytes at 8000x6000.\n";
  return 0;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc == 1) return TestHeif();
  if (argc == 2 && std::strcmp(argv[1], "--raster") == 0) return TestRaster();
  if (argc == 3 && std::strcmp(argv[1], "--large") == 0) {
    return TestLargePng(argv[2]);
  }
  std::cerr << "Usage: crisp_heif_codec_test [--raster | --large FILE]\n";
  return 1;
}
