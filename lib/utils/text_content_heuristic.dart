// lib/utils/text_content_heuristic.dart
//
// Shared, conservative byte heuristic used by viewer/editor routing.

import 'dart:typed_data';

/// Heuristic: should this data be displayed as plain text?
///
/// Data is considered text when it contains no NUL bytes, its control
/// character ratio is tiny (<2%) and at most half the bytes are high bytes
/// (UTF-8 prose vs. compressed/encrypted streams). BOMs are strong signals.
bool looksLikeTextBytes(Uint8List header) {
  if (header.isEmpty) return true;

  // UTF-8 BOM.
  if (header.length >= 3 &&
      header[0] == 0xEF &&
      header[1] == 0xBB &&
      header[2] == 0xBF) {
    return true;
  }
  // UTF-16 BOMs.
  if (header.length >= 2 &&
      ((header[0] == 0xFF && header[1] == 0xFE) ||
          (header[0] == 0xFE && header[1] == 0xFF))) {
    return true;
  }

  // Skip a UTF-8 BOM for the statistics if present.
  var start = 0;
  if (header.length >= 3 &&
      header[0] == 0xEF &&
      header[1] == 0xBB &&
      header[2] == 0xBF) {
    start = 3;
  }

  var controls = 0;
  var highBytes = 0;
  for (var i = start; i < header.length; i++) {
    final b = header[i];
    if (b == 0) return false; // NUL byte → almost never text
    if (b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0D) controls++;
    if (b >= 0x80) highBytes++;
  }
  final n = header.length - start;
  if (n == 0) return true;
  if (controls / n > 0.02) return false;
  return highBytes / n < 0.5;
}
