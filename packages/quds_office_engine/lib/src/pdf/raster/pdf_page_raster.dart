import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../fonts/glyph_outlines.dart';
import '../../fonts/sfnt_parser.dart';
import '../../opc/zip/crc32.dart';
import '../../opc/zip/deflate_codec.dart';
import '../file/interp/pdf_display_list.dart';

/// A host font the rasterizer may use for text whose PDF font is not embedded
/// as TrueType outlines. [bold] and [italic] describe the face itself; the
/// rasterizer only synthesizes a style the face lacks.
final class PdfRasterFace {
  /// PdfRasterFace API.
  const PdfRasterFace(this.font, {this.bold = false, this.italic = false});

  /// A TrueType (`glyf`) face.
  final SfntFont font;

  /// The face is bold.
  final bool bold;

  /// The face is italic.
  final bool italic;
}

/// Host faces for a PDF font, most preferred first. Glyphs missing from one
/// face are looked up in the next.
typedef PdfRasterFontResolver =
    List<PdfRasterFace> Function(
      String family, {
      required bool bold,
      required bool italic,
    });

/// An opaque RGB raster of one PDF page.
final class PdfRasterImage {
  /// PdfRasterImage API.
  const PdfRasterImage({
    required this.width,
    required this.height,
    required this.rgb,
    this.imagesSkipped = 0,
    this.glyphsMissing = 0,
  });

  /// Width in pixels.
  final int width;

  /// Height in pixels.
  final int height;

  /// Packed RGB888, top row first.
  final Uint8List rgb;

  /// Images that could not be decoded and were drawn as placeholder boxes.
  final int imagesSkipped;

  /// Characters for which no face had an outline.
  final int glyphsMissing;

  /// The red, green and blue values of the pixel at ([x], [y]).
  (int, int, int) pixel(int x, int y) {
    final i = (y * width + x) * 3;
    return (rgb[i], rgb[i + 1], rgb[i + 2]);
  }

  /// Encodes the raster as a compressed 8-bit RGB PNG.
  Uint8List toPng() {
    final row = width * 3;
    final raw = Uint8List((row + 1) * height);
    for (var y = 0; y < height; y++) {
      // Filter type 0 (none); white rows compress to almost nothing.
      raw.setRange(y * (row + 1) + 1, (y + 1) * (row + 1), rgb, y * row);
    }
    final deflated = RawDeflate.deflate(raw);
    final zlib = BytesBuilder(copy: false)
      ..add(const [0x78, 0x9C])
      ..add(deflated)
      ..add(_u32(_adler32(raw)));
    final header = ByteData(13)
      ..setUint32(0, width)
      ..setUint32(4, height)
      ..setUint8(8, 8)
      ..setUint8(9, 2);
    final out = BytesBuilder(copy: false)
      ..add(const [137, 80, 78, 71, 13, 10, 26, 10]);
    _chunk(out, 'IHDR', header.buffer.asUint8List());
    _chunk(out, 'IDAT', zlib.takeBytes());
    _chunk(out, 'IEND', Uint8List(0));
    return out.takeBytes();
  }

  static Uint8List _u32(int value) =>
      (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

  static void _chunk(BytesBuilder out, String type, Uint8List data) {
    final body = Uint8List(4 + data.length)
      ..setRange(0, 4, type.codeUnits)
      ..setRange(4, 4 + data.length, data);
    out
      ..add(_u32(data.length))
      ..add(body)
      ..add(_u32(Crc32.compute(body)));
  }

  static int _adler32(Uint8List data) {
    var a = 1;
    var b = 0;
    var i = 0;
    while (i < data.length) {
      final end = math.min(i + 5552, data.length);
      for (; i < end; i++) {
        a += data[i];
        b += a;
      }
      a %= 65521;
      b %= 65521;
    }
    return (b << 16) | a;
  }
}

/// Software rasterizer for a [PdfDisplayList], without `dart:ui`.
///
/// Paths are filled with anti-aliased scanline coverage (nonzero and
/// even-odd), strokes are expanded to polygons with caps, joins and dashes,
/// clips are coverage masks kept per graphics state, images are sampled
/// bilinearly through their placement transform, and text is drawn from
/// TrueType outlines: the embedded face first, then [PdfRasterFontResolver]
/// faces. The page is painted on white in its `/Rotate` orientation.
abstract final class PdfPageRaster {
  /// The largest raster [render] produces.
  static const int maxPixels = 64 * 1024 * 1024;

  /// Pixel size of [page] at [scale] device pixels per PDF point.
  static (int, int) sizeOf(PdfDisplayList page, double scale) => (
    math.max(1, (page.page.width * scale).ceil()),
    math.max(1, (page.page.height * scale).ceil()),
  );

