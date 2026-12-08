import 'dart:io';
import 'dart:typed_data';

/// Inflates a PNG zlib stream within its declared scanline length.
Uint8List? inflatePngData(Uint8List compressed, int length) {
  if (compressed.length < 6) return null;
  final sink = _PngInflateSink(length);
  try {
    ZLibDecoder().startChunkedConversion(sink)
      ..add(compressed)
      ..close();
  } on FormatException {
    return null;
  }
  return sink.takeBytes();
}

final class _PngInflateSink implements Sink<List<int>> {
  _PngInflateSink(this._length);

  final int _length;
  final _output = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (_output.length + chunk.length > _length) {
      throw const FormatException('PNG data exceeds its scanline length');
    }
    _output.add(chunk);
  }

  @override
  void close() {}

  Uint8List? takeBytes() =>
      _output.length == _length ? _output.takeBytes() : null;
}
