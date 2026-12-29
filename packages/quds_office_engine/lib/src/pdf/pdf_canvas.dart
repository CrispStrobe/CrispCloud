import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'file/text/pdf_std14.dart';

/// An opaque axial gradient in the canvas's current coordinate space.
typedef PdfAxialGradient = ({
  double x1,
  double y1,
  double x2,
  double y2,
  List<({double offset, int rgb})> stops,
});

/// Vector emitter: cm, BT/ET, Tf, Td, TJ, m/l/c/re/f/S.
class PdfCanvas {
  /// PdfCanvas API.
  PdfCanvas(this.pageWidth, this.pageHeight) {
    // Map top-left document space to PDF bottom-left via 1 0 0 -1 0 H cm.
    _buf.writeln('1 0 0 -1 0 ${_n(pageHeight, precision: 4)} cm');
  }

  /// pageWidth API.
  final double pageWidth;

  /// pageHeight API.
  final double pageHeight;

  /// StringBuffer API.
  final StringBuffer _buf = StringBuffer();
  var _inText = false;
  String _color = '';
  double _fontSize = 0;
  String _fontName = '';
  final Set<String> _alphaStates = <String>{};
  final List<PdfAxialGradient> _axialGradients = [];

  /// Transparency states referenced by this content stream.
  Set<String> get alphaStates => Set<String>.unmodifiable(_alphaStates);

  /// Gradient resources in the order referenced by this content stream.
  List<PdfAxialGradient> get axialGradients =>
      List<PdfAxialGradient>.unmodifiable(_axialGradients);

  /// Paints an axial gradient within the current clipping path.
  void paintAxialGradient(PdfAxialGradient gradient) {
    endText();
    _axialGradients.add(gradient);
    _buf.writeln('/Sh${_axialGradients.length} sh');
  }

  /// Applies a constant opacity through a reusable PDF ExtGState.
  void setAlpha(double alpha) {
    if (!alpha.isFinite) {
      throw ArgumentError.value(alpha, 'alpha', 'Must be finite');
    }
    endText();
    final double value = alpha.clamp(0.0, 1.0);
    final int key = (value * 1000).round();
    _alphaStates.add('GS$key');
    _buf.writeln('/GS$key gs');
  }

  /// beginText API.
  void beginText() {
    if (_inText) {
      return;
    }
    _buf.writeln('BT');
    _inText = true;
  }

  /// endText API.
  void endText() {
    if (!_inText) {
      return;
    }
    _buf.writeln('ET');
    _inText = false;
  }

  /// setFillColor API.
  void setFillColor(String hex) {
    if (hex == _color) {
      return;
    }
    _color = hex;
    final int rgb = _parseRgb(hex);
    final double r = ((rgb >> 16) & 0xFF) / 255.0;
    final double g = ((rgb >> 8) & 0xFF) / 255.0;
    final double b = (rgb & 0xFF) / 255.0;
    _buf.writeln('${_n(r)} ${_n(g)} ${_n(b)} rg');
  }

  /// Strips `#` and alpha; keeps the last 6 hex digits as RRGGBB.
  static int _parseRgb(String hex) {
    final String clean = hex.replaceAll('#', '').trim();
    if (clean.length >= 8) {
      return int.tryParse(clean.substring(clean.length - 6), radix: 16) ?? 0;
    }
    if (clean.length == 6) {
      return int.tryParse(clean, radix: 16) ?? 0;
    }
    if (clean.length == 3) {
      final int n = int.tryParse(clean, radix: 16) ?? 0;
      final int r = (n >> 8) & 0xF;
      final int g = (n >> 4) & 0xF;
      final int b = n & 0xF;
      return (r << 20) | (r << 16) | (g << 12) | (g << 8) | (b << 4) | b;
    }
    return int.tryParse(clean, radix: 16) ?? 0;
  }

