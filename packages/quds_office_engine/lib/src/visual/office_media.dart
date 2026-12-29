import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'office_metafile.dart';

/// The kinds of pictures that office files have inside.
enum OfficeMedia {
  png('image/png', 'png'),
  jpeg('image/jpeg', 'jpg'),
  gif('image/gif', 'gif'),
  bmp('image/bmp', 'bmp'),
  tiff('image/tiff', 'tiff'),
  webp('image/webp', 'webp'),
  emf('image/x-emf', 'emf'),
  wmf('image/x-wmf', 'wmf');

  const OfficeMedia(this.mime, this.extension);

  final String mime, extension;

  /// The kind of the file [bytes], or null if it is not known.
  static OfficeMedia? of(Uint8List bytes) {
    bool starts(List<int> letters, [int at = 0]) {
      if (bytes.length < at + letters.length) return false;
      for (final (i, letter) in letters.indexed) {
        if (bytes[at + i] != letter) return false;
      }
      return true;
    }

    if (starts(const [0x89, 0x50, 0x4E, 0x47])) return png;
    if (starts(const [0xFF, 0xD8])) return jpeg;
    if (starts('GIF8'.codeUnits)) return gif;
    if (starts('BM'.codeUnits) && bytes.length > 26) return bmp;
    if (starts(const [0x49, 0x49, 0x2A, 0]) ||
        starts(const [0x4D, 0x4D, 0, 0x2A])) {
      return tiff;
    }
    if (starts('RIFF'.codeUnits) && starts('WEBP'.codeUnits, 8)) return webp;
    return switch (OfficeMetafile.mimeOf(bytes)) {
      'image/x-emf' => emf,
      'image/x-wmf' => wmf,
      _ => null,
    };
  }

  /// The kind of a file with the name [path].
  static OfficeMedia? named(String path) {
    final extension = path.split('.').last.toLowerCase();
    for (final kind in values) {
      if (kind.extension == extension) return kind;
    }
    return switch (extension) {
      'jpeg' => jpeg,
      'tif' => tiff,
      _ => null,
    };
  }

  /// How parts of Office files are named that have a picture with this [mime].
  static String partExtension(String mime) {
    if (mime == jpeg.mime) return '.jpeg';
    for (final kind in values) {
      if (kind.mime == mime) return '.${kind.extension}';
    }
    return '.png';
  }

  static const _maxPixels = 40 * 1000 * 1000;

  /// A GIF, BMP, TIFF or WebP file as PNG, or null if it cannot be read.
  static Uint8List? asPng(Uint8List bytes) {
    final img.Decoder decoder;
    switch (of(bytes)) {
      case gif:
        decoder = img.GifDecoder();
      case bmp:
        decoder = img.BmpDecoder();
      case tiff:
        decoder = img.TiffDecoder();
      case webp:
        decoder = img.WebPDecoder();
      default:
        return null;
    }
    // The decoders throw errors of many kinds for damaged files.
    try {
      final info = decoder.startDecode(bytes);
      if (info == null || info.width * info.height > _maxPixels) return null;
      final picture = decoder.decodeFrame(0);
      if (picture == null) return null;
      return img.encodePng(
        picture.convert(
          format: img.Format.uint8,
          numChannels: picture.hasAlpha ? 4 : 3,
        ),
        singleFrame: true,
      );
      // ignore: avoid_catches_without_on_clauses
    } catch (_) {
      return null;
    }
  }
}
