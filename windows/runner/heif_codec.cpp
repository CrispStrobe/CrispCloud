#include "heif_codec.h"

#include <mferror.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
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

WICBitmapTransformOptions ReadOrientation(IWICBitmapFrameDecode* frame) {
  ComPtr<IWICMetadataQueryReader> reader;
  if (FAILED(frame->GetMetadataQueryReader(&reader))) {
    return WICBitmapTransformRotate0;
  }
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

bool WithinPixelBudget(UINT width, UINT height, UINT max_dimension,
                       int64_t max_pixels) {
  return width > 0 && height > 0 && width <= max_dimension &&
         height <= max_dimension &&
         static_cast<int64_t>(width) * height <= max_pixels;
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

  ComPtr<IWICFormatConverter> converter;
  status = factory->CreateFormatConverter(&converter);
  if (FAILED(status)) return status;
  status = converter->Initialize(source, pixel_format, WICBitmapDitherTypeNone,
                                 nullptr, 0, WICBitmapPaletteTypeCustom);
  if (FAILED(status)) return status;
  // Only pixels enter the encoder. No source metadata or thumbnail is copied.
  status = frame->WriteSource(converter.Get(), nullptr);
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
  // Use only the system HEIF decoder, rather than trying unrelated codecs.
  if (FAILED(CoCreateInstance(CLSID_WICHeifDecoder, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&decoder)))) {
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

  const auto orientation = ReadOrientation(frame.Get());
  const bool swaps_axes = (static_cast<unsigned>(orientation) & 1u) != 0;
  output.source_width = swaps_axes ? height : width;
  output.source_height = swaps_axes ? width : height;

  const uint64_t original_width = output.source_width;
  const uint64_t original_height = output.source_height;
  const uint64_t max_width = std::min(output.source_width, options.max_width);
  const uint64_t max_height =
      std::min(output.source_height, options.max_height);
  if (max_width * original_height <= max_height * original_width) {
    output.width = static_cast<UINT>(max_width);
    output.height = static_cast<UINT>(
        std::max<uint64_t>(1, max_width * original_height / original_width));
  } else {
    output.width = static_cast<UINT>(
        std::max<uint64_t>(1, max_height * original_width / original_height));
    output.height = static_cast<UINT>(max_height);
  }
  if (!WithinPixelBudget(output.width, output.height, options.max_dimension,
                         options.max_output_pixels)) {
    return Failure("outputTooLarge");
  }

  ComPtr<IWICBitmapSource> source = frame.Get();
  ComPtr<IWICBitmapScaler> scaler;
  const UINT scaled_width = swaps_axes ? output.height : output.width;
  const UINT scaled_height = swaps_axes ? output.width : output.height;
  if (width != scaled_width || height != scaled_height) {
    if (FAILED(factory->CreateBitmapScaler(&scaler))) return output;
    status = scaler->Initialize(source.Get(), scaled_width, scaled_height,
                                WICBitmapInterpolationModeFant);
    if (FAILED(status))
      return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");
    source = scaler.Get();
  }

  ComPtr<IWICBitmapFlipRotator> rotator;
  ComPtr<IWICBitmap> bitmap;
  if (orientation != WICBitmapTransformRotate0) {
    // Buffer the already bounded image to keep a 90° rotation from repeatedly
    // decoding the same scanlines.
    status = factory->CreateBitmapFromSource(source.Get(), WICBitmapCacheOnLoad,
                                             &bitmap);
    if (FAILED(status))
      return Failure(IsCodecUnavailable(status) ? "unsupported" : "invalid");
    if (FAILED(factory->CreateBitmapFlipRotator(&rotator)) ||
        FAILED(rotator->Initialize(bitmap.Get(), orientation))) {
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
