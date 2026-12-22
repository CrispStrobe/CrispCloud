import 'dart:typed_data';

import '../io/byte_source.dart';

/// Build Windows Unicode cmap subtables for the supplied scalar-to-glyph map.
Uint8List buildSfntCmap(Map<int, int> unicodeToGlyph) {
  final entries =
      unicodeToGlyph.entries
          .where(
            (entry) =>
                isUnicodeScalar(entry.key) &&
                entry.value >= 0 &&
                entry.value <= 0xFFFF,
          )
          .toList()
        ..sort((a, b) => a.key.compareTo(b.key));
  // U+FFFF is the mandatory format 4 sentinel. A real mapping for it must
  // live in format 12, just like a supplementary character.
  final bmp = _cmapSegments(entries.where((e) => e.key < 0xFFFF))
    ..add(const _Seg(0xFFFF, 0xFFFF, 0));
  final format4Length = 16 + bmp.length * 8;
  final include4 = format4Length <= 0xFFFF;
  final include12 = !include4 || entries.any((e) => e.key >= 0xFFFF);
  final format4 = include4 ? _cmapFormat4(bmp) : null;
  final format12 = include12 ? _cmapFormat12(_cmapSegments(entries)) : null;
  final count = (include4 ? 1 : 0) + (include12 ? 1 : 0);
  final headerLength = 4 + count * 8;
  final sink = ByteSink();
  sink.u16be(0);
  sink.u16be(count);
  if (format4 != null) {
    sink.u16be(3); // Windows, Unicode BMP.
    sink.u16be(1);
    sink.u32be(headerLength);
  }
  if (format12 != null) {
    sink.u16be(3); // Windows, full Unicode repertoire.
    sink.u16be(10);
    sink.u32be(headerLength + (format4?.length ?? 0));
  }
  if (format4 != null) sink.add(format4);
  if (format12 != null) sink.add(format12);
  return sink.takeBytes();
}

List<_Seg> _cmapSegments(Iterable<MapEntry<int, int>> entries) {
  final segments = <_Seg>[];
  int? start;
  var end = 0;
  var firstGid = 0;
  for (final entry in entries) {
    if (start != null &&
        entry.key == end + 1 &&
        entry.value == firstGid + entry.key - start) {
      end = entry.key;
      continue;
    }
    if (start != null) segments.add(_Seg(start, end, firstGid));
    start = end = entry.key;
    firstGid = entry.value;
  }
  if (start != null) segments.add(_Seg(start, end, firstGid));
  return segments;
}

Uint8List _cmapFormat4(List<_Seg> segs) {
  final int segCount = segs.length;
  final int entrySelector = segCount.bitLength - 1;
  final int searchRange = 2 << entrySelector;
  final int rangeShift = segCount * 2 - searchRange;
  // The 16-byte fixed header already includes reservedPad. Never wrap the
  // uint16 length: large sparse mappings use format 12 instead.
  final int length = 16 + segCount * 8;
  final ByteSink sink = ByteSink(capacity: length);
  sink.u16be(4);
  sink.u16be(length);
  sink.u16be(0);
  sink.u16be(segCount * 2);
  sink.u16be(searchRange);
  sink.u16be(entrySelector);
  sink.u16be(rangeShift);
  for (final _Seg s in segs) {
    sink.u16be(s.end);
  }
  sink.u16be(0);
  for (final _Seg s in segs) {
    sink.u16be(s.start);
  }
  for (final _Seg s in segs) {
    if (s.start == 0xFFFF) {
      sink.u16be(1);
    } else {
      sink.u16be((s.startGid - s.start) & 0xFFFF);
    }
  }
  for (int i = 0; i < segCount; i++) {
    sink.u16be(0);
  }
  return sink.takeBytes();
}

Uint8List _cmapFormat12(List<_Seg> groups) {
  final length = 16 + groups.length * 12;
  final sink = ByteSink(capacity: length);
  sink.u16be(12);
  sink.u16be(0); // Reserved.
  sink.u32be(length);
  sink.u32be(0); // Language-neutral Unicode mapping.
  sink.u32be(groups.length);
  for (final group in groups) {
    sink.u32be(group.start);
    sink.u32be(group.end);
    sink.u32be(group.startGid);
  }
  return sink.takeBytes();
}

/// Whether [value] represents a Unicode scalar.
bool isUnicodeScalar(int value) =>
    value >= 0 && value <= 0x10FFFF && (value < 0xD800 || value > 0xDFFF);

class _Seg {
  const _Seg(this.start, this.end, this.startGid);

  /// start API.
  final int start;

  /// end API.
  final int end;

  /// startGid API.
  final int startGid;
}
