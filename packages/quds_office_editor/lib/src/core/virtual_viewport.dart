import 'dart:math' as math;
import 'dart:ui';

/// When a document of pages takes the zoom that shows their whole width.
enum ViewportFit {
  /// Only the zoom the user chose.
  none,

  /// In a view as narrow as a phone's, until the user chooses another zoom.
  narrow,

  /// In every view, until the user chooses another zoom.
  width,
}

/// 2D axis-aligned virtualization with an overscan buffer.
class VirtualViewport {
  /// VirtualViewport API.
  VirtualViewport({
    this.overscan = 64,
    this.origin = Offset.zero,
    this.extent = Size.zero,
    this.scale = 1,
    this.fit = ViewportFit.none,
    this.clampMin = minScale,
    this.clampMax = maxScale,
  });

  /// overscan API.
  double overscan;

  /// origin API.
  Offset origin;

  /// extent API.
  Size extent;

  /// scale API.
  double scale;

  /// Whether the zoom follows the width of the view. [setScale] ends that.
  ViewportFit fit;

  /// Below this width a view is as narrow as a phone's.
  static const double narrowWidth = 600;

  /// Room on either side of the pages in a view of [width].
  static double pageGutter(double width) => width < narrowWidth ? 8 : 64;

  /// The zoom that [fit] asks for, or null to keep the present one.
  /// [pageWidth] and [available], the width without the scroll bar, are both in
  /// pixels, the former at a scale of 1.
  double? fitScale({required double pageWidth, required double available}) {
    if (fit == ViewportFit.none ||
        fit == ViewportFit.narrow && extent.width >= narrowWidth ||
        pageWidth <= 0) {
      return null;
    }
    final room = available - pageGutter(extent.width) * 2;
    return room <= 0 ? null : (room / pageWidth).clamp(clampMin, clampMax);
  }

  /// Per-viewport lower zoom bound.
  double clampMin;

  /// Per-viewport upper zoom bound.
  double clampMax;

  /// Default lower zoom bound (also the initial [clampMin]).
  static const double minScale = 0.25;

  /// Default upper zoom bound (also the initial [clampMax]).
  static const double maxScale = 4;

  /// Zooms while keeping the content under [focal] in place.
  ///
  /// [origin] is measured in scaled content pixels, so a plain scale change
  /// otherwise makes the visible position jump by the zoom ratio. Without an
  /// explicit focal point the view centre is used, matching ordinary editor
  /// zoom gestures.
  void setScale(double value, {Offset? focal}) {
    fit = ViewportFit.none;
    final double next = value.clamp(clampMin, clampMax);
    final double previous = scale;
    if (previous <= 0 || previous == next) {
      scale = next;
      return;
    }
    final Offset anchor = focal ?? Offset(extent.width / 2, extent.height / 2);
    final double factor = next / previous;
    origin = Offset(
      origin.dx * factor + anchor.dx * (factor - 1),
      origin.dy * factor + anchor.dy * (factor - 1),
    );
    scale = next;
  }

  /// Apply host zoom limits from viewer options.
  void applyZoomLimits({required double min, required double max}) {
    clampMin = min;
    clampMax = max < min ? min : max;
    scale = scale.clamp(clampMin, clampMax);
  }

  /// visible API.
  Rect get visible => Rect.fromLTWH(
    origin.dx - overscan,
    origin.dy - overscan,
    extent.width + overscan * 2,
    extent.height + overscan * 2,
  );

  /// pan API.
  void pan(Offset delta) {
    origin += delta;
  }

  /// Keeps [origin] inside the document so the user cannot scroll forever.
  void clampTo({required Size content, required Size view, double pad = 0}) {
    final double maxX = math.max(0, content.width - view.width + pad);
    final double maxY = math.max(0, content.height - view.height + pad);
    origin = Offset(origin.dx.clamp(-pad, maxX), origin.dy.clamp(-pad, maxY));
  }

  /// zoomAt API.
  void zoomAt(Offset focal, double factor) {
    origin = Offset(
      focal.dx - (focal.dx - origin.dx) * factor,
      focal.dy - (focal.dy - origin.dy) * factor,
    );
  }

  /// intersects API.
  bool intersects(Rect box) => visible.overlaps(box);

  /// Visible integer range along one axis given [sizes] starting at [start].
  (int, int) visibleSpan(List<double> sizes, double start) {
    var cursor = start;
    var first = 0;
    var last = sizes.length;
    for (int i = 0; i < sizes.length; i++) {
      if (cursor + sizes[i] >= visible.top && first == 0 && i > 0) {
        first = i;
      }
      if (cursor > visible.bottom) {
        last = i;
        break;
      }
      cursor += sizes[i];
    }
    return (math.max(0, first), math.min(sizes.length, last));
  }
}
