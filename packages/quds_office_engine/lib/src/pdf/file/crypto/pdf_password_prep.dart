import 'dart:convert';

part 'pdf_password_prep_data.dart';

/// RFC 4013 password preparation for ISO 32000-2 Algorithm 2.A.
///
/// Returns null for a code point or directionality the profile prohibits.
String? preparePdfPassword(String input) {
  if (input.codeUnits.every((unit) => unit >= 0x20 && unit < 0x7f)) {
    return input;
  }
  final decomposed = <int>[];
  for (final rune in input.runes) {
    if (_inRanges(rune, _mappedToNothing)) continue;
    final codePoint = _inRanges(rune, _spaces) ? 0x20 : rune;
    final hangul = codePoint - _syllableBase;
    if (hangul >= 0 && hangul < _syllableCount) {
      final tail = hangul % _tailCount;
      decomposed
        ..add(_leadingBase + hangul ~/ _vowelTailCount)
        ..add(_vowelBase + (hangul % _vowelTailCount) ~/ _tailCount);
      if (tail != 0) decomposed.add(_tailBase + tail);
    } else {
      final components = _decompositions[codePoint];
      if (components == null) {
        _insertCanonical(decomposed, codePoint);
      } else {
        for (final component in components) {
          _insertCanonical(decomposed, component);
        }
      }
    }
  }

  final normalized = _compose(decomposed);
  if (normalized.any((point) => _inRanges(point, _prohibited))) return null;

  bool isRandAL(int point) => _inRanges(point, _randAL);
  if (normalized.any(isRandAL) &&
      (!isRandAL(normalized.first) ||
          !isRandAL(normalized.last) ||
          normalized.any((point) => _inRanges(point, _leftToRight)))) {
    return null;
  }
  return String.fromCharCodes(normalized);
}

void _insertCanonical(List<int> output, int point) {
  final combiningClass = _combiningClasses[point] ?? 0;
  if (combiningClass == 0) {
    output.add(point);
    return;
  }
  var index = output.length;
  while (index > 0 &&
      (_combiningClasses[output[index - 1]] ?? 0) > combiningClass) {
    index--;
  }
  output.insert(index, point);
}

List<int> _compose(List<int> decomposed) {
  var starterIndex = -1;
  var previousClass = 0;
  final result = <int>[];
  for (final point in decomposed) {
    final combiningClass = _combiningClasses[point] ?? 0;
    if (starterIndex != -1 &&
        (previousClass == 0 || previousClass < combiningClass)) {
      final composite = _composePair(result[starterIndex], point);
      if (composite != null) {
        result[starterIndex] = composite;
        continue;
      }
    }
    if (combiningClass == 0) starterIndex = result.length;
    previousClass = combiningClass;
    result.add(point);
  }
  return result;
}

const _syllableBase = 0xac00;
const _leadingBase = 0x1100;
const _vowelBase = 0x1161;
const _tailBase = 0x11a7;
const _leadingCount = 19;
const _vowelCount = 21;
const _tailCount = 28;
const _vowelTailCount = _vowelCount * _tailCount;
const _syllableCount = _leadingCount * _vowelTailCount;

int? _composePair(int first, int next) {
  final leading = first - _leadingBase;
  final vowel = next - _vowelBase;
  if (leading >= 0 &&
      leading < _leadingCount &&
      vowel >= 0 &&
      vowel < _vowelCount) {
    return _syllableBase + leading * _vowelTailCount + vowel * _tailCount;
  }
  final syllable = first - _syllableBase;
  final tail = next - _tailBase;
  if (syllable >= 0 &&
      syllable < _syllableCount &&
      syllable % _tailCount == 0 &&
      tail > 0 &&
      tail < _tailCount) {
    return first + tail;
  }
  return _compositions[(first, next)];
}

bool _inRanges(int point, List<int> ranges) {
  var first = 0;
  var last = ranges.length ~/ 2;
  while (first < last) {
    final middle = (first + last) ~/ 2;
    final from = ranges[2 * middle];
    final to = ranges[2 * middle + 1];
    if (point < from) {
      last = middle;
    } else if (point > to) {
      first = middle + 1;
    } else {
      return true;
    }
  }
  return false;
}

Iterable<int> _table(String encoded) sync* {
  var value = 0;
  var shift = 0;
  for (final byte in base64Decode(encoded)) {
    value |= (byte & 0x7f) << shift;
    if (byte < 0x80) {
      yield value;
      value = 0;
      shift = 0;
    } else {
      shift += 7;
    }
  }
}

final _mappedToNothing = _table(_mappedToNothingData).toList(growable: false);
final _spaces = _table(_spaceData).toList(growable: false);
final _prohibited = _table(_prohibitedData).toList(growable: false);
final _randAL = _table(_randALData).toList(growable: false);
final _leftToRight = _table(_leftToRightData).toList(growable: false);
final _decompositions = _readDecompositions();
final _combiningClasses = _readCombiningClasses();
final _compositions = _readCompositions();

Map<int, List<int>> _readDecompositions() {
  final data = _table(_decompositionData).toList(growable: false);
  final result = <int, List<int>>{};
  var offset = 0;
  while (offset < data.length) {
    final point = data[offset++];
    final count = data[offset++];
    result[point] = data.sublist(offset, offset + count);
    offset += count;
  }
  return result;
}

Map<int, int> _readCombiningClasses() {
  final data = _table(_combiningClassData).toList(growable: false);
  return {
    for (var index = 0; index < data.length; index += 2)
      data[index]: data[index + 1],
  };
}

Map<(int, int), int> _readCompositions() {
  final data = _table(_compositionData).toList(growable: false);
  return {
    for (var index = 0; index < data.length; index += 3)
      (data[index], data[index + 1]): data[index + 2],
  };
}
