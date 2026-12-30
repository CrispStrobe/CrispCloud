#include "heif_conversion.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <deque>
#include <mutex>
#include <optional>
#include <thread>
#include <utility>
#include <variant>
#include <vector>

#include "heif_codec.h"

namespace {

using heif::ConversionOptions;
using heif::ConversionResult;
using Value = flutter::EncodableValue;
using MethodResult = flutter::MethodResult<Value>;

constexpr size_t kMaxInputBytes = 64 * 1024 * 1024;
constexpr int kMaxPixels = 64 * 1000 * 1000;
constexpr int kMaxOutputBytes = 256 * 1024 * 1024;
constexpr UINT kMaxDimension = 32768;

const Value* Field(const flutter::EncodableMap& map, const char* name) {
  const auto entry = map.find(Value(name));
  return entry == map.end() ? nullptr : &entry->second;
}

int PositiveInt(const flutter::EncodableMap& map, const char* name,
                int default_value = 0) {
  const Value* value = Field(map, name);
  if (!value || value->IsNull()) return default_value;
  const auto* number = std::get_if<int32_t>(value);
  return number && *number > 0 ? *number : 0;
}

template <typename T>
std::optional<T> OptionalArg(const flutter::EncodableMap& map, const char* name,
                             T default_value) {
  const auto* value = Field(map, name);
  if (!value) return default_value;
  const auto* parsed = std::get_if<T>(value);
  return parsed ? std::optional<T>(*parsed) : std::nullopt;
}

bool IsColorFactor(std::optional<double> value) {
  return value && std::isfinite(*value) && *value >= 0 && *value <= 2;
}

struct WorkerState {
  explicit WorkerState(HWND window) : window(window) {}

  std::mutex mutex;
  HWND window;
  std::optional<ConversionResult> completed;
};

}  // namespace

class HeifConversionChannel::Impl {
 public:
  Impl(flutter::BinaryMessenger* messenger, HWND window)
      : worker_state_(std::make_shared<WorkerState>(window)),
        channel_(messenger, "crispcloud/heif",
                 &flutter::StandardMethodCodec::GetInstance()) {
    channel_.SetMethodCallHandler([this](const flutter::MethodCall<Value>& call,
                                         std::unique_ptr<MethodResult> result) {
      if (call.method_name() != "convert") {
        result->NotImplemented();
        return;
      }
      Start(call.arguments(), std::move(result));
    });
  }

  ~Impl() {
    channel_.SetMethodCallHandler(nullptr);
    std::lock_guard<std::mutex> guard(worker_state_->mutex);
    worker_state_->window = nullptr;
  }

  void DeliverResult() {
    std::optional<ConversionResult> completed;
    {
      std::lock_guard<std::mutex> guard(worker_state_->mutex);
      completed.swap(worker_state_->completed);
    }
    if (!completed || !pending_) return;
    auto reply = std::move(pending_);
    auto& output = *completed;
    if (output.error) {
      reply->Error(output.error);
      LaunchNext();
      return;
    }
    flutter::EncodableMap fields;
    fields.emplace(Value("bytes"), Value(std::move(output.bytes)));
    fields.emplace(Value("width"), Value(static_cast<int32_t>(output.width)));
    fields.emplace(Value("height"), Value(static_cast<int32_t>(output.height)));
    fields.emplace(Value("exportWidth"),
                   Value(static_cast<int32_t>(output.export_width)));
    fields.emplace(Value("exportHeight"),
                   Value(static_cast<int32_t>(output.export_height)));
    fields.emplace(Value("sourceWidth"),
                   Value(static_cast<int32_t>(output.source_width)));
    fields.emplace(Value("sourceHeight"),
                   Value(static_cast<int32_t>(output.source_height)));
    fields.emplace(Value("frameCount"),
                   Value(static_cast<int32_t>(output.frame_count)));
    reply->Success(Value(std::move(fields)));
    LaunchNext();
  }

 private:
  struct Job {
    std::vector<uint8_t> bytes;
    ConversionOptions options;
    std::unique_ptr<MethodResult> reply;
  };

