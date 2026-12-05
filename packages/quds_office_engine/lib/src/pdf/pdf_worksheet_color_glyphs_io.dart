import 'dart:io';
import 'dart:typed_data';

import '../fonts/sbix_bitmap_font.dart';
import '../io/byte_source.dart';

SbixGlyph? Function(int, int?)? worksheetColorGlyphs() {
  if (!Platform.isMacOS) return null;
  const path = '/System/Library/Fonts/Apple Color Emoji.ttc';
  SbixBitmapFont? font;
  var initialized = false;
  return (first, second) {
    try {
      if (!initialized) {
        initialized = true;
        final file = File(path);
        font = SbixBitmapFont.open(_FontFile(file, file.lengthSync()));
      }
      return second == null ? font?.glyph(first) : font?.flag(first, second);
    } on FileSystemException {
      font = null;
      return null;
    }
  };
}

class _FontFile extends ByteSource {
  _FontFile(this.file, this.length);

  final File file;

  @override
  final int length;

  @override
  Uint8List read(int offset, int count) {
    if (offset < 0 || count < 0 || offset > length - count) {
      throw RangeError('Font read exceeds file bounds');
    }
    final handle = file.openSync();
    try {
      handle.setPositionSync(offset);
      final bytes = handle.readSync(count);
      if (bytes.length != count) throw RangeError('Font read is truncated');
      return bytes;
    } finally {
      handle.closeSync();
    }
  }
}
