/// Writes numbers as one section of a number format asks for.
library;

import 'dart:math' as math;

/// [value], which is not negative, with [places] decimals.
///
/// A cell has 15 digits, and these are rounded: 1.005 has no exact counterpart
/// in the computer and is stored as a little less, but gives 1.01. Negative
/// [places] round to tens, hundreds and so on. A positive [direction] rounds up
/// and a negative one down.
String roundedDecimal(double value, int places, {int direction = 0}) {
  if (value == 0) {
    return places > 0 ? '0.${'0' * places}' : '0';
  }
  if (places >= 0 && places <= 12) {
    // Nearly all numbers are far enough from the edge between two results.
    final scaled = value * math.pow(10, places);
    if (scaled < 1e11) {
      final rest = scaled - scaled.floorToDouble();
      if (direction == 0 && (rest - 0.5).abs() > 1e-4) {
        return value.toStringAsFixed(places);
      }
    }
  }
  final parts = value.toStringAsExponential(14).split('e');
  var digits = BigInt.parse(parts[0].replaceFirst('.', ''));
  final shift = int.parse(parts[1]) - 14 + places;
  if (shift >= 0) {
    digits *= BigInt.from(10).pow(shift);
  } else {
    final unit = BigInt.from(10).pow(-shift);
    final rest = digits.remainder(unit);
    digits ~/= unit;
    if (direction > 0 && rest > BigInt.zero ||
        direction == 0 && rest * BigInt.two >= unit) {
      digits += BigInt.one;
    }
  }
  final text = '$digits';
  if (places <= 0) return digits == BigInt.zero ? '0' : text + '0' * -places;
  final padded = text.padLeft(places + 1, '0');
  final point = padded.length - places;
  return '${padded.substring(0, point)}.${padded.substring(point)}';
}

enum _Kind { digit, group, point, exponent, literal }

typedef _Token = ({_Kind kind, String text});