  /// Writes a two-byte PDF character code.
  ///
  /// [glyphId] is the subset glyph ID for the default identity encoding, or
  /// a CID from the embedded face's explicit encoding when one is supplied.
  void showGlyph({
    required double x,
    required double y,
    required double fontSize,
    required int glyphId,
    required String color,
    bool italic = false,
    bool bold = false,
    String fontName = 'F1',
    double horizontalScale = 1,
  }) {
    beginText();
    setFillColor(color);
    _setFont(fontName, fontSize);
    final String hex = glyphId.toRadixString(16).padLeft(4, '0');
    final String shear = _n(
      italic ? 0.25 * horizontalScale : 0,
      precision: horizontalScale == 1 ? 3 : 8,
    );
    final String scale = _n(horizontalScale, precision: 8);
    // Page CTM is Y-flipped (top-left). Negate d so glyphs grow up the page.
    _buf.writeln('$scale 0 $shear -1 ${_n(x)} ${_n(y)} Tm');
    _buf.writeln('[<$hex>] TJ');
    if (bold) {
      // A second pass 5% of the em over thickens stems by about the gap
      // between a regular and a bold cut.
      final double dx = math.max(0.35, fontSize * 0.05) * horizontalScale;
      _buf.writeln('$scale 0 $shear -1 ${_n(x + dx)} ${_n(y)} Tm');
      _buf.writeln('[<$hex>] TJ');
    }
  }

  /// moveTo API.
  void moveTo(double x, double y, {int precision = 3}) => _buf.writeln(
    '${_n(x, precision: precision)} ${_n(y, precision: precision)} m',
  );

  /// lineTo API.
  void lineTo(double x, double y, {int precision = 3}) => _buf.writeln(
    '${_n(x, precision: precision)} ${_n(y, precision: precision)} l',
  );

