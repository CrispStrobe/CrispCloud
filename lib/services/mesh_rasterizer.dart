import 'dart:math' as math;
import 'dart:typed_data';

import 'mesh_preview.dart';

/// Start view: upright (Z up, as STL and 3MF define it), looking at the front
/// (-Y) from the right (+X) and from above.
const meshStartAzimuth = math.pi / 6;
const meshStartElevation = math.pi / 6;

/// What the widget needs to know about a model; the triangles stay with the
/// renderer.
class MeshInfo {
  const MeshInfo({
    required this.format,
    required this.unit,
    required this.triangleCount,
    required this.sizeX,
    required this.sizeY,
    required this.sizeZ,
    required this.startWidth,
    required this.startHeight,
  });

  final String format;

  /// Null when the file format has no unit.
  final String? unit;
  final int triangleCount;
  final double sizeX, sizeY, sizeZ;

  /// Size of the model's outline in the start view, in model units.
  final double startWidth, startHeight;

  /// Pixels per model unit that make the start view fill [fill] of the side
  /// that limits it.
  double fitScale(double width, double height, {double fill = .8}) =>
      fill * math.min(width / startWidth, height / startHeight);
}

/// One picture to draw. Lengths are in output pixels.
class MeshFrameRequest {
  const MeshFrameRequest({
    required this.width,
    required this.height,
    required this.scale,
    this.azimuth = meshStartAzimuth,
    this.elevation = meshStartElevation,
    this.offsetX = 0,
    this.offsetY = 0,
    this.smooth = false,
    this.wireframe = false,
    this.red = 128,
    this.green = 128,
    this.blue = 128,
  });

  final int width, height;
  final double scale, azimuth, elevation, offsetX, offsetY;

  /// Averages four samples per pixel, which removes the steps on slanted edges.
  final bool smooth;
  final bool wireframe;
  final int red, green, blue;
}

/// Orthographic software renderer with one depth value per sample.
///
/// Sorting whole triangles cannot hide correctly: long triangles, which flat
/// CAD faces are made of, have no single distance. This needs neither a GPU
/// interface nor a package, so it behaves the same on every platform.
class MeshRasterizer {
  MeshRasterizer._(this._points, this._normals, this._radius, this.info);

