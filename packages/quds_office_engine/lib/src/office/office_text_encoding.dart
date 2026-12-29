import 'dart:convert';
import 'dart:typed_data';

/// How a text file without a mark of its own stores its characters.
enum OfficeTextEncoding {
  utf8,

  /// Western European (Windows-1252).
  western,

  /// Greek (Windows-1253).
  greek,

  /// Hebrew (Windows-1255).
  hebrew,

  /// Arabic and Persian (Windows-1256).
  arabic;

  /// The text of [bytes]. A byte order mark says it for sure, and is left out.
  static String? marked(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return const Utf8Decoder(allowMalformed: true).convert(bytes, 3);
    }
    if (bytes.length < 2) return null;
    final endian = switch ((bytes[0], bytes[1])) {
      (0xFF, 0xFE) => Endian.little,
      (0xFE, 0xFF) => Endian.big,
      _ => null,
    };
    if (endian == null) return null;
    final data = ByteData.sublistView(bytes);
    return String.fromCharCodes([
      for (var i = 2; i + 1 < bytes.length; i += 2) data.getUint16(i, endian),
    ]);
  }

  /// Whether [bytes] are UTF-8 without a mistake. Text in another encoding
  /// practically never is, unless it has no letters beyond A to Z.
  static bool isUtf8(Uint8List bytes) {
    try {
      const Utf8Decoder().convert(bytes);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// The text of [bytes]. What this encoding does not know is shown as U+FFFD.
  String decode(Uint8List bytes) {
    final table = switch (this) {
      OfficeTextEncoding.utf8 => null,
      OfficeTextEncoding.western => _western,
      OfficeTextEncoding.greek => _greek,
      OfficeTextEncoding.hebrew => _hebrew,
      OfficeTextEncoding.arabic => _arabic,
    };
    if (table == null) {
      return const Utf8Decoder(allowMalformed: true).convert(bytes);
    }
    return String.fromCharCodes([
      for (final byte in bytes)
        byte < 0x80 ? byte : table.codeUnitAt(byte - 0x80),
    ]);
  }

  static const _western =
      '\u20ac\ufffd\u201a\u0192\u201e\u2026\u2020\u2021\u02c6\u2030'
      '\u0160\u2039\u0152\ufffd\u017d\ufffd\ufffd\u2018\u2019\u201c'
      '\u201d\u2022\u2013\u2014\u02dc\u2122\u0161\u203a\u0153\ufffd'
      '\u017e\u0178\u00a0\u00a1\u00a2\u00a3\u00a4\u00a5\u00a6\u00a7'
      '\u00a8\u00a9\u00aa\u00ab\u00ac\u00ad\u00ae\u00af\u00b0\u00b1'
      '\u00b2\u00b3\u00b4\u00b5\u00b6\u00b7\u00b8\u00b9\u00ba\u00bb'
      '\u00bc\u00bd\u00be\u00bf\u00c0\u00c1\u00c2\u00c3\u00c4\u00c5'
      '\u00c6\u00c7\u00c8\u00c9\u00ca\u00cb\u00cc\u00cd\u00ce\u00cf'
      '\u00d0\u00d1\u00d2\u00d3\u00d4\u00d5\u00d6\u00d7\u00d8\u00d9'
      '\u00da\u00db\u00dc\u00dd\u00de\u00df\u00e0\u00e1\u00e2\u00e3'
      '\u00e4\u00e5\u00e6\u00e7\u00e8\u00e9\u00ea\u00eb\u00ec\u00ed'
      '\u00ee\u00ef\u00f0\u00f1\u00f2\u00f3\u00f4\u00f5\u00f6\u00f7'
      '\u00f8\u00f9\u00fa\u00fb\u00fc\u00fd\u00fe\u00ff';

  static const _greek =
      '\u20ac\ufffd\u201a\u0192\u201e\u2026\u2020\u2021\ufffd\u2030'
      '\ufffd\u2039\ufffd\ufffd\ufffd\ufffd\ufffd\u2018\u2019\u201c'
      '\u201d\u2022\u2013\u2014\ufffd\u2122\ufffd\u203a\ufffd\ufffd'
      '\ufffd\ufffd\u00a0\u0385\u0386\u00a3\u00a4\u00a5\u00a6\u00a7'
      '\u00a8\u00a9\ufffd\u00ab\u00ac\u00ad\u00ae\u2015\u00b0\u00b1'
      '\u00b2\u00b3\u0384\u00b5\u00b6\u00b7\u0388\u0389\u038a\u00bb'
      '\u038c\u00bd\u038e\u038f\u0390\u0391\u0392\u0393\u0394\u0395'
      '\u0396\u0397\u0398\u0399\u039a\u039b\u039c\u039d\u039e\u039f'
      '\u03a0\u03a1\ufffd\u03a3\u03a4\u03a5\u03a6\u03a7\u03a8\u03a9'
      '\u03aa\u03ab\u03ac\u03ad\u03ae\u03af\u03b0\u03b1\u03b2\u03b3'
      '\u03b4\u03b5\u03b6\u03b7\u03b8\u03b9\u03ba\u03bb\u03bc\u03bd'
      '\u03be\u03bf\u03c0\u03c1\u03c2\u03c3\u03c4\u03c5\u03c6\u03c7'
      '\u03c8\u03c9\u03ca\u03cb\u03cc\u03cd\u03ce\ufffd';

  static const _hebrew =
      '\u20ac\ufffd\u201a\u0192\u201e\u2026\u2020\u2021\u02c6\u2030'
      '\ufffd\u2039\ufffd\ufffd\ufffd\ufffd\ufffd\u2018\u2019\u201c'
      '\u201d\u2022\u2013\u2014\u02dc\u2122\ufffd\u203a\ufffd\ufffd'
      '\ufffd\ufffd\u00a0\u00a1\u00a2\u00a3\u20aa\u00a5\u00a6\u00a7'
      '\u00a8\u00a9\u00d7\u00ab\u00ac\u00ad\u00ae\u00af\u00b0\u00b1'
      '\u00b2\u00b3\u00b4\u00b5\u00b6\u00b7\u00b8\u00b9\u00f7\u00bb'
      '\u00bc\u00bd\u00be\u00bf\u05b0\u05b1\u05b2\u05b3\u05b4\u05b5'
      '\u05b6\u05b7\u05b8\u05b9\ufffd\u05bb\u05bc\u05bd\u05be\u05bf'
      '\u05c0\u05c1\u05c2\u05c3\u05f0\u05f1\u05f2\u05f3\u05f4\ufffd'
      '\ufffd\ufffd\ufffd\ufffd\ufffd\ufffd\u05d0\u05d1\u05d2\u05d3'
      '\u05d4\u05d5\u05d6\u05d7\u05d8\u05d9\u05da\u05db\u05dc\u05dd'
      '\u05de\u05df\u05e0\u05e1\u05e2\u05e3\u05e4\u05e5\u05e6\u05e7'
      '\u05e8\u05e9\u05ea\ufffd\ufffd\u200e\u200f\ufffd';

  static const _arabic =
      '\u20ac\u067e\u201a\u0192\u201e\u2026\u2020\u2021\u02c6\u2030'
      '\u0679\u2039\u0152\u0686\u0698\u0688\u06af\u2018\u2019\u201c'
      '\u201d\u2022\u2013\u2014\u06a9\u2122\u0691\u203a\u0153\u200c'
      '\u200d\u06ba\u00a0\u060c\u00a2\u00a3\u00a4\u00a5\u00a6\u00a7'
      '\u00a8\u00a9\u06be\u00ab\u00ac\u00ad\u00ae\u00af\u00b0\u00b1'
      '\u00b2\u00b3\u00b4\u00b5\u00b6\u00b7\u00b8\u00b9\u061b\u00bb'
      '\u00bc\u00bd\u00be\u061f\u06c1\u0621\u0622\u0623\u0624\u0625'
      '\u0626\u0627\u0628\u0629\u062a\u062b\u062c\u062d\u062e\u062f'
      '\u0630\u0631\u0632\u0633\u0634\u0635\u0636\u00d7\u0637\u0638'
      '\u0639\u063a\u0640\u0641\u0642\u0643\u00e0\u0644\u00e2\u0645'
      '\u0646\u0647\u0648\u00e7\u00e8\u00e9\u00ea\u00eb\u0649\u064a'
      '\u00ee\u00ef\u064b\u064c\u064d\u064e\u00f4\u064f\u0650\u00f7'
      '\u0651\u00f9\u0652\u00fb\u00fc\u200e\u200f\u06d2';
}