  /// Paints [list] at [scale] pixels per point (`dpi / 72`).
  static PdfRasterImage render(
    PdfDisplayList list, {
    double scale = 1,
    PdfRasterFontResolver? fonts,
  }) {
    if (!scale.isFinite || scale <= 0) {
      throw ArgumentError.value(scale, 'scale', 'must be positive');
    }
    final (width, height) = sizeOf(list, scale);
    if (width * height > maxPixels) {
      throw ArgumentError('The raster would be ${width}x$height pixels.');
    }
    final painter = _Painter(width, height, _deviceTransform(list, scale));
    painter.fonts = fonts;
    for (final op in list.ops) {
      painter.paint(op);
    }
    return PdfRasterImage(
      width: width,
      height: height,
      rgb: painter.rgb,
      imagesSkipped: painter.imagesSkipped,
      glyphsMissing: painter.glyphsMissing,
    );
  }

  /// Maps top-left, unrotated crop space to device pixels, turning the page
  /// clockwise by its `/Rotate` the way the viewer does.
  static _Affine _deviceTransform(PdfDisplayList list, double s) {
    final w = list.page.cropBox.width;
    final h = list.page.cropBox.height;
    final quarter = ((list.page.rotate % 360) + 360) % 360 ~/ 90;
    return switch (quarter) {
      1 => _Affine(0, s, -s, 0, h * s, 0),
      2 => _Affine(-s, 0, 0, -s, w * s, h * s),
      3 => _Affine(0, -s, s, 0, 0, w * s),
      _ => _Affine(s, 0, 0, s, 0, 0),
    };
  }
}

/// `X = a·x + c·y + e`, `Y = b·x + d·y + f`.
final class _Affine {
  const _Affine(this.a, this.b, this.c, this.d, this.e, this.f);

  final double a, b, c, d, e, f;

  double x(double px, double py) => a * px + c * py + e;
  double y(double px, double py) => b * px + d * py + f;

  /// This after [inner]: `this(inner(p))`.
  _Affine times(_Affine inner) => _Affine(
    a * inner.a + c * inner.b,
    b * inner.a + d * inner.b,
    a * inner.c + c * inner.d,
    b * inner.c + d * inner.d,
    a * inner.e + c * inner.f + e,
    b * inner.e + d * inner.f + f,
  );

  _Affine? inverse() {
    final det = a * d - b * c;
    if (det.abs() < 1e-12 || !det.isFinite) return null;
    return _Affine(
      d / det,
      -b / det,
      -c / det,
      a / det,
      (c * f - d * e) / det,
      (b * e - a * f) / det,
    );
  }
}

/// One flattened subpath in device pixels: x0, y0, x1, y1, …
final class _Poly {
  _Poly(this.closed);
  final List<double> xy = <double>[];
  bool closed;

  int get length => xy.length >> 1;

  void add(double x, double y) {
    final n = xy.length;
    if (n >= 2 && xy[n - 2] == x && xy[n - 1] == y) return;
    xy
      ..add(x)
      ..add(y);
  }
}

/// Polygon edges for one fill, kept with their winding direction.
final class _Edges {
  final List<double> top = <double>[];
  final List<double> bottom = <double>[];
  final List<double> xTop = <double>[];
  final List<double> slope = <double>[];
  final List<int> dir = <int>[];
  double minX = double.infinity;
  double minY = double.infinity;
  double maxX = double.negativeInfinity;
  double maxY = double.negativeInfinity;

  int get length => top.length;

  void edge(double x0, double y0, double x1, double y1) {
    if (!(x0.isFinite && y0.isFinite && x1.isFinite && y1.isFinite)) return;
    minX = math.min(minX, math.min(x0, x1));
    maxX = math.max(maxX, math.max(x0, x1));
    minY = math.min(minY, math.min(y0, y1));
    maxY = math.max(maxY, math.max(y0, y1));
    if (y0 == y1) return;
    if (y0 < y1) {
      top.add(y0);
      bottom.add(y1);
      xTop.add(x0);
      dir.add(1);
    } else {
      top.add(y1);
      bottom.add(y0);
      xTop.add(x1);
      dir.add(-1);
    }
    slope.add((x1 - x0) / (y1 - y0));
  }

  /// Adds [xy] as a closed polygon.
  void polygon(List<double> xy) {
    final n = xy.length >> 1;
    if (n < 2) return;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      edge(xy[2 * i], xy[2 * i + 1], xy[2 * j], xy[2 * j + 1]);
    }
  }

  /// Adds [xy] as a polygon with positive orientation, so unions of
  /// several such polygons fill correctly under the nonzero rule.
  void oriented(List<double> xy) {
    final n = xy.length >> 1;
    var area = 0.0;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      area += xy[2 * i] * xy[2 * j + 1] - xy[2 * j] * xy[2 * i + 1];
    }
    if (area >= 0) {
      polygon(xy);
      return;
    }
    final reversed = <double>[];
    for (var i = n - 1; i >= 0; i--) {
      reversed
        ..add(xy[2 * i])
        ..add(xy[2 * i + 1]);
    }
    polygon(reversed);
  }
}

/// Coverage in a device rectangle, 0 (none) to 255 (full).
final class _Mask {
  _Mask(this.x0, this.y0, this.w, this.h, this.alpha);

  _Mask.empty() : x0 = 0, y0 = 0, w = 0, h = 0, alpha = Uint8List(0);

