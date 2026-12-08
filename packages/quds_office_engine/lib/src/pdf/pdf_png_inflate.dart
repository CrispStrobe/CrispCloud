import 'dart:typed_data';

import 'package:archive/archive.dart' show getAdler32;

import '../opc/zip/deflate_codec.dart';

/// Inflates a PNG zlib stream within its declared scanline length.
Uint8List? inflatePngData(Uint8List compressed, int length) {
  if (compressed.length < 6) return null;
  final cmf = compressed[0];
  final flg = compressed[1];
  final window = cmf >> 4;
  if ((cmf & 15) != 8 ||
      window > 7 ||
      ((cmf << 8) | flg) % 31 != 0 ||
      (flg & 32) != 0) {
    return null;
  }
  try {
    final tail = compressed.length - 4;
    final result = RawDeflate.inflatePrefix(
      Uint8List.sublistView(compressed, 2, tail),
      maxOutputBytes: length,
      windowBytes: 1 << (window + 8),
    );
    if (result.consumed != tail - 2 ||
        result.bytes.length != length ||
        ByteData.sublistView(compressed).getUint32(tail) !=
            getAdler32(result.bytes)) {
      return null;
    }
    return result.bytes;
  } on ZipDeflateException {
    return null;
  }
}
