// SPDX-License-Identifier: MPL-2.0

import 'legacy_word_file_kind.dart';

import 'dart:typed_data';

import 'compound/cfbf_reader.dart'
    show CfbfDirectoryEntry, CfbfFile, CfbfObjectType;

export 'compound/cfbf_reader.dart' show CfbfDirectoryEntry, CfbfObjectType;

/// Resource-bounded access to the MIT office engine's compound-file reader.
///
/// Validate allocation tables before the underlying reader materializes them.
/// In particular, repeated DIFAT references must not expand a tiny file into a
/// very large FAT, and untrusted stream sizes must never drive allocations.
class BoundedCfbReader {
  /// The largest compound file admitted, and so the largest possible stream.
  static const maxFileBytesDefault = 64 * 1024 * 1024;

  BoundedCfbReader(
    Uint8List bytes, {
    int maxFileBytes = maxFileBytesDefault,
    this.maxStreamBytes = 32 * 1024 * 1024,
    this.maxTotalReadBytes = 64 * 1024 * 1024,
  }) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException(
        'Compound file exceeds the preview size limit',
      );
    }
    _preflight(bytes);
    _file = CfbfFile.fromBytes(bytes);
    if (_file.entries.length > 65536 ||
        _file.entries
                .where((entry) => entry.type == CfbfObjectType.root)
                .length !=
            1) {
      throw const FormatException('Invalid compound-file directory');
    }
    for (final entry in _file.entries) {
      if ((entry.isStream || entry.type == CfbfObjectType.root) &&
          (entry.streamSize < 0 || entry.streamSize > bytes.length)) {
        throw const FormatException('Compound stream exceeds its container');
      }
    }
  }

  late final CfbfFile _file;
  final int maxStreamBytes;
  final int maxTotalReadBytes;
  int _readBytes = 0;

  CfbfDirectoryEntry get root => _file.root;

  List<CfbfDirectoryEntry> childrenOf(CfbfDirectoryEntry parent) =>
      _file.childrenOf(parent);

  /// Looks only in this storage, never in an unrelated embedded message.
  CfbfDirectoryEntry? child(CfbfDirectoryEntry parent, String name) =>
      _file.child(parent, name);

  /// [maxBytes] replaces [maxStreamBytes] for this one stream; the total read
  /// budget still applies.
  Uint8List? readPath(String path, {int? maxBytes}) {
    final parts = path.split('/').where((part) => part.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    var current = root;
    for (var index = 0; index < parts.length; index++) {
      final entry = child(current, parts[index]);
      if (entry == null) return null;
      if (index == parts.length - 1) {
        return entry.isStream ? readEntry(entry, maxBytes: maxBytes) : null;
      }
      if (!entry.isStorage) return null;
      current = entry;
    }
    return null;
  }

  Uint8List readEntry(CfbfDirectoryEntry entry, {int? maxBytes}) {
    if (!entry.isStream ||
        entry.streamSize < 0 ||
        entry.streamSize > (maxBytes ?? maxStreamBytes) ||
        _readBytes + entry.streamSize > maxTotalReadBytes) {
      throw const FormatException(
        'Compound stream exceeds the preview size limit',
      );
    }
    _readBytes += entry.streamSize;
    // The underlying reader caches the mini-stream container and validated
    // allocation suffixes; both small-property reads and spare-capacity checks
    // stay linear in the file size plus the logical bytes requested here.
    return _file.readEntry(entry);
  }

  static void _preflight(Uint8List bytes) {
    const free = 0xffffffff;
    const end = 0xfffffffe;
    if (bytes.length < 512 || !CfbfFile.isCfbf(bytes)) {
      throw LegacyWordNotCompoundException(sniffLegacyWordFile(bytes));
    }
    final data = ByteData.sublistView(bytes);
    int u16(int offset) => data.getUint16(offset, Endian.little);
    int u32(int offset) => data.getUint32(offset, Endian.little);
    final major = u16(26);
    final shift = u16(30);
    if (u16(28) != 0xfffe ||
        !((major == 3 && shift == 9) || (major == 4 && shift == 12)) ||
        u16(32) != 6 ||
        u32(56) != 4096) {
      throw const FormatException('Unsupported compound-file header');
    }
    final size = 1 << shift;
    final sectors = bytes.length ~/ size - 1;
    if (sectors < 1) {
      throw const FormatException('Truncated compound file');
    }
    int offsetOf(int sector) {
      if (sector < 0 || sector >= sectors) {
        throw const FormatException('Compound sector outside its container');
      }
      return (sector + 1) * size;
    }

    final fatSectors = <int>[];
    final seenFat = <int>{};
    void addFat(int sector) {
      if (sector == free) return;
      offsetOf(sector);
      if (!seenFat.add(sector)) {
        throw const FormatException('Repeated compound allocation table');
      }
      fatSectors.add(sector);
      if (fatSectors.length > (sectors + size ~/ 4 - 1) ~/ (size ~/ 4)) {
        throw const FormatException('Oversized compound allocation table');
      }
    }

    for (var index = 0; index < 109; index++) {
      addFat(u32(76 + index * 4));
    }
    var difat = u32(68);
    final seenDifat = <int>{};
    while (difat != end && difat != free) {
      if (!seenDifat.add(difat)) {
        throw const FormatException('Compound allocation-table cycle');
      }
      final start = offsetOf(difat);
      for (var index = 0; index < size ~/ 4 - 1; index++) {
        addFat(u32(start + index * 4));
      }
      difat = u32(start + size - 4);
    }
    if (fatSectors.length != u32(44) || seenDifat.length != u32(72)) {
      throw const FormatException('Inconsistent compound allocation tables');
    }
    final fat = <int>[
      for (final sector in fatSectors)
        for (var index = 0; index < size ~/ 4; index++)
          u32(offsetOf(sector) + index * 4),
    ];
    List<int> checkChain(int sector, int limit) {
      final seen = <int>{};
      while (sector != end) {
        offsetOf(sector);
        if (sector >= fat.length || !seen.add(sector) || seen.length > limit) {
          throw const FormatException(
            'Invalid or oversized compound sector chain',
          );
        }
        sector = fat[sector];
      }
      return seen.toList(growable: false);
    }

    final directory = checkChain(u32(48), 65536 ~/ (size ~/ 128));
    if (major == 4 && directory.length != u32(40)) {
      throw const FormatException('Inconsistent compound directory count');
    }
    for (final sector in directory) {
      final offset = offsetOf(sector);
      for (var index = 0; index < size; index += 128) {
        final type = bytes[offset + index + 66];
        if ((type == 2 || type == 5) &&
            ((major == 4 && u32(offset + index + 124) != 0) ||
                u32(offset + index + 120) > bytes.length)) {
          // Version 3 ignores historically uninitialized high DWORDs (MS-CFB
          // §2.6.3). Version 4 uses all 64 bits; every preview input is below
          // 4 GiB, so check its raw high word before JavaScript int operations.
          throw const FormatException('Compound stream exceeds its container');
        }
      }
    }
    if (u32(64) > 0 && checkChain(u32(60), sectors).length != u32(64)) {
      throw const FormatException('Inconsistent compound mini FAT count');
    }
  }
}
