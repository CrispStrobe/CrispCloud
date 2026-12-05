import 'dart:typed_data';

import '../io/byte_source.dart';
import 'sfnt_parser.dart';

/// One PNG glyph and its lower-left bearing, in strike pixels.
typedef SbixGlyph = ({
  Uint8List png,
  int pixelsPerEm,
  int offsetX,
  int offsetY,
});

/// Reads raster glyphs on demand without loading an entire font collection.
class SbixBitmapFont {
  SbixBitmapFont._(
    this._source,
    this._cmap,
    this._glyphCount,
    this._strike,
    this._strikeEnd,
    this._pixelsPerEm,
    this._post,
  );

  final ByteSource _source;
  final CmapTable _cmap;
  final int _glyphCount;
  final int _strike;
  final int _strikeEnd;
  final int _pixelsPerEm;
  final ({int offset, int size})? _post;
  Map<String, int>? _flagGlyphs;

  static final _flagName = RegExp(
    r'^(?:u1F1[E-F][0-9A-F]_u1F1[E-F][0-9A-F]|'
    r'u1F3F3_u(?:1F308|26A7)|u1F3F4_u2620)$',
  );
  static const _maxPostBytes = 512 * 1024;

  static const _ttc = 0x74746366;
  static const _maxBitmapDimension = 256;
  static const _maxBitmapBytes = 512 * 1024;

  static SbixBitmapFont? open(ByteSource source) {
    try {
      final header = _read(source, 0, 12);
      final isCollection = header.getUint32(0) == _ttc;
      if (isCollection && header.getUint32(8) == 0) return null;
      final face = isCollection ? _read(source, 12, 4).getUint32(0) : 0;
      final tables = _read(source, face, 12).getUint16(4);
      if (tables > 128) return null;
      final index = _read(source, face + 12, tables * 16);
      final ranges = <int, ({int offset, int size})>{};
      for (var entry = 0; entry < index.lengthInBytes; entry += 16) {
        final tag = index.getUint32(entry);
        final offset = index.getUint32(entry + 8);
        final size = index.getUint32(entry + 12);
        if (offset > source.length || size > source.length - offset) {
          return null;
        }
        ranges[tag] = (offset: offset, size: size);
      }
      final maxp = ranges[0x6d617870];
      final cmap = ranges[0x636d6170];
      final sbix = ranges[0x73626978];
      if (maxp == null ||
          maxp.size < 6 ||
          cmap == null ||
          cmap.size > 1024 * 1024 ||
          sbix == null ||
          sbix.size < 12) {
        return null;
      }
      final glyphCount = _read(source, maxp.offset + 4, 2).getUint16(0);
      final bitmapHeader = _read(source, sbix.offset, 8);
      final strikeCount = bitmapHeader.getUint32(4);
      final directorySize = 8 + strikeCount * 4;
      if (bitmapHeader.getUint16(0) != 1 ||
          strikeCount > 64 ||
          directorySize > sbix.size) {
        return null;
      }
      final directory = _read(source, sbix.offset + 8, strikeCount * 4);
      final minimumStrikeSize = 4 + (glyphCount + 1) * 4;
      var bestPpem = 0;
      var bestStart = 0;
      var bestEnd = 0;
      for (var i = 0; i < strikeCount; i++) {
        final start = directory.getUint32(i * 4);
        final end = i + 1 == strikeCount
            ? sbix.size
            : directory.getUint32((i + 1) * 4);
        if (start < directorySize ||
            end > sbix.size ||
            end - start < minimumStrikeSize) {
          return null;
        }
        final ppem = _read(source, sbix.offset + start, 2).getUint16(0);
        if (ppem <= _maxBitmapDimension && ppem > bestPpem) {
          bestPpem = ppem;
          bestStart = sbix.offset + start;
          bestEnd = sbix.offset + end;
        }
      }
      if (bestPpem == 0) return null;
      final map = CmapTable.parse(
        ByteCursor.view(source, cmap.offset, cmap.size),
        numGlyphs: glyphCount,
      );
      return SbixBitmapFont._(
        source,
        map,
        glyphCount,
        bestStart,
        bestEnd,
        bestPpem,
        ranges[0x706f7374],
      );
    } on RangeError {
      return null;
    } on SfntException {
      return null;
    }
  }

  /// Returns an exact scalar glyph. Ligatures and variation sequences use
  /// shaping outside this reader.
  SbixGlyph? glyph(int codePoint) => _bitmap(_cmap.glyphId(codePoint));

  /// Looks up the two symbols of a supported flag in the font's glyph names.
  SbixGlyph? flag(int first, int second) {
    final names = _flagGlyphs ??= _readFlagNames();
    final a = first.toRadixString(16).toUpperCase();
    final b = second.toRadixString(16).toUpperCase();
    return _bitmap(names['u${a}_u$b'] ?? 0);
  }

  Map<String, int> _readFlagNames() {
    final post = _post;
    if (post == null || post.size < 34 || post.size > _maxPostBytes) {
      return const {};
    }
    try {
      final data = _read(_source, post.offset, post.size);
      final count = data.getUint16(32);
      var offset = 34 + count * 2;
      if (data.getUint32(0) != 0x00020000 ||
          count != _glyphCount ||
          offset > post.size) {
        return const {};
      }
      final names = <int, String>{};
      for (var index = 258; offset < post.size; index++) {
        final length = data.getUint8(offset++);
        if (length > 63 || length > post.size - offset) return const {};
        if (length == 11 || length == 13) {
          final name = String.fromCharCodes(
            Uint8List.sublistView(data, offset, offset + length),
          );
          if (_flagName.hasMatch(name)) names[index] = name;
        }
        offset += length;
      }
      return {
        for (var id = 1; id < count; id++)
          ?names[data.getUint16(34 + id * 2)]: id,
      };
    } on RangeError {
      return const {};
    }
  }

  SbixGlyph? _bitmap(int id) {
    int? offsetX;
    int? offsetY;
    try {
      for (var depth = 0; depth < 8 && id > 0 && id < _glyphCount; depth++) {
        final offsets = _read(_source, _strike + 4 + id * 4, 8);
        final start = offsets.getUint32(0);
        final end = offsets.getUint32(4);
        final size = end - start;
        if (start < 4 + (_glyphCount + 1) * 4 ||
            end > _strikeEnd - _strike ||
            size < 8 ||
            size > _maxBitmapBytes) {
          return null;
        }
        final data = _source.view(_strike + start, size);
        final record = ByteData.sublistView(data);
        offsetX ??= record.getInt16(0);
        offsetY ??= record.getInt16(2);
        final tag = record.getUint32(4);
        if (tag == 0x64757065 && size == 10) {
          id = record.getUint16(8);
          continue;
        }
        if (tag != 0x706e6720 || size < 32) return null;
        final width = record.getUint32(24);
        final height = record.getUint32(28);
        if (width < 1 ||
            width > _maxBitmapDimension ||
            height < 1 ||
            height > _maxBitmapDimension) {
          return null;
        }
        return (
          png: Uint8List.sublistView(data, 8),
          pixelsPerEm: _pixelsPerEm,
          offsetX: offsetX,
          offsetY: offsetY,
        );
      }
    } on RangeError {
      return null;
    }
    return null;
  }

  static ByteData _read(ByteSource source, int offset, int size) =>
      ByteData.sublistView(source.view(offset, size));
}
