import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../opc/zip/deflate_codec.dart';
import '../visual/office_emf_bitmap.dart';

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

  /// decode API.
  static PdfRaster? decode(Uint8List bytes) {
    final raster = decodePng(bytes) ?? decodeJpeg(bytes);
    if (raster != null) return raster;
    final emf = OfficeEmfBitmap.decode(bytes);
    if (emf == null) return null;
    return PdfRaster(
      width: emf.width,
      height: emf.height,
      rgb: emf.rgb,
      alpha: emf.alpha,
    );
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
    final ({int width, int height})? size = _pngSize(bytes);
    if (size == null ||
        size.width > 65535 ||
        size.height > 65535 ||
        size.width * size.height > maxPixels) {
      return null;
    }
    final raster = _decodePngCore(bytes);
    return raster ?? _decodePngWithPackage(bytes);
  }

  static ({int width, int height})? _pngSize(Uint8List bytes) {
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
      final decoded = img.decodePng(bytes);
      if (decoded == null ||
          decoded.width <= 0 ||
          decoded.height <= 0 ||
          decoded.width * decoded.height > maxPixels) {
        return null;
      }
      final rgba = decoded
          .convert(numChannels: 4)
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
        alpha: alpha,
      );
    } on Object {
      return null;
    }
  }

  static PdfRaster? _decodePngCore(Uint8List bytes) {
    if (bytes.length < 33 ||
        bytes[0] != 0x89 ||
        bytes[1] != 0x50 ||
        bytes[2] != 0x4E ||
        bytes[3] != 0x47) {
      return null;
    }
    var offset = 8;
    var width = 0;
    var height = 0;
    var bitDepth = 8;
    var colorType = 2;
    final BytesBuilder idat = BytesBuilder(copy: false);
    List<int>? palette;
    List<int>? trns;
    while (offset + 12 <= bytes.length) {
      final int len = _u32(bytes, offset);
      final String type = String.fromCharCodes(
        bytes.sublist(offset + 4, offset + 8),
      );
      final int dataAt = offset + 8;
      if (dataAt + len + 4 > bytes.length) {
        break;
      }
      final Uint8List data = bytes.sublist(dataAt, dataAt + len);
      if (type == 'IHDR') {
        width = _u32(data, 0);
        height = _u32(data, 4);
        bitDepth = data[8];
        colorType = data[9];
        if (data.length > 12 && data[12] != 0) {
          // Adam7 is decoded by the package fallback below.
          return null;
        }
      } else if (type == 'PLTE') {
        palette = data;
      } else if (type == 'tRNS') {
        trns = data;
      } else if (type == 'IDAT') {
        idat.add(data);
      } else if (type == 'IEND') {
        break;
      }
      offset = dataAt + len + 4;
    }
    if (width <= 0 ||
        height <= 0 ||
        bitDepth != 8 ||
        width > 65535 ||
        height > 65535 ||
        width * height > maxPixels) {
      return null;
    }
    final int channelsForLimit = switch (colorType) {
      0 => 1,
      2 => 3,
      3 => 1,
      4 => 2,
      6 => 4,
      _ => 0,
    };
    if (channelsForLimit == 0) return null;
    final int expectedRaw = width * height * channelsForLimit + height;
    final Uint8List compressed = idat.takeBytes();
    if (compressed.length < 6) {
      return null;
    }
    final Uint8List raw;
    try {
      raw = RawDeflate.inflate(
        compressed.sublist(2, compressed.length - 4),
        maxOutputBytes: expectedRaw,
      );
    } on ZipDeflateException {
      return null;
    }
    final int channels = switch (colorType) {
      0 => 1,
      2 => 3,
      3 => 1,
      4 => 2,
      6 => 4,
      _ => 0,
    };
    if (channels == 0) {
      return null;
    }
    final int stride = width * channels;
    final Uint8List rgb = Uint8List(width * height * 3);
    final bool keyed =
        trns != null && (colorType == 0 || colorType == 2 || colorType == 3);
    final Uint8List? alpha = (colorType == 4 || colorType == 6 || keyed)
        ? Uint8List(width * height)
        : null;
    final List<int> prev = List<int>.filled(stride, 0);
    var src = 0;
    var dst = 0;
    var dstA = 0;
    for (int y = 0; y < height; y++) {
      if (src >= raw.length) {
        return null;
      }
      final int filter = raw[src++];
      if (src + stride > raw.length) {
        return null;
      }
      final List<int> row = List<int>.filled(stride, 0);
      for (int x = 0; x < stride; x++) {
        final int cur = raw[src++];
        final int a = x >= channels ? row[x - channels] : 0;
        final int b = prev[x];
        final int c = x >= channels ? prev[x - channels] : 0;
        row[x] =
            (cur +
                switch (filter) {
                  1 => a,
                  2 => b,
                  3 => (a + b) >> 1,
                  4 => _paeth(a, b, c),
                  _ => 0,
                }) &
            0xFF;
      }
      for (int x = 0; x < width; x++) {
        late int r, g, b;
        switch (colorType) {
          case 0:
            r = g = b = row[x];
            if (alpha != null && keyed && trns.length >= 2) {
              alpha[dstA++] = row[x] == trns[1] ? 0 : 255;
            }
          case 2:
            r = row[x * 3];
            g = row[x * 3 + 1];
            b = row[x * 3 + 2];
            if (alpha != null && keyed && trns.length >= 6) {
              final bool match = r == trns[1] && g == trns[3] && b == trns[5];
              alpha[dstA++] = match ? 0 : 255;
            }
          case 3:
            final int idx = row[x] * 3;
            if (palette == null || idx + 2 >= palette.length) {
              r = g = b = 0;
            } else {
              r = palette[idx];
              g = palette[idx + 1];
              b = palette[idx + 2];
            }
            if (alpha != null && keyed) {
              alpha[dstA++] = row[x] < trns.length ? trns[row[x]] : 255;
            }
          case 4:
            r = g = b = row[x * 2];
            alpha?[dstA++] = row[x * 2 + 1];
          case 6:
            r = row[x * 4];
            g = row[x * 4 + 1];
            b = row[x * 4 + 2];
            alpha?[dstA++] = row[x * 4 + 3];
          default:
            r = g = b = 0;
        }
        rgb[dst++] = r;
        rgb[dst++] = g;
        rgb[dst++] = b;
      }
      prev.setAll(0, row);
    }
    Uint8List? mask = alpha;
    if (mask != null && mask.every((int a) => a == 255)) {
      mask = null;
    }
    return PdfRaster(width: width, height: height, rgb: rgb, alpha: mask);
  }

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
