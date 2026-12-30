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

  struct Edits {
    var quarterTurns = 0
    var flipHorizontal = false
    var flipVertical = false
    var allowUpscale = false
    var brightness = 1.0
    var contrast = 1.0
    var saturation = 1.0

    var adjustsColor: Bool { brightness != 1 || contrast != 1 || saturation != 1 }
  }

  struct Image {
    let bytes: Data
    let width: Int
    let height: Int
    let sourceWidth: Int
    let sourceHeight: Int
    let frameCount: Int
    let exportWidth: Int
    let exportHeight: Int
  }

  static func convert(
    _ bytes: Data, inputFormat: InputFormat = .heif, options: Options, edits: Edits = Edits(), preview: Bool = false
  ) throws -> Image {
    guard (0...3).contains(edits.quarterTurns),
          [edits.brightness, edits.contrast, edits.saturation].allSatisfy({ (0...2).contains($0) }),
          !bytes.isEmpty, bytes.count <= maxInputBytes,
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
    let turnsSwapAxes = !edits.quarterTurns.isMultiple(of: 2)
    let swapsAxes = (5...8).contains(orientation) != turnsSwapAxes
    let orientedWidth = swapsAxes ? sourceHeight : sourceWidth
    let orientedHeight = swapsAxes ? sourceWidth : sourceHeight
    let (exportWidth, exportHeight) = fit(width: orientedWidth, height: orientedHeight,
                              options: options, allowUpscale: edits.allowUpscale)
    guard exportWidth <= dimensionLimit, exportHeight <= dimensionLimit,
          exportWidth <= min(options.maxOutputPixels, maxPixels) / exportHeight else {
      throw HEIFConversionError.outputTooLarge
    }

    let previewScale = preview ? min(1, 512.0 / Double(max(exportWidth, exportHeight))) : 1
    let width = max(1, Int((Double(exportWidth) * previewScale).rounded()))
    let height = max(1, Int((Double(exportHeight) * previewScale).rounded()))

    let compositeJPEG = options.format == .jpeg && !edits.adjustsColor
    guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, primary, [
      kCGImageSourceCreateThumbnailFromImageAlways as String: true,
      kCGImageSourceCreateThumbnailWithTransform as String: true,
      kCGImageSourceThumbnailMaxPixelSize as String: min(max(width, height), max(sourceWidth, sourceHeight))
    ] as CFDictionary),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let bitmap = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | (compositeJPEG
          ? CGImageAlphaInfo.noneSkipLast.rawValue
          : CGImageAlphaInfo.premultipliedLast.rawValue)
      ) else {
      throw HEIFConversionError.invalid
    }

    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    if compositeJPEG {
      bitmap.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      bitmap.fill(bounds)
    }
    let drawWidth = CGFloat(turnsSwapAxes ? height : width)
    let drawHeight = CGFloat(turnsSwapAxes ? width : height)
    bitmap.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
    // The flips are in the output axes, after the clockwise rotation.
    bitmap.scaleBy(x: edits.flipHorizontal ? -1 : 1, y: edits.flipVertical ? -1 : 1)
    bitmap.rotate(by: -CGFloat(edits.quarterTurns) * .pi / 2)
    bitmap.interpolationQuality = .high
    bitmap.draw(decoded, in: CGRect(x: -drawWidth / 2, y: -drawHeight / 2,
                                   width: drawWidth, height: drawHeight))
    if edits.adjustsColor {
      adjustColor(in: bitmap, edits: edits, flatten: options.format == .jpeg)
    }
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
                 sourceWidth: sourceWidth, sourceHeight: sourceHeight, frameCount: count,
                 exportWidth: exportWidth, exportHeight: exportHeight)
  }

  private static func fit(
    width: Int, height: Int, options: Options, allowUpscale: Bool
  ) -> (Int, Int) {
    guard options.maxWidth != nil || options.maxHeight != nil else {
      return (width, height)
    }
    let unbounded = Int(Int32.max)
    let widthLimit = min(options.maxWidth ?? unbounded, allowUpscale ? unbounded : width)
    let heightLimit = min(options.maxHeight ?? unbounded, allowUpscale ? unbounded : height)
    if widthLimit * height <= heightLimit * width {
      return (widthLimit, max(1, height * widthLimit / width))
    }
    return (max(1, width * heightLimit / height), heightLimit)
  }

  private static func adjustColor(in bitmap: CGContext, edits: Edits, flatten: Bool) {
    guard let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return }
    for row in 0..<bitmap.height {
      var pixel = bytes + row * bitmap.bytesPerRow
      for _ in 0..<bitmap.width {
        let alpha = Double(pixel[3]) / 255
        if alpha > 0 {
          let peak = Double(max(pixel[0], pixel[1], pixel[2])) / alpha
          for channel in 0..<3 {
            let value = Double(pixel[channel]) / alpha
            let adjusted = min(255, max(0, edits.brightness * (peak + (value - peak) * edits.saturation)))
            let final = UInt8(min(255, max(0, 127.5 + (adjusted - 127.5) * edits.contrast)))
            let composite = flatten ? 255 * (1 - alpha) : 0
            pixel[channel] = UInt8((Double(final) * alpha + composite).rounded())
          }
        } else if flatten {
          pixel[0] = 255
          pixel[1] = 255
          pixel[2] = 255
        }
        if flatten { pixel[3] = 255 }
        pixel += 4
      }
    }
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
            let options = options(from: args),
            let edits = edits(from: args) else {
        result(FlutterError(code: HEIFConversionError.invalid.rawValue,
                            message: nil, details: nil))
        return
      }

      let data = bytes.data
      let preview = args["preview"] as? Bool == true
      queue.async {
        let response: Any
        do {
          let image = try autoreleasepool {
            try HEIFConversion.convert(data, inputFormat: inputFormat, options: options, edits: edits,
                                       preview: preview)
          }
          response = [
            "bytes": FlutterStandardTypedData(bytes: image.bytes),
            "width": image.width,
            "exportWidth": image.exportWidth,
            "exportHeight": image.exportHeight,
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

  private static func edits(from args: [String: Any]) -> HEIFConversion.Edits? {
    func flag(_ key: String) -> Bool? {
      guard let argument = args[key] else { return false }
      guard let number = argument as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
        return nil
      }
      return number.boolValue
    }

    func color(_ key: String) -> Double? {
      guard let argument = args[key] else { return 1 }
      guard let number = argument as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            (0...2).contains(number.doubleValue) else {
        return nil
      }
      return number.doubleValue
    }

    let turns = args["quarterTurns"] ?? 0
    guard let number = turns as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          let quarterTurns = turns as? Int, (0...3).contains(quarterTurns),
          let flipHorizontal = flag("flipHorizontal"), let flipVertical = flag("flipVertical"),
          let allowUpscale = flag("allowUpscale"),
          let brightness = color("brightness"), let contrast = color("contrast"),
          let saturation = color("saturation") else {
      return nil
    }
    return HEIFConversion.Edits(quarterTurns: quarterTurns, flipHorizontal: flipHorizontal,
                                flipVertical: flipVertical, allowUpscale: allowUpscale,
                                brightness: brightness, contrast: contrast, saturation: saturation)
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
