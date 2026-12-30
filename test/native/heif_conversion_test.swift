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
    try verifyEdits()
    print("ImageIO native conversion smoke test passed")
  }

  private static func verifyEdits() throws {
    let bitmap = CGContext(data: nil, width: 80, height: 48, bitsPerComponent: 8,
                           bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let red: [UInt8] = [255, 0, 0, 255]
    let green: [UInt8] = [0, 255, 0, 255]
    let blue: [UInt8] = [0, 0, 255, 255]
    let sample: [UInt8] = [200, 100, 40, 255]
    for (x, y, color) in [(0, 24, red), (40, 24, green), (0, 0, blue), (40, 0, sample)] {
      bitmap.setFillColor(red: Double(color[0]) / 255, green: Double(color[1]) / 255,
                          blue: Double(color[2]) / 255, alpha: 1)
      bitmap.fill(CGRect(x: x, y: y, width: 40, height: 24))
    }
    let image = bitmap.makeImage()!
    let pngInput = encode(image, as: "public.png")

    func check(_ converted: HEIFConversion.Image, corners: [[UInt8]], tolerance: Int = 0) {
      let actual = [
        pixel(in: converted.bytes, x: converted.width / 4, y: converted.height / 4),
        pixel(in: converted.bytes, x: 3 * converted.width / 4, y: converted.height / 4),
        pixel(in: converted.bytes, x: converted.width / 4, y: 3 * converted.height / 4),
        pixel(in: converted.bytes, x: 3 * converted.width / 4, y: 3 * converted.height / 4)
      ]
      for (actual, expected) in zip(actual, corners) {
        precondition(zip(actual, expected).allSatisfy { abs(Int($0) - Int($1)) <= tolerance },
                     "Unexpected pixel \(actual), expected \(expected)")
      }
    }

    let rotated = try HEIFConversion.convert(pngInput, inputFormat: .png, options: options(),
                                             edits: .init(quarterTurns: 1))
    precondition(rotated.width == 48 && rotated.height == 80)
    check(rotated, corners: [blue, red, sample, green])
    let rotatedFlipped = try HEIFConversion.convert(
      pngInput, inputFormat: .png, options: options(width: 24),
      edits: .init(quarterTurns: 1, flipHorizontal: true)
    )
    precondition(rotatedFlipped.width == 24 && rotatedFlipped.height == 40)
    check(rotatedFlipped, corners: [red, blue, green, sample])
    let vertical = try HEIFConversion.convert(pngInput, inputFormat: .png, options: options(),
                                              edits: .init(flipVertical: true))
    check(vertical, corners: [blue, sample, red, green])

    let jpegInput = encode(image, as: "public.jpeg", orientation: 6)
    let metadataAndEdit = try HEIFConversion.convert(jpegInput, inputFormat: .jpeg, options: options(),
                                                     edits: .init(quarterTurns: 1))
    precondition(metadataAndEdit.width == 80 && metadataAndEdit.height == 48)
    check(metadataAndEdit, corners: [sample, blue, green, red], tolerance: 4)

    let enlarged = try HEIFConversion.convert(pngInput, inputFormat: .png,
                                              options: options(height: 96),
                                              edits: .init(allowUpscale: true))
    precondition(enlarged.width == 160 && enlarged.height == 96)
    let noTarget = try HEIFConversion.convert(pngInput, inputFormat: .png, options: options(),
                                              edits: .init(allowUpscale: true))
    precondition(noTarget.width == 80 && noTarget.height == 48)
    expectError(.outputTooLarge) {
      try HEIFConversion.convert(pngInput, inputFormat: .png, options: options(width: 201),
                                 edits: .init(allowUpscale: true))
    }
    expectError(.outputTooLarge) {
      try HEIFConversion.convert(pngInput, inputFormat: .png,
                                 options: options(width: 160, outputPixels: 14_000),
                                 edits: .init(allowUpscale: true))
    }

    let colored = try HEIFConversion.convert(pngInput, inputFormat: .png, options: options(),
                                             edits: .init(brightness: 0.8, contrast: 1.2, saturation: 0.5))
    let adjusted = pixel(in: colored.bytes, x: 60, y: 36)
    precondition(zip(adjusted, [166, 118, 89, 255]).allSatisfy { abs(Int($0) - $1) <= 2 })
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
    let edits = HEIFConversion.Edits(brightness: 0.8, contrast: 1.2, saturation: 0.5)
    let editedPNG = try HEIFConversion.convert(pngInput, inputFormat: .png,
                                               options: options(), edits: edits)
    let editedJPEG = try HEIFConversion.convert(pngInput, inputFormat: .png,
                                                options: options(.jpeg), edits: edits)
    precondition(pixel(in: editedPNG.bytes, x: 5)[3] == 0)
    precondition(pixel(in: editedJPEG.bytes, x: 5).allSatisfy { $0 >= 250 })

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

  private static func pixel(in bytes: Data, x: Int, y: Int = 0) -> [UInt8] {
    let source = CGImageSourceCreateWithData(bytes as CFData, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let sample = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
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
                       outputBytes: 256 * 1024 * 1024, dimension: 32_768),
      edits: .init(quarterTurns: 1, flipHorizontal: true, brightness: 0.8,
                   contrast: 1.2, saturation: 0.5)
    )
    precondition(result.width == 6000 && result.height == 8000)
    precondition(result.bytes.count > 32 * 1024 * 1024)
    let encoded = CGImageSourceCreateWithData(result.bytes as CFData, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil)! as NSDictionary
    precondition(properties[kCGImagePropertyPixelWidth as String] as? Int == result.width)
    precondition(properties[kCGImagePropertyPixelHeight as String] as? Int == result.height)
    precondition(result.sourceWidth == result.height && result.sourceHeight == result.width)
    let preview = try HEIFConversion.convert(
      input, inputFormat: .png,
      options: options(inputPixels: 64_000_000, outputPixels: 64_000_000,
                       outputBytes: 256 * 1024 * 1024, dimension: 32_768),
      edits: .init(quarterTurns: 1), preview: true
    )
    precondition(preview.width == 384 && preview.height == 512)
    precondition(preview.exportWidth == 6000 && preview.exportHeight == 8000)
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
