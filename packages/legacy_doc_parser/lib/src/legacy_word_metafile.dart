// SPDX-License-Identifier: MPL-2.0

import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'legacy_word_media_model.dart';

part 'legacy_word_metafile_render.dart';

/// Limits apply before inflation or allocation from a stored record count.
const legacyWordMetafileByteLimit = 16 * 1024 * 1024;
const legacyWordMetafileRecordLimit = 50000;
const legacyWordMetafileObjectLimit = 4096;

/// Extracted OfficeArt file data, separate from the original BLIP evidence.
class DecodedOfficeArtMetafile {
  const DecodedOfficeArtMetafile({
    required this.bytes,
    required this.info,
    required this.dataOffset,
    required this.encodedLength,
  });
  final Uint8List bytes;
  final LegacyWordMetafileInfo info;
  final int dataOffset, encodedLength;
}

/// MS-ODRAW 2.2.24/25/31. [data] excludes the OfficeArt record header.
/// The returned source extent is the encoded payload, not a fictitious extent
/// of decompressed bytes in the original compound stream.
DecodedOfficeArtMetafile decodeOfficeArtMetafile(
  Uint8List data, {
  required LegacyWordImageFormat format,
  required bool twoUids,
  int maxDecodedBytes = legacyWordMetafileByteLimit,
}) {
  final input = _MetaBytes(data);
  final start = twoUids ? 32 : 16;
  input.require(start, 34);
  final decodedLength = input.u32(start);
  final bounds = LegacyWordVectorBounds(
    input.i32(start + 4),
    input.i32(start + 8),
    input.i32(start + 12),
    input.i32(start + 16),
  );
  final width = input.i32(start + 20), height = input.i32(start + 24);
  final savedLength = input.u32(start + 28);
  final compression = input.u8(start + 32), filter = input.u8(start + 33);
  final offset = start + 34;
  if (decodedLength == 0 ||
      decodedLength > legacyWordMetafileByteLimit ||
      decodedLength > maxDecodedBytes ||
      savedLength != data.length - offset ||
      filter != 0xfe ||
      (compression != 0 && compression != 0xfe)) {
    throw const FormatException('Invalid or oversized OfficeArt metafile.');
  }
  final encoded = Uint8List.sublistView(data, offset);
  final Uint8List decoded;
  if (compression == 0xfe) {
    if (savedLength != decodedLength) {
      throw const FormatException('Inconsistent OfficeArt metafile length.');
    }
    decoded = encoded;
  } else {
    decoded = _inflateMetafile(encoded, decodedLength);
  }
  final info = _parseLegacyWordMetafile(
    decoded,
    format: format,
    officeArtBounds: bounds,
    widthEmu: width,
    heightEmu: height,
    maxPreviewCharacters: (maxDecodedBytes - decodedLength).clamp(
      0,
      8 * 1024 * 1024,
    ),
  );
  return DecodedOfficeArtMetafile(
    bytes: decoded,
    info: info,
    dataOffset: offset,
    encodedLength: savedLength,
  );
}

Uint8List _inflateMetafile(Uint8List encoded, int expected) {
  if (encoded.length < 6 ||
      (encoded[0] & 15) != 8 ||
      encoded[0] >> 4 > 7 ||
      ((encoded[0] << 8) + encoded[1]) % 31 != 0 ||
      (encoded[1] & 0x20) != 0) {
    throw const FormatException('Invalid OfficeArt zlib header.');
  }
  // The high-level zlib decoder allocates its own complete inflated buffer.
  // Passing an OutputMemoryStream subclass directly to Inflate keeps every
  // write/back-reference inside the declared capacity on both VM and web.
  final input = InputMemoryStream(
    Uint8List.sublistView(encoded, 2, encoded.length - 4),
  );
  final output = _ExactMetafileOutput(expected);
  try {
    final inflater = Inflate.stream(input, output: output, throwOnError: true);
    if (!inflater.isFinished || !input.isEOS || output.length != expected) {
      throw const FormatException('Truncated or trailing OfficeArt deflate.');
    }
    final bytes = output.getBytes();
    final checksum = ByteData.sublistView(
      encoded,
    ).getUint32(encoded.length - 4, Endian.big);
    if (getAdler32(bytes) != checksum) {
      throw const FormatException('Invalid OfficeArt metafile checksum.');
    }
    return bytes;
  } on ArchiveException {
    throw const FormatException('Invalid OfficeArt metafile compression.');
  } on RangeError {
    throw const FormatException('Truncated OfficeArt metafile compression.');
  }
}