  final int x0, y0, w, h;
  final Uint8List alpha;

  int get x1 => x0 + w;
  int get y1 => y0 + h;
  bool get isEmpty => w <= 0 || h <= 0;

  int at(int x, int y) {
    final lx = x - x0;
    final ly = y - y0;
    if (lx < 0 || ly < 0 || lx >= w || ly >= h) return 0;
    return alpha[ly * w + lx];
  }
}

final class _Face {
  _Face(
    this.font, {
    this.bold = false,
    this.italic = false,
    this.embedded = false,
  }) : decoder = GlyphOutlineDecoder(font);

  final SfntFont font;
  final GlyphOutlineDecoder decoder;
  final bool bold;
  final bool italic;
  final bool embedded;
  final Map<int, List<GlyphPathCommand>> outlines =
      <int, List<GlyphPathCommand>>{};

  List<GlyphPathCommand> outline(int glyph) =>
      outlines[glyph] ??= decoder.decode(glyph).commands;
}

final class _Painter {
  _Painter(this.width, this.height, this.device)
    : rgb = Uint8List(width * height * 3)
        ..fillRange(0, width * height * 3, 255);

  static const int _samples = 4;
  static const double _tolerance = 0.2;
  static const int _maxDashPieces = 200000;

  final int width;
  final int height;
  final _Affine device;
  final Uint8List rgb;
  PdfRasterFontResolver? fonts;
  int imagesSkipped = 0;
  int glyphsMissing = 0;

  /// Null means no clip.
  _Mask? clip;
  final List<_Mask?> _stack = <_Mask?>[];
  final Map<Uint8List, _Face?> _embedded =
      HashMap<Uint8List, _Face?>.identity();
  final Map<String, List<_Face>> _hosts = <String, List<_Face>>{};

  double get scale => math.sqrt(device.a * device.a + device.b * device.b);

  void paint(PdfPaintOp op) {
    switch (op) {
      case PdfSaveGState():
        _stack.add(clip);
      case PdfRestoreGState():
        if (_stack.isNotEmpty) clip = _stack.removeLast();
      case PdfClipPath(:final points, :final evenOdd):
        _clipTo(points, evenOdd);
      case PdfFillPath(
        :final points,
        :final color,
        :final evenOdd,
        :final blend,
      ):
        final edges = _Edges();
        for (final poly in _flatten(points, device)) {
          edges.polygon(poly.xy);
        }
        _fill(edges, evenOdd, color, blend);
      case final PdfStrokePath stroke:
        _stroke(stroke);
      case final PdfDrawText text:
        _text(text);
      case final PdfDrawImage image:
        _image(image);
    }
  }

  // ---------------------------------------------------------------- paths

  List<_Poly> _flatten(List<PdfPathVerb> verbs, _Affine t) {
    final polys = <_Poly>[];
    _Poly? current;
    var cx = 0.0;
    var cy = 0.0;
    var sx = 0.0;
    var sy = 0.0;
    _Poly start(double x, double y) {
      final poly = _Poly(false)..add(t.x(x, y), t.y(x, y));
      polys.add(poly);
      sx = x;
      sy = y;
      return poly;
    }

    for (final v in verbs) {
      switch (v.kind) {
        case PdfPathKind.move:
          current = start(v.x, v.y);
          cx = v.x;
          cy = v.y;
        case PdfPathKind.line:
          current ??= start(cx, cy);
          current.add(t.x(v.x, v.y), t.y(v.x, v.y));
          cx = v.x;
          cy = v.y;
        case PdfPathKind.cubic:
          current ??= start(cx, cy);
          _cubic(
            current,
            t.x(cx, cy),
            t.y(cx, cy),
            t.x(v.x, v.y),
            t.y(v.x, v.y),
            t.x(v.x2, v.y2),
            t.y(v.x2, v.y2),
            t.x(v.x3, v.y3),
            t.y(v.x3, v.y3),
          );
          cx = v.x3;
          cy = v.y3;
        case PdfPathKind.close:
          if (current != null) {
            current.closed = true;
            current = null;
          }
          cx = sx;
          cy = sy;
        case PdfPathKind.rect:
          start(v.x, v.y)
            ..add(t.x(v.x + v.x2, v.y), t.y(v.x + v.x2, v.y))
            ..add(t.x(v.x + v.x2, v.y + v.y2), t.y(v.x + v.x2, v.y + v.y2))
            ..add(t.x(v.x, v.y + v.y2), t.y(v.x, v.y + v.y2))
            ..closed = true;
          current = null;
          cx = v.x;
          cy = v.y;
      }
    }
    return polys;
  }