/// Writes [n] with one section of a number format: `0`, `#` and `?` for digits,
/// thousands, decimals, `%`, exponents, fractions, and other text anywhere, as
/// in `(000) 000-0000`.
///
/// [decimalSeparator] and [groupSeparator] are the signs in [code], and the
/// display ones those in the result.
String formatNumberSection(
  double n,
  String code,
  String decimalSeparator,
  String groupSeparator,
  String displayDecimalSeparator,
  String displayGroupSeparator, {
  void Function(int offset, int count)? onBlankDigits,
}) {
  final tokens = _tokens(code, decimalSeparator, groupSeparator);
  final percent = tokens
      .where((token) => token.kind == _Kind.literal && token.text == '%')
      .length;
  final first = tokens.indexWhere((token) => token.kind == _Kind.digit);
  if (first < 0) {
    final text = tokens.map((token) => token.text).join();
    return text.trim().isEmpty
        ? (n == n.roundToDouble() ? '${n.round()}' : '$n')
        : text;
  }
  var value = n.abs() * math.pow(100, percent);
  if (!value.isFinite) return '$n';
  final fraction = _fraction(tokens, value);
  if (fraction != null) {
    return n < 0 && fraction.contains(RegExp('[1-9]'))
        ? '-$fraction'
        : fraction;
  }

  // Thousands signs after the last digit divide, others group.
  var scale = 1.0;
  var grouped = false;
  final last = tokens.lastIndexWhere((token) => token.kind == _Kind.digit);
  final point = tokens.indexWhere((token) => token.kind == _Kind.point);
  final exponent = tokens.indexWhere((token) => token.kind == _Kind.exponent);
  final mantissaEnd = exponent < 0 ? tokens.length : exponent;
  final whole = <int>[];
  final decimals = <int>[];
  final powers = <int>[];
  for (final (i, token) in tokens.indexed) {
    if (token.kind != _Kind.digit) continue;
    (i > mantissaEnd
            ? powers
            : point >= 0 && i > point
            ? decimals
            : whole)
        .add(i);
  }
  for (final (i, token) in tokens.indexed) {
    if (token.kind != _Kind.group) continue;
    if (whole.isNotEmpty && i < whole.last) {
      grouped = true;
    } else {
      scale *= 1000;
    }
  }
  value /= scale;

  final required = decimals.lastIndexWhere((i) => tokens[i].text == '0') + 1;
  var power = 0;
  if (exponent >= 0 && value != 0) {
    power = int.parse(value.toStringAsExponential(14).split('e')[1]);
    int start(int power) => whole.length > 1
        ? (power / whole.length).floor() * whole.length
        : power + (whole.isEmpty ? 1 : 0);
    final from = power;
    power = start(from);
    double mantissa(int power) => power > 300
        ? value / 1e300 / math.pow(10, power - 300)
        : value * math.pow(10.0, -power);
    var text = roundedDecimal(mantissa(power), decimals.length);
    // 9.99 rounds to 10, which is 1 with the next power.
    if (text.split('.').first.length > math.max(1, whole.length) ||
        whole.isEmpty && !text.startsWith('0')) {
      power = start(from + 1);
      text = roundedDecimal(mantissa(power), decimals.length);
    }
    value = double.parse(text);
  }
  final text = roundedDecimal(value, decimals.length).split('.');
  var integer = text.first == '0' ? '' : text.first;
  final decimalDigits = text.length == 1 ? '' : text[1];
  var kept = decimalDigits.length;
  while (kept > required && decimalDigits[kept - 1] == '0') {
    kept--;
  }

  if (onBlankDigits != null &&
      n == 0 &&
      integer.isEmpty &&
      decimals.isEmpty &&
      tokens
          .sublist(first, last + 1)
          .every((token) => token.kind == _Kind.digit && token.text == '?')) {
    onBlankDigits(
      tokens.take(first).map((token) => token.text).join().length,
      last - first + 1,
    );
  }

  // The first place that must show a digit pads the number with zeros.
  final zero = whole.indexWhere((i) => tokens[i].text == '0');
  if (zero >= 0) integer = integer.padLeft(whole.length - zero, '0');

  final out = StringBuffer();
  final sign = n < 0 && RegExp('[1-9]').hasMatch(text.join()) ? '-' : '';
  var wholeWritten = false;
  void writeInteger(int position) {
    final index = whole.indexOf(position);
    final behind = whole.length - 1 - index;
    final end = integer.length - behind;
    if (end <= 0) return;
    for (var i = index == 0 ? 0 : end - 1; i < end; i++) {
      final left = integer.length - i;
      if (grouped && i > 0 && left % 3 == 0) out.write(displayGroupSeparator);
      out.write(integer[i]);
    }
    wholeWritten = true;
  }

  out.write(sign);
  for (var i = 0; i < tokens.length; i++) {
    final token = tokens[i];
    switch (token.kind) {
      case _Kind.digit when powers.contains(i):
        if (i == powers.first) {
          out.write(
            '${power.abs()}'.padLeft(
              powers.where((i) => tokens[i].text == '0').length,
              '0',
            ),
          );
        }
      case _Kind.digit when i < mantissaEnd && (point < 0 || i < point):
        writeInteger(i);
      case _Kind.digit:
        final index = decimals.indexOf(i);
        if (index < kept) out.write(decimalDigits[index]);
      case _Kind.point:
        // Digits before the point can be missing, as in `.00`.
        if (whole.isEmpty && !wholeWritten) out.write(integer);
        if (kept > 0) out.write(displayDecimalSeparator);
      case _Kind.exponent:
        out
          ..write(token.text[0])
          ..write(
            power < 0
                ? '-'
                : token.text[1] == '+'
                ? '+'
                : '',
          );
      case _Kind.group:
        break;
      case _Kind.literal:
        out.write(token.text);
    }
  }
  return out.toString();
}

List<_Token> _tokens(String code, String decimalSign, String groupSign) {
  bool isDigit(int index) =>
      index >= 0 && index < code.length && '0#?'.contains(code[index]);
  final tokens = <_Token>[];
  void literal(String text) {
    if (text.isNotEmpty) tokens.add((kind: _Kind.literal, text: text));
  }

  var point = false;
  var i = 0;
  while (i < code.length) {
    final ch = code[i];
    if (ch == '"') {
      final end = code.indexOf('"', i + 1);
      literal(code.substring(i + 1, end < 0 ? code.length : end));
      i = end < 0 ? code.length : end + 1;
    } else if (ch == r'\' && i + 1 < code.length) {
      literal(code[i + 1]);
      i += 2;
    } else if (ch == '[') {
      final end = code.indexOf(']', i + 1);
      final inner = code.substring(i + 1, end < 0 ? code.length : end);
      if (inner.startsWith(r'$')) {
        final dash = inner.indexOf('-');
        literal(inner.substring(1, dash < 0 ? inner.length : dash));
      }
      i = end < 0 ? code.length : end + 1;
    } else if (ch == '_' && i + 1 < code.length) {
      literal(' ');
      i += 2;
    } else if (ch == '*' && i + 1 < code.length) {
      i += 2;
    } else if (isDigit(i)) {
      tokens.add((kind: _Kind.digit, text: ch));
      i++;
    } else if (ch == decimalSign &&
        !point &&
        (isDigit(i + 1) ||
            isDigit(i - 1) ||
            tokens.lastOrNull?.kind == _Kind.group)) {
      point = true;
      tokens.add((kind: _Kind.point, text: ch));
      i++;
    } else if (ch == groupSign &&
        (tokens.lastOrNull?.kind == _Kind.digit ||
            tokens.lastOrNull?.kind == _Kind.group)) {
      tokens.add((kind: _Kind.group, text: ch));
      i++;
    } else if ((ch == 'E' || ch == 'e') &&
        i + 2 < code.length &&
        (code[i + 1] == '+' || code[i + 1] == '-') &&
        isDigit(i + 2) &&
        (tokens.lastOrNull?.kind == _Kind.digit ||
            tokens.lastOrNull?.kind == _Kind.point)) {
      tokens.add((kind: _Kind.exponent, text: 'E${code[i + 1]}'));
      i += 2;
    } else {
      literal(ch);
      i++;
    }
  }
  return tokens;
}