class _ExactMetafileOutput extends OutputMemoryStream {
  _ExactMetafileOutput(this.limit) : super(size: limit);
  final int limit;
  void _check(int count) {
    if (count < 0 || count > limit - length) {
      throw const FormatException(
        'OfficeArt metafile exceeds its output limit.',
      );
    }
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _check(count);
    if (distance <= 0 || distance > length) {
      throw const FormatException('Invalid metafile deflate back-reference.');
    }
    super.writeBackReference(distance, count);
  }

  @override
  void reserve(int total) {
    if (total > limit) {
      throw const FormatException(
        'OfficeArt metafile exceeds its output limit.',
      );
    }
    super.reserve(total);
  }
}

/// Validates a raw EMF/WMF record stream without calling GDI or native code.
/// Unsupported GDI operations are retained. Escape records disable native
/// embedding as well, so original escape payloads remain inert evidence.
/// [allowWmfGdiFallback] permits replay of the vector records alongside
/// recognized WMF escape records, without interpreting their payloads.
LegacyWordMetafileInfo parseLegacyWordMetafile(
  Uint8List bytes, {
  required LegacyWordImageFormat format,
  LegacyWordVectorBounds? bounds,
  int? widthEmu,
  int? heightEmu,
  int maxPreviewCharacters = 8 * 1024 * 1024,
  bool allowWmfGdiFallback = false,
}) => _parseLegacyWordMetafile(
  bytes,
  format: format,
  bounds: bounds,
  widthEmu: widthEmu,
  heightEmu: heightEmu,
  maxPreviewCharacters: maxPreviewCharacters,
  allowWmfGdiFallback: allowWmfGdiFallback,
);

/// Recheck actual immutable image bytes at the native output boundary. Public
/// callers can supply arbitrary metadata, so its native-embedding flag alone
/// cannot establish this property. This bounded scan does not build an SVG.
bool canEmbedLegacyWordMetafile(
  Uint8List bytes, {
  required LegacyWordImageFormat format,
}) => _scanLegacyWordMetafile(bytes, format, null).nativeEmbeddingAllowed;

_MetafileScan _scanLegacyWordMetafile(
  Uint8List bytes,
  LegacyWordImageFormat format,
  LegacyWordVectorBounds? bounds,
) {
  if (bytes.length > legacyWordMetafileByteLimit) {
    throw const FormatException('Metafile exceeds its byte limit.');
  }
  final input = _MetaBytes(_withoutWmfPadding(bytes, format));
  return switch (format) {
    LegacyWordImageFormat.emf => _scanEmf(input),
    LegacyWordImageFormat.wmf => _scanWmf(input, bounds),
    _ => throw ArgumentError.value(format, 'format', 'Expected EMF or WMF'),
  };
}