  static void _cubic(
    _Poly poly,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    final ddx = math.max((x0 - 2 * x1 + x2).abs(), (x1 - 2 * x2 + x3).abs());
    final ddy = math.max((y0 - 2 * y1 + y2).abs(), (y1 - 2 * y2 + y3).abs());
    final dd = math.sqrt(ddx * ddx + ddy * ddy);
    final steps = math.sqrt(0.75 * dd / _tolerance);
    final n = steps.isFinite ? steps.ceil().clamp(1, 128) : 1;
    for (var i = 1; i <= n; i++) {
      final t = i / n;
      final u = 1 - t;
      final a = u * u * u;
      final b = 3 * u * u * t;
      final c = 3 * u * t * t;
      final d = t * t * t;
      poly.add(
        a * x0 + b * x1 + c * x2 + d * x3,
        a * y0 + b * y1 + c * y2 + d * y3,
      );
    }
  }

  static void _quad(
    _Poly poly,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    final ddx = x0 - 2 * x1 + x2;
    final ddy = y0 - 2 * y1 + y2;
    final dd = math.sqrt(ddx * ddx + ddy * ddy);
    final steps = math.sqrt(dd / (4 * _tolerance));
    final n = steps.isFinite ? steps.ceil().clamp(1, 64) : 1;
    for (var i = 1; i <= n; i++) {
      final t = i / n;
      final u = 1 - t;
      poly.add(
        u * u * x0 + 2 * u * t * x1 + t * t * x2,
        u * u * y0 + 2 * u * t * y1 + t * t * y2,
      );
    }
  }

  // ------------------------------------------------------------- coverage

  (int, int, int, int) get _clipBounds {
    final c = clip;
    if (c == null) return (0, 0, width, height);
    return (c.x0, c.y0, c.x1, c.y1);
  }

  _Mask _rasterize(_Edges edges, bool evenOdd) {
    if (edges.length == 0) return _Mask.empty();
    final (cx0, cy0, cx1, cy1) = _clipBounds;
    final x0 = math.max(cx0, edges.minX.floor());
    final y0 = math.max(cy0, edges.minY.floor());
    final x1 = math.min(cx1, edges.maxX.ceil());
    final y1 = math.min(cy1, edges.maxY.ceil());
    if (x1 <= x0 || y1 <= y0) return _Mask.empty();
    final w = x1 - x0;
    final h = y1 - y0;
    final alpha = Uint8List(w * h);
    final n = edges.length;
    final order = List<int>.generate(n, (i) => i)
      ..sort((p, q) => edges.top[p].compareTo(edges.top[q]));
    final active = <int>[];
    var next = 0;
    final cover = Float64List(w + 1);
    final run = Float64List(w + 2);
    var xs = Float64List(16);
    var ds = Int32List(16);
    const weight = 1.0 / _samples;
    final top = edges.top;
    final bottom = edges.bottom;
    final xTop = edges.xTop;
    final slope = edges.slope;
    final dir = edges.dir;

    void span(double a, double b) {
      final la = (a < x0 ? x0.toDouble() : a) - x0;
      final lb = (b > x1 ? x1.toDouble() : b) - x0;
      if (lb <= la) return;
      final ia = la.floor();
      final ib = lb.floor();
      if (ia == ib) {
        cover[ia] += (lb - la) * weight;
        return;
      }
      cover[ia] += (ia + 1 - la) * weight;
      run[ia + 1] += weight;
      run[ib] -= weight;
      if (ib < w) cover[ib] += (lb - ib) * weight;
    }

    for (var row = 0; row < h; row++) {
      final py = y0 + row;
      var touched = false;
      for (var s = 0; s < _samples; s++) {
        final sy = py + (s + 0.5) * weight;
        while (next < n && top[order[next]] <= sy) {
          active.add(order[next++]);
        }
        var count = 0;
        var k = 0;
        while (k < active.length) {
          final e = active[k];
          if (bottom[e] <= sy) {
            active[k] = active.last;
            active.removeLast();
            continue;
          }
          k++;
          if (count == xs.length) {
            xs = Float64List(count * 2)..setRange(0, count, xs);
            ds = Int32List(count * 2)..setRange(0, count, ds);
          }
          // Insertion sort while collecting: crossings per line are few.
          final x = xTop[e] + (sy - top[e]) * slope[e];
          var j = count++;
          while (j > 0 && xs[j - 1] > x) {
            xs[j] = xs[j - 1];
            ds[j] = ds[j - 1];
            j--;
          }
          xs[j] = x;
          ds[j] = dir[e];
        }
        if (count < 2) continue;
        var winding = 0;
        var start = 0.0;
        for (var i = 0; i < count; i++) {
          final was = evenOdd ? winding & 1 != 0 : winding != 0;
          winding += ds[i];
          final now = evenOdd ? winding & 1 != 0 : winding != 0;
          if (!was && now) {
            start = xs[i];
          } else if (was && !now) {
            span(start, xs[i]);
            touched = true;
          }
        }
      }
      if (!touched) continue;
      var acc = 0.0;
      final base = row * w;
      for (var i = 0; i < w; i++) {
        acc += run[i];
        final v = cover[i] + acc;
        alpha[base + i] = v >= 0.998
            ? 255
            : v <= 0
            ? 0
            : (v * 255 + 0.5).toInt();
        cover[i] = 0;
        run[i] = 0;
      }
      cover[w] = 0;
      run[w] = 0;
      run[w + 1] = 0;
      if (next >= n && active.isEmpty) break;
    }
    return _Mask(x0, y0, w, h, alpha);
  }

