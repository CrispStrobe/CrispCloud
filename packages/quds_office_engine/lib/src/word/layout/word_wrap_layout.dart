part of 'word_layout.dart';

/// One available horizontal interval at the requested line's page position.
typedef _WrapBand = ({double left, double width, double y});
typedef _WrapInterval = ({double left, double right});

typedef _WrapPoint = ({double x, double y});
typedef _PictureWrapGeometry = ({
  List<_WrapPoint>? contour,
  double left,
  double top,
  double right,
  double bottom,
});

_PictureWrapGeometry? _pictureWrapGeometry(LaidOutBox box) {
  final picture = box.frame == null ? box.visual?.picture : null;
  if (picture == null) return null;
  final contourMode =
      picture.wrap == PictureWrap.tight || picture.wrap == PictureWrap.through;
  final outline = contourMode ? picture.wrapOutline?.points : null;
  // Bound layout cost for complex imported outlines, keeping the DOCX data.
  final hasOutline =
      outline != null && outline.length >= 3 && outline.length <= 256;
  final angle = picture.rotationDeg % 360;
  final rotated = angle.isFinite && angle.abs() > 0.05;
  if (!hasOutline && !rotated) return null;
  const extent = PictureWrapOutline.extent;
  final points = hasOutline
      ? outline
      : const <PictureWrapPoint>[
          (x: 0, y: 0),
          (x: extent, y: 0),
          (x: extent, y: extent),
          (x: 0, y: extent),
        ];
  final radians = rotated ? angle * math.pi / 180 : 0.0;
  final cos = math.cos(radians);
  final sin = math.sin(radians);
  final cx = box.width / 2;
  final cy = box.height / 2;
  final sx = (picture.flipH ? -1 : 1) * box.width / extent;
  final sy = (picture.flipV ? -1 : 1) * box.height / extent;
  final result = <_WrapPoint>[];
  var left = double.infinity;
  var right = double.negativeInfinity;
  var top = double.infinity;
  var bottom = double.negativeInfinity;
  for (final point in points) {
    final x = (point.x - extent / 2) * sx;
    final y = (point.y - extent / 2) * sy;
    final px = cx + x * cos - y * sin;
    final py = cy + x * sin + y * cos;
    result.add((x: px, y: py));
    left = math.min(left, px);
    right = math.max(right, px);
    top = math.min(top, py);
    bottom = math.max(bottom, py);
  }
  return (
    contour: contourMode ? result : null,
    left: left,
    top: top,
    right: right,
    bottom: bottom,
  );
}

/// Project a simple polygon onto the line's horizontal axis. Between
/// consecutive vertex heights its crossings stay ordered, so the two ends of
/// each intersected slab bound the space used anywhere in the line.
List<_WrapInterval> _pictureOutlineBands(
  List<_WrapPoint> points,
  double top,
  double bottom,
) {
  final levels = {
    top,
    bottom,
    for (final point in points)
      if (point.y > top && point.y < bottom) point.y,
  }.toList()..sort();
  final bands = <_WrapInterval>[];
  for (var level = 1; level < levels.length; level++) {
    final upper = levels[level - 1];
    final lower = levels[level];
    final middle = (upper + lower) / 2;
    final crossings = <({double upper, double lower})>[];
    var start = points.last;
    for (final end in points) {
      if ((start.y > middle) != (end.y > middle)) {
        final slope = (end.x - start.x) / (end.y - start.y);
        crossings.add((
          upper: start.x + (upper - start.y) * slope,
          lower: start.x + (lower - start.y) * slope,
        ));
      }
      start = end;
    }
    crossings.sort((a, b) => (a.upper + a.lower).compareTo(b.upper + b.lower));
    for (var i = 1; i < crossings.length; i += 2) {
      final a = crossings[i - 1];
      final b = crossings[i];
      bands.add((
        left: math.min(a.upper, a.lower),
        right: math.max(b.upper, b.lower),
      ));
    }
  }
  return bands;
}

List<_WrapInterval> _excludeWrapInterval(
  List<_WrapInterval> intervals,
  _WrapInterval excluded,
) {
  final remaining = <_WrapInterval>[];
  for (final interval in intervals) {
    if (excluded.left >= interval.right || excluded.right <= interval.left) {
      remaining.add(interval);
      continue;
    }
    if (excluded.left > interval.left) {
      remaining.add((left: interval.left, right: excluded.left));
    }
    if (excluded.right < interval.right) {
      remaining.add((left: excluded.right, right: interval.right));
    }
  }
  return remaining;
}

bool _wrapsPicture(OfficeVisual? visual) =>
    visual != null &&
    visual.isPicture &&
    switch (visual.picture.wrap) {
      PictureWrap.square || PictureWrap.tight || PictureWrap.through => true,
      _ => false,
    };

bool _excludesWordText(LaidOutBox box) =>
    (box.frame != null && box.frame!.wrap != WmlFrameWrap.none) ||
    _wrapsPicture(box.visual) ||
    _floatingPictureTopBottom(box);

bool _floatingPictureTopBottom(LaidOutBox box) =>
    box.visual?.picture.wrap == PictureWrap.topAndBottom &&
    (box.isParagraphAnchoredPicture ||
        box.visual?.picture.hasFixedVerticalReference == true);

