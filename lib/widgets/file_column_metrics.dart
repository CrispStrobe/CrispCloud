import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../utils/formatters.dart' show DateTimeDisplay;

/// Reserve enough room for an ordinary formatted size at the actual list font.
double minimumFileSizeColumnWidth(
  BuildContext context, {
  required double fontSize,
  String? fontFamily,
}) {
  final painter = TextPainter(
    text: TextSpan(
      text: '1023.9 GiB',
      style: TextStyle(
        fontSize: math.max(9, fontSize - 1),
        fontFamily: fontFamily,
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final width = math.max(80.0, painter.width.ceilToDouble() + 8);
  painter.dispose();
  return width;
}

/// Width needed to show a full date/time value at the list font.
///
/// Defaults to a sample of the active date/time pattern and never exceeds the
/// 600 px column limit, so callers can apply the result directly.
double fileListDateColumnWidth(
  BuildContext context, {
  required double fontSize,
  String? fontFamily,
  String? sample,
}) {
  final painter = TextPainter(
    text: TextSpan(
      text: sample ?? DateTimeDisplay.sample(),
      style: TextStyle(
        fontSize: math.max(9, fontSize - 1),
        fontFamily: fontFamily,
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final width = (painter.width.ceilToDouble() + 8)
      .clamp(72.0, 600.0)
      .toDouble();
  painter.dispose();
  return width;
}

/// Suffix used when a value does not fit its column.
const String columnAbbreviation = '..';

final Map<String, String> _abbreviations = <String, String>{};

/// Shortens [text] with a trailing [columnAbbreviation] so that it fits
/// [maxWidth], the way Double Commander abbreviates over-long values.
///
/// Results are cached because every visible row re-renders on each scroll.
String abbreviateToWidth(
  String text, {
  required TextStyle style,
  required double maxWidth,
  required TextDirection textDirection,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  if (text.isEmpty) return text;
  if (maxWidth <= 0) return columnAbbreviation;
  // Every input that changes the measured width belongs in the key: two styles
  // can share a size and family yet differ in weight, slant or spacing, and an
  // RTL row measures differently from an LTR one.
  final key =
      '$text|${style.fontSize}|${style.fontFamily}|${style.fontFamilyFallback}'
      '|${style.fontWeight?.value}|${style.fontStyle?.name}'
      '|${style.letterSpacing}|${maxWidth.round()}|${textDirection.name}'
      '|${textScaler.scale(10).toStringAsFixed(1)}';
  final cached = _abbreviations[key];
  if (cached != null) return cached;

  double measure(String value) {
    final painter = TextPainter(
      text: TextSpan(text: value, style: style),
      textDirection: textDirection,
      maxLines: 1,
      textScaler: textScaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  String fitted;
  if (measure(text) <= maxWidth) {
    fitted = text;
  } else if (measure(columnAbbreviation) > maxWidth) {
    // Even the dots do not fit; the column clips them.
    fitted = columnAbbreviation;
  } else {
    var low = 0;
    var high = text.length;
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      if (measure('${text.substring(0, middle)}$columnAbbreviation') <=
          maxWidth) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }
    fitted = '${text.substring(0, low).trimRight()}$columnAbbreviation';
  }

  if (_abbreviations.length > 4000) _abbreviations.clear();
  _abbreviations[key] = fitted;
  return fitted;
}
