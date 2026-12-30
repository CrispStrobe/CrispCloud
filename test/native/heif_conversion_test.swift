import CoreGraphics
import Foundation
import ImageIO

// An 80×48 solid-color HEIC encoded with ImageIO, with orientation 6 and
// synthetic GPS coordinates. Keep the fixture in memory so the test only
// needs a HEIC decoder, including on CI hosts without a HEIC encoder.
private let heicFixture = """
AAAAJGZ0eXBoZWljAAAAAG1pZjFNaVBybWlhZk1pSEJoZWljAAABw21ldGEAAAAAAAAAIWhkbHIA
AAAAAAAAAHBpY3QAAAAAAAAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAA
AAABAAAADnBpdG0AAAAAAAEAAAA4aWluZgAAAAAAAgAAABVpbmZlAgAAAAABAABodmMxAAAAABVp
bmZlAgAAAQACAABFeGlmAAAAABppcmVmAAAAAAAAAA5jZHNjAAIAAQABAAAA5mlwcnAAAADFaXBj
bwAAABNjb2xybmNseAACAAIABoAAAAAMY2xsaQDLAEAAAAAUaXNwZQAAAAAAAABQAAAAMAAAAAlp
cm90AwAAABBwaXhpAAAAAAMICAgAAABxaHZjQwEDcAAAALAAAAAAAB7wAPz9+PgAAAsDoAABABdA
AQwB//8DcAAAAwCwAAADAAADAB5wJKEAAQAjQgEBA3AAAAMAsAAAAwAAAwAeoBQgQcFMTiHuRZVN
wICBgCCiAAEACUQBwGFyyEBTJAAAABlpcG1hAAAAAAAAAAEAAQaBAgMFhoQAAAAsaWxvYwAAAABE
AAACAAEAAAABAAACjQAAAEUAAgAAAAEAAAH3AAAAlgAAAAFtZGF0AAAAAAAAAOsAAAAGRXhpZgAA
TU0AKgAAAAgAAgESAAMAAAABAAYAAIglAAQAAAABAAAAJgAAAAAABAABAAIAAAACTgAAAAACAAUA
AAADAAAAXAADAAIAAAACVwAAAAAEAAUAAAADAAAAdAAAAAAAAAAlAAAAAQAAAAAAAAABAAAAAAAA
AGQAAAB6AAAAAQAAAAAAAAABAAAAAAAAAGQAAABBKAGvo0NGxX/+wHu97bHIehTmMmHjg///Eg//
9oBF/vNj8/qvPRiAIn6xEG//8SD//2gEX+8zKtKM2UiAAvP3CDA=
"""

@main
private struct HEIFConversionTest {
  static func main() throws {
    if CommandLine.arguments.count == 2 {
      try verifyLargePNG(at: URL(fileURLWithPath: CommandLine.arguments[1]))
      return
    }

    let bytes = Data(base64Encoded: heicFixture, options: .ignoreUnknownCharacters)!
    let source = CGImageSourceCreateWithData(bytes as CFData, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
    precondition(properties[kCGImagePropertyOrientation as String] as? Int == 6)
    precondition(properties[kCGImagePropertyGPSDictionary as String] != nil)

    for format in [HEIFConversion.Format.png, .jpeg] {
      let converted = try HEIFConversion.convert(bytes, options: options(format, height: 40))
      precondition(converted.width == 24 && converted.height == 40)
      precondition(converted.sourceWidth == 80 && converted.sourceHeight == 48)
      precondition(converted.frameCount == 1)

      let encoded = CGImageSourceCreateWithData(converted.bytes as CFData, nil)!
      precondition(CGImageSourceGetType(encoded)! == format.typeIdentifier)
      let rendered = CGImageSourceCreateImageAtIndex(encoded, 0, nil)!
      precondition(rendered.width == 24 && rendered.height == 40)
      let output = CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil)! as NSDictionary
      precondition(output[kCGImagePropertyGPSDictionary as String] == nil)
      precondition((output[kCGImagePropertyOrientation as String] as? Int ?? 1) == 1)

      expectError(.unsupported) {
        try HEIFConversion.convert(converted.bytes, options: options())
      }
    }

    let unscaled = try HEIFConversion.convert(bytes, options: options(width: 400, height: 400))
    precondition(unscaled.width == 48 && unscaled.height == 80)
    expectError(.invalid) {
      try HEIFConversion.convert(Data([0]), options: options())
    }
    expectError(.inputDimensions) {
      try HEIFConversion.convert(bytes, options: options(inputPixels: 100))
    }
    expectError(.inputDimensions) {
      try HEIFConversion.convert(bytes, options: options(dimension: 50))
    }
    expectError(.outputTooLarge) {
      try HEIFConversion.convert(bytes, options: options(outputPixels: 100))
    }
    expectError(.outputTooLarge) {
      try HEIFConversion.convert(bytes, options: options(outputBytes: 32))
    }
    try verifyJPEGAndPNG()
    print("ImageIO native conversion smoke test passed")
  }