LegacyWordMetafileInfo _parseLegacyWordMetafile(
  Uint8List bytes, {
  required LegacyWordImageFormat format,
  LegacyWordVectorBounds? bounds,
  LegacyWordVectorBounds? officeArtBounds,
  int? widthEmu,
  int? heightEmu,
  int maxPreviewCharacters = 8 * 1024 * 1024,
  bool allowWmfGdiFallback = false,
}) {
  bytes = _withoutWmfPadding(bytes, format);
  final input = _MetaBytes(bytes);
  final scan = _scanLegacyWordMetafile(bytes, format, bounds);
  if (maxPreviewCharacters < 0 || maxPreviewCharacters > 8 * 1024 * 1024) {
    throw ArgumentError.value(maxPreviewCharacters, 'maxPreviewCharacters');
  }
  final embedded = format == LegacyWordImageFormat.wmf
      ? _readWmfEnhancedMetafile(input, scan.records)
      : null;
  final playbackInput = embedded?.input ?? input;
  final playbackScan = embedded?.scan ?? scan;
  final playbackFormat = embedded == null ? format : LegacyWordImageFormat.emf;
  final selectedBounds =
      bounds ??
      (playbackFormat == LegacyWordImageFormat.emf
          ? _declaredDualFrame(playbackInput, playbackScan)
          : null) ??
      playbackScan.bounds;
  final useGdiFallback =
      allowWmfGdiFallback && playbackFormat == LegacyWordImageFormat.wmf;
  final preview =
      (scan.boundsKnown || embedded != null) &&
          selectedBounds.width > 0 &&
          selectedBounds.height > 0
      ? _MetafileRenderer(
          playbackInput,
          playbackScan,
          playbackFormat,
          selectedBounds,
          maxPreviewCharacters,
          useWmfGdiFallback: useGdiFallback,
        ).render()
      : const _MetafilePreview(null, []);
  return LegacyWordMetafileInfo(
    bounds: selectedBounds,
    officeArtBounds: officeArtBounds,
    recordCount: scan.records.length,
    nativeEmbeddingAllowed: scan.nativeEmbeddingAllowed,
    widthEmu: widthEmu,
    heightEmu: heightEmu,
    previewSvg: preview.svg,
    unsupportedPreviewRecords: preview.unsupported,
  );
}

LegacyWordVectorBounds? _declaredDualFrame(
  _MetaBytes input,
  _MetafileScan scan,
) {
  if (scan.records.first.size != 108) {
    return null;
  }
  final comment = scan.records[1];
  final start = comment.offset;
  if (comment.type != 70 ||
      comment.size < 44 ||
      input.u32(start + 12) != 0x2b464d45 ||
      input.u16(start + 16) != 0x4001 ||
      input.u16(start + 18) != 1) {
    return null;
  }
  // MS-EMF 2.2.9 and 2.2.11. A dual Office chart's Bounds describe
  // visible ink inside the Frame. PlayEnhMetaFile scales the Frame onto the
  // target drawing rectangle. Preserve that canvas and its outer margins.
  final deviceX = input.i32(72), deviceY = input.i32(76);
  final micrometersX = input.i32(100), micrometersY = input.i32(104);
  if (deviceX <= 0 || deviceY <= 0 || micrometersX <= 0 || micrometersY <= 0) {
    return null;
  }
  int coordinate(int offset, int device, int micrometers) =>
      (input.i32(offset) * 10.0 * device / micrometers).round();
  final frame = LegacyWordVectorBounds(
    coordinate(24, deviceX, micrometersX),
    coordinate(28, deviceY, micrometersY),
    coordinate(32, deviceX, micrometersX),
    coordinate(36, deviceY, micrometersY),
  );
  return frame.width > 0 &&
          frame.height > 0 &&
          frame.width <= 1000000 &&
          frame.height <= 1000000 &&
          frame.left.abs() <= 1000000 &&
          frame.top.abs() <= 1000000
      ? frame
      : null;
}

