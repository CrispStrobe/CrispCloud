import 'dart:math' as math;
import 'dart:ui';

import 'package:quds_office_engine/pdf_file.dart';

/// Shared page-stack metrics for the PDF canvas, thumbs, and [goToPage].
abstract final class PdfPageLayout {
  /// Gap between pages (device pixels).
  static const double gap = 24;

  /// Side inset when the view is wider than the paper.
  static const double gutter = 36;

  /// Overlay scrollbar thickness.
  static const double scrollBar = 14;

  /// CSS pixels per PDF point (same as the Word canvas).
  static const double pointsToPixels = 96 / 72;

  /// viewScale API.
  static double viewScale(double scale) => scale * pointsToPixels;

  /// Position a page along the cross-axis, matching how the canvas paints it.
  static double crossStart(
    double pageLength,
    double viewLength, {
    required double inset,
    required bool showScrollIndicators,
  }) {
    final double usable = viewLength - (showScrollIndicators ? scrollBar : 0);
    return usable > pageLength + inset * 2 ? (usable - pageLength) / 2 : inset;
  }

  /// Map an explicit target to the rotated crop space used by the canvas.
  ///
  /// [retained] is the current view position in PDF user space. It supplies
  /// unspecified XYZ operands and the optional offset in axis fit modes.
  static Offset destinationOffset(
    PdfPageInfo page,
    PdfDestination destination, {
    Offset? retained,
  }) {
    if (destination.mode == PdfDestinationMode.fit ||
        destination.mode == PdfDestinationMode.fitB ||
        destination.mode == PdfDestinationMode.fitR) {
      return destinationRect(page, destination)?.topLeft ?? Offset.zero;
    }
    final PdfBox crop = page.cropBox;
    final start = PdfPageView.fromView(page, 0, 0);
    final bool retainX =
        destination.mode != PdfDestinationMode.fitH &&
        destination.mode != PdfDestinationMode.fitBH;
    final bool retainY =
        destination.mode != PdfDestinationMode.fitV &&
        destination.mode != PdfDestinationMode.fitBV;
    final double x = destination.left?.isFinite == true
        ? (destination.left! - crop.llx).clamp(0, crop.width)
        : retainX && retained != null
        ? retained.dx - crop.llx
        : start.x;
    final double y = destination.top?.isFinite == true
        ? (crop.ury - destination.top!).clamp(0, crop.height)
        : retainY && retained != null
        ? crop.ury - retained.dy
        : start.y;
    final point = PdfPageView.toView(page, x, y);
    return Offset(point.x, point.y);
  }

  /// The visible portion of a FitR destination in rotated crop coordinates.
  static Rect? destinationRect(PdfPageInfo page, PdfDestination destination) {
    if (destination.mode != PdfDestinationMode.fitR) return null;
    final left = destination.left;
    final top = destination.top;
    final right = destination.right;
    final bottom = destination.bottom;
    if (left == null ||
        top == null ||
        right == null ||
        bottom == null ||
        !left.isFinite ||
        !top.isFinite ||
        !right.isFinite ||
        !bottom.isFinite ||
        left >= right ||
        bottom >= top) {
      return null;
    }
    final crop = page.cropBox;
    final first = PdfPageView.toView(page, left - crop.llx, crop.ury - top);
    final last = PdfPageView.toView(page, right - crop.llx, crop.ury - bottom);
    final rect = Rect.fromPoints(
      Offset(first.x, first.y),
      Offset(last.x, last.y),
    ).intersect(Rect.fromLTWH(0, 0, page.width, page.height));
    return rect.isEmpty ? null : rect;
  }

  // The controller replaces the list when page geometry changes. Metadata
  // updates can replace individual display lists without changing page sizes.
  static final _metrics = Expando<_PdfStackMetrics>();

  static _PdfStackMetrics _index(List<PdfDisplayList> lists) =>
      _metrics[lists] ??= _PdfStackMetrics(lists);

