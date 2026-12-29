import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../visual/office_emf_bitmap.dart';
import '../visual/office_media.dart';

import 'pdf_png_inflate.dart' if (dart.library.io) 'pdf_png_inflate_io.dart';

import 'pdf_print_color_profile_stub.dart'
    if (dart.library.io) 'pdf_print_color_profile_io.dart';
import 'pdf_print_thumbnail_stub.dart'
    if (dart.library.io) 'pdf_print_thumbnail_io.dart';

/// Decoded raster ready for a PDF image XObject.
class PdfRaster {
  /// PdfRaster API.
  const PdfRaster({
    required this.width,
    required this.height,
    required this.rgb,
    this.jpegBytes,
    this.alpha,
  });

  /// width API.
  final int width;

  /// height API.
  final int height;

  /// rgb API.
  final Uint8List rgb;

  /// jpegBytes API.
  final Uint8List? jpegBytes;

  /// Per-pixel opacity when the source PNG had an alpha channel.
  final Uint8List? alpha;

  /// isJpeg API.
  bool get isJpeg => jpegBytes != null;
}

/// PNG (IHDR/IDAT) and JPEG embedding helpers. No Flutter / `dart:ui`.
abstract final class PdfImageCodec {
  /// Maximum source pixels decoded into an RGB buffer (32 MP ≈ 96 MiB RGB).
  static const int maxPixels = 32 * 1024 * 1024;

  /// Prepares an image for embedding. Tone changes affect RGB samples only,
  /// leaving the source bytes and any per-pixel alpha untouched.
  static PdfRaster? decode(
    Uint8List bytes, {
    double brightness = 0,
    double contrast = 1,
  }) {
    final raster = _decodeSource(bytes);
    if (raster == null ||
        (brightness == 0 && contrast == 1) ||
        !brightness.isFinite ||
        !contrast.isFinite) {
      return raster;
    }
    final rgb = raster.isJpeg ? _decodeJpegRgb(raster) : raster.rgb;
    if (rgb == null) return raster;
    final offset = brightness * 255;
    final tone = Uint8List.fromList([
      for (var value = 0; value < 256; value++)
        (value * contrast + offset).clamp(0, 255).round(),
    ]);
    for (var i = 0; i < rgb.length; i++) {
      rgb[i] = tone[rgb[i]];
    }
    return PdfRaster(
      width: raster.width,
      height: raster.height,
      rgb: rgb,
      alpha: raster.alpha,
    );
  }

  static PdfRaster? _decodeSource(Uint8List bytes) {
    final raster = decodePng(bytes) ?? decodeJpeg(bytes);
    if (raster != null) return raster;
    final emf = OfficeEmfBitmap.decode(bytes);
    if (emf == null) {
      final png = OfficeMedia.asPng(bytes);
      return png == null ? null : decodePng(png);
    }
    return PdfRaster(
      width: emf.width,
      height: emf.height,
      rgb: emf.rgb,
      alpha: emf.alpha,
    );
  }

  static Uint8List? _decodeJpegRgb(PdfRaster raster) {
    try {
      var jpeg = raster.jpegBytes!;
      final exif = img.decodeJpgExif(jpeg);
      final orientation = exif?.imageIfd.orientation ?? 1;
      if (exif != null && orientation >= 2 && orientation <= 8) {
        // Direct PDF embedding paints the JPEG samples in file order. Keep
        // their placement stable when this image switches to decoded RGB.
        exif.imageIfd.orientation = 1;
        final normalized = img.injectJpgExif(jpeg, exif);
        if (normalized == null) return null;
        jpeg = normalized;
      }
      final image = img.decodeJpg(jpeg, maxPixels: maxPixels);
      if (image == null ||
          image.width != raster.width ||
          image.height != raster.height) {
        return null;
      }
      final rgb = image.getBytes(order: img.ChannelOrder.rgb);
      return rgb.length == raster.width * raster.height * 3 ? rgb : null;
    } on Exception {
      return null;
    }
  }

  /// decodeJpeg API.
  static PdfRaster? decodeJpeg(Uint8List bytes) {
    final frame = jpegFrame(bytes);
    if (frame == null ||
        frame.width <= 0 ||
        frame.height <= 0 ||
        frame.width * frame.height > maxPixels) {
      return null;
    }
    return PdfRaster(
      width: frame.width,
      height: frame.height,
      rgb: Uint8List(0),
      jpegBytes: bytes,
    );
  }