/// MS-WMF 2.3.6.25. Read only the leading sequence of enhanced-metafile
/// comments. The outer fallback drawing and the original WMF stay untouched.
({_MetaBytes input, _MetafileScan scan})? _readWmfEnhancedMetafile(
  _MetaBytes input,
  List<_MetafileRecord> records,
) {
  const escape = 0x0626, headerSize = 44, maxChunk = 8192;
  final head = records.first;
  if (head.type != escape || head.size < headerSize) return null;
  final first = head.offset;
  final count = input.u32(first + 28);
  final total = input.u32(first + 40);
  if (count == 0 ||
      count >= records.length ||
      total < 88 ||
      total % 4 != 0 ||
      total > legacyWordMetafileByteLimit ||
      total > input.length ||
      total > count * maxChunk ||
      records.skip(count).any((record) => record.type == escape)) {
    return null;
  }
  final checksum = input.u16(first + 22);
  var repeatedChecksum = true, continuedWindowsChecksum = true;
  final chunks = BytesBuilder(copy: false);
  for (var index = 0; index < count; index++) {
    final record = records[index];
    if (record.type != escape || record.size < headerSize) return null;
    final offset = record.offset;
    final size = input.u32(offset + 32);
    if (size == 0 ||
        size > maxChunk ||
        size > total - chunks.length ||
        record.size != headerSize + ((size + 1) & ~1) ||
        input.u16(offset + 6) != 0x000f ||
        input.u16(offset + 8) != 34 + size ||
        input.u32(offset + 10) != 0x43464d57 ||
        input.u32(offset + 14) != 1 ||
        input.u32(offset + 18) != 0x00010000 ||
        input.u32(offset + 24) != 0 ||
        input.u32(offset + 28) != count ||
        input.u32(offset + 36) != total - chunks.length - size ||
        input.u32(offset + 40) != total) {
      return null;
    }
    final expected = input.u16(offset + 22);
    repeatedChecksum = repeatedChecksum && expected == checksum;
    continuedWindowsChecksum =
        continuedWindowsChecksum && (index == 0 || expected == 0);
    chunks.add(
      Uint8List.sublistView(
        input.bytes,
        offset + headerSize,
        offset + headerSize + size,
      ),
    );
  }
  if (chunks.length != total) return null;
  final enhanced = _MetaBytes(chunks.takeBytes());
  var xor = 0;
  if (repeatedChecksum) {
    for (var offset = 0; offset < enhanced.length; offset += 2) {
      xor ^= enhanced.data.getUint16(offset, Endian.little);
    }
  }
  if (!repeatedChecksum || (xor ^ 0xffff) != checksum) {
    // Windows-generated WMFC carries a checksum on its first comment
    // that balances the sum of the whole WMF stream (without its optional
    // placeable prefix). Its continuation comments leave that field zero.
    if (!continuedWindowsChecksum) return null;
    var sum = 0;
    for (var offset = first - 18; offset < input.length; offset += 2) {
      sum = (sum + input.data.getUint16(offset, Endian.little)) & 0xffff;
    }
    if (sum != 0) return null;
  }
  try {
    return (input: enhanced, scan: _scanEmf(enhanced));
  } on FormatException {
    // Keep the fallback's ordinary WMF classification for a corrupt payload.
    return null;
  }
}

class _MetafileRecord {
  const _MetafileRecord(this.type, this.offset, this.size);
  final int type, offset, size;
}

class _MetafileScan {
  const _MetafileScan(
    this.records,
    this.bounds,
    this.nativeEmbeddingAllowed,
    this.objects, {
    this.boundsKnown = true,
  });
  final List<_MetafileRecord> records;
  final LegacyWordVectorBounds bounds;
  final bool nativeEmbeddingAllowed;
  final int objects;
  final bool boundsKnown;
}