  /// Content-Y of the top of [index] (including the leading gap).
  static double stackTop(List<PdfDisplayList> lists, int index, double scale) =>
      _index(lists).start(index, viewScale(scale), false);

  /// Content-X of the start of [index] for a horizontal stack.
  static double stackStart(
    List<PdfDisplayList> lists,
    int index,
    double scale,
  ) => _index(lists).start(index, viewScale(scale), true);

  /// Scrollable document size at [scale].
  static Size contentSize(
    List<PdfDisplayList> lists,
    double scale, {
    bool horizontal = false,
  }) {
    final metrics = _index(lists);
    final vs = viewScale(scale);
    if (horizontal) {
      final height = metrics.maxHeight > 0 ? metrics.maxHeight : 842.0;
      return Size(
        metrics.start(lists.length, vs, true) + gutter,
        height * vs + gap * 2 + scrollBar,
      );
    }
    final width = metrics.maxWidth > 0 ? metrics.maxWidth : 595.0;
    return Size(
      width * vs + gutter * 2 + scrollBar,
      metrics.start(lists.length, vs, false),
    );
  }

  /// Page whose band contains content-Y [y].
  static int pageAtY(List<PdfDisplayList> lists, double y, double scale) =>
      _index(lists).pageAt(y, viewScale(scale), false);

  /// Page whose band contains content-X [x] in a horizontal stack.
  static int pageAtX(List<PdfDisplayList> lists, double x, double scale) =>
      _index(lists).pageAt(x, viewScale(scale), true);

  /// Origin that keeps [focal] (content space at [oldScale]) on screen.
  static Offset originAfterScale({
    required List<PdfDisplayList> lists,
    required Offset origin,
    required Offset focal,
    required double oldScale,
    required double nextScale,
    bool horizontal = false,
  }) {
    if (lists.isEmpty || oldScale <= 0 || nextScale <= 0) {
      return origin;
    }
    final double oldVs = viewScale(oldScale);
    final double newVs = viewScale(nextScale);
    if (horizontal) {
      final int page = pageAtX(lists, focal.dx, oldScale);
      final double localX =
          (focal.dx - stackStart(lists, page, oldScale)) / oldVs;
      final double newX = stackStart(lists, page, nextScale) + localX * newVs;
      final double newY = focal.dy * (newVs / oldVs);
      return Offset(
        newX - (focal.dx - origin.dx),
        newY - (focal.dy - origin.dy),
      );
    }
    final int page = pageAtY(lists, focal.dy, oldScale);
    final double localY = (focal.dy - stackTop(lists, page, oldScale)) / oldVs;
    final double newY = stackTop(lists, page, nextScale) + localY * newVs;
    final double newX = focal.dx * (newVs / oldVs);
    return Offset(newX - (focal.dx - origin.dx), newY - (focal.dy - origin.dy));
  }
}

class _PdfStackMetrics {
  _PdfStackMetrics(List<PdfDisplayList> lists) {
    for (final list in lists) {
      final page = list.page;
      _widths.add(_widths.last + page.width);
      _heights.add(_heights.last + page.height);
      maxWidth = math.max(maxWidth, page.width);
      maxHeight = math.max(maxHeight, page.height);
    }
  }

  final _widths = <double>[0];
  final _heights = <double>[0];
  double maxWidth = 0;
  double maxHeight = 0;

  double start(int index, double scale, bool horizontal) {
    final lengths = horizontal ? _widths : _heights;
    final page = index.clamp(0, lengths.length - 1);
    final inset = horizontal ? PdfPageLayout.gutter : PdfPageLayout.gap;
    return inset + lengths[page] * scale + page * PdfPageLayout.gap;
  }

  int pageAt(double coordinate, double scale, bool horizontal) {
    var low = 0;
    var high = _widths.length - 2;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (coordinate < start(mid + 1, scale, horizontal)) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low;
  }
}
