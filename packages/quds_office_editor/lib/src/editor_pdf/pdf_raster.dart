import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:quds_office_engine/pdf_file.dart';

/// Decodes PDF image XObjects for [ui.Canvas] (JPEG, PNG, or raw RGB).
abstract final class PdfRaster {
  static const _maxImagePixels = 32 * 1024 * 1024;
  static const _hardMaxImagePixels = 128 * 1024 * 1024;
  static const _workerPixelThreshold = 512 * 512;
  static Future<void> _rawPixelWorker = Future<void>.value();

  /// Invokes [onReady] when a viewer image decodes successfully.
  static void decode(PdfDrawImage op, void Function(ui.Image image) onReady) {
    unawaited(decodeAsync(op).then(onReady, onError: (Object _) {}));
  }

  /// Resolves an entire image before a print or other single-pass paint.
  /// If [stillNeeded] returns false, a queued native raw conversion can skip
  /// its work and complete with [PdfRasterDecodeCancelled].
  static Future<ui.Image> decodeAsync(
    PdfDrawImage op, {
    int maxPixels = _maxImagePixels,
    bool Function()? stillNeeded,
  }) async {
    if (op.placeholder || op.bytes.isEmpty) {
      throw const FormatException('PDF image is unavailable');
    }
    if (op.jpeg || _isPng(op.bytes)) {
      final image = await _decodeEncoded(op.bytes, maxPixels);
      final maskBytes = op.softMaskJpeg;
      if (!op.jpeg || maskBytes == null || maskBytes.isEmpty) return image;
      try {
        final mask = await _decodeEncoded(maskBytes, _maxImagePixels);
        try {
          return await _composeJpegSoftMask(image, mask);
        } finally {
          mask.dispose();
        }
      } finally {
        image.dispose();
      }
    }

    final width = op.pixelWidth;
    final height = op.pixelHeight;
    _checkDimensions(width, height);
    final count = width * height;
    if (op.bytes.length < count * (op.hasAlpha ? 4 : 3)) {
      throw const FormatException('Incomplete PDF image pixels');
    }
    final pixels = (bytes: op.bytes, count: count, hasAlpha: op.hasAlpha);
    final Uint8List rgba;
    if (!kIsWeb && count >= _workerPixelThreshold) {
      // Scans can require tens of megabytes of pixel conversion. Serialize
      // large jobs to limit concurrent buffer copies when a page loads images.
      final work = _rawPixelWorker.then((_) {
        if (stillNeeded?.call() == false) {
          throw const PdfRasterDecodeCancelled();
        }
        return compute(_convertRawPixels, pixels, debugLabel: 'PDF raw pixels');
      });
      _rawPixelWorker = work.then<void>((_) {}, onError: (Object _) {});
      rgba = await work;
      if (stillNeeded?.call() == false) {
        throw const PdfRasterDecodeCancelled();
      }
    } else {
      rgba = _convertRawPixels(pixels);
    }
    return _decodeRaw(rgba, width, height);
  }

  static Uint8List _convertRawPixels(
    ({Uint8List bytes, int count, bool hasAlpha}) pixels,
  ) {
    final (:bytes, :count, :hasAlpha) = pixels;
    if (hasAlpha) {
      final rgba = Uint8List.fromList(
        Uint8List.sublistView(bytes, 0, count * 4),
      );
      for (var i = 0; i < rgba.length; i += 4) {
        _premultiply(rgba, i, rgba[i + 3]);
      }
      return rgba;
    }
    final rgba = Uint8List(count * 4);
    for (var i = 0, source = 0; i < rgba.length; i += 4, source += 3) {
      rgba[i] = bytes[source];
      rgba[i + 1] = bytes[source + 1];
      rgba[i + 2] = bytes[source + 2];
      rgba[i + 3] = 255;
    }
    return rgba;
  }

