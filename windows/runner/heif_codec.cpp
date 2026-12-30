#include "heif_codec.h"

#include <mferror.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <cstring>
#include <new>
#include <utility>

namespace heif {
namespace {

using Microsoft::WRL::ComPtr;

// A seekable memory stream that rejects writes before they exceed the budget.
class BoundedOutputStream final : public IStream {
 public:
  explicit BoundedOutputStream(size_t limit) : limit_(limit) {}

  IFACEMETHODIMP QueryInterface(REFIID id, void** object) override {
    if (!object) return E_POINTER;
    *object = nullptr;
    if (id != IID_IUnknown && id != IID_ISequentialStream &&
        id != IID_IStream) {
      return E_NOINTERFACE;
    }
    *object = static_cast<IStream*>(this);
    AddRef();
    return S_OK;
  }

  IFACEMETHODIMP_(ULONG) AddRef() override { return ++refs_; }

  IFACEMETHODIMP_(ULONG) Release() override {
    const ULONG remaining = --refs_;
    if (remaining == 0) delete this;
    return remaining;
  }

  IFACEMETHODIMP Read(void* data, ULONG count, ULONG* read) override {
    const size_t remaining =
        position_ < bytes.size() ? bytes.size() - position_ : 0;
    const auto actual = static_cast<ULONG>(std::min<size_t>(count, remaining));
    if (actual != 0) {
      std::copy_n(bytes.data() + position_, actual, static_cast<BYTE*>(data));
      position_ += actual;
    }
    if (read) *read = actual;
    return actual == count ? S_OK : S_FALSE;
  }

  IFACEMETHODIMP Write(const void* data, ULONG count, ULONG* written) override {
    if (written) *written = 0;
    if (count > limit_ - position_) return RejectWrite();
    const size_t end = position_ + count;
    if (end > bytes.size() && FAILED(Resize(end))) return E_OUTOFMEMORY;
    if (count != 0) {
      std::copy_n(static_cast<const BYTE*>(data), count,
                  bytes.data() + position_);
    }
    position_ = end;
    if (written) *written = count;
    return S_OK;
  }

  IFACEMETHODIMP Seek(LARGE_INTEGER offset, DWORD origin,
                      ULARGE_INTEGER* position) override {
    size_t base = 0;
    if (origin == STREAM_SEEK_CUR) {
      base = position_;
    } else if (origin == STREAM_SEEK_END) {
      base = bytes.size();
    } else if (origin != STREAM_SEEK_SET) {
      return STG_E_INVALIDFUNCTION;
    }
    if (offset.QuadPart < -static_cast<int64_t>(base)) {
      return STG_E_INVALIDFUNCTION;
    }
    if (offset.QuadPart > static_cast<int64_t>(limit_ - base)) {
      return RejectWrite();
    }
    position_ =
        static_cast<size_t>(static_cast<int64_t>(base) + offset.QuadPart);
    if (position) position->QuadPart = position_;
    return S_OK;
  }

  IFACEMETHODIMP SetSize(ULARGE_INTEGER size) override {
    if (size.QuadPart > limit_) return RejectWrite();
    return Resize(static_cast<size_t>(size.QuadPart));
  }

  IFACEMETHODIMP Stat(STATSTG* stat, DWORD) override {
    if (!stat) return STG_E_INVALIDPOINTER;
    *stat = {};
    stat->type = STGTY_STREAM;
    stat->cbSize.QuadPart = bytes.size();
    stat->grfMode = STGM_READWRITE;
    return S_OK;
  }

  IFACEMETHODIMP Commit(DWORD) override { return S_OK; }
  IFACEMETHODIMP Revert() override { return STG_E_INVALIDFUNCTION; }
  IFACEMETHODIMP CopyTo(IStream*, ULARGE_INTEGER, ULARGE_INTEGER*,
                        ULARGE_INTEGER*) override {
    return E_NOTIMPL;
  }
  IFACEMETHODIMP LockRegion(ULARGE_INTEGER, ULARGE_INTEGER, DWORD) override {
    return STG_E_INVALIDFUNCTION;
  }
  IFACEMETHODIMP UnlockRegion(ULARGE_INTEGER, ULARGE_INTEGER, DWORD) override {
    return STG_E_INVALIDFUNCTION;
  }
  IFACEMETHODIMP Clone(IStream**) override { return E_NOTIMPL; }

