import 'dart:typed_data';

import '../cos/pdf_cos.dart';

/// Decoded image samples without per-placement geometry or blend mode.
typedef PdfDecodedImage = ({
  Uint8List bytes,
  int width,
  int height,
  bool jpeg,
  bool hasAlpha,
  Uint8List? softMaskJpeg,
});

/// Recent, successfully decoded image XObjects from one PDF revision.
final class PdfDecodedImageCache {
  PdfDecodedImageCache({
    this.maxBytes = 32 * 1024 * 1024,
    this.maxEntries = 48,
  });

  final int maxBytes;
  final int maxEntries;
  final _images = <(PdfCosStream, int), PdfDecodedImage>{};
  var _bytes = 0;

  PdfDecodedImage? find(PdfCosStream source, int opacity) {
    final key = (source, opacity);
    final image = _images.remove(key);
    if (image != null) _images[key] = image;
    return image;
  }

  PdfDecodedImage remember(
    PdfCosStream source,
    int opacity,
    PdfDecodedImage image,
  ) {
    final length = _size(image);
    if (length == 0 || length > maxBytes || maxEntries < 1) return image;
    final key = (source, opacity);
    final previous = _images.remove(key);
    if (previous != null) _bytes -= _size(previous);
    while (_images.isNotEmpty &&
        (_images.length >= maxEntries || _bytes + length > maxBytes)) {
      _bytes -= _size(_images.remove(_images.keys.first)!);
    }
    final shared = (
      bytes: image.bytes.asUnmodifiableView(),
      width: image.width,
      height: image.height,
      jpeg: image.jpeg,
      hasAlpha: image.hasAlpha,
      softMaskJpeg: image.softMaskJpeg?.asUnmodifiableView(),
    );
    _images[key] = shared;
    _bytes += length;
    return shared;
  }

  void clear() {
    _images.clear();
    _bytes = 0;
  }

  static int _size(PdfDecodedImage image) =>
      image.bytes.lengthInBytes + (image.softMaskJpeg?.lengthInBytes ?? 0);
}
