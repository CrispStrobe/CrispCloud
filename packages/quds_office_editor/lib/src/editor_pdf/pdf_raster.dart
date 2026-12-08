import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:quds_office_engine/pdf_file.dart';

/// Source data and interpretation needed to reuse a decoded PDF image.
typedef PdfRasterKey = ({
  Uint8List bytes,
  Uint8List? mask,
  bool jpeg,
  bool hasAlpha,
  int width,
  int height,
});

/// Decodes PDF image XObjects for [ui.Canvas] (JPEG, PNG, or raw RGB).
abstract final class PdfRaster {
  static const _maxImagePixels = 32 * 1024 * 1024;
  static const _hardMaxImagePixels = 128 * 1024 * 1024;
  static const _workerPixelThreshold = 512 * 512;
  static Future<void> _pixelWorker = Future<void>.value();

  /// Identity of a decoded image, independent of its page placement.
  static PdfRasterKey keyFor(PdfDrawImage image) => (
    bytes: image.bytes,
    mask: image.softMaskJpeg,
    jpeg: image.jpeg,
    hasAlpha: image.hasAlpha,
    width: image.pixelWidth,
    height: image.pixelHeight,
  );

  /// Invokes [onReady] when a viewer image decodes successfully.
  static void decode(PdfDrawImage op, void Function(ui.Image image) onReady) {
    unawaited(decodeAsync(op).then(onReady, onError: (Object _) {}));
  }

  /// Resolves an entire image before a print or other single-pass paint.
  /// Queued native pixel work can stop with [PdfRasterDecodeCancelled]
  /// when [stillNeeded] returns false.
  static Future<ui.Image> decodeAsync(
    PdfDrawImage op, {
    int maxPixels = _maxImagePixels,
    bool Function()? stillNeeded,
  }) async {
    if (maxPixels <= 0) {
      throw const FormatException('PDF image pixel budget exhausted');
    }
    _checkNeeded(stillNeeded);
    if (op.placeholder || op.bytes.isEmpty) {
      throw const FormatException('PDF image is unavailable');
    }
    if (op.jpeg || _isPng(op.bytes)) {
      final image = await _decodeEncoded(op.bytes, maxPixels);
      var returnSource = false;
      try {
        _checkNeeded(stillNeeded);
        final maskBytes = op.softMaskJpeg;
        if (!op.jpeg || maskBytes == null || maskBytes.isEmpty) {
          returnSource = true;
          return image;
        }
        final mask = await _decodeEncoded(maskBytes, maxPixels);
        try {
          return await _composeJpegSoftMask(image, mask, stillNeeded);
        } finally {
          mask.dispose();
        }
      } finally {
        if (!returnSource) image.dispose();
      }
    }

    final width = op.pixelWidth;
    final height = op.pixelHeight;
    _checkDimensions(width, height);
    final count = width * height;
    if (op.bytes.length < count * (op.hasAlpha ? 4 : 3)) {
      throw const FormatException('Incomplete PDF image pixels');
    }
    final target = _targetSize(width, height, maxPixels);
    final pixels = (
      bytes: op.bytes,
      width: width,
      height: height,
      targetWidth: target.$1,
      targetHeight: target.$2,
      hasAlpha: op.hasAlpha,
    );
    final Uint8List rgba;
    if (!kIsWeb && count >= _workerPixelThreshold) {
      // Scans can require tens of megabytes of pixel conversion. Serialize
      // large jobs to limit concurrent buffer copies when a page loads images.
      rgba = await _queuePixelWork(
        () => compute(_convertRawPixels, pixels, debugLabel: 'PDF raw pixels'),
        stillNeeded,
      );
      _checkNeeded(stillNeeded);
    } else {
      rgba = _convertRawPixels(pixels);
    }
    return _decodeRaw(rgba, target.$1, target.$2);
  }

  static Future<T> _queuePixelWork<T>(
    Future<T> Function() run,
    bool Function()? stillNeeded,
  ) {
    final work = _pixelWorker.then((_) {
      _checkNeeded(stillNeeded);
      return run();
    });
    _pixelWorker = work.then<void>((_) {}, onError: (Object _) {});
    return work;
  }

  static void _checkNeeded(bool Function()? stillNeeded) {
    if (stillNeeded?.call() == false) {
      throw const PdfRasterDecodeCancelled();
    }
  }

