import CoreGraphics
import Foundation
import ImageIO

enum HEIFConversionError: String, Error {
  case unsupported, invalid, inputDimensions, outputTooLarge
}

enum HEIFConversion {
  private static let maxInputBytes = 64 * 1024 * 1024
  private static let maxPixels = 64_000_000
  private static let maxOutputBytes = 256 * 1024 * 1024
  private static let maxDimension = 32_768

  enum InputFormat: String {
    case heif, jpeg, png

    func matches(_ typeIdentifier: String) -> Bool {
      switch self {
      case .heif:
        return ["public.heic", "public.heif", "public.heics", "public.heifs"].contains(typeIdentifier)
      case .jpeg:
        return typeIdentifier == "public.jpeg"
      case .png:
        return typeIdentifier == "public.png"
      }
    }
  }

  enum Format: String {
    case jpeg, png

    var typeIdentifier: CFString {
      (self == .jpeg ? "public.jpeg" : "public.png") as CFString
    }
  }

  struct Options {
    let format: Format
    let quality: Int
    let maxWidth: Int?
    let maxHeight: Int?
    let maxInputPixels: Int
    let maxOutputPixels: Int
    let maxOutputBytes: Int
    let maxDimension: Int
  }

  struct Image {
    let bytes: Data
    let width: Int
    let height: Int
    let sourceWidth: Int
    let sourceHeight: Int
    let frameCount: Int
  }

  static func convert(
    _ bytes: Data, inputFormat: InputFormat = .heif, options: Options
  ) throws -> Image {
    guard !bytes.isEmpty, bytes.count <= maxInputBytes,
          let source = CGImageSourceCreateWithData(bytes as CFData, [
            kCGImageSourceShouldCache as String: false
          ] as CFDictionary),
          let type = CGImageSourceGetType(source) else {
      throw HEIFConversionError.invalid
    }
    guard inputFormat.matches(type as String) else {
      throw HEIFConversionError.unsupported
    }

    let count = CGImageSourceGetCount(source)
    let primary = inputFormat == .heif ? CGImageSourceGetPrimaryImageIndex(source) : 0
    guard primary >= 0, primary < count,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, primary, nil)
            as? [String: Any],
          let sourceWidth = properties[kCGImagePropertyPixelWidth as String] as? Int,
          let sourceHeight = properties[kCGImagePropertyPixelHeight as String] as? Int,
          sourceWidth > 0, sourceHeight > 0 else {
      throw HEIFConversionError.invalid
    }
    let dimensionLimit = min(options.maxDimension, maxDimension)
    guard sourceWidth <= dimensionLimit, sourceHeight <= dimensionLimit,
          sourceWidth <= min(options.maxInputPixels, maxPixels) / sourceHeight else {
      throw HEIFConversionError.inputDimensions
    }

    let orientation = properties[kCGImagePropertyOrientation as String] as? Int ?? 1
    let swapsAxes = (5...8).contains(orientation)
    let orientedWidth = swapsAxes ? sourceHeight : sourceWidth
    let orientedHeight = swapsAxes ? sourceWidth : sourceHeight
    let scale = min(
      1.0,
      Double(options.maxWidth ?? orientedWidth) / Double(orientedWidth),
      Double(options.maxHeight ?? orientedHeight) / Double(orientedHeight)
    )
    let width = max(1, Int((Double(orientedWidth) * scale).rounded(.down)))
    let height = max(1, Int((Double(orientedHeight) * scale).rounded(.down)))
    guard width <= min(options.maxOutputPixels, maxPixels) / height else {
      throw HEIFConversionError.outputTooLarge
    }

    guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, primary, [
      kCGImageSourceCreateThumbnailFromImageAlways as String: true,
      kCGImageSourceCreateThumbnailWithTransform as String: true,
      kCGImageSourceThumbnailMaxPixelSize as String: max(width, height)
    ] as CFDictionary),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let bitmap = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: options.format == .jpeg
          ? CGImageAlphaInfo.noneSkipLast.rawValue
          : CGImageAlphaInfo.premultipliedLast.rawValue
      ) else {
      throw HEIFConversionError.invalid
    }

    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    if options.format == .jpeg {
      bitmap.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      bitmap.fill(bounds)
    }
    bitmap.interpolationQuality = .high
    bitmap.draw(decoded, in: bounds)
    guard let rendered = bitmap.makeImage() else {
      throw HEIFConversionError.invalid
    }

    let output = Output(limit: min(options.maxOutputBytes, maxOutputBytes))
    var callbacks = CGDataConsumerCallbacks(
      putBytes: { info, buffer, count in
        guard let info else { return 0 }
        return Unmanaged<Output>.fromOpaque(info).takeUnretainedValue().append(buffer, count: count)
      },
      releaseConsumer: nil
    )
    guard let consumer = CGDataConsumer(info: Unmanaged.passUnretained(output).toOpaque(),
                                       cbks: &callbacks),
          let destination = CGImageDestinationCreateWithDataConsumer(
            consumer, options.format.typeIdentifier, 1, nil
          ) else {
      throw HEIFConversionError.unsupported
    }
    let encodeOptions = options.format == .jpeg
      ? [kCGImageDestinationLossyCompressionQuality as String: Double(options.quality) / 100]
      : [:]
    CGImageDestinationAddImage(destination, rendered, encodeOptions as CFDictionary)
    let encoded = CGImageDestinationFinalize(destination)
    if output.exceededLimit { throw HEIFConversionError.outputTooLarge }
    guard encoded, !output.data.isEmpty else { throw HEIFConversionError.invalid }

    return Image(bytes: output.data, width: width, height: height,
                 sourceWidth: sourceWidth, sourceHeight: sourceHeight, frameCount: count)
  }

  private final class Output {
    let limit: Int
    var data = Data()
    var exceededLimit = false

    init(limit: Int) { self.limit = limit }

    func append(_ buffer: UnsafeRawPointer, count: Int) -> Int {
      guard !exceededLimit, count <= limit - data.count else {
        exceededLimit = true
        return 0
      }
      data.append(buffer.assumingMemoryBound(to: UInt8.self), count: count)
      return count
    }
  }
}

#if canImport(FlutterMacOS)
import FlutterMacOS
#elseif canImport(Flutter)
import Flutter
#endif

#if canImport(FlutterMacOS) || canImport(Flutter)
enum HEIFChannel {
  private static let queue = DispatchQueue(label: "crispcloud.heif", qos: .userInitiated)

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "crispcloud/heif", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "convert" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
            let bytes = args["bytes"] as? FlutterStandardTypedData,
            bytes.type == .uInt8,
            let inputName = (args["inputFormat"] ?? "heif") as? String,
            let inputFormat = HEIFConversion.InputFormat(rawValue: inputName),
            let options = options(from: args) else {
        result(FlutterError(code: HEIFConversionError.invalid.rawValue,
                            message: nil, details: nil))
        return
      }

      let data = bytes.data
      queue.async {
        let response: Any
        do {
          let image = try autoreleasepool {
            try HEIFConversion.convert(data, inputFormat: inputFormat, options: options)
          }
          response = [
            "bytes": FlutterStandardTypedData(bytes: image.bytes),
            "width": image.width,
            "height": image.height,
            "sourceWidth": image.sourceWidth,
            "sourceHeight": image.sourceHeight,
            "frameCount": image.frameCount
          ]
        } catch {
          let code = (error as? HEIFConversionError ?? .invalid).rawValue
          response = FlutterError(code: code, message: nil, details: nil)
        }
        DispatchQueue.main.async { result(response) }
      }
    }
  }

  private static func options(from args: [String: Any]) -> HEIFConversion.Options? {
    func positiveInt(_ key: String) -> Int? {
      guard let value = args[key] as? Int, (1...Int(Int32.max)).contains(value) else {
        return nil
      }
      return value
    }

    let maxWidth = positiveInt("maxWidth")
    let maxHeight = positiveInt("maxHeight")
    guard let formatName = args["format"] as? String,
          let format = HEIFConversion.Format(rawValue: formatName),
          let quality = positiveInt("quality"), quality <= 100,
          let maxInputPixels = positiveInt("maxInputPixels"),
          let maxOutputPixels = positiveInt("maxOutputPixels"),
          let maxOutputBytes = positiveInt("maxOutputBytes"),
          let maxDimension = positiveInt("maxDimension"),
          maxWidth != nil || args["maxWidth"] == nil || args["maxWidth"] is NSNull,
          maxHeight != nil || args["maxHeight"] == nil || args["maxHeight"] is NSNull else {
      return nil
    }
    return HEIFConversion.Options(format: format, quality: quality,
                                  maxWidth: maxWidth, maxHeight: maxHeight,
                                  maxInputPixels: maxInputPixels, maxOutputPixels: maxOutputPixels,
                                  maxOutputBytes: maxOutputBytes, maxDimension: maxDimension)
  }
}
#endif
