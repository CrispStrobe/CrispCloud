import 'dart:typed_data';

import '../cos/pdf_search_budget.dart';

/// Parses a ToUnicode CMap stream (ISO 32000-1 §9.10.3).
class PdfToUnicode {
  /// PdfToUnicode API.
  PdfToUnicode(this._map);

  final Map<int, String> _map;

  /// parse API.
  factory PdfToUnicode.parse(Uint8List bytes, {PdfSearchBudget? searchBudget}) {
    if (searchBudget != null && bytes.length > 64 * 1024) {
      searchBudget.exceeded();
    }
    final String text = String.fromCharCodes(bytes);
    if (searchBudget != null) {
      // Reject malformed blocks before running a search for a closing marker.
      String? ending;
      for (final marker in _blockMarkers.allMatches(text)) {
        searchBudget.steps();
        final word = marker.group(0)!;
        if (ending == null && word.startsWith('begin')) {
          ending = 'end${word.substring(5)}';
        } else if (word == ending) {
          ending = null;
        } else {
          throw const FormatException('Invalid PDF text mapping');
        }
      }
      if (ending != null) {
        throw const FormatException('Incomplete PDF text mapping');
      }
    }
    final Map<int, String> map = <int, String>{};
    final RegExp hex = RegExp(r'<([0-9A-Fa-f]+)>');
    final Iterable<RegExpMatch> bfchar = RegExp(
      r'beginbfchar([\s\S]*?)endbfchar',
    ).allMatches(text);
    for (final RegExpMatch block in bfchar) {
      final List<RegExpMatch> pairs = hex.allMatches(block.group(1)!).toList();
      searchBudget?.steps(pairs.length ~/ 2);
      for (int i = 0; i + 1 < pairs.length; i += 2) {
        final source = pairs[i].group(1)!;
        final target = pairs[i + 1].group(1)!;
        if (searchBudget != null &&
            (source.length > 4 || target.length > 128)) {
          searchBudget.exceeded();
        }
        map[_cid(source)] = _ucs(target);
      }
    }
    final Iterable<RegExpMatch> bfrange = RegExp(
      r'beginbfrange([\s\S]*?)endbfrange',
    ).allMatches(text);
    for (final RegExpMatch block in bfrange) {
      final String body = block.group(1)!;
      final List<String> lines = body.split(RegExp(r'[\r\n]+'));
      for (final String line in lines) {
        final List<RegExpMatch> xs = hex.allMatches(line).toList();
        if (xs.length >= 3) {
          if (searchBudget != null &&
              xs.take(3).any((item) => item.group(1)!.length > 8)) {
            searchBudget.exceeded();
          }
          final int from = _cid(xs[0].group(1)!);
          final int to = _cid(xs[1].group(1)!);
          final String destination = xs[2].group(1)!;
          final int dest = _cid(destination);
          if (searchBudget != null) {
            if (from < 0 ||
                to > 0xffff ||
                to < from ||
                (_singleCodeUnit(destination) &&
                    dest > 0x10ffff - (to - from))) {
              searchBudget.exceeded();
            }
            searchBudget.steps(to - from + 1);
          }
          if (from == to) {
            map[from] = _ucs(destination);
          } else if (_singleCodeUnit(destination)) {
            for (int c = from; c <= to; c++) {
              map[c] = String.fromCharCode(dest + (c - from));
            }
          } else {
            // A bfrange destination may itself be a multi-code-unit string
            // (for example an 'i' followed by a combining macron). Increment
            // its big-endian UTF-16 value instead of treating the whole
            // string as one Unicode scalar.
            final List<int> units = _utf16Units(destination);
            for (int c = from; c <= to; c++) {
              map[c] = _incrementUtf16(units, c - from);
            }
          }
        }
      }
    }
    return PdfToUnicode(map);
  }

  static final _blockMarkers = RegExp(r'\b(?:begin|end)bf(?:char|range)\b');

  /// mapCid API.
  String mapCid(int cid) => _map[cid] ?? '';

  /// First CID for each leading Unicode scalar in ToUnicode destinations.
  Map<int, int> invertLeadingScalars() {
    final Map<int, int> out = <int, int>{};
    _map.forEach((int cid, String text) {
      if (text.isNotEmpty) {
        out.putIfAbsent(text.runes.first, () => cid);
      }
    });
    return out;
  }

  /// A destination is one UTF-16 code unit when it is a 4-digit value or a
  /// zero-padded UTF-32 value (`00000041`). Surrogate pairs and combining
  /// sequences use the multi-unit path.
  static bool _singleCodeUnit(String hex) =>
      hex.length <= 4 || (hex.length == 8 && hex.startsWith('0000'));

  static List<int> _utf16Units(String hex) {
    final units = <int>[];
    for (var i = 0; i < hex.length; i += 4) {
      final end = i + 4 <= hex.length ? i + 4 : hex.length;
      units.add(int.parse(hex.substring(i, end).padLeft(4, '0'), radix: 16));
    }
    return units.isEmpty ? const <int>[0] : units;
  }

  static String _incrementUtf16(List<int> units, int delta) {
    final out = List<int>.of(units);
    var carry = delta;
    for (var i = out.length - 1; i >= 0 && carry != 0; i--) {
      final value = out[i] + carry;
      out[i] = value & 0xffff;
      carry = value >> 16;
    }
    return String.fromCharCodes(out);
  }

  static int _cid(String hex) => int.parse(hex, radix: 16);

  static String _ucs(String hex) {
    if (hex.isEmpty) {
      return '';
    }
    if (hex.length <= 4) {
      return String.fromCharCode(int.parse(hex, radix: 16));
    }
    // UTF-32BE padded BMP (`00000041`) used by some writers.
    if (hex.length == 8 && hex.startsWith('0000')) {
      return String.fromCharCode(int.parse(hex.substring(4), radix: 16));
    }
    final StringBuffer buf = StringBuffer();
    for (int i = 0; i + 3 < hex.length; i += 4) {
      final int cu = int.parse(hex.substring(i, i + 4), radix: 16);
      if (cu == 0) {
        continue;
      }
      buf.writeCharCode(cu);
    }
    return buf.toString();
  }
}