  static Uint8List _convertRawPixels(
    ({
      Uint8List bytes,
      int width,
      int height,
      int targetWidth,
      int targetHeight,
      bool hasAlpha,
    })
    pixels,
  ) {
    final (:bytes, :width, :height, :targetWidth, :targetHeight, :hasAlpha) =
        pixels;
    if (width == targetWidth && height == targetHeight) {
      return _convertFullSizePixels(bytes, width * height, hasAlpha);
    }
    final channels = hasAlpha ? 4 : 3;
    final rgba = Uint8List(targetWidth * targetHeight * 4);
    var out = 0;
    for (var y = 0; y < targetHeight; y++) {
      final row = (y * height ~/ targetHeight) * width * channels;
      for (var x = 0; x < targetWidth; x++) {
        final source = row + (x * width ~/ targetWidth) * channels;
        rgba[out] = bytes[source];
        rgba[out + 1] = bytes[source + 1];
        rgba[out + 2] = bytes[source + 2];
        final alpha = hasAlpha ? bytes[source + 3] : 255;
        rgba[out + 3] = alpha;
        if (hasAlpha) _premultiply(rgba, out, alpha);
        out += 4;
      }
    }
    return rgba;
  }

  static Uint8List _convertFullSizePixels(
    Uint8List bytes,
    int count,
    bool hasAlpha,
  ) {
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
    if (width <= 0 || height <= 0 || width > _hardMaxImagePixels ~/ height) {
      throw const FormatException('PDF image dimensions are out of range');
    }
  }

  static Future<ui.Image> _decodeEncoded(Uint8List bytes, int maxPixels) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        _checkDimensions(descriptor.width, descriptor.height);
        if (descriptor.width * descriptor.height <= maxPixels) {
          return await _decodeFrame(descriptor);
        }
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
    if (total <= maxPixels) return (width, height);
    final scale = math.sqrt(maxPixels / total);
    final scaledWidth = (width * scale).floor().clamp(1, maxPixels);
    final scaledHeight = (height * scale).floor().clamp(
      1,
      maxPixels ~/ scaledWidth,
    );
    return (scaledWidth, scaledHeight);
  }

  static Future<ui.Image> _composeJpegSoftMask(
    ui.Image color,
    ui.Image mask,
    bool Function()? stillNeeded,
  ) async {
    final useWorker =
        !kIsWeb && color.width * color.height >= _workerPixelThreshold;

    Future<Uint8List> compose() async {
      final colorData = await color.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final maskData = await mask.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (colorData == null || maskData == null) {
        throw const FormatException('PDF image mask is unavailable');
      }
      _checkNeeded(stillNeeded);
      final pixels = (
        rgb: Uint8List.sublistView(colorData),
        mask: Uint8List.sublistView(maskData),
        width: color.width,
        height: color.height,
        maskWidth: mask.width,
        maskHeight: mask.height,
      );
      if (!useWorker) return _applyJpegSoftMask(pixels);
      return compute(_applyJpegSoftMask, pixels, debugLabel: 'PDF JPEG mask');
    }

    _checkNeeded(stillNeeded);
    final rgba = useWorker
        ? await _queuePixelWork(compose, stillNeeded)
        : await compose();
    _checkNeeded(stillNeeded);
    return _decodeRaw(rgba, color.width, color.height);
  }

  static Uint8List _applyJpegSoftMask(
    ({
      Uint8List rgb,
      Uint8List mask,
      int width,
      int height,
      int maskWidth,
      int maskHeight,
    })
    pixels,
  ) {
    final (:rgb, :mask, :width, :height, :maskWidth, :maskHeight) = pixels;
    var offset = 0;
    for (var y = 0; y < height; y++) {
      final maskRow = (y * maskHeight ~/ height) * maskWidth * 4;
      for (var x = 0; x < width; x++) {
        final maskColumn = x * maskWidth ~/ width;
        final alpha = mask[maskRow + maskColumn * 4];
        _premultiply(rgb, offset, alpha);
        rgb[offset + 3] = alpha;
        offset += 4;
      }
    }
    return rgb;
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
      bytes[3] == 71 &&
      bytes[4] == 13 &&
      bytes[5] == 10 &&
      bytes[6] == 26 &&
      bytes[7] == 10;
}

/// A pending pixel conversion skipped after it left the viewport.
final class PdfRasterDecodeCancelled implements Exception {
  const PdfRasterDecodeCancelled();
}