  factory MeshRasterizer(PreviewMesh mesh) {
    final p = mesh.positions;
    final low = Float64List(3)..fillRange(0, 3, double.infinity);
    final high = Float64List(3)..fillRange(0, 3, double.negativeInfinity);
    for (var i = 0; i < p.length; i++) {
      final axis = i % 3;
      if (p[i] < low[axis]) low[axis] = p[i];
      if (p[i] > high[axis]) high[axis] = p[i];
    }
    final center = [for (var i = 0; i < 3; i++) (low[i] + high[i]) / 2];

    // The turning point is moved within the start view's picture plane so that
    // the outline, not only the bounding box, is centred there.
    final view = _Axes(meshStartAzimuth, meshStartElevation);
    var left = double.infinity, right = double.negativeInfinity;
    var bottom = double.infinity, top = double.negativeInfinity;
    for (var i = 0; i < p.length; i += 3) {
      final x = p[i] - center[0],
          y = p[i + 1] - center[1],
          z = p[i + 2] - center[2];
      final h = view.horizontal(x, y), v = view.vertical(x, y, z);
      left = math.min(left, h);
      right = math.max(right, h);
      bottom = math.min(bottom, v);
      top = math.max(top, v);
    }
    final h = (left + right) / 2, v = (bottom + top) / 2;
    center[0] += view.rightX * h + view.upX * v;
    center[1] += view.rightY * h + view.upY * v;
    center[2] += view.upZ * v;

    final points = Float32List(p.length);
    final normals = Float32List(p.length ~/ 3);
    var radius = 0.0;
    var used = 0;
    for (var i = 0; i < p.length; i += 9) {
      final ux = p[i + 3] - p[i],
          uy = p[i + 4] - p[i + 1],
          uz = p[i + 5] - p[i + 2];
      final vx = p[i + 6] - p[i],
          vy = p[i + 7] - p[i + 1],
          vz = p[i + 8] - p[i + 2];
      final nx = uy * vz - uz * vy,
          ny = uz * vx - ux * vz,
          nz = ux * vy - uy * vx;
      final length = math.sqrt(nx * nx + ny * ny + nz * nz);
      if (length == 0) continue; // A line or a point covers nothing.
      normals[used * 3] = nx / length;
      normals[used * 3 + 1] = ny / length;
      normals[used * 3 + 2] = nz / length;
      for (var j = 0; j < 9; j += 3) {
        final x = p[i + j] - center[0],
            y = p[i + j + 1] - center[1],
            z = p[i + j + 2] - center[2];
        points[used * 9 + j] = x;
        points[used * 9 + j + 1] = y;
        points[used * 9 + j + 2] = z;
        radius = math.max(radius, x * x + y * y + z * z);
      }
      used++;
    }
    radius = math.sqrt(radius);
    // Keeps the scale finite for models without extent.
    final smallest = radius > 0 ? radius * 1e-3 : 1.0;
    return MeshRasterizer._(
      Float32List.sublistView(points, 0, used * 9),
      Float32List.sublistView(normals, 0, used * 3),
      radius,
      MeshInfo(
        format: mesh.format,
        unit: mesh.unit,
        triangleCount: mesh.triangleCount,
        sizeX: high[0] - low[0],
        sizeY: high[1] - low[1],
        sizeZ: high[2] - low[2],
        startWidth: math.max(right - left, smallest),
        startHeight: math.max(top - bottom, smallest),
      ),
    );
  }

  /// Corners relative to the turning point and one unit normal per triangle.
  final Float32List _points, _normals;
  final double _radius;
  final MeshInfo info;

  Float32List _depth = Float32List(0);
  Uint32List _color = Uint32List(0);
  int _width = 0, _height = 0;

  /// Premultiplied RGBA bytes, transparent where there is no model.
  Uint8List render(MeshFrameRequest request) {
    final samples = request.smooth ? 2 : 1;
    _width = request.width * samples;
    _height = request.height * samples;
    final count = _width * _height;
    if (_depth.length != count) {
      _depth = Float32List(count);
      _color = Uint32List(count);
    } else {
      _color.fillRange(0, count, 0);
    }
    _depth.fillRange(0, count, double.negativeInfinity);

    final view = _Axes(request.azimuth, request.elevation);
    final scale = request.scale * samples;
    final centerX = _width / 2 + request.offsetX * samples;
    final centerY = _height / 2 + request.offsetY * samples;
    final p = _points, n = _normals;
    // On a shared edge the side that faces the viewer wins over the one behind.
    final backBias = _radius * 1e-5;
    for (var i = 0, t = 0; i < p.length; i += 9, t += 3) {
      final x0 = p[i], y0 = p[i + 1], z0 = p[i + 2];
      final x1 = p[i + 3], y1 = p[i + 4], z1 = p[i + 5];
      final x2 = p[i + 6], y2 = p[i + 7], z2 = p[i + 8];
      var nx = view.horizontal(n[t], n[t + 1]);
      var ny = view.vertical(n[t], n[t + 1], n[t + 2]);
      var nz = view.toward(n[t], n[t + 1], n[t + 2]);
      final bias = nz < 0 ? backBias : 0.0;
      if (nz < 0) {
        nx = -nx;
        ny = -ny;
        nz = -nz;
      }
      final color = _shade(request, nx, ny, nz);
      final ax = centerX + view.horizontal(x0, y0) * scale,
          ay = centerY - view.vertical(x0, y0, z0) * scale,
          ad = view.toward(x0, y0, z0) - bias;
      final bx = centerX + view.horizontal(x1, y1) * scale,
          by = centerY - view.vertical(x1, y1, z1) * scale,
          bd = view.toward(x1, y1, z1) - bias;
      final cx = centerX + view.horizontal(x2, y2) * scale,
          cy = centerY - view.vertical(x2, y2, z2) * scale,
          cd = view.toward(x2, y2, z2) - bias;
      if (request.wireframe) {
        _line(ax, ay, ad, bx, by, bd, color);
        _line(bx, by, bd, cx, cy, cd, color);
        _line(cx, cy, cd, ax, ay, ad, color);
      } else {
        _triangle(ax, ay, ad, bx, by, bd, cx, cy, cd, color);
      }
    }
    return request.smooth
        ? _average(request.width, request.height)
        : Uint32List.fromList(_color).buffer.asUint8List();
  }

