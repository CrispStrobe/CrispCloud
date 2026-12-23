// SPDX-License-Identifier: MPL-2.0

part of 'legacy_word_document.dart';

// Text of pre-compound word-processing formats. These files keep their text
// as one contiguous 8-bit run directly after a fixed header, with formatting
// in separate 128-byte pages (Word for DOS, Windows Write, Word for Windows
// 1.x/2.x), or interleave it with self-delimiting function codes
// (WordPerfect 5.x). Only text is read; no formatting is reconstructed.

const _maxEarlyTextBytes = 16 * 1024 * 1024;

LegacyWordText _earlyWordText(Uint8List bytes) {
  if (bytes.length < 128) {
    throw const FormatException('Truncated early Word document.');
  }
  final header = ByteData.sublistView(bytes);
  int u16(int offset) => header.getUint16(offset, Endian.little);
  int u32(int offset) => header.getUint32(offset, Endian.little);
  final ident = u16(0);
  if (ident == 0xbe31 || ident == 0xbe32) return _dosWordText(bytes, u16, u32);
  if (ident == 0xa59b || ident == 0xa59c || ident == 0xa5db) {
    return _winWord2Text(bytes, u16, u32);
  }
  throw const LegacyWordUnsupportedFormatException(
    LegacyWordFileKind.wordForDos,
    'This early Word variant is not supported. Save it as DOCX.',
  );
}

/// Word for DOS and Windows Write: the text runs from byte 128 to `fcMac`
/// (offset 14); paragraph formatting pages start at the next 128-byte page.
/// Write stores pictures and OLE objects as paragraphs inside that run; such
/// binary paragraphs are skipped. Word for DOS text uses the OEM code page
/// (437) and Write uses Windows-1252; the header does not say which, so the
/// encoding whose accented letters the high bytes match is chosen.
LegacyWordText _dosWordText(
  Uint8List bytes,
  int Function(int) u16,
  int Function(int) u32,
) {
  if (u16(2) != 0 || u16(4) != 0xab00) {
    throw const LegacyWordUnsupportedFormatException(
      LegacyWordFileKind.wordForDos,
      'This early Word variant is not supported. Save it as DOCX.',
    );
  }
  final fcMac = u32(0x0e);
  if (fcMac < 128 || fcMac > bytes.length) {
    throw const FormatException('Invalid early Word text extent.');
  }
  if (fcMac - 128 > _maxEarlyTextBytes) {
    throw const FormatException('Word text exceeds the preview size limit.');
  }
  final raw = Uint8List.sublistView(bytes, 128, fcMac);
  final oem = _prefersOem(raw);
  final limitations = <LegacyWordTextLimitation>{};
  final units = <int>[];
  var start = 0;
  while (start < raw.length) {
    var end = start;
    while (end < raw.length && raw[end] != 0x0d && raw[end] != 0x0a) {
      end++;
    }
    // Text never contains NUL, and real paragraphs are mostly printable;
    // Write's picture and OLE paragraphs are neither.
    var controls = 0, nul = false;
    for (var i = start; i < end; i++) {
      final byte = raw[i];
      if (byte == 0) nul = true;
      if (byte < 0x20 && byte != 0x09 && byte != 0x0b && byte != 0x0c) {
        controls++;
      }
    }
    if (nul || controls * 4 > end - start) {
      limitations.add(LegacyWordTextLimitation.objectsOmitted);
    } else {
      for (var i = start; i < end; i++) {
        final byte = raw[i];
        units.add(
          byte < 0x80
              ? byte
              : oem
              ? _cp437High.codeUnitAt(byte - 0x80)
              : (_windows1252[byte] ?? byte),
        );
      }
    }
    if (end < raw.length) {
      units.add(0x0d);
      end += raw[end] == 0x0d && end + 1 < raw.length && raw[end + 1] == 0x0a
          ? 2
          : 1;
    }
    start = end;
  }
  return LegacyWordText(
    text: _searchText(_readableBody(String.fromCharCodes(units))),
    kind: LegacyWordFileKind.wordForDos,
    source: LegacyWordTextSource.earlyWord,
    limitations: [LegacyWordTextLimitation.mainTextOnly, ...limitations],
  );
}

/// True when the high bytes look like OEM (code page 437/850) letters rather
/// than Windows-1252 letters; ties go to Windows-1252.
bool _prefersOem(Uint8List raw) {
  var oem = 0, ansi = 0;
  for (final byte in raw) {
    if (byte < 0x80) continue;
    if (byte <= 0xa5 || byte == 0xe1) oem++;
    if (byte >= 0xc0) ansi++;
  }
  return oem > ansi;
}