_MetafileScan _scanEmf(_MetaBytes input) {
  input.require(0, 88);
  final headerSize = input.u32(4), totalRecords = input.u32(52);
  final handles = input.u16(56);
  if (input.u32(0) != 1 ||
      headerSize < 88 ||
      headerSize % 4 != 0 ||
      input.u32(40) != 0x464d4520 ||
      input.u32(44) != 0x00010000 ||
      input.u32(48) != input.length ||
      totalRecords < 2 ||
      totalRecords > legacyWordMetafileRecordLimit ||
      handles < 1 ||
      handles > legacyWordMetafileObjectLimit) {
    throw const FormatException('Invalid or oversized EMF header.');
  }
  input.require(0, headerSize);
  final descriptionCount = input.u32(60), descriptionOffset = input.u32(64);
  if (descriptionCount > 0 &&
      (descriptionOffset < 88 ||
          descriptionOffset > headerSize ||
          descriptionCount > (headerSize - descriptionOffset) ~/ 2)) {
    throw const FormatException('Invalid EMF description extent.');
  }
  final records = <_MetafileRecord>[_MetafileRecord(1, 0, headerSize)];
  var cursor = headerSize, native = true, eof = false;
  while (cursor < input.length) {
    input.require(cursor, 8);
    final type = input.u32(cursor), size = input.u32(cursor + 4);
    if (size < 8 || size % 4 != 0 || type == 0 || type == 1) {
      throw const FormatException('Invalid EMF record header.');
    }
    input.require(cursor, size);
    if (records.length >= legacyWordMetafileRecordLimit) {
      throw const FormatException('Metafile exceeds its record limit.');
    }
    records.add(_MetafileRecord(type, cursor, size));
    if (const {105, 106, 110}.contains(type)) native = false;
    if (type == 14) {
      if (size < 20 || cursor + size != input.length) {
        throw const FormatException('Invalid EMF end record.');
      }
      final count = input.u32(cursor + 8), offset = input.u32(cursor + 12);
      if (input.u32(cursor + size - 4) != size ||
          (count > 0 &&
              (offset < 16 ||
                  offset > size - 4 ||
                  count > (size - 4 - offset) ~/ 4))) {
        throw const FormatException('Invalid EMF palette extent.');
      }
      eof = true;
    }
    cursor += size;
  }
  if (!eof || records.length != totalRecords) {
    throw const FormatException('Inconsistent EMF record count or end.');
  }
  return _MetafileScan(
    records,
    LegacyWordVectorBounds(
      input.i32(8),
      input.i32(12),
      input.i32(16),
      input.i32(20),
    ),
    native,
    handles,
  );
}

/// A WMF is a sequence of 16-bit words, but Word stores some OfficeArt WMF
/// blobs with one trailing pad byte after the declared `mtSize` words; the
/// metafile itself, end record included, is complete. Only that single byte
/// is dropped; any other disagreement with `mtSize` is still rejected by
/// [_scanWmf].
Uint8List _withoutWmfPadding(Uint8List bytes, LegacyWordImageFormat format) {
  if (format != LegacyWordImageFormat.wmf || bytes.length.isEven) return bytes;
  final data = ByteData.sublistView(bytes);
  final start =
      bytes.length >= 4 && data.getUint32(0, Endian.little) == 0x9ac6cdd7
      ? 22
      : 0;
  if (bytes.length < start + 18) return bytes;
  final words = data.getUint32(start + 6, Endian.little);
  return words * 2 == bytes.length - start - 1
      ? Uint8List.sublistView(bytes, 0, bytes.length - 1)
      : bytes;
}

_MetafileScan _scanWmf(
  _MetaBytes input,
  LegacyWordVectorBounds? suppliedBounds,
) {
  input.require(0, 18);
  var start = 0;
  LegacyWordVectorBounds? placeableBounds;
  if (input.u32(0) == 0x9ac6cdd7) {
    input.require(0, 40);
    var checksum = 0;
    for (var i = 0; i < 20; i += 2) {
      checksum ^= input.u16(i);
    }
    if (checksum != input.u16(20) || input.u16(14) == 0) {
      throw const FormatException('Invalid placeable WMF header.');
    }
    placeableBounds = LegacyWordVectorBounds(
      input.i16(6),
      input.i16(8),
      input.i16(10),
      input.i16(12),
    );
    start = 22;
  }
  final words = input.u32(start + 6), objects = input.u16(start + 10);
  final maxRecord = input.u32(start + 12);
  if (!const {1, 2}.contains(input.u16(start)) ||
      input.u16(start + 2) != 9 ||
      !const {0x100, 0x300}.contains(input.u16(start + 4)) ||
      words != (input.length - start) ~/ 2 ||
      (input.length - start) % 2 != 0 ||
      objects > legacyWordMetafileObjectLimit ||
      maxRecord < 3 ||
      maxRecord > words) {
    throw const FormatException('Invalid or oversized WMF header.');
  }
  final records = <_MetafileRecord>[];
  var cursor = start + 18, native = true, eof = false, observedMax = 0;
  while (cursor < input.length) {
    input.require(cursor, 6);
    final sizeWords = input.u32(cursor), type = input.u16(cursor + 4);
    if (sizeWords < 3 || sizeWords > (input.length - cursor) ~/ 2) {
      throw const FormatException('Invalid WMF record extent.');
    }
    if (records.length >= legacyWordMetafileRecordLimit) {
      throw const FormatException('Metafile exceeds its record limit.');
    }
    final size = sizeWords * 2;
    records.add(_MetafileRecord(type, cursor, size));
    if (sizeWords > observedMax) observedMax = sizeWords;
    if (type == 0x0626) native = false;
    if (type == 0) {
      if (size != 6 || cursor + size != input.length) {
        throw const FormatException('Invalid WMF end record.');
      }
      eof = true;
    }
    cursor += size;
  }
  if (!eof || observedMax > maxRecord) {
    throw const FormatException('Inconsistent WMF maximum record or end.');
  }
  final canvas =
      suppliedBounds ?? placeableBounds ?? _initialWmfCanvas(input, records);
  return _MetafileScan(
    records,
    canvas ?? const LegacyWordVectorBounds(0, 0, 1, 1),
    native,
    objects,
    boundsKnown: canvas != null,
  );
}