  /// curveTo API.
  void curveTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3, {
    int precision = 3,
  }) => _buf.writeln(
    '${_n(x1, precision: precision)} ${_n(y1, precision: precision)} '
    '${_n(x2, precision: precision)} ${_n(y2, precision: precision)} '
    '${_n(x3, precision: precision)} ${_n(y3, precision: precision)} c',
  );

  /// rect API.
  void rect(double x, double y, double w, double h) =>
      _buf.writeln('${_n(x)} ${_n(y)} ${_n(w)} ${_n(h)} re');

  /// fill API.
  void fill({bool evenOdd = false}) => _buf.writeln(evenOdd ? 'f*' : 'f');

  /// stroke API.
  void stroke() => _buf.writeln('S');

  /// setStrokeColor API.
  void setStrokeColor(String hex) {
    final int rgb = _parseRgb(hex);
    final double r = ((rgb >> 16) & 0xFF) / 255.0;
    final double g = ((rgb >> 8) & 0xFF) / 255.0;
    final double b = (rgb & 0xFF) / 255.0;
    _buf.writeln('${_n(r)} ${_n(g)} ${_n(b)} RG');
  }

  /// setLineWidth API.
  void setLineWidth(double w) => _buf.writeln('${_n(w)} w');

  /// Line cap style: 0 butt, 1 round, 2 projecting square.
  void setLineCap(int style) => _buf.writeln('$style J');

  /// Line join style: 0 miter, 1 round, 2 bevel.
  void setLineJoin(int style) => _buf.writeln('$style j');

  /// setDash API.
  void setDash(List<double> pattern, [double phase = 0]) {
    _buf.writeln('[${pattern.map(_n).join(' ')}] ${_n(phase)} d');
  }

  /// resetDash API.
  void resetDash() => _buf.writeln('[] 0 d');

  /// save API.
  void save() {
    endText();
    _buf.writeln('q');
  }

  /// restore API.
  void restore() {
    endText();
    _buf.writeln('Q');
    _color = '';
    _fontSize = 0;
    _fontName = '';
  }

  /// closePath API.
  void closePath() => _buf.writeln('h');

  /// clip API.
  void clip({bool evenOdd = false}) {
    endText();
    _buf.writeln(evenOdd ? 'W* n' : 'W n');
  }

  /// clipRect API.
  void clipRect(double x, double y, double w, double h) {
    endText();
    rect(x, y, w, h);
    clip();
  }

  /// translateScale API.
  void translateScale(double x, double y, double scale, {int precision = 3}) {
    endText();
    final factor = _n(scale, precision: precision);
    _buf.writeln(
      '$factor 0 0 $factor ${_n(x, precision: precision)} ${_n(y, precision: precision)} cm',
    );
  }

  /// Shift subsequent drawing by ([dx], [dy]) in the current user space.
  void translate(double dx, double dy) {
    endText();
    _buf.writeln('1 0 0 1 ${_n(dx)} ${_n(dy)} cm');
  }

  /// Scale around ([cx], [cy]). [sy] is independent so a bar can stretch.
  void scaleAround(
    double cx,
    double cy,
    double sx,
    double sy, {
    int precision = 3,
  }) {
    endText();
    _buf.writeln('1 0 0 1 ${_n(cx)} ${_n(cy)} cm');
    _buf.writeln(
      '${_n(sx, precision: precision)} 0 0 ${_n(sy, precision: precision)} 0 0 cm',
    );
    _buf.writeln('1 0 0 1 ${_n(-cx)} ${_n(-cy)} cm');
  }

  /// rotateAround API.
  void rotateAround(double cx, double cy, double degrees) {
    endText();
    final double rad = degrees * math.pi / 180;
    final double c = math.cos(rad);
    final double s = math.sin(rad);
    _buf.writeln('1 0 0 1 ${_n(cx)} ${_n(cy)} cm');
    _buf.writeln('${_n(c)} ${_n(s)} ${_n(-s)} ${_n(c)} 0 0 cm');
    _buf.writeln('1 0 0 1 ${_n(-cx)} ${_n(-cy)} cm');
  }

  /// roundedRect API.
  void roundedRect(double x, double y, double w, double h, double radius) {
    final double r = radius.clamp(0, w < h ? w / 2 : h / 2);
    if (r <= 0.2) {
      rect(x, y, w, h);
      return;
    }
    final double k = 0.5522847498 * r;
    moveTo(x + r, y);
    lineTo(x + w - r, y);
    curveTo(x + w - r + k, y, x + w, y + r - k, x + w, y + r);
    lineTo(x + w, y + h - r);
    curveTo(x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h);
    lineTo(x + r, y + h);
    curveTo(x + r - k, y + h, x, y + h - r + k, x, y + h - r);
    lineTo(x, y + r);
    curveTo(x, y + r - k, x + r - k, y, x + r, y);
    closePath();
  }

  /// Bar / column with rounded top corners only (square baseline).
  void roundedTopRect(double x, double y, double w, double h, double radius) {
    final double r = radius.clamp(0, w < h ? w / 2 : h / 2);
    if (r <= 0.2 || h <= r * 2) {
      rect(x, y, w, h);
      return;
    }
    final double k = 0.5522847498 * r;
    moveTo(x, y + h);
    lineTo(x, y + r);
    curveTo(x, y + r - k, x + r - k, y, x + r, y);
    lineTo(x + w - r, y);
    curveTo(x + w - r + k, y, x + w, y + r - k, x + w, y + r);
    lineTo(x + w, y + h);
    closePath();
  }

  /// ellipse API.
  void ellipse(double x, double y, double w, double h) {
    final double cx = x + w / 2;
    final double cy = y + h / 2;
    final double rx = w / 2;
    final double ry = h / 2;
    final double kx = 0.5522847498 * rx;
    final double ky = 0.5522847498 * ry;
    moveTo(cx + rx, cy);
    curveTo(cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry);
    curveTo(cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy);
    curveTo(cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry);
    curveTo(cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy);
    closePath();
  }

  /// fillAndStroke API.
  void fillAndStroke({bool evenOdd = false}) =>
      _buf.writeln(evenOdd ? 'B*' : 'B');

  /// fillRect API.
  void fillRect(double x, double y, double w, double h, String hex) {
    endText();
    setFillColor(hex);
    rect(x, y, w, h);
    fill();
  }

  /// strokeRect API.
  void strokeRect(double x, double y, double w, double h, String hex) {
    endText();
    setStrokeColor(hex);
    rect(x, y, w, h);
    stroke();
  }

  /// Draws XObject [name] at top-left ([x], [y]) in the flipped page space.
  void drawImage(String name, double x, double y, double w, double h) {
    endText();
    _buf.writeln('q');
    _buf.writeln('${_n(w)} 0 0 ${_n(-h)} ${_n(x)} ${_n(y + h)} cm');
    _buf.writeln('/$name Do');
    _buf.writeln('Q');
  }

  /// showLatin API.
  void showLatin({
    required double x,
    required double y,
    required double fontSize,
    required String text,
    required String color,
    double horizontalScale = 1,
  }) {
    beginText();
    setFillColor(color);
    _setFont('F2', fontSize);
    _buf.writeln(
      '${_n(horizontalScale, precision: 8)} 0 0 -1 ${_n(x)} ${_n(y)} Tm',
    );
    _buf.writeln('(${escapeLatin(text)}) Tj');
  }

  /// Gives an ActualText span a text position when its visible ink is an
  /// image. PDF text extractors generally skip spans with image operators only.
  void anchorActualText(double x, double y, double fontSize) {
    beginText();
    _setFont('F2', fontSize);
    _buf.writeln('3 Tr');
    _buf.writeln('1 0 0 -1 ${_n(x)} ${_n(y)} Tm');
    _buf.writeln('(x) Tj');
    _buf.writeln('0 Tr');
    endText();
  }

  /// One text showing under the current CTM, not one operator per letter.
  ///
  /// [logical] is stored as ActualText (UTF-16BE) for extraction. The explicit
  /// QudsLogicalLine hint retains Quds's whole-word watermark reconstruction;
  /// ordinary ActualText spans never replace painted glyphs. [glyphIds] is
  /// the visual-order subset TJ used by other readers.
  void showMarkedLine({
    required double x,
    required double y,
    required double fontSize,
    required String logical,
    required String color,
    required String fontName,
    List<int> glyphIds = const <int>[],
    String? visual,
  }) {
    endText();
    _buf.writeln(
      '/Span << /ActualText ${_utf16Hex(logical)} /QudsLogicalLine 1 >> BDC',
    );
    beginText();
    setFillColor(color);
    _setFont(fontName, fontSize);
    _buf.writeln('1 0 0 -1 ${_n(x)} ${_n(y)} Tm');
    if (glyphIds.isEmpty) {
      _buf.writeln('(${escapeLatin(visual ?? logical)}) Tj');
    } else {
      final String hex = glyphIds
          .map((int id) => id.toRadixString(16).padLeft(4, '0'))
          .join();
      _buf.writeln('[<$hex>] TJ');
    }
    endActualText();
  }

  /// Retains authored text while one or more following glyphs use a display
  /// substitution, for example synthetic small capitals or a ligature.
  void beginActualText(String text) {
    endText();
    _buf.writeln('/Span << /ActualText ${_utf16Hex(text)} >> BDC');
  }

  void endActualText() {
    endText();
    _buf.writeln('EMC');
  }

  static String _utf16Hex(String text) {
    final StringBuffer hex = StringBuffer('FEFF');
    for (final int unit in text.codeUnits) {
      hex.write(unit.toRadixString(16).padLeft(4, '0'));
    }
    return '<$hex>';
  }

  /// PDF literal-string body for Helvetica WinAnsi.
  ///
  /// The content stream is UTF-8-encoded as ASCII. Bytes above 0x7E must be
  /// octal escapes — stuffing the Dart character (or its UTF-8) into `(…)` is
  /// how `·` becomes `Â·` and Arabic becomes `Ø…`.
  static String escapeLatin(String value) {
    final StringBuffer out = StringBuffer();
    for (final int cp in value.runes) {
      final int? byte = PdfStd14.winAnsiByte(cp);
      if (byte == null) {
        continue;
      }
      if (byte == 0x5C) {
        out.write(r'\\');
      } else if (byte == 0x28) {
        out.write(r'\(');
      } else if (byte == 0x29) {
        out.write(r'\)');
      } else if (byte < 0x20 || byte > 0x7E) {
        out.write('\\${byte.toRadixString(8).padLeft(3, '0')}');
      } else {
        out.writeCharCode(byte);
      }
    }
    return out.toString();
  }

  /// toStream API.
  Uint8List toStream() => Uint8List.fromList(utf8.encode(_buf.toString()));

  void _setFont(String name, double size) {
    if (_fontName == name && _fontSize == size) {
      return;
    }
    _buf.writeln('/$name ${_n(size)} Tf');
    _fontName = name;
    _fontSize = size;
  }

  static String _n(double v, {int precision = 3}) =>
      v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(precision);
}