  void _triangle(
    double ax,
    double ay,
    double ad,
    double bx,
    double by,
    double bd,
    double cx,
    double cy,
    double cd,
    int color,
  ) {
    // From top to bottom. Every edge is then always evaluated from its upper
    // end, so neighbours get the same border and leave no gap between them.
    double s;
    if (by < ay) {
      s = ax;
      ax = bx;
      bx = s;
      s = ay;
      ay = by;
      by = s;
      s = ad;
      ad = bd;
      bd = s;
    }
    if (cy < by) {
      s = bx;
      bx = cx;
      cx = s;
      s = by;
      by = cy;
      cy = s;
      s = bd;
      bd = cd;
      cd = s;
      if (by < ay) {
        s = ax;
        ax = bx;
        bx = s;
        s = ay;
        ay = by;
        by = s;
        s = ad;
        ad = bd;
        bd = s;
      }
    }
    if (cy < .5 || ay > _height - .5) return;
    final firstRow = math.max(0, (ay - .5).ceil());
    final lastRow = math.min(_height - 1, (cy - .5).floor());
    if (firstRow > lastRow) return;
    final area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay);
    if (area == 0) return; // Seen exactly from the side.
    final depthX = ((bd - ad) * (cy - ay) - (cd - ad) * (by - ay)) / area;
    final depthY = ((cd - ad) * (bx - ax) - (bd - ad) * (cx - ax)) / area;
    final nearest = math.max(ad, math.max(bd, cd));
    final farthest = math.min(ad, math.min(bd, cd));
    final slopeAc = (cx - ax) / (cy - ay);
    final slopeAb = by > ay ? (bx - ax) / (by - ay) : 0.0;
    final slopeBc = cy > by ? (cx - bx) / (cy - by) : 0.0;
    final depth = _depth, colors = _color;
    for (var row = firstRow; row <= lastRow; row++) {
      final y = row + .5;
      final long = ax + (y - ay) * slopeAc;
      final short = (y < by || cy == by) && by > ay
          ? ax + (y - ay) * slopeAb
          : bx + (y - by) * slopeBc;
      // The tiny margin closes rounding gaps where an edge meets the middle of
      // another one.
      final from = math.min(long, short) - 1e-4;
      final to = math.max(long, short) + 1e-4;
      if (to < .5 || from > _width - .5) continue;
      final first = math.max(0, (from - .5).ceil());
      final last = math.min(_width - 1, (to - .5).floor());
      if (first > last) continue;
      var d = ad + (first + .5 - ax) * depthX + (y - ay) * depthY;
      final end = d + (last - first) * depthX;
      final start = row * _width;
      if (d <= nearest && d >= farthest && end <= nearest && end >= farthest) {
        for (var i = start + first; i <= start + last; i++) {
          if (d > depth[i]) {
            depth[i] = d;
            colors[i] = color;
          }
          d += depthX;
        }
      } else {
        // Nearly edge-on: the plane is too steep to leave the corners' range.
        for (var i = start + first; i <= start + last; i++) {
          final limited = d > nearest ? nearest : (d < farthest ? farthest : d);
          if (limited > depth[i]) {
            depth[i] = limited;
            colors[i] = color;
          }
          d += depthX;
        }
      }
    }
  }

  void _line(
    double ax,
    double ay,
    double ad,
    double bx,
    double by,
    double bd,
    int color,
  ) {
    final dx = bx - ax, dy = by - ay;
    final length = math.max(dx.abs(), dy.abs());
    // Only the part inside the picture is walked.
    var from = 0.0, to = 1.0;
    for (final (start, delta, limit) in [(ax, dx, _width), (ay, dy, _height)]) {
      if (delta == 0) {
        if (start < 0 || start >= limit) return;
        continue;
      }
      final enter = (0 - start) / delta, leave = (limit - start) / delta;
      from = math.max(from, math.min(enter, leave));
      to = math.min(to, math.max(enter, leave));
    }
    if (from > to) return;
    final steps = ((to - from) * length).ceil();
    for (var i = 0; i <= steps; i++) {
      final t = steps == 0 ? from : from + (to - from) * i / steps;
      final x = (ax + dx * t).floor(), y = (ay + dy * t).floor();
      if (x < 0 || y < 0 || x >= _width || y >= _height) continue;
      final at = y * _width + x;
      final d = ad + (bd - ad) * t;
      if (d > _depth[at]) {
        _depth[at] = d;
        _color[at] = color;
      }
    }
  }

  /// The mean of every block of 2 x 2 samples.
  Uint8List _average(int width, int height) {
    // Two colour channels at a time; the gaps between them take the carry.
    const mask = 0x00ff00ff;
    final output = Uint32List(width * height), colors = _color;
    for (var y = 0, at = 0, i = 0; y < height; y++, i += _width) {
      for (var x = 0; x < width; x++, at++, i += 2) {
        final a = colors[i], b = colors[i + 1];
        final c = colors[i + _width], d = colors[i + _width + 1];
        if (a == b && a == c && a == d) {
          output[at] = a;
          continue;
        }
        final low = (a & mask) + (b & mask) + (c & mask) + (d & mask);
        final high =
            ((a >> 8) & mask) +
            ((b >> 8) & mask) +
            ((c >> 8) & mask) +
            ((d >> 8) & mask);
        output[at] = ((low >> 2) & mask) | (((high >> 2) & mask) << 8);
      }
    }
    return output.buffer.asUint8List();
  }

  /// The light stands left of and above the viewer and turns with the view. It
  /// never clips to black, so all directions stay distinguishable.
  static int _shade(MeshFrameRequest request, double x, double y, double z) {
    final facing = .5 + .5 * (-.352 * x + .755 * y + .553 * z);
    final light = .25 + .75 * facing * math.sqrt(facing);
    return _pack(
      (request.red * light).round(),
      (request.green * light).round(),
      (request.blue * light).round(),
      255,
    );
  }

  // RGBA in memory order; every Flutter platform is little-endian.
  static int _pack(int r, int g, int b, int a) =>
      r | (g << 8) | (b << 16) | (a << 24);
}

/// Picture axes of a camera that turns around Z and never tilts sideways.
class _Axes {
  _Axes(double azimuth, double elevation)
    : rightX = math.cos(azimuth),
      rightY = math.sin(azimuth),
      upX = -math.sin(azimuth) * math.sin(elevation),
      upY = math.cos(azimuth) * math.sin(elevation),
      upZ = math.cos(elevation),
      towardX = math.sin(azimuth) * math.cos(elevation),
      towardY = -math.cos(azimuth) * math.cos(elevation),
      towardZ = math.sin(elevation);

  final double rightX, rightY, upX, upY, upZ, towardX, towardY, towardZ;

  double horizontal(double x, double y) => x * rightX + y * rightY;
  double vertical(double x, double y, double z) => x * upX + y * upY + z * upZ;

  /// Grows toward the viewer.
  double toward(double x, double y, double z) =>
      x * towardX + y * towardY + z * towardZ;
}
