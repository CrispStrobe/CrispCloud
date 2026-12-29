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
    print("ImageIO HEIC native smoke test passed")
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