/// Word for Windows 1.x/2.x: the FIB gives `fcMin`/`fcMac` (0x18/0x1C) and
/// the story lengths from `ccpText` (0x34). Text is Windows-1252, stored
/// contiguously for files that were not fast-saved (`fComplex`).
LegacyWordText _winWord2Text(
  Uint8List bytes,
  int Function(int) u16,
  int Function(int) u32,
) {
  final flags = u16(0x0a);
  if ((flags & 0x0100) != 0) throw const LegacyWordEncryptedException();
  if ((flags & 0x0004) != 0) {
    throw const LegacyWordUnsupportedFormatException(
      LegacyWordFileKind.wordForDos,
      'This fast-saved Word 1.x/2.x document is not supported. Open it in '
      'Word and save it again.',
    );
  }
  final fcMin = u32(0x18), fcMac = u32(0x1c);
  if (fcMin < 0x80 || fcMin > fcMac || fcMac > bytes.length) {
    throw const FormatException('Invalid Word 1.x/2.x text extent.');
  }
  final available = fcMac - fcMin;
  final main = u32(0x34);
  if (main > available || available > _maxEarlyTextBytes) {
    throw const FormatException('Invalid Word 1.x/2.x text length.');
  }
  // Footnotes, headers/footers, macro text and annotations follow the main
  // text in CP order. Use them only when the declared lengths fit.
  var count = main;
  final footnotes = u32(0x38), headers = u32(0x3c), macros = u32(0x40);
  final annotations = u32(0x44);
  final complete = main + footnotes + headers + macros + annotations;
  final limitations = <LegacyWordTextLimitation>[];
  if (complete <= available) {
    count = complete;
  } else {
    limitations.add(LegacyWordTextLimitation.mainTextOnly);
  }
  final units = <int>[];
  for (var i = 0; i < count; i++) {
    final byte = bytes[fcMin + i];
    // Paragraphs end with CR LF; keep one mark.
    if (byte == 0x0a && i > 0 && bytes[fcMin + i - 1] == 0x0d) continue;
    if (macros != 0 &&
        i >= main + footnotes + headers &&
        i < main + footnotes + headers + macros) {
      continue;
    }
    units.add(byte < 0x80 ? byte : (_windows1252[byte] ?? byte));
  }
  if (units.contains(0x01)) {
    limitations.add(LegacyWordTextLimitation.objectsOmitted);
  }
  return LegacyWordText(
    text: _searchText(_readableBody(String.fromCharCodes(units))),
    kind: LegacyWordFileKind.wordForDos,
    source: LegacyWordTextSource.earlyWord,
    limitations: limitations,
  );
}

/// Code page 437, 0x80–0xFF.
const _cp437High =
    'ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»'
    '░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀'
    'αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■ ';

/// WordPerfect 5.x. A 16-byte prefix ("\xFFWPC", document offset, product,
/// file type, major/minor version, encryption key) precedes the document
/// area. There, 0x20–0x7E are ASCII; 0x00–0x1F and 0x80–0xBF are one-byte
/// codes (returns, hyphens, spaces); 0xC0–0xCF are fixed-length codes that
/// end with their own code byte (0xC0 is an extended character: character,
/// set); 0xD0–0xFF are variable-length groups `code, subcode, length16, …,
/// length16, subcode, code`. Header and footer groups (0xD5) carry their
/// text as a nested code stream after an 18-byte definition.
LegacyWordText _wordPerfectText(Uint8List bytes) {
  if (bytes.length < 16) {
    throw const FormatException('Truncated WordPerfect document.');
  }
  final header = ByteData.sublistView(bytes);
  final start = header.getUint32(4, Endian.little);
  final fileType = bytes[9], major = bytes[10];
  if (header.getUint16(12, Endian.little) != 0) {
    throw const LegacyWordEncryptedException(
      'This WordPerfect document is password-protected. Open it in '
      'WordPerfect and save an unprotected copy.',
    );
  }
  if (fileType != 0x0a || major != 0) {
    throw const LegacyWordUnsupportedFormatException(
      LegacyWordFileKind.wordPerfect,
      'Only WordPerfect 5.x documents are supported. Save it as DOCX or RTF.',
    );
  }
  if (start < 16 || start > bytes.length) {
    throw const FormatException('Invalid WordPerfect document offset.');
  }
  if (bytes.length - start > _maxEarlyTextBytes) {
    throw const FormatException('Word text exceeds the preview size limit.');
  }
  final reader = _WordPerfect5Reader(bytes);
  final main = reader.read(start, bytes.length, nested: false);
  final output = StringBuffer(main.trimRight());
  for (final story in reader.headersFooters) {
    if (story.trim().isEmpty) continue;
    output
      ..write('\n\n')
      ..write(story);
  }
  return LegacyWordText(
    text: _searchText(output.toString()),
    kind: LegacyWordFileKind.wordPerfect,
    source: LegacyWordTextSource.wordPerfect,
    limitations: reader.limitations.toList(),
  );
}