/// MS-WMF 3.1.1/3.1.3: an independent WMF supplies its window mapping; its
/// player supplies the viewport. A nonplaceable WMF has no intrinsic pixel
/// rectangle. Use a normalized initial anisotropic window only when explicit
/// setup precedes painting. Never reinterpret OfficeArt rcBounds as pixels:
/// real producers store their preferred physical-unit size there.
LegacyWordVectorBounds? _initialWmfCanvas(
  _MetaBytes input,
  List<_MetafileRecord> records,
) {
  var mode = 1;
  int? width, height;
  LegacyWordVectorBounds? canvas() =>
      mode == 8 && width != null && height != null && width != 0 && height != 0
      ? LegacyWordVectorBounds(0, 0, width.abs(), height.abs())
      : null;
  for (final record in records) {
    final data = _MetaBytes(
      Uint8List.sublistView(
        input.bytes,
        record.offset,
        record.offset + record.size,
      ),
    );
    switch (record.type) {
      case 0x0103:
        mode = data.i16(6);
      case 0x020c:
        height = data.i16(6);
        width = data.i16(8);
      case 0x020b:
      case 0x020f:
        data.require(6, 4); // Window origin is replayed, not a device origin.
      case 0x001e:
      case 0x0127:
      case 0x020d:
      case 0x020e:
      case 0x0211:
        return null; // Context-dependent viewport/stack setup is ambiguous.
      case 0x0102:
      case 0x0104:
      case 0x0106:
      case 0x012d:
      case 0x01f0:
      case 0x0201:
      case 0x0209:
      case 0x02fa:
      case 0x02fc:
        break; // Object and color setup do not establish a coordinate canvas.
      default:
        return canvas();
    }
  }
  return canvas();
}

class _MetaBytes {
  _MetaBytes(this.bytes) : data = ByteData.sublistView(bytes);
  final Uint8List bytes;
  final ByteData data;
  int get length => bytes.length;
  void require(int offset, int size) {
    if (offset < 0 || size < 0 || offset > length || size > length - offset) {
      throw const FormatException('Truncated metafile structure.');
    }
  }

  int u8(int offset) {
    require(offset, 1);
    return bytes[offset];
  }

  int u16(int offset) {
    require(offset, 2);
    return data.getUint16(offset, Endian.little);
  }

  int i16(int offset) {
    require(offset, 2);
    return data.getInt16(offset, Endian.little);
  }

  int u32(int offset) {
    require(offset, 4);
    return data.getUint32(offset, Endian.little);
  }

  int i32(int offset) {
    require(offset, 4);
    return data.getInt32(offset, Endian.little);
  }

  double f32(int offset) {
    require(offset, 4);
    return data.getFloat32(offset, Endian.little);
  }
}