  /// Samples a dense worksheet print image in sRGB using the Mac print path.
  ///
  /// The original embedded JPEG remains available on other platforms and
  /// when native thumbnail creation fails.
  static PdfRaster? worksheetPrintThumbnail(
    PdfRaster raster, {
    required double widthPoints,
    required double heightPoints,
  }) {
    final jpeg = raster.jpegBytes;
    const maxPrintDpi = 400;
    const pointsPerInch = 72;
    if (jpeg == null ||
        widthPoints <= 0 ||
        heightPoints <= 0 ||
        raster.width * pointsPerInch <= widthPoints * maxPrintDpi ||
        raster.height * pointsPerInch <= heightPoints * maxPrintDpi ||
        jpegFrame(jpeg)?.components != 3) {
      return null;
    }
    final width = (raster.width + 1) ~/ 2;
    final height = (raster.height + 1) ~/ 2;
    final rgb = macPrintThumbnail(jpeg, width, height);
    return rgb == null
        ? null
        : PdfRaster(width: width, height: height, rgb: rgb);
  }

  /// Reads the component count and Adobe polarity without decoding JPEG pixels.
  static ({int width, int height, int components, bool adobe})? jpegFrame(
    Uint8List bytes,
  ) {
    if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
      return null;
    }
    var i = 2;
    var adobe = false;
    while (i + 3 < bytes.length && bytes[i] == 0xFF) {
      final marker = bytes[i + 1];
      if (marker == 0xFF) {
        i++;
        continue;
      }
      if (marker == 0xDA || marker == 0xD9) return null;
      final length = (bytes[i + 2] << 8) | bytes[i + 3];
      final next = i + 2 + length;
      if (length < 2 || next > bytes.length) return null;
      if (marker == 0xEE &&
          length >= 14 &&
          bytes[i + 4] == 0x41 &&
          bytes[i + 5] == 0x64 &&
          bytes[i + 6] == 0x6F &&
          bytes[i + 7] == 0x62 &&
          bytes[i + 8] == 0x65) {
        adobe = true;
      }
      if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2) {
        if (length < 8 || bytes[i + 4] != 8) return null;
        final components = bytes[i + 9];
        if ((components != 1 && components != 3 && components != 4) ||
            length < 8 + components * 3) {
          return null;
        }
        return (
          width: (bytes[i + 7] << 8) | bytes[i + 8],
          height: (bytes[i + 5] << 8) | bytes[i + 6],
          components: components,
          adobe: adobe,
        );
      }
      i = next;
    }
    return null;
  }

  static final _platformCmykPrintProfile = loadPlatformCmykPrintProfile()
      ?.asUnmodifiableView();

  /// Selects the authored JPEG profile. For untagged CMYK print images,
  /// macOS supplies its installed generic ColorSync profile.
  static Uint8List? jpegPrintColorProfile(Uint8List jpeg) {
    final components = jpegFrame(jpeg)?.components;
    if (components == null) return null;
    final embedded = _embeddedJpegProfile(jpeg);
    if (embedded != null && iccComponents(embedded) == components) {
      return embedded;
    }
    return components == 4 ? _platformCmykPrintProfile : null;
  }

  /// Number of source color channels declared in a bounded ICC profile.
  static int? iccComponents(Uint8List bytes) {
    if (bytes.length < 132 || bytes.length > 4 * 1024 * 1024) return null;
    final header = ByteData.sublistView(bytes);
    if (header.getUint32(0) != bytes.length ||
        header.getUint32(36) != 0x61637370) {
      return null;
    }
    return switch (header.getUint32(16)) {
      0x47524159 => 1, // GRAY
      0x52474220 => 3, // RGB
      0x434d594b => 4, // CMYK
      _ => null,
    };
  }

  static Uint8List? _embeddedJpegProfile(Uint8List jpeg) {
    const signature = 'ICC_PROFILE\u0000';
    var at = 2;
    List<Uint8List?>? pieces;
    var byteCount = 0;
    while (at + 3 < jpeg.length && jpeg[at] == 0xff) {
      final marker = jpeg[at + 1];
      if (marker == 0xff) {
        at++;
        continue;
      }
      if (marker == 0xda || marker == 0xd9) break;
      final length = jpeg[at + 2] * 256 + jpeg[at + 3];
      final next = at + 2 + length;
      if (length < 2 || next > jpeg.length) return null;
      if (marker == 0xe2 &&
          length > 16 &&
          String.fromCharCodes(jpeg, at + 4, at + 16) == signature) {
        final index = jpeg[at + 16];
        final count = jpeg[at + 17];
        if (index < 1 || index > count) return null;
        final parts = pieces ??= List<Uint8List?>.filled(count, null);
        if (count != parts.length || parts[index - 1] != null) return null;
        byteCount += next - (at + 18);
        if (byteCount > 4 * 1024 * 1024) return null;
        parts[index - 1] = Uint8List.sublistView(jpeg, at + 18, next);
      }
      at = next;
    }
    if (pieces == null || pieces.any((piece) => piece == null)) return null;
    final result = BytesBuilder(copy: false);
    for (final piece in pieces) {
      result.add(piece!);
    }
    return result.takeBytes();
  }

  /// decodePng API.
  static PdfRaster? decodePng(Uint8List bytes) {
    final ({int width, int height})? size = pngSize(bytes);
    if (size == null ||
        size.width > 65535 ||
        size.height > 65535 ||
        size.width * size.height > maxPixels) {
      return null;
    }
    if (bytes.length < 33 || _u32(bytes, 8) != 13) return null;
    // The package decoder handles packed samples, 16-bit samples and Adam7.
    if (bytes[24] != 8 || bytes[28] != 0) return _decodePngWithPackage(bytes);
    return _decodePngCore(bytes, size.width, size.height);
  }

  /// Reads the declared PNG dimensions without decoding pixels.
  static ({int width, int height})? pngSize(Uint8List bytes) {
    if (bytes.length < 24 ||
        bytes[0] != 0x89 ||
        bytes[1] != 0x50 ||
        bytes[2] != 0x4E ||
        bytes[3] != 0x47 ||
        bytes[12] != 0x49 ||
        bytes[13] != 0x48 ||
        bytes[14] != 0x44 ||
        bytes[15] != 0x52) {
      return null;
    }
    final width =
        (bytes[16] << 24) | (bytes[17] << 16) | (bytes[18] << 8) | bytes[19];
    final height =
        (bytes[20] << 24) | (bytes[21] << 16) | (bytes[22] << 8) | bytes[23];
    if (width <= 0 || height <= 0) return null;
    return (width: width, height: height);
  }

  static PdfRaster? _decodePngWithPackage(Uint8List bytes) {
    try {
      final decoded = img.PngDecoder(
        maxPixels: maxPixels,
      ).decode(bytes, frame: 0);
      if (decoded == null ||
          decoded.width <= 0 ||
          decoded.height <= 0 ||
          decoded.width * decoded.height > maxPixels) {
        return null;
      }
      final rgba = decoded
          .convert(format: img.Format.uint8, numChannels: 4)
          .getBytes(order: img.ChannelOrder.rgba);
      final pixelCount = decoded.width * decoded.height;
      final rgb = Uint8List(pixelCount * 3);
      final alpha = Uint8List(pixelCount);
      for (var i = 0; i < pixelCount; i++) {
        final source = i * 4;
        rgb[i * 3] = rgba[source];
        rgb[i * 3 + 1] = rgba[source + 1];
        rgb[i * 3 + 2] = rgba[source + 2];
        alpha[i] = rgba[source + 3];
      }
      return PdfRaster(
        width: decoded.width,
        height: decoded.height,
        rgb: rgb,
        alpha: alpha.any((value) => value != 255) ? alpha : null,
      );
    } on Object {
      return null;
    }
  }

  static PdfRaster? _decodePngCore(Uint8List bytes, int width, int height) {
    final colorType = bytes[25];
    final channels = switch (colorType) {
      0 || 3 => 1,
      2 => 3,
      4 => 2,
      6 => 4,
      _ => 0,
    };
    if (channels == 0 || bytes[26] != 0 || bytes[27] != 0) return null;

    final idat = BytesBuilder(copy: false);
    Uint8List? palette;
    Uint8List? transparency;
    var offset = 33; // First chunk following IHDR.
    while (offset + 12 <= bytes.length) {
      final length = _u32(bytes, offset);
      final dataAt = offset + 8;
      if (length < 0 || dataAt + length + 4 > bytes.length) return null;
      final end = dataAt + length;
      final type = _u32(bytes, offset + 4);
      if (type == 0x49454e44) break; // IEND
      switch (type) {
        case 0x504c5445: // PLTE
          palette = Uint8List.sublistView(bytes, dataAt, end);
        case 0x74524e53: // tRNS
          transparency = Uint8List.sublistView(bytes, dataAt, end);
        case 0x49444154: // IDAT
          idat.add(Uint8List.sublistView(bytes, dataAt, end));
      }
      offset = end + 4;
    }

    final stride = width * channels;
    final scanline = stride + 1;
    final raw = inflatePngData(idat.takeBytes(), height * scanline);
    if (raw == null) return null;

    final rgb = Uint8List(width * height * 3);
    final keyed =
        transparency != null &&
        (colorType == 0 || colorType == 2 || colorType == 3);
    final alpha = (colorType == 4 || colorType == 6 || keyed)
        ? Uint8List(width * height)
        : null;
    for (var y = 0; y < height; y++) {
      final row = y * scanline + 1;
      final previous = y == 0 ? null : row - scanline;
      if (!_unfilterPngRow(raw, row, stride, channels, previous)) return null;
      var dst = y * width * 3;
      var dstA = y * width;
      if (colorType == 2) {
        rgb.setRange(dst, dst + stride, raw, row);
        if (keyed) {
          if (transparency.length != 6) return null;
          for (var x = row; x < row + stride; x += 3) {
            final match =
                raw[x] == _u16(transparency, 0) &&
                raw[x + 1] == _u16(transparency, 2) &&
                raw[x + 2] == _u16(transparency, 4);
            alpha![dstA++] = match ? 0 : 255;
          }
        }
        continue;
      }
      if (colorType == 6) {
        for (var x = row; x < row + stride; x += 4) {
          rgb[dst++] = raw[x];
          rgb[dst++] = raw[x + 1];
          rgb[dst++] = raw[x + 2];
          alpha![dstA++] = raw[x + 3];
        }
        continue;
      }
      for (var x = row; x < row + stride; x += channels) {
        final sample = raw[x];
        if (colorType == 3) {
          final index = sample * 3;
          if (palette == null || index + 2 >= palette.length) return null;
          rgb[dst++] = palette[index];
          rgb[dst++] = palette[index + 1];
          rgb[dst++] = palette[index + 2];
          if (transparency != null) {
            alpha![dstA++] = sample < transparency.length
                ? transparency[sample]
                : 255;
          }
        } else {
          rgb[dst++] = sample;
          rgb[dst++] = sample;
          rgb[dst++] = sample;
          if (colorType == 4) {
            alpha![dstA++] = raw[x + 1];
          } else if (keyed) {
            if (transparency.length != 2) return null;
            alpha![dstA++] = sample == _u16(transparency, 0) ? 0 : 255;
          }
        }
      }
    }
    return PdfRaster(
      width: width,
      height: height,
      rgb: rgb,
      alpha: alpha != null && alpha.any((value) => value != 255) ? alpha : null,
    );
  }

  static bool _unfilterPngRow(
    Uint8List raw,
    int row,
    int stride,
    int channels,
    int? previous,
  ) {
    final filter = raw[row - 1];
    if (filter == 0) return true;
    if (filter > 4) return false;
    if (filter == 1 || (filter == 4 && previous == null)) {
      for (var x = channels; x < stride; x++) {
        raw[row + x] += raw[row + x - channels];
      }
    } else if (filter == 2) {
      if (previous != null) {
        for (var x = 0; x < stride; x++) {
          raw[row + x] += raw[previous + x];
        }
      }
    } else if (filter == 3) {
      for (var x = 0; x < stride; x++) {
        final left = x < channels ? 0 : raw[row + x - channels];
        final above = previous == null ? 0 : raw[previous + x];
        raw[row + x] += (left + above) >> 1;
      }
    } else {
      for (var x = 0; x < channels; x++) {
        raw[row + x] += raw[previous! + x];
      }
      for (var x = channels; x < stride; x++) {
        raw[row + x] += _paeth(
          raw[row + x - channels],
          raw[previous! + x],
          raw[previous + x - channels],
        );
      }
    }
    return true;
  }

  static int _u16(Uint8List bytes, int i) => (bytes[i] << 8) | bytes[i + 1];

  static int _paeth(int a, int b, int c) {
    final int p = a + b - c;
    final int pa = (p - a).abs();
    final int pb = (p - b).abs();
    final int pc = (p - c).abs();
    if (pa <= pb && pa <= pc) {
      return a;
    }
    if (pb <= pc) {
      return b;
    }
    return c;
  }

  static int _u32(Uint8List b, int i) =>
      (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
}