  void _clipTo(List<PdfPathVerb> points, bool evenOdd) {
    final edges = _Edges();
    for (final poly in _flatten(points, device)) {
      edges.polygon(poly.xy);
    }
    final mask = _rasterize(edges, evenOdd);
    final previous = clip;
    if (previous != null && !mask.isEmpty) {
      for (var y = 0; y < mask.h; y++) {
        for (var x = 0; x < mask.w; x++) {
          final i = y * mask.w + x;
          final a = mask.alpha[i];
          if (a == 0) continue;
          final b = previous.at(mask.x0 + x, mask.y0 + y);
          mask.alpha[i] = (a * b + 127) ~/ 255;
        }
      }
    }
    clip = mask;
  }

  void _fill(
    _Edges edges,
    bool evenOdd,
    int color,
    PdfBlendMode blend, {
    double alphaScale = 1,
  }) {
    final ca = (((color >>> 24) & 0xff) * alphaScale).round().clamp(0, 255);
    if (ca == 0) return;
    final mask = _rasterize(edges, evenOdd);
    if (mask.isEmpty) return;
    final r = (color >> 16) & 0xff;
    final g = (color >> 8) & 0xff;
    final b = color & 0xff;
    final c = clip;
    for (var y = 0; y < mask.h; y++) {
      final py = mask.y0 + y;
      final base = y * mask.w;
      for (var x = 0; x < mask.w; x++) {
        var a = mask.alpha[base + x];
        if (a == 0) continue;
        final px = mask.x0 + x;
        if (c != null) {
          a = (a * c.at(px, py) + 127) ~/ 255;
          if (a == 0) continue;
        }
        if (ca != 255) a = (a * ca + 127) ~/ 255;
        _blend((py * width + px) * 3, r, g, b, a, blend);
      }
    }
  }

  void _blend(int i, int r, int g, int b, int a, PdfBlendMode mode) {
    if (a == 0) return;
    final dr = rgb[i];
    final dg = rgb[i + 1];
    final db = rgb[i + 2];
    var sr = r;
    var sg = g;
    var sb = b;
    switch (mode) {
      case PdfBlendMode.multiply:
        sr = (r * dr + 127) ~/ 255;
        sg = (g * dg + 127) ~/ 255;
        sb = (b * db + 127) ~/ 255;
      case PdfBlendMode.screen:
        sr = r + dr - (r * dr + 127) ~/ 255;
        sg = g + dg - (g * dg + 127) ~/ 255;
        sb = b + db - (b * db + 127) ~/ 255;
      case PdfBlendMode.normal:
        break;
    }
    if (a == 255) {
      rgb[i] = sr;
      rgb[i + 1] = sg;
      rgb[i + 2] = sb;
      return;
    }
    final ia = 255 - a;
    rgb[i] = (sr * a + dr * ia + 127) ~/ 255;
    rgb[i + 1] = (sg * a + dg * ia + 127) ~/ 255;
    rgb[i + 2] = (sb * a + db * ia + 127) ~/ 255;
  }

  // -------------------------------------------------------------- strokes

  void _stroke(PdfStrokePath op) {
    final s = scale;
    var lineWidth = (op.width <= 0 ? 1 : op.width) * s;
    var alphaScale = 1.0;
    if (lineWidth < 1) {
      // Thinner than a pixel: keep one pixel and fade instead of dropping out.
      alphaScale = math.max(0.25, lineWidth);
      lineWidth = 1;
    }
    var polys = _flatten(op.points, device);
    if (op.dash.isNotEmpty) {
      polys = _dash(polys, [for (final d in op.dash) d * s], op.dashPhase * s);
    }
    final edges = _Edges();
    final hw = lineWidth / 2;
    final miter = op.miter <= 0 ? 4.0 : op.miter;
    for (final poly in polys) {
      _strokePoly(edges, poly, hw, op.cap, op.join, miter);
    }
    _fill(edges, false, op.color, op.blend, alphaScale: alphaScale);
  }

  List<_Poly> _dash(List<_Poly> polys, List<double> dash, double phase) {
    final pattern = [for (final d in dash) d <= 0 ? 0.01 : d];
    final total = pattern.fold<double>(0, (a, b) => a + b);
    if (!total.isFinite || total <= 0) return polys;
    final out = <_Poly>[];
    for (final poly in polys) {
      final xy = poly.xy;
      final n = poly.length;
      if (n < 2) continue;
      var index = 0;
      var on = true;
      var left = pattern[0];
      var skip = phase % total;
      if (skip < 0) skip += total;
      while (skip > 0) {
        if (skip >= left) {
          skip -= left;
          index = (index + 1) % pattern.length;
          on = !on;
          left = pattern[index];
        } else {
          left -= skip;
          skip = 0;
        }
      }
      _Poly? piece = on ? (_Poly(false)..add(xy[0], xy[1])) : null;
      if (piece != null) out.add(piece);
      final segments = poly.closed ? n : n - 1;
      for (var i = 0; i < segments; i++) {
        final j = (i + 1) % n;
        var ax = xy[2 * i];
        var ay = xy[2 * i + 1];
        final bx = xy[2 * j];
        final by = xy[2 * j + 1];
        var len = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
        if (len == 0) continue;
        final ux = (bx - ax) / len;
        final uy = (by - ay) / len;
        while (len > left) {
          ax += ux * left;
          ay += uy * left;
          len -= left;
          if (on) {
            piece!.add(ax, ay);
            piece = null;
          } else {
            piece = _Poly(false)..add(ax, ay);
            out.add(piece);
            if (out.length > _maxDashPieces) return polys;
          }
          on = !on;
          index = (index + 1) % pattern.length;
          left = pattern[index];
        }
        left -= len;
        if (on) piece!.add(bx, by);
      }
    }
    return out;
  }