  std::vector<uint8_t> bytes;
  bool limit_exceeded = false;

 private:
  HRESULT Resize(size_t size) {
    try {
      if (size > bytes.capacity()) {
        bytes.reserve(std::min(limit_, std::max(size, bytes.capacity() * 2)));
      }
      bytes.resize(size);
      return S_OK;
    } catch (const std::bad_alloc&) {
      return E_OUTOFMEMORY;
    }
  }

  HRESULT RejectWrite() {
    limit_exceeded = true;
    return STG_E_MEDIUMFULL;
  }

  size_t position_ = 0;
  size_t limit_;
  std::atomic<ULONG> refs_{1};
};

ConversionResult Failure(const char* code) {
  ConversionResult result;
  result.error = code;
  return result;
}

class WorkerCom {
 public:
  const HRESULT status = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  ~WorkerCom() {
    if (SUCCEEDED(status)) CoUninitialize();
  }
};

uint32_t ReadBigEndian32(const uint8_t* bytes) {
  return (static_cast<uint32_t>(bytes[0]) << 24) |
         (static_cast<uint32_t>(bytes[1]) << 16) |
         (static_cast<uint32_t>(bytes[2]) << 8) | bytes[3];
}

UINT ReadTiffOrientation(const uint8_t* data, size_t size) {
  if (size < 8) return 0;
  const bool little_endian = data[0] == 'I' && data[1] == 'I';
  if (!little_endian && (data[0] != 'M' || data[1] != 'M')) return 0;
  const auto read16 = [little_endian](const uint8_t* value) {
    return little_endian ? (value[1] << 8) | value[0]
                         : (value[0] << 8) | value[1];
  };
  const auto read32 = [&](const uint8_t* value) {
    return little_endian ? (static_cast<uint32_t>(read16(value + 2)) << 16) |
                               static_cast<uint32_t>(read16(value))
                         : ReadBigEndian32(value);
  };
  const size_t offset = read32(data + 4);
  if (read16(data + 2) != 42 || offset < 8 || offset > size - 2) return 0;
  const size_t count = read16(data + offset);
  if (count > (size - offset - 2) / 12) return 0;
  for (size_t i = 0; i < count; ++i) {
    const uint8_t* field = data + offset + 2 + i * 12;
    if (read16(field) == 274 && read16(field + 2) == 3 &&
        read32(field + 4) == 1) {
      const auto orientation = static_cast<UINT>(read16(field + 8));
      return orientation <= 8 ? orientation : 0;
    }
  }
  return 0;
}

UINT ReadPngOrientation(const std::vector<uint8_t>& input) {
  // The system PNG decoder may omit eXIf from its metadata query reader.
  constexpr size_t kPngSignatureSize = 8;
  for (size_t offset = kPngSignatureSize;
       offset <= input.size() && input.size() - offset >= 12;) {
    const auto* chunk = input.data() + offset;
    const size_t size = ReadBigEndian32(chunk);
    if (size > input.size() - offset - 12) return 0;
    if (std::memcmp(chunk + 4, "eXIf", 4) == 0) {
      return ReadTiffOrientation(chunk + 8, size);
    }
    if (std::memcmp(chunk + 4, "IEND", 4) == 0) return 0;
    offset += size + 12;
  }
  return 0;
}

WICBitmapTransformOptions ReadOrientation(IWICBitmapFrameDecode* frame,
                                          UINT png_orientation) {
  ComPtr<IWICMetadataQueryReader> reader;
  // Prefer the container's display orientation, with embedded EXIF as fallback.
  const wchar_t* queries[] = {L"/heif/{ushort=1}", L"/ifd/{ushort=274}",
                              L"/app1/ifd/{ushort=274}"};
  const WICBitmapTransformOptions transforms[] = {
      WICBitmapTransformRotate0,
      WICBitmapTransformFlipHorizontal,
      WICBitmapTransformRotate180,
      WICBitmapTransformFlipVertical,
      static_cast<WICBitmapTransformOptions>(WICBitmapTransformRotate90 |
                                             WICBitmapTransformFlipVertical),
      WICBitmapTransformRotate90,
      static_cast<WICBitmapTransformOptions>(WICBitmapTransformRotate90 |
                                             WICBitmapTransformFlipHorizontal),
      WICBitmapTransformRotate270,
  };
  if (png_orientation != 0) return transforms[png_orientation - 1];
  if (FAILED(frame->GetMetadataQueryReader(&reader))) {
    return WICBitmapTransformRotate0;
  }
  for (const wchar_t* query : queries) {
    PROPVARIANT value = {};
    const HRESULT status = reader->GetMetadataByName(query, &value);
    const UINT orientation = value.vt == VT_UI2 ? value.uiVal : 0;
    PropVariantClear(&value);
    if (SUCCEEDED(status) && orientation >= 1 && orientation <= 8) {
      return transforms[orientation - 1];
    }
  }
  return WICBitmapTransformRotate0;
}

bool WithinPixelBudget(uint64_t width, uint64_t height, UINT max_dimension,
                       int64_t max_pixels) {
  return width > 0 && height > 0 && width <= max_dimension &&
         height <= max_dimension && max_pixels > 0 &&
         width <= static_cast<uint64_t>(max_pixels) / height;
}

bool SwapsAxes(WICBitmapTransformOptions transform) {
  return (static_cast<UINT>(transform) & 1u) != 0;
}

WICBitmapTransformOptions ComposeTransform(
    WICBitmapTransformOptions orientation, const ConversionOptions& options) {
  constexpr UINT kRotationMask = 3;
  const UINT source = static_cast<UINT>(orientation);
  const UINT turns = (source + options.quarter_turns) & kRotationMask;
  UINT flags = source & ~kRotationMask;
  // WIC mirrors before rotating. Final-axis mirrors swap source axes if the
  // combined rotation is odd.
  const bool swaps_axes = (turns & 1u) != 0;
  if (options.flip_horizontal) {
    flags ^= swaps_axes ? WICBitmapTransformFlipVertical
                        : WICBitmapTransformFlipHorizontal;
  }
  if (options.flip_vertical) {
    flags ^= swaps_axes ? WICBitmapTransformFlipHorizontal
                        : WICBitmapTransformFlipVertical;
  }
  return static_cast<WICBitmapTransformOptions>(turns | flags);
}

struct Dimensions {
  uint64_t width;
  uint64_t height;
};

Dimensions FitDimensions(Dimensions source, const ConversionOptions& options) {
  const uint64_t max_width = options.max_width;
  const uint64_t max_height = options.max_height;
  Dimensions fitted = source;
  if (max_width != 0 && (max_height == 0 || max_width * source.height <=
                                                max_height * source.width)) {
    fitted = {max_width,
              std::max<uint64_t>(1, max_width * source.height / source.width)};
  } else if (max_height != 0) {
    fitted = {std::max<uint64_t>(1, max_height * source.width / source.height),
              max_height};
  }
  if (!options.allow_upscale &&
      (fitted.width > source.width || fitted.height > source.height)) {
    return source;
  }
  return fitted;
}

HRESULT WriteEditedPixels(IWICBitmapSource* source,
                          IWICBitmapFrameEncode* frame, UINT width, UINT height,
                          const ConversionOptions& options,
                          bool adjust_colors) {
  constexpr UINT kRowsPerChunk = 32;
  const UINT source_stride = width * 4;
  const UINT output_channels = options.jpeg ? 3 : 4;
  const UINT output_stride = width * output_channels;
  std::vector<BYTE> pixels(source_stride * std::min(height, kRowsPerChunk));
  for (UINT y = 0; y < height; y += kRowsPerChunk) {
    const UINT rows = std::min(height - y, kRowsPerChunk);
    WICRect rect{0, static_cast<INT>(y), static_cast<INT>(width),
                 static_cast<INT>(rows)};
    HRESULT status = source->CopyPixels(&rect, source_stride,
                                        source_stride * rows, pixels.data());
    if (FAILED(status)) return status;

    for (UINT pixel = 0; pixel < width * rows; ++pixel) {
      auto* bgra = pixels.data() + pixel * 4;
      auto* output = pixels.data() + pixel * output_channels;
      const UINT alpha = bgra[3];
      const double peak = std::max({bgra[0], bgra[1], bgra[2]});
      for (UINT channel = 0; channel < 3; ++channel) {
        UINT color = bgra[channel];
        if (adjust_colors) {
          const double adjusted = std::clamp(
              options.brightness * (peak + (color - peak) * options.saturation),
              0.0, 255.0);
          color = static_cast<UINT>(std::clamp(
              127.5 + (adjusted - 127.5) * options.contrast, 0.0, 255.0));
        }
        if (options.jpeg)
          color = (color * alpha + 255 * (255 - alpha) + 127) / 255;
        output[channel] = static_cast<BYTE>(color);
      }
    }
    status = frame->WritePixels(rows, output_stride, output_stride * rows,
                                pixels.data());
    if (FAILED(status)) return status;
  }
  return S_OK;
}

HRESULT Encode(IWICImagingFactory* factory, IWICBitmapSource* source,
               UINT width, UINT height, const ConversionOptions& options,
               IStream* output) {
  const auto& container =
      options.jpeg ? GUID_ContainerFormatJpeg : GUID_ContainerFormatPng;
  ComPtr<IWICBitmapEncoder> encoder;
  HRESULT status =
      factory->CreateEncoder(container, &GUID_VendorMicrosoft, &encoder);
  if (FAILED(status)) return status;
  status = encoder->Initialize(output, WICBitmapEncoderNoCache);
  if (FAILED(status)) return status;
  ComPtr<IWICBitmapFrameEncode> frame;
  ComPtr<IPropertyBag2> properties;
  status = encoder->CreateNewFrame(&frame, &properties);
  if (FAILED(status)) return status;
  if (options.jpeg) {
    if (!properties) return E_UNEXPECTED;
    wchar_t quality_name[] = L"ImageQuality";
    PROPBAG2 property = {};
    property.pstrName = quality_name;
    VARIANT value = {};
    value.vt = VT_R4;
    value.fltVal = static_cast<float>(options.quality) / 100.0f;
    status = properties->Write(1, &property, &value);
    if (FAILED(status)) return status;
  }
  status = frame->Initialize(properties.Get());
  if (FAILED(status)) return status;
  status = frame->SetSize(width, height);
  if (FAILED(status)) return status;
  const auto& requested_pixel_format =
      options.jpeg ? GUID_WICPixelFormat24bppBGR : GUID_WICPixelFormat32bppBGRA;
  auto pixel_format = requested_pixel_format;
  status = frame->SetPixelFormat(&pixel_format);
  if (FAILED(status)) return status;

  const bool adjust = options.brightness != 1 || options.contrast != 1 ||
                      options.saturation != 1;
  const bool use_chunks =
      adjust || (options.jpeg && options.input_format != InputFormat::jpeg);
  if (use_chunks && pixel_format != requested_pixel_format) {
    return WINCODEC_ERR_UNSUPPORTEDPIXELFORMAT;
  }
  ComPtr<IWICFormatConverter> converter;
  status = factory->CreateFormatConverter(&converter);
  if (FAILED(status)) return status;
  status = converter->Initialize(
      source, use_chunks ? GUID_WICPixelFormat32bppBGRA : pixel_format,
      WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom);
  if (FAILED(status)) return status;
  // Only pixels enter the encoder. No source metadata or thumbnail is copied.
  status = use_chunks ? WriteEditedPixels(converter.Get(), frame.Get(), width,
                                          height, options, adjust)
                      : frame->WriteSource(converter.Get(), nullptr);
  if (FAILED(status)) return status;
  status = frame->Commit();
  return FAILED(status) ? status : encoder->Commit();
}

bool IsCodecUnavailable(HRESULT status) {
  return status == WINCODEC_ERR_COMPONENTNOTFOUND ||
         status == WINCODEC_ERR_COMPONENTINITIALIZEFAILURE ||
         status == WINCODEC_ERR_UNSUPPORTEDOPERATION ||
         status == WINCODEC_ERR_UNSUPPORTEDPIXELFORMAT ||
         status == REGDB_E_CLASSNOTREG ||
         status == HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND) ||
         status == MF_E_TOPO_CODEC_NOT_FOUND;
}

}  // namespace