/// [value] with a fraction such as 1/3, or null if [tokens] ask for none.
String? _fraction(List<_Token> tokens, double value) {
  final slash = tokens.indexWhere(
    (token) => token.kind == _Kind.literal && token.text == '/',
  );
  if (slash < 1) return null;
  bool digit(int index) =>
      index >= 0 && index < tokens.length && tokens[index].kind == _Kind.digit;
  bool number(int index) =>
      digit(index) ||
      index < tokens.length &&
          tokens[index].kind == _Kind.literal &&
          RegExp(r'^\d$').hasMatch(tokens[index].text);

  var top = slash - 1;
  while (top >= 0 && tokens[top].text == ' ') {
    top--;
  }
  final topEnd = top + 1;
  while (digit(top)) {
    top--;
  }
  final topStart = top + 1;
  var bottomStart = slash + 1;
  while (bottomStart < tokens.length && tokens[bottomStart].text == ' ') {
    bottomStart++;
  }
  var bottomEnd = bottomStart;
  while (number(bottomEnd)) {
    bottomEnd++;
  }
  if (topStart == topEnd || bottomStart == bottomEnd) return null;
  final wholeEnd =
      tokens
          .take(topStart)
          .toList()
          .lastIndexWhere((token) => token.kind == _Kind.digit) +
      1;
  var wholeStart = wholeEnd;
  while (digit(wholeStart - 1) ||
      wholeStart > 0 && tokens[wholeStart - 1].kind == _Kind.group) {
    wholeStart--;
  }

  String text(int from, int to) =>
      tokens.sublist(from, to).map((token) => token.text).join();
  final bottom = text(bottomStart, bottomEnd);
  final hasWhole = wholeEnd > 0;
  var whole = hasWhole ? value.floorToDouble() : 0.0;
  final rest = value - whole;
  final fixed = int.tryParse(bottom);
  int numerator;
  var denominator = 1;
  if (fixed != null && fixed > 0) {
    denominator = fixed;
    numerator = (rest * fixed).round();
  } else {
    numerator = rest.round();
    var error = (rest - numerator).abs();
    final limit = math.pow(10, math.min(bottom.length, 4)).toInt();
    for (var candidate = 2; candidate < limit && error > 1e-12; candidate++) {
      final above = (rest * candidate).round();
      final distance = (rest - above / candidate).abs();
      if (distance < error - 1e-12) {
        error = distance;
        numerator = above;
        denominator = candidate;
      }
    }
  }
  if (hasWhole && numerator == denominator) {
    whole++;
    numerator = 0;
  }

  String fill(String digits, int from, int to, {bool left = true}) {
    var result = digits;
    for (var i = digits.length; i < to - from; i++) {
      final place = tokens[left ? to - 1 - i : from + i].text;
      result = switch (place) {
        '0' when left => '0$result',
        '?' when left => ' $result',
        '?' => '$result ',
        _ => result,
      };
    }
    return result;
  }

  final wholeText = whole == 0 ? '' : whole.toStringAsFixed(0);
  final out = StringBuffer(text(0, wholeStart));
  if (hasWhole) {
    out.write(
      fill(
        wholeText.isEmpty && numerator == 0 ? '0' : wholeText,
        wholeStart,
        wholeEnd,
      ),
    );
  }
  final parts =
      '${text(wholeEnd, topStart)}${fill('$numerator', topStart, topEnd)}'
      '${text(topEnd, bottomStart)}'
      '${fixed == null ? fill('$denominator', bottomStart, bottomEnd, left: false) : bottom}';
  out
    ..write(hasWhole && numerator == 0 ? ' ' * parts.length : parts)
    ..write(text(bottomEnd, tokens.length));
  return out.toString();
}