  private static func verifyJPEGAndPNG() throws {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmap = CGContext(data: nil, width: 80, height: 48, bitsPerComponent: 8,
                           bytesPerRow: 0, space: space,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bitmap.clear(CGRect(x: 0, y: 0, width: 80, height: 48))
    bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    bitmap.fill(CGRect(x: 40, y: 0, width: 40, height: 48))
    let fixture = bitmap.makeImage()!

    let pngInput = encode(fixture, as: "public.png")
    let png = try HEIFConversion.convert(pngInput, inputFormat: .png, options: options())
    let jpeg = try HEIFConversion.convert(pngInput, inputFormat: .png, options: options(.jpeg))
    precondition(png.width == 80 && png.height == 48)
    precondition(pixel(in: png.bytes, x: 5)[3] == 0)
    precondition(pixel(in: png.bytes, x: 75)[3] == 255)
    precondition(pixel(in: jpeg.bytes, x: 5).allSatisfy { $0 >= 250 })

    let jpegInput = encode(fixture, as: "public.jpeg", orientation: 6)
    let rotated = try HEIFConversion.convert(jpegInput, inputFormat: .jpeg, options: options())
    precondition(rotated.width == 48 && rotated.height == 80)
    precondition(rotated.sourceWidth == 80 && rotated.sourceHeight == 48)
    expectError(.unsupported) {
      try HEIFConversion.convert(jpegInput, inputFormat: .png, options: options())
    }
  }

  private static func encode(
    _ image: CGImage, as type: String, orientation: Int = 1
  ) -> Data {
    let bytes = NSMutableData()
    let destination = CGImageDestinationCreateWithData(bytes, type as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, [
      kCGImagePropertyOrientation as String: orientation
    ] as CFDictionary)
    precondition(CGImageDestinationFinalize(destination))
    return bytes as Data
  }

  private static func pixel(in bytes: Data, x: Int) -> [UInt8] {
    let source = CGImageSourceCreateWithData(bytes as CFData, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let sample = image.cropping(to: CGRect(x: x, y: 0, width: 1, height: 1))!
    let bitmap = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                           bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bitmap.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let pixel = bitmap.data!.assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: pixel, count: 4))
  }

  private static func verifyLargePNG(at url: URL) throws {
    let input = try Data(contentsOf: url)
    precondition(input.count > 32 * 1024 * 1024)
    let started = Date()
    let result = try HEIFConversion.convert(
      input, inputFormat: .png,
      options: options(inputPixels: 64_000_000, outputPixels: 64_000_000,
                       outputBytes: 256 * 1024 * 1024, dimension: 32_768)
    )
    precondition(result.width == 8000 && result.height == 6000)
    precondition(result.bytes.count > 32 * 1024 * 1024)
    let encoded = CGImageSourceCreateWithData(result.bytes as CFData, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil)! as NSDictionary
    precondition(properties[kCGImagePropertyPixelWidth as String] as? Int == result.width)
    precondition(properties[kCGImagePropertyPixelHeight as String] as? Int == result.height)
    precondition(result.sourceWidth == result.width && result.sourceHeight == result.height)
    print("Large PNG passed: \(result.width) × \(result.height), \(input.count) input bytes, "
      + "\(result.bytes.count) output bytes, \(Date().timeIntervalSince(started)) seconds")
  }

  private static func options(
    _ format: HEIFConversion.Format = .png,
    width: Int? = nil, height: Int? = nil,
    inputPixels: Int = 100_000, outputPixels: Int = 100_000,
    outputBytes: Int = 100_000, dimension: Int = 200
  ) -> HEIFConversion.Options {
    .init(format: format, quality: 87, maxWidth: width, maxHeight: height,
          maxInputPixels: inputPixels, maxOutputPixels: outputPixels,
          maxOutputBytes: outputBytes, maxDimension: dimension)
  }

  private static func expectError(
    _ expected: HEIFConversionError, _ operation: () throws -> HEIFConversion.Image
  ) {
    do {
      _ = try operation()
      preconditionFailure("Expected \(expected)")
    } catch {
      precondition(error as? HEIFConversionError == expected, "Expected \(expected), got \(error)")
    }
  }
}