class _WordPerfect5Reader {
  _WordPerfect5Reader(this.bytes);
  final Uint8List bytes;
  final headersFooters = <String>[];
  final limitations = <LegacyWordTextLimitation>{};
  final _seenStories = <String>{};

  static const _fixedLengths = <int, int>{
    0xc0: 4,
    0xc1: 9,
    0xc2: 11,
    0xc3: 3,
    0xc4: 3,
    0xc5: 5,
    0xc6: 6,
    0xc7: 7,
  };

  /// Reads codes in [start, end). A nested stream that is not well formed
  /// throws; the top-level stream keeps the text read before the damage.
  String read(int start, int end, {required bool nested}) {
    final output = StringBuffer();
    var position = start;
    while (position < end) {
      final code = bytes[position];
      if (code >= 0x20 && code <= 0x7e) {
        output.writeCharCode(code);
        position++;
      } else if (code < 0x20) {
        switch (code) {
          case 0x09:
            output.write('\t');
          case 0x0a:
          case 0x0c:
            output.write('\n');
          case 0x0d:
            output.write(' ');
        }
        position++;
      } else if (code < 0xc0) {
        switch (code) {
          case 0x8c:
            output.write('\n');
          case 0xa0:
            output.write(' ');
          case 0xa9:
          case 0xaa:
            output.write('-');
        }
        position++;
      } else if (code < 0xd0) {
        final length = _fixedLengths[code];
        if (length == null ||
            position + length > end ||
            bytes[position + length - 1] != code) {
          if (nested) throw const FormatException('Invalid WordPerfect code.');
          limitations.add(LegacyWordTextLimitation.embeddedStoriesOmitted);
          break;
        }
        if (code == 0xc0) {
          final character = _wordPerfectCharacter(
            bytes[position + 2],
            bytes[position + 1],
          );
          if (character == null) {
            limitations.add(LegacyWordTextLimitation.unmappedCharacters);
          } else {
            output.writeCharCode(character);
          }
        } else if (code == 0xc1) {
          output.write('\t');
        }
        position += length;
      } else {
        if (position + 4 > end) {
          if (nested) throw const FormatException('Invalid WordPerfect code.');
          break;
        }
        final subcode = bytes[position + 1];
        final length = bytes[position + 2] | bytes[position + 3] << 8;
        final groupEnd = position + 4 + length;
        if (length < 4 ||
            groupEnd > end ||
            bytes[groupEnd - 1] != code ||
            bytes[groupEnd - 2] != subcode) {
          if (nested) throw const FormatException('Invalid WordPerfect code.');
          limitations.add(LegacyWordTextLimitation.embeddedStoriesOmitted);
          break;
        }
        if (code == 0xd5 && !nested) {
          _headerFooter(position + 4 + 18, groupEnd - 4);
        } else if (code == 0xe2) {
          limitations.add(LegacyWordTextLimitation.embeddedStoriesOmitted);
        }
        position = groupEnd;
      }
    }
    return output.toString();
  }

  void _headerFooter(int start, int end) {
    if (start >= end) return;
    try {
      final text = read(start, end, nested: true).trim();
      // A header is redefined at each change; index each text once.
      if (text.isNotEmpty && _seenStories.add(text)) headersFooters.add(text);
    } on FormatException {
      limitations.add(LegacyWordTextLimitation.embeddedStoriesOmitted);
    }
  }
}

/// WordPerfect character sets: 0 is ASCII; 1 (Multinational 1) has ß at 23
/// and the accented Latin letters at 26–75 as uppercase/lowercase pairs.
int? _wordPerfectCharacter(int set, int index) {
  if (set == 0) return index >= 0x20 && index <= 0x7e ? index : null;
  if (set != 1) return null;
  if (index == 23) return 0xdf;
  if (index < 26 || index > 75) return null;
  return _wordPerfectMultinational.codeUnitAt(index - 26);
}

const _wordPerfectMultinational =
    'ÁáÂâÄäÀàÅåÆæÇçÉéÊêËëÈèÍíÎîÏïÌìÑñÓóÔôÖöÒòÚúÛûÜüÙùŸÿ';
