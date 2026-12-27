/// Joining forms from a font's `GSUB` table.
library;

import 'dart:typed_data';

import '../bidi/arabic_shaping.dart';
import '../bidi/line_breaker.dart';
import 'sfnt_parser.dart';

/// Glyphs for the initial, medial and final shape of joining letters.
///
/// Most Arabic letters have a Unicode presentation form that fonts map
/// directly. Syriac letters and many Arabic letters outside Arabic and Persian
/// have none; the font selects their shape with the `init`, `medi` and `fina`
/// features. Only one-to-one substitutions (lookup type 1) are read.
class GsubForms {
  GsubForms._(this._forms);

  static const int _maxLookups = 4096;
  static const int _maxSubtables = 4096;
  static const Map<int, ArabicJoinForm> _features = <int, ArabicJoinForm>{
    0x696e6974: ArabicJoinForm.initial,
    0x6d656469: ArabicJoinForm.medial,
    0x66696e61: ArabicJoinForm.finalForm,
  };

  final Map<ArabicJoinForm, Map<int, int>> _forms;

  static final Expando<GsubForms> _cache = Expando<GsubForms>();

  /// Cached parse of [font]. Empty when the font has no such features.
  static GsubForms of(SfntFont font) => _cache[font] ??= parse(font);

  static GsubForms parse(SfntFont font) {
    if (font.hasTable('GSUB')) {
      try {
        return GsubForms._(
          _parse(ByteData.sublistView(font.tableBytes('GSUB'))),
        );
      } on RangeError {
        // A damaged table only loses the joining shapes.
      }
    }
    return GsubForms._(const <ArabicJoinForm, Map<int, int>>{});
  }

  /// The glyph for [glyphId] in [form], or null when it does not change.
  int? glyph(int glyphId, ArabicJoinForm form) => _forms[form]?[glyphId];

  /// Every joining shape of [glyphId], for embedding.
  Iterable<int> shapesOf(int glyphId) => <int>{
    for (final glyphs in _forms.values) ?glyphs[glyphId],
  };

  /// Line-breaker callback. [faceOf] and [sizeOf] give the face and size that
  /// measured the glyph.
  static GlyphFormFn fnFor({
    required SfntFont? Function(ShapedGlyph glyph) faceOf,
    required double Function(ShapedGlyph glyph) sizeOf,
  }) => (glyph, form) {
    final face = faceOf(glyph);
    if (face == null) return null;
    final nominal = face.glyphIdFor(glyph.codePoint);
    final shaped = of(face).glyph(nominal, form);
    if (shaped == null) return null;
    return (
      glyphId: shaped,
      advance:
          glyph.advance +
          face.unitsToPoints(
            face.advanceWidth(shaped) - face.advanceWidth(nominal),
            sizeOf(glyph),
          ),
    );
  };

  static Map<ArabicJoinForm, Map<int, int>> _parse(ByteData data) {
    final out = <ArabicJoinForm, Map<int, int>>{};
    if (data.getUint16(0) != 1) return out;
    final featureList = data.getUint16(6);
    final lookupList = data.getUint16(8);
    final lookupCount = data.getUint16(lookupList);
    if (lookupCount > _maxLookups) return out;
    final done = <(ArabicJoinForm, int)>{};
    final featureCount = data.getUint16(featureList);
    for (var i = 0; i < featureCount; i++) {
      final record = featureList + 2 + i * 6;
      final form = _features[data.getUint32(record)];
      if (form == null) continue;
      final feature = featureList + data.getUint16(record + 4);
      final count = data.getUint16(feature + 2);
      for (var k = 0; k < count; k++) {
        final lookup = data.getUint16(feature + 4 + k * 2);
        if (lookup >= lookupCount || !done.add((form, lookup))) continue;
        _readLookup(
          data,
          lookupList + data.getUint16(lookupList + 2 + lookup * 2),
          out.putIfAbsent(form, () => <int, int>{}),
        );
      }
    }
    return out;
  }

  static void _readLookup(ByteData data, int at, Map<int, int> out) {
    final type = data.getUint16(at);
    final count = data.getUint16(at + 4);
    if (count > _maxSubtables) return;
    for (var i = 0; i < count; i++) {
      var sub = at + data.getUint16(at + 6 + i * 2);
      if (type == 7) {
        if (data.getUint16(sub + 2) != 1) continue;
        sub += data.getUint32(sub + 4);
      } else if (type != 1) {
        return;
      }
      final format = data.getUint16(sub);
      var index = 0;
      for (final glyph in _covered(data, sub + data.getUint16(sub + 2))) {
        if (format == 1) {
          out.putIfAbsent(
            glyph,
            () => (glyph + data.getInt16(sub + 4)) & 0xffff,
          );
        } else if (format == 2 && index < data.getUint16(sub + 4)) {
          final target = data.getUint16(sub + 6 + index * 2);
          out.putIfAbsent(glyph, () => target);
        }
        index++;
      }
    }
  }

  static Iterable<int> _covered(ByteData data, int at) sync* {
    final format = data.getUint16(at);
    final count = data.getUint16(at + 2);
    if (format == 1) {
      for (var i = 0; i < count; i++) {
        yield data.getUint16(at + 4 + i * 2);
      }
    } else if (format == 2) {
      var total = 0;
      for (var i = 0; i < count; i++) {
        final range = at + 4 + i * 6;
        final last = data.getUint16(range + 2);
        for (var glyph = data.getUint16(range); glyph <= last; glyph++) {
          // A font has at most 65536 glyphs; damaged ranges may overlap.
          if (++total > 0x10000) return;
          yield glyph;
        }
      }
    }
  }
}