  void _strokePoly(
    _Edges edges,
    _Poly poly,
    double hw,
    int cap,
    int join,
    double miterLimit,
  ) {
    final xy = poly.xy;
    var n = poly.length;
    if (poly.closed &&
        n > 2 &&
        xy[0] == xy[2 * n - 2] &&
        xy[1] == xy[2 * n - 1]) {
      n--;
    }
    if (n == 0) return;
    if (n == 1) {
      if (cap == 1) _circle(edges, xy[0], xy[1], hw);
      if (cap == 2) {
        edges.oriented([
          xy[0] - hw, xy[1] - hw, xy[0] + hw, xy[1] - hw, //
          xy[0] + hw, xy[1] + hw, xy[0] - hw, xy[1] + hw,
        ]);
      }
      return;
    }
    final closed = poly.closed && n > 2;
    final segments = closed ? n : n - 1;
    for (var i = 0; i < segments; i++) {
      final j = (i + 1) % n;
      final ax = xy[2 * i];
      final ay = xy[2 * i + 1];
      final bx = xy[2 * j];
      final by = xy[2 * j + 1];
      final len = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
      if (len == 0) continue;
      final nx = -(by - ay) / len * hw;
      final ny = (bx - ax) / len * hw;
      edges.oriented([
        ax + nx, ay + ny, bx + nx, by + ny, //
        bx - nx, by - ny, ax - nx, ay - ny,
      ]);
    }
    // Joins at every vertex where two segments meet.
    final first = closed ? 0 : 1;
    final last = closed ? n : n - 1;
    for (var i = first; i < last; i++) {
      final p = (i - 1 + n) % n;
      final q = (i + 1) % n;
      _join(
        edges,
        xy[2 * p],
        xy[2 * p + 1],
        xy[2 * i],
        xy[2 * i + 1],
        xy[2 * q],
        xy[2 * q + 1],
        hw,
        join,
        miterLimit,
      );
    }
    if (closed) return;
    if (cap == 1) {
      _circle(edges, xy[0], xy[1], hw);
      _circle(edges, xy[2 * n - 2], xy[2 * n - 1], hw);
    } else if (cap == 2) {
      _squareCap(edges, xy[2], xy[3], xy[0], xy[1], hw);
      _squareCap(
        edges,
        xy[2 * n - 4],
        xy[2 * n - 3],
        xy[2 * n - 2],
        xy[2 * n - 1],
        hw,
      );
    }
  }

  /// Extends the segment from ([fx], [fy]) beyond its end ([ex], [ey]).
  static void _squareCap(
    _Edges edges,
    double fx,
    double fy,
    double ex,
    double ey,
    double hw,
  ) {
    final len = math.sqrt((ex - fx) * (ex - fx) + (ey - fy) * (ey - fy));
    if (len == 0) return;
    final ux = (ex - fx) / len * hw;
    final uy = (ey - fy) / len * hw;
    edges.oriented([
      ex - uy, ey + ux, ex + ux - uy, ey + uy + ux, //
      ex + ux + uy, ey + uy - ux, ex + uy, ey - ux,
    ]);
  }

  static void _join(
    _Edges edges,
    double ax,
    double ay,
    double vx,
    double vy,
    double bx,
    double by,
    double hw,
    int join,
    double miterLimit,
  ) {
    final l0 = math.sqrt((vx - ax) * (vx - ax) + (vy - ay) * (vy - ay));
    final l1 = math.sqrt((bx - vx) * (bx - vx) + (by - vy) * (by - vy));
    if (l0 == 0 || l1 == 0) return;
    final d0x = (vx - ax) / l0;
    final d0y = (vy - ay) / l0;
    final d1x = (bx - vx) / l1;
    final d1y = (by - vy) / l1;
    final dot = d0x * d1x + d0y * d1y;
    final n0x = -d0y;
    final n0y = d0x;
    final n1x = -d1y;
    final n1y = d1x;
    // The outer side is where the offset of the incoming segment points
    // against the outgoing direction.
    final side = n0x * d1x + n0y * d1y > 0 ? -1.0 : 1.0;
    final p0x = vx + side * n0x * hw;
    final p0y = vy + side * n0y * hw;
    final p1x = vx + side * n1x * hw;
    final p1y = vy + side * n1y * hw;
    if (join == 1 && dot < 0.98) {
      _circle(edges, vx, vy, hw);
      return;
    }
    final half = math.sqrt(math.max(0, (1 + dot) / 2));
    if (join == 0 && half > 1e-6 && 1 / half <= miterLimit) {
      var mx = n0x + n1x;
      var my = n0y + n1y;
      final ml = math.sqrt(mx * mx + my * my);
      if (ml > 1e-9) {
        mx = mx / ml * side * hw / half;
        my = my / ml * side * hw / half;
        edges.oriented([vx, vy, p0x, p0y, vx + mx, vy + my, p1x, p1y]);
        return;
      }
    }
    edges.oriented([vx, vy, p0x, p0y, p1x, p1y]);
  }