  static void _checkDimensions(int width, int height) {
    // The decoder downsamples encoded images to [maxPixels], but still reject
    // hostile dimensions that would overflow the target-size arithmetic.
    if (width <= 0 ||
        height <= 0 ||
        width > _hardMaxImagePixels ~/ height) {
      throw const FormatException('PDF image dimensions are out of range');
    }
  }

  static Future<ui.Image> _decodeEncoded(Uint8List bytes, int maxPixels) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        _checkDimensions(descriptor.width, descriptor.height);
        final (int targetWidth, int targetHeight) = _targetSize(
          descriptor.width,
          descriptor.height,
          maxPixels,
        );
        return await _decodeFrame(
          descriptor,
          targetWidth: targetWidth,
          targetHeight: targetHeight,
        );
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  static Future<ui.Image> _decodeRaw(
    Uint8List rgba,
    int width,
    int height,
  ) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    try {
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: width,
        height: height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      try {
        return await _decodeFrame(descriptor);
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  static Future<ui.Image> _decodeFrame(
    ui.ImageDescriptor descriptor, {
    int targetWidth = 0,
    int targetHeight = 0,
  }) async {
    final codec = targetWidth > 0 && targetHeight > 0
        ? await descriptor.instantiateCodec(
            targetWidth: targetWidth,
            targetHeight: targetHeight,
          )
        : await descriptor.instantiateCodec();
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  /// A JPEG/PNG page scan can be far larger than the display needs. Decode
  /// encoded images at a bounded size instead of rejecting the whole page or
  /// allocating a full-resolution RGBA image.
  static (int, int) _targetSize(int width, int height, int maxPixels) {
    final total = width * height;
    if (total <= maxPixels) return (0, 0);
    final scale = math.sqrt(maxPixels / total);
    return (
      (width * scale).floor().clamp(1, width),
      (height * scale).floor().clamp(1, height),
    );
  }

  static Future<ui.Image> _composeJpegSoftMask(
    ui.Image color,
    ui.Image mask,
  ) async {
    final colorData = await color.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    final maskData = await mask.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (colorData == null || maskData == null) {
      throw const FormatException('PDF image mask is unavailable');
    }
    final width = color.width;
    final height = color.height;
    final maskWidth = mask.width;
    final maskHeight = mask.height;
    final rgb = Uint8List.sublistView(colorData);
    final gray = Uint8List.sublistView(maskData);
    for (var y = 0; y < height; y++) {
      final maskY = y * maskHeight ~/ height;
      for (var x = 0; x < width; x++) {
        final maskX = x * maskWidth ~/ width;
        final offset = (y * width + x) * 4;
        final alpha = gray[(maskY * maskWidth + maskX) * 4];
        _premultiply(rgb, offset, alpha);
        rgb[offset + 3] = alpha;
      }
    }
    return _decodeRaw(rgb, width, height);
  }

  // PDF raster bytes use straight alpha. Flutter's raw codec expects
  // premultiplied samples, including the colors in fully transparent pixels.
  static void _premultiply(Uint8List rgba, int offset, int alpha) {
    if (alpha == 255) return;
    for (var c = offset; c < offset + 3; c++) {
      rgba[c] = (rgba[c] * alpha + 127) ~/ 255;
    }
  }

  /// True for source formats whose decoded pixels fill an opaque page.
  static bool isOpaqueScan(PdfDrawImage image) =>
      !image.hasAlpha &&
      image.softMaskJpeg == null &&
      (image.jpeg
          ? image.bytes.length >= 3 &&
                image.bytes[0] == 0xff &&
                image.bytes[1] == 0xd8 &&
                image.bytes[2] == 0xff
          : !_isPng(image.bytes));

  static bool _isPng(Uint8List bytes) =>
      bytes.length >= 8 &&
      bytes[0] == 137 &&
      bytes[1] == 80 &&
      bytes[2] == 78 &&
      bytes[3] == 71;
}

/// A pending raw image decode skipped after it left the viewport.
final class PdfRasterDecodeCancelled implements Exception {
  const PdfRasterDecodeCancelled();
}
