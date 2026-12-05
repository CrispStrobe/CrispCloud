import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:quds_office_engine/quds_office_engine.dart';

typedef PictureCrop = ({double left, double top, double right, double bottom});

/// Trace the outer silhouette of a small alpha sample. DOCX supports a single
/// polygon, so holes are filled and disconnected details use a bounding box.
abstract final class WordPictureOutline {
  static const sampleSize = PictureWrapMask.maxSide;
  static const _maxEncodedBytes = 12 * 1024 * 1024;
  static const _minimumVisibleAlpha = 16;

  static PictureCrop cropOf(PictureAdjust adjust) => (
    left: adjust.cropLeft,
    top: adjust.cropTop,
    right: adjust.cropRight,
    bottom: adjust.cropBottom,
  );

  static bool canSample(Uint8List encoded) =>
      encoded.length >= 12 &&
      encoded.length <= _maxEncodedBytes &&
      (encoded[0] != 0xff || encoded[1] != 0xd8);

  /// Decode on demand. Ordinary image import and scrolling never call this.
  static Future<PictureWrapOutline?> trace(
    Uint8List encoded, {
    PictureCrop crop = (left: 0, top: 0, right: 0, bottom: 0),
  }) async {
    if (!canSample(encoded)) return null;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width;
      final height = descriptor.height;
      if (width > 8192 || height > 8192 || width * height > 24 * 1024 * 1024) {
        return null;
      }
      final scale = math.min(1.0, sampleSize / math.max(width, height));
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (width * scale).round()),
        targetHeight: math.max(1, (height * scale).round()),
      );
      image = (await codec.getNextFrame()).image;
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) return null;
      final source = _sampleAlpha(
        rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
        width: image.width,
        height: image.height,
      );
      return source == null ? null : _traceSample(source, crop);
    } on Exception {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static PictureWrapOutline? recrop(
    PictureWrapOutline? outline,
    PictureCrop crop,
  ) {
    final source = outline?.sourceMask;
    if (source == null) return outline;
    const edge = PictureWrapOutline.extent;
    return _traceSample(source, crop) ??
        PictureWrapOutline(
          const [
            (x: 0, y: 0),
            (x: edge, y: 0),
            (x: edge, y: edge),
            (x: 0, y: edge),
            (x: 0, y: 0),
          ],
          edited: true,
          sourceMask: source,
        );
  }

  static PictureWrapOutline? _traceSample(
    PictureWrapMask source,
    PictureCrop crop,
  ) {
    final width = source.width;
    final height = source.height;
    if (crop == (left: 0.0, top: 0.0, right: 0.0, bottom: 0.0)) {
      return _traceMask(source, source.visibleAt);
    }
    final left = crop.left.clamp(0, .99);
    final top = crop.top.clamp(0, .99);
    final keepWidth = (1 - left - crop.right.clamp(0, .99)).clamp(1 / width, 1);
    final keepHeight = (1 - top - crop.bottom.clamp(0, .99)).clamp(
      1 / height,
      1,
    );
    final sourceX = List.generate(
      width,
      (x) => (left * width + (x + .5) * keepWidth).floor().clamp(0, width - 1),
    );
    final sourceY = List.generate(
      height,
      (y) =>
          (top * height + (y + .5) * keepHeight).floor().clamp(0, height - 1),
    );
    return _traceMask(
      source,
      (x, y) =>
          x >= 0 &&
          x < width &&
          y >= 0 &&
          y < height &&
          source.visibleAt(sourceX[x], sourceY[y]),
    );
  }

  /// Convert an RGBA sample no larger than [sampleSize] in either dimension.
  static PictureWrapOutline? fromRgba(
    Uint8List rgba, {
    required int width,
    required int height,
  }) {
    final source = _sampleAlpha(rgba, width: width, height: height);
    return source == null ? null : _traceMask(source, source.visibleAt);
  }

  static PictureWrapMask? _sampleAlpha(
    Uint8List rgba, {
    required int width,
    required int height,
  }) {
    if (width < 1 ||
        height < 1 ||
        width > sampleSize ||
        height > sampleSize ||
        rgba.length != width * height * 4) {
      return null;
    }
    final bits = Uint8List((width * height + 7) ~/ 8);
    for (var index = 0; index < width * height; index++) {
      if (rgba[index * 4 + 3] >= _minimumVisibleAlpha) {
        bits[index >> 3] |= 1 << (index & 7);
      }
    }
    return PictureWrapMask.fromBits(width, height, bits);
  }

  static PictureWrapOutline? _traceMask(
    PictureWrapMask source,
    bool Function(int, int) visible,
  ) {
    final width = source.width;
    final height = source.height;
    var left = width;
    var right = 0;
    var top = height;
    var bottom = 0;
    var count = 0;
    final stride = width + 1;
    final edges = <int, int>{};
    var ambiguous = false;
    void edge(int from, int to) {
      if (edges.containsKey(from)) ambiguous = true;
      edges[from] = to;
    }

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (!visible(x, y)) continue;
        count++;
        left = math.min(left, x);
        right = math.max(right, x + 1);
        top = math.min(top, y);
        bottom = math.max(bottom, y + 1);
        final tl = y * stride + x;
        final bl = tl + stride;
        if (!visible(x, y - 1)) edge(tl, tl + 1);
        if (!visible(x + 1, y)) edge(tl + 1, bl + 1);
        if (!visible(x, y + 1)) edge(bl + 1, bl);
        if (!visible(x - 1, y)) edge(bl, tl);
      }
    }
    if (count == 0 || count == width * height) return null;

    PictureWrapOutline? bounds() {
      if (left == 0 && top == 0 && right == width && bottom == height) {
        return null;
      }
      return _outline([
        top * stride + left,
        top * stride + right,
        bottom * stride + right,
        bottom * stride + left,
      ], source);
    }

    if (ambiguous) return bounds();

    List<int>? exterior;
    while (edges.isNotEmpty) {
      final start = edges.keys.first;
      final turns = <int>[];
      var current = start;
      var direction = 0;
      var firstDirection = 0;
      var area = 0;
      do {
        final next = edges.remove(current);
        if (next == null) return bounds();
        final nextDirection = next - current;
        if (current == start) {
          firstDirection = nextDirection;
        } else if (direction != nextDirection) {
          turns.add(current);
        }
        area +=
            (current % stride) * (next ~/ stride) -
            (next % stride) * (current ~/ stride);
        direction = nextDirection;
        current = next;
      } while (current != start);
      if (area <= 0) continue;
      if (direction != firstDirection) turns.insert(0, start);
      if (exterior != null || turns.length > 255) return bounds();
      exterior = turns;
    }
    if (exterior == null || exterior.length < 3) return bounds();
    return _outline(exterior, source);
  }

  static PictureWrapOutline _outline(
    List<int> vertices,
    PictureWrapMask source,
  ) {
    final width = source.width;
    final height = source.height;
    final stride = width + 1;
    const extent = PictureWrapOutline.extent;
    return PictureWrapOutline(
      [
        for (final vertex in [...vertices, vertices.first])
          (
            x: ((vertex % stride) * extent / width).round(),
            y: ((vertex ~/ stride) * extent / height).round(),
          ),
      ],
      edited: true,
      sourceMask: source,
    );
  }
}