  static void _circle(_Edges edges, double cx, double cy, double r) {
    final n = (r * 4).ceil().clamp(8, 64);
    final xy = <double>[];
    for (var i = 0; i < n; i++) {
      final t = 2 * math.pi * i / n;
      xy
        ..add(cx + r * math.cos(t))
        ..add(cy + r * math.sin(t));
    }
    edges.oriented(xy);
  }

  // ----------------------------------------------------------------- text

  _Face? _embeddedFace(Uint8List? bytes) {
    if (bytes == null || bytes.length < 16) return null;
    return _embedded.putIfAbsent(bytes, () {
      try {
        final font = SfntFont.parse(bytes);
        if (!font.hasTable('glyf') || font.unitsPerEm <= 0) return null;
        return _Face(font, embedded: true);
      } on Object {
        return null;
      }
    });
  }

  List<_Face> _hostFaces(String family, bool bold, bool italic) {
    final resolve = fonts;
    if (resolve == null) return const <_Face>[];
    return _hosts.putIfAbsent('$family\u0000$bold\u0000$italic', () {
      try {
        return [
          for (final face in resolve(family, bold: bold, italic: italic))
            if (face.font.hasTable('glyf') && face.font.unitsPerEm > 0)
              _Face(face.font, bold: face.bold, italic: face.italic),
        ];
      } on Object {
        return const <_Face>[];
      }
    });
  }

  void _text(PdfDrawText op) {
    if (op.text.isEmpty || op.size <= 0 || !op.size.isFinite) return;
    final embedded = _embeddedFace(op.fontBytes);
    // A rotated op carries one logical string; the viewer draws it with the
    // host face. Upright ops use the embedded face first, like the viewer.
    final faces = <_Face>[
      if (embedded != null && op.angle.abs() <= 0.01) embedded,
      ..._hostFaces(op.fontFamily, op.bold, op.italic),
    ];
    if (faces.isEmpty) {
      glyphsMissing += op.text.runes.length;
      return;
    }
    final cos = math.cos(op.angle);
    final sin = math.sin(op.angle);
    // (x, y) is the top-left of the em box; the baseline is one size below
    // it, perpendicular to the (screen-space) baseline direction.
    final bx = op.x - op.size * sin;
    final by = op.y + op.size * cos;
    final edges = _Edges();
    var pen = 0.0;
    final glyph = op.embeddedGlyph;
    final codes = glyph != null && embedded != null && faces.first == embedded
        ? glyph.runes.toList()
        : op.text.runes.toList();
    for (final code in codes) {
      _Face? face;
      var id = 0;
      for (final candidate in faces) {
        id = candidate.font.cmap.glyphId(code, allowSymbolByte: true);
        if (id != 0) {
          face = candidate;
          break;
        }
      }
      if (face == null) {
        if (code > 0x20) glyphsMissing++;
        pen += op.size * 0.5;
        continue;
      }
      final k = op.size / face.font.unitsPerEm;
      final shear = !face.embedded && op.italic && !face.italic ? 0.2 : 0.0;
      final bold = !face.embedded && op.bold && !face.bold;
      final page = _Affine(
        k * cos,
        k * sin,
        k * (sin + shear * cos),
        k * (shear * sin - cos),
        bx + pen * cos,
        by + pen * sin,
      );
      final t = device.times(page);
      _glyph(edges, face.outline(id), t);
      if (bold) {
        final dx = face.font.unitsPerEm * 0.04;
        _glyph(edges, face.outline(id), t.times(_Affine(1, 0, 0, 1, dx, 0)));
      }
      pen += face.font.advanceWidth(id) * k;
    }
    _fill(edges, false, op.color, PdfBlendMode.normal);
  }