ConversionResult Convert(std::vector<uint8_t>& input,
                         const ConversionOptions& options) {
  WorkerCom com;
  if (FAILED(com.status)) return Failure("unsupported");
  ComPtr<IWICImagingFactory> factory;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) {
    return Failure("unsupported");
  }
  ComPtr<IWICStream> stream;
  if (FAILED(factory->CreateStream(&stream)) ||
      FAILED(stream->InitializeFromMemory(input.data(),
                                          static_cast<DWORD>(input.size())))) {
    return Failure("invalid");
  }
  ComPtr<IWICBitmapDecoder> decoder;
  const CLSID* decoder_class = &CLSID_WICHeifDecoder;
  if (options.input_format == InputFormat::jpeg) {
    decoder_class = &CLSID_WICJpegDecoder;
  } else if (options.input_format == InputFormat::png) {
    decoder_class = &CLSID_WICPngDecoder;
  }
  if (FAILED(CoCreateInstance(*decoder_class, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&decoder)))) {
    return Failure("unsupported");
  }
  HRESULT status =
      decoder->Initialize(stream.Get(), WICDecodeMetadataCacheOnDemand);
  if (FAILED(status))
    return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");

  ConversionResult output;
  status = decoder->GetFrameCount(&output.frame_count);
  if (FAILED(status))
    return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");
  if (output.frame_count == 0 ||
      output.frame_count > static_cast<UINT>(INT32_MAX)) {
    return output;
  }
  ComPtr<IWICBitmapFrameDecode> frame;
  status = decoder->GetFrame(0, &frame);
  if (FAILED(status))
    return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");
  UINT width = 0;
  UINT height = 0;
  status = frame->GetSize(&width, &height);
  if (FAILED(status))
    return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");
  if (!WithinPixelBudget(width, height, options.max_dimension,
                         options.max_input_pixels)) {
    return Failure("inputDimensions");
  }

  const auto orientation = ReadOrientation(
      frame.Get(),
      options.input_format == InputFormat::png ? ReadPngOrientation(input) : 0);
  output.source_width = SwapsAxes(orientation) ? height : width;
  output.source_height = SwapsAxes(orientation) ? width : height;

  const auto transform = ComposeTransform(orientation, options);
  const bool swaps_axes = SwapsAxes(transform);
  const Dimensions transformed = {swaps_axes ? height : width,
                                  swaps_axes ? width : height};
  const Dimensions fitted = FitDimensions(transformed, options);
  if (!WithinPixelBudget(fitted.width, fitted.height, options.max_dimension,
                         options.max_output_pixels)) {
    return Failure("outputTooLarge");
  }
  output.export_width = static_cast<UINT>(fitted.width);
  output.export_height = static_cast<UINT>(fitted.height);
  const uint64_t longest_side = std::max(fitted.width, fitted.height);
  if (options.preview && longest_side > 512) {
    output.width = static_cast<UINT>(std::max<uint64_t>(
        1, (fitted.width * 512 + longest_side / 2) / longest_side));
    output.height = static_cast<UINT>(std::max<uint64_t>(
        1, (fitted.height * 512 + longest_side / 2) / longest_side));
  } else {
    output.width = output.export_width;
    output.height = output.export_height;
  }

  ComPtr<IWICBitmapSource> source = frame.Get();
  ComPtr<IWICBitmapScaler> scaler;
  const UINT scaled_width = swaps_axes ? output.height : output.width;
  const UINT scaled_height = swaps_axes ? output.width : output.height;
  if (width != scaled_width || height != scaled_height) {
    if (FAILED(factory->CreateBitmapScaler(&scaler))) return output;
    const auto interpolation = scaled_width > width || scaled_height > height
                                   ? WICBitmapInterpolationModeCubic
                                   : WICBitmapInterpolationModeFant;
    status = scaler->Initialize(source.Get(), scaled_width, scaled_height,
                                interpolation);
    if (FAILED(status))
      return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");
    source = scaler.Get();
  }

  ComPtr<IWICBitmapFlipRotator> rotator;
  ComPtr<IWICBitmap> bitmap;
  if (transform != WICBitmapTransformRotate0) {
    // Buffer the already bounded image to keep a 90° rotation from repeatedly
    // decoding the same scanlines.
    status = factory->CreateBitmapFromSource(source.Get(), WICBitmapCacheOnLoad,
                                             &bitmap);
    if (FAILED(status))
      return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");
    if (FAILED(factory->CreateBitmapFlipRotator(&rotator)) ||
        FAILED(rotator->Initialize(bitmap.Get(), transform))) {
      return output;
    }
    source = rotator.Get();
  }
  auto* bounded = new BoundedOutputStream(options.max_output_bytes);
  ComPtr<IStream> encoded;
  encoded.Attach(bounded);
  status = Encode(factory.Get(), source.Get(), output.width, output.height,
                  options, encoded.Get());
  if (bounded->limit_exceeded) return Failure("outputTooLarge");
  if (FAILED(status))
    return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");
  if (bounded->bytes.empty()) return output;

  output.bytes = std::move(bounded->bytes);
  output.error = nullptr;
  return output;
}

}  // namespace heif