double _wrapExclusionTop(LaidOutBox box) {
  final picture = box.frame == null ? box.visual?.picture : null;
  return box.y + (box._wrapGeometry?.top ?? 0) - (picture?.wrapDistT ?? 0);
}

/// Exclude already anchored frames and pictures from subsequent body flow.
///
/// Square wrap uses the widest remaining interval (direction breaks ties).
/// Top/bottom wrap excludes the whole intersected column. When no interval can
/// fit, advance to the nearest frame bottom and retry; page/column movement is
/// still handled by the normal paragraph flow and clears old page exclusions.
_WrapBand _frameWrapBand(
  List<LaidOutBox> frames, {
  required double left,
  required double width,
  required double y,
  required double height,
  required bool rightToLeft,
  double minimumWidth = 12,
  bool enforceWrapSide = false,
  _WrapInterval? unwrappedArea,
}) {
  final right = left + width;
  final referenceLeft = unwrappedArea?.left ?? left;
  final referenceRight = unwrappedArea?.right ?? right;
  var top = y;
  while (true) {
    List<_WrapInterval>? intervals;
    var nextBottom = double.infinity;
    for (final box in frames) {
      if (!_excludesWordText(box) || box.width <= 0 || box.height <= 0) {
        continue;
      }
      final picture = box.frame == null ? box.visual?.picture : null;
      final distanceLeft = picture?.wrapDistL ?? 0;
      final distanceRight = picture?.wrapDistR ?? 0;
      final distanceTop = picture?.wrapDistT ?? 0;
      final distanceBottom = picture?.wrapDistB ?? 0;
      final geometry = box._wrapGeometry;
      final contour = geometry?.contour;
      final boxTop = box.y + (geometry?.top ?? 0) - distanceTop;
      final boxBottom =
          box.y + (geometry?.bottom ?? box.height) + distanceBottom;
      if (boxBottom <= top + 0.001 || boxTop >= top + height - 0.001) {
        continue;
      }

      if (box.frame?.wrap == WmlFrameWrap.topBottom ||
          _floatingPictureTopBottom(box)) {
        final boxLeft = box.x + (geometry?.left ?? 0);
        final boxRight = box.x + (geometry?.right ?? box.width);
        if (boxRight > referenceLeft + 0.001 &&
            boxLeft < referenceRight - 0.001) {
          intervals = const [];
          nextBottom = math.min(nextBottom, boxBottom);
        }
        continue;
      }
      var contourLeft = box.x + (geometry?.left ?? 0) - distanceLeft;
      var contourRight = box.x + (geometry?.right ?? box.width) + distanceRight;
      List<_WrapInterval>? occupied;
      if (contour != null) {
        final projected = _pictureOutlineBands(
          contour,
          top - box.y - distanceBottom,
          top + height - box.y + distanceTop,
        );
        if (projected.isEmpty) continue;
        occupied = [
          for (final band in projected)
            (
              left: box.x + band.left - distanceLeft,
              right: box.x + band.right + distanceRight,
            ),
        ];
        contourLeft = occupied.map((band) => band.left).reduce(math.min);
        contourRight = occupied.map((band) => band.right).reduce(math.max);
      }
      final side = picture?.wrapSide ?? PictureWrapSide.bothSides;
      if (side == PictureWrapSide.largest &&
          (contourRight <= referenceLeft || contourLeft >= referenceRight)) {
        continue;
      }
      final useLeft =
          side == PictureWrapSide.left ||
          side == PictureWrapSide.largest &&
              contourLeft - referenceLeft >= referenceRight - contourRight;
      final useRight =
          side == PictureWrapSide.right ||
          side == PictureWrapSide.largest && !useLeft;
      // A committed band can be narrower than the text area used to pick
      // the wrapping side. A picture outside the band can still forbid it.
      if ((contourRight <= left && (!enforceWrapSide || !useLeft)) ||
          (contourLeft >= right && (!enforceWrapSide || !useRight))) {
        continue;
      }
      nextBottom = math.min(nextBottom, boxBottom);
      var remaining = intervals ?? [(left: left, right: right)];
      if (occupied != null &&
          picture?.wrap == PictureWrap.through &&
          !useLeft &&
          !useRight) {
        for (final band in occupied) {
          remaining = _excludeWrapInterval(remaining, band);
        }
      } else {
        remaining = _excludeWrapInterval(remaining, (
          left: useRight ? left : contourLeft,
          right: useLeft ? right : contourRight,
        ));
      }
      intervals = remaining;
    }
    if (intervals == null) return (left: left, width: width, y: top);
    _WrapInterval? widest;
    var widestWidth = 0.0;
    for (final interval in intervals) {
      final intervalWidth = interval.right - interval.left;
      if (widest == null ||
          intervalWidth > widestWidth ||
          intervalWidth == widestWidth &&
              (rightToLeft
                  ? interval.left > widest.left
                  : interval.left < widest.left)) {
        widest = interval;
        widestWidth = intervalWidth;
      }
    }
    if (widest != null && widestWidth >= minimumWidth - 0.001) {
      return (left: widest.left, width: widestWidth, y: top);
    }
    if (!nextBottom.isFinite) return (left: left, width: width, y: top);
    top = nextBottom;
  }
}