  static void _glyph(_Edges edges, List<GlyphPathCommand> commands, _Affine t) {
    _Poly? poly;
    var cx = 0.0;
    var cy = 0.0;
    void finish() {
      if (poly != null) edges.polygon(poly!.xy);
      poly = null;
    }

    for (final c in commands) {
      switch (c.op) {
        case GlyphPathOp.move:
          finish();
          cx = t.x(c.x, c.y);
          cy = t.y(c.x, c.y);
          poly = _Poly(true)..add(cx, cy);
        case GlyphPathOp.line:
          cx = t.x(c.x, c.y);
          cy = t.y(c.x, c.y);
          (poly ??= _Poly(true)..add(cx, cy)).add(cx, cy);
        case GlyphPathOp.quad:
          final ex = t.x(c.x, c.y);
          final ey = t.y(c.x, c.y);
          final p = poly ??= _Poly(true)..add(cx, cy);
          _quad(p, cx, cy, t.x(c.cx, c.cy), t.y(c.cx, c.cy), ex, ey);
          cx = ex;
          cy = ey;
        case GlyphPathOp.close:
          finish();
      }
    }
    finish();
  }

  // --------------------------------------------------------------- images

  void _image(PdfDrawImage op) {
    final placement = switch (op.transform) {
      null => _Affine(op.width, 0, 0, op.height, op.x, op.y),
      final t => _Affine(t.a, t.b, t.c, t.d, t.tx, t.ty),
    };
    var pixels = op.bytes;
    var pw = op.pixelWidth;
    var ph = op.pixelHeight;
    var channels = op.hasAlpha ? 4 : 3;
    if (!op.placeholder && op.jpeg && pixels.isNotEmpty) {
      try {
        final decoded = img.decodeJpg(pixels);
        if (decoded != null) {
          final rgba = decoded.convert(
            numChannels: 4,
            format: img.Format.uint8,
          );
          pixels = rgba.getBytes(order: img.ChannelOrder.rgba);
          pw = decoded.width;
          ph = decoded.height;
          channels = 4;
        } else {
          pixels = Uint8List(0);
        }
      } on Object {
        pixels = Uint8List(0);
      }
    }
    if (op.placeholder ||
        pw < 1 ||
        ph < 1 ||
        pixels.length < pw * ph * channels) {
      _placeholder(placement);
      return;
    }
    final t = device.times(placement);
    final inverse = t.inverse();
    if (inverse == null) return;
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final (u, v) in const [
      (0.0, 0.0),
      (1.0, 0.0),
      (0.0, 1.0),
      (1.0, 1.0),
    ]) {
      final x = t.x(u, v);
      final y = t.y(u, v);
      minX = math.min(minX, x);
      maxX = math.max(maxX, x);
      minY = math.min(minY, y);
      maxY = math.max(maxY, y);
    }
    final (cx0, cy0, cx1, cy1) = _clipBounds;
    final x0 = math.max(cx0, minX.floor());
    final y0 = math.max(cy0, minY.floor());
    final x1 = math.min(cx1, maxX.ceil());
    final y1 = math.min(cy1, maxY.ceil());
    final c = clip;
    for (var py = y0; py < y1; py++) {
      for (var px = x0; px < x1; px++) {
        final dx = px + 0.5;
        final dy = py + 0.5;
        final u = inverse.x(dx, dy);
        final v = inverse.y(dx, dy);
        if (u < 0 || v < 0 || u >= 1 || v >= 1) continue;
        var clipAlpha = 255;
        if (c != null) {
          clipAlpha = c.at(px, py);
          if (clipAlpha == 0) continue;
        }
        // Bilinear sample at the source pixel centers.
        final sx = (u * pw - 0.5).clamp(0.0, pw - 1.0);
        final sy = (v * ph - 0.5).clamp(0.0, ph - 1.0);
        final ix = sx.floor();
        final iy = sy.floor();
        final fx = sx - ix;
        final fy = sy - iy;
        final ix1 = math.min(ix + 1, pw - 1);
        final iy1 = math.min(iy + 1, ph - 1);
        final i00 = (iy * pw + ix) * channels;
        final i10 = (iy * pw + ix1) * channels;
        final i01 = (iy1 * pw + ix) * channels;
        final i11 = (iy1 * pw + ix1) * channels;
        int sample(int k) =>
            (pixels[i00 + k] * (1 - fx) * (1 - fy) +
                    pixels[i10 + k] * fx * (1 - fy) +
                    pixels[i01 + k] * (1 - fx) * fy +
                    pixels[i11 + k] * fx * fy)
                .round();
        var a = channels == 4 ? sample(3) : 255;
        if (clipAlpha != 255) a = (a * clipAlpha + 127) ~/ 255;
        _blend(
          (py * width + px) * 3,
          sample(0),
          sample(1),
          sample(2),
          a,
          op.blend,
        );
      }
    }
  }

  void _placeholder(_Affine placement) {
    imagesSkipped++;
    final t = device.times(placement);
    final box = [
      t.x(0, 0),
      t.y(0, 0),
      t.x(1, 0),
      t.y(1, 0),
      t.x(1, 1),
      t.y(1, 1),
      t.x(0, 1),
      t.y(0, 1),
    ];
    _fill(_Edges()..oriented(box), false, 0xFFE0E4EA, PdfBlendMode.normal);
    final border = _Edges();
    _strokePoly(border, _Poly(true)..xy.addAll(box), 0.5, 0, 0, 10);
    _fill(border, false, 0xFF7A8494, PdfBlendMode.normal);
  }
}