  void Start(const Value* arguments, std::unique_ptr<MethodResult> result) {
    const auto* map =
        arguments ? std::get_if<flutter::EncodableMap>(arguments) : nullptr;
    if (!map) {
      result->Error("invalid");
      return;
    }
    const auto* input = Field(*map, "bytes");
    const auto* bytes =
        input ? std::get_if<std::vector<uint8_t>>(input) : nullptr;
    const auto* format_value = Field(*map, "format");
    const auto* format =
        format_value ? std::get_if<std::string>(format_value) : nullptr;
    const auto* input_format_value = Field(*map, "inputFormat");
    const auto* input_format =
        input_format_value ? std::get_if<std::string>(input_format_value)
                           : nullptr;
    auto input_type = heif::InputFormat::heif;
    if (input_format && *input_format == "jpeg") {
      input_type = heif::InputFormat::jpeg;
    } else if (input_format && *input_format == "png") {
      input_type = heif::InputFormat::png;
    } else if (input_format_value &&
               (!input_format || *input_format != "heif")) {
      result->Error("invalid");
      return;
    }
    const int quality = PositiveInt(*map, "quality");
    const int width = PositiveInt(*map, "maxWidth", -1);
    const int height = PositiveInt(*map, "maxHeight", -1);
    const auto turns = OptionalArg<int32_t>(*map, "quarterTurns", 0);
    const auto flip_horizontal = OptionalArg(*map, "flipHorizontal", false);
    const auto flip_vertical = OptionalArg(*map, "flipVertical", false);
    const auto allow_upscale = OptionalArg(*map, "allowUpscale", false);
    const auto brightness = OptionalArg(*map, "brightness", 1.0);
    const auto contrast = OptionalArg(*map, "contrast", 1.0);
    const auto saturation = OptionalArg(*map, "saturation", 1.0);
    const auto preview = OptionalArg(*map, "preview", false);
    const int max_input_pixels = PositiveInt(*map, "maxInputPixels");
    const int max_output_pixels = PositiveInt(*map, "maxOutputPixels");
    const int max_output_bytes = PositiveInt(*map, "maxOutputBytes");
    const int max_dimension = PositiveInt(*map, "maxDimension");
    if (!bytes || bytes->empty() || bytes->size() > kMaxInputBytes || !format ||
        (*format != "png" && *format != "jpeg") || quality < 1 ||
        quality > 100 || !width || !height || !max_input_pixels ||
        !max_output_pixels || !max_output_bytes || !max_dimension || !turns ||
        *turns < 0 || *turns > 3 || !flip_horizontal || !flip_vertical ||
        !allow_upscale || !preview || !IsColorFactor(brightness) ||
        !IsColorFactor(contrast) || !IsColorFactor(saturation)) {
      result->Error("invalid");
      return;
    }
    const ConversionOptions options = {
        *format == "jpeg",
        quality,
        static_cast<UINT>(std::max(0, width)),
        static_cast<UINT>(std::max(0, height)),
        std::min(max_input_pixels, kMaxPixels),
        std::min(max_output_pixels, kMaxPixels),
        std::min(static_cast<size_t>(max_output_bytes),
                 static_cast<size_t>(kMaxOutputBytes)),
        std::min(static_cast<UINT>(max_dimension), kMaxDimension),
        input_type,
        static_cast<UINT>(*turns),
        *flip_horizontal,
        *flip_vertical,
        *allow_upscale,
        *brightness,
        *contrast,
        *saturation,
        *preview,
    };
    // Export, viewer and thumbnail requests can briefly share a window.
    constexpr size_t kMaxWaitingJobs = 3;
    if (waiting_.size() == kMaxWaitingJobs) {
      result->Error("invalid", "The image converter is busy.");
      return;
    }
    try {
      waiting_.push_back(Job{*bytes, options, nullptr});
    } catch (const std::bad_alloc&) {
      result->Error("outputTooLarge");
      return;
    }
    waiting_.back().reply = std::move(result);
    LaunchNext();
  }

  void LaunchNext() {
    if (pending_ || waiting_.empty()) return;
    auto job = std::move(waiting_.front());
    waiting_.pop_front();
    pending_ = std::move(job.reply);
    try {
      std::thread([state = worker_state_, input_bytes = std::move(job.bytes),
                   options = job.options]() mutable {
        ConversionResult output;
        try {
          output = heif::Convert(input_bytes, options);
        } catch (const std::bad_alloc&) {
          output.error = "outputTooLarge";
        }
        std::lock_guard<std::mutex> guard(state->mutex);
        if (!state->window) return;
        state->completed = std::move(output);
        PostMessageW(state->window, HeifConversionChannel::kResultMessage, 0,
                     0);
      }).detach();
    } catch (...) {
      auto reply = std::move(pending_);
      reply->Error("unsupported");
      LaunchNext();
    }
  }

  std::shared_ptr<WorkerState> worker_state_;
  flutter::MethodChannel<Value> channel_;
  std::unique_ptr<MethodResult> pending_;
  std::deque<Job> waiting_;
};

HeifConversionChannel::HeifConversionChannel(
    flutter::BinaryMessenger* messenger, HWND window)
    : impl_(std::make_unique<Impl>(messenger, window)) {}

HeifConversionChannel::~HeifConversionChannel() = default;

void HeifConversionChannel::DeliverResult() { impl_->DeliverResult(); }
