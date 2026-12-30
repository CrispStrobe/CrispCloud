import 'dart:math' as math;
import 'dart:typed_data';

import '../builders/office_markup.dart';
import '../visual/office_metafile.dart';
import '../visual/office_visual.dart';
import 'office_pdf_svg.dart';
import 'pdf_canvas.dart';
import 'pdf_document.dart';
import 'pdf_image.dart';

/// Draws a styled chart title or legend label.
typedef PdfChartText =
    void Function(
      String text,
      double x,
      double y,
      double size,
      String color,
      bool bold,
      String? family,
    );

/// Returns and registers a picture resource for the current page.
typedef PdfPictureResolver =
    PdfEmbeddedImage? Function(
      Uint8List bytes,
      PictureAdjust picture,
      bool interpolateAlpha,
    );

/// Paints [OfficeVisual] charts, diagrams, and pictures onto a PDF page.
abstract final class OfficePdfVisuals {
  /// paint API.
  static void paint(
    PdfCanvas canvas,
    double x,
    double y,
    double width,
    double height,
    OfficeVisual visual,
    List<PdfEmbeddedImage> images, {
    required void Function(
      String text,
      double x,
      double y,
      double size,
      String color,
    )
    drawText,
    String Function()? nextImageName,
    PdfPictureResolver? resolvePicture,
    ChartTextMeasure? measureChartText,
    PdfChartText? drawChartText,
    PdfChartText? drawWorksheetPiePercentage,
    String? axisLocale,
    ({double x, double y})? worksheetPageOrigin,
    bool interpolatePictureAlpha = false,
    Uint8List? alternateSvg,
  }) {
    if (visual.isChart && visual.chart.ink != null) {
      final plain = drawText;
      drawText = (text, x, y, size, color) =>
          plain(text, x, y, size, visual.chart.inkFor(color));
      PdfChartText? inked(PdfChartText? draw) => draw == null
          ? null
          : (text, x, y, size, color, bold, family) => draw(
              text,
              x,
              y,
              size,
              visual.chart.inkFor(color),
              bold,
              family,
            );
      drawChartText = inked(drawChartText);
      drawWorksheetPiePercentage = inked(drawWorksheetPiePercentage);
    }
    switch (visual.kind) {
      case OfficeVisualKind.picture:
        _picture(
          canvas,
          x,
          y,
          width,
          height,
          visual,
          images,
          drawText,
          nextImageName,
          resolvePicture,
          interpolatePictureAlpha,
          alternateSvg,
          drawChartText,
          measureChartText,
        );
      case OfficeVisualKind.chartColumn:
      case OfficeVisualKind.chartBar:
      case OfficeVisualKind.chartLine when visual.importedBarChart != null:
        if (visual.importedBarChart == null) {
          (visual.kind == OfficeVisualKind.chartColumn ? _column : _bar)(
            canvas,
            x,
            y,
            width,
            height,
            visual,
            drawText,
          );
        } else {
          final layout = OfficeBarLayout(
            visual,
            width,
            height,
            measure: measureChartText,
            locale: axisLocale,
            snapBars: true,
          );
          canvas.save();
          canvas.clipRect(x, y, width, height);
          _chartFrame(canvas, x, y, width, height, visual, inset: true);
          for (final line in layout.gridlines) {
            final stroke = line.stroke;
            canvas.setLineWidth(
              stroke == null
                  ? .75
                  : math.max(1.0, stroke.width.roundToDouble()),
            );
            canvas.setStrokeColor(stroke?.color ?? visual.chart.gridColor);
            if (stroke != null && stroke.dashed) {
              canvas.setDash([stroke.width * 4, stroke.width * 3]);
            } else {
              canvas.resetDash();
            }
            canvas.moveTo(x + line.x1, y + line.y1);
            canvas.lineTo(x + line.x2, y + line.y2);
            canvas.stroke();
          }
          canvas.resetDash();
          String? fill;
          for (final bar in layout.bars) {
            if (fill != bar.color) {
              if (fill != null) canvas.fill();
              fill = bar.color;
              canvas.setFillColor(fill);
            }
            final left = x + bar.x;
            final right = left + bar.width;
            final top = y + bar.y;
            final bottom = top + bar.height;
            canvas.moveTo(right, bottom);
            canvas.lineTo(left, bottom);
            canvas.lineTo(left, top);
            canvas.lineTo(right, top);
            canvas.closePath();
          }
          if (fill != null) canvas.fill();
          for (final area in layout.areas) {
            canvas.setFillColor(area.color);
            for (final (index, point) in area.points.indexed) {
              (index == 0 ? canvas.moveTo : canvas.lineTo)(
                x + point.x,
                y + point.y,
              );
            }
            canvas.closePath();
            canvas.fill();
          }
          for (final line in layout.lines) {
            canvas.setLineWidth(line.width);
            canvas.setStrokeColor(line.color);
            for (final (index, point) in line.points.indexed) {
              (index == 0 ? canvas.moveTo : canvas.lineTo)(
                x + point.x,
                y + point.y,
              );
            }
            canvas.stroke();
          }
          for (final dot in layout.dots) {
            canvas.setFillColor(dot.color);
            _circle(canvas, x + dot.x, y + dot.y, dot.radius);
            canvas.fill();
          }
          for (final label in layout.labels) {
            final advance =
                measureChartText?.call(
                  label.text,
                  label.size,
                  label.bold,
                  label.family,
                ) ??
                label.text.runes.length * label.size * .5;
            final left = x + math.max(0, label.x - label.alignment * advance);
            final baseline = y + label.y + label.size * .32;
            if (drawChartText case final styled?) {
              styled(
                label.text,
                left,
                baseline,
                label.size,
                '000000',
                label.bold,
                label.family,
              );
            } else {
              drawText(label.text, left, baseline, label.size, '000000');
            }
          }
          canvas.restore();
        }
      case OfficeVisualKind.chartPie:
        _pie(
          canvas,
          x,
          y,
          width,
          height,
          visual,
          drawText,
          measureChartText,
          drawChartText,
          drawWorksheetPiePercentage,
        );
      case OfficeVisualKind.chartLine:
        _line(
          canvas,
          x,
          y,
          width,
          height,
          visual,
          drawText,
          measureChartText,
          drawChartText,
          images,
          nextImageName,
          axisLocale,
          worksheetPageOrigin,
        );
      case OfficeVisualKind.diagramProcess:
        _process(canvas, x, y, width, height, visual, drawText);
      case OfficeVisualKind.diagramCycle:
        _cycle(canvas, x, y, width, height, visual, drawText);
      case OfficeVisualKind.diagramHierarchy:
        _hierarchy(canvas, x, y, width, height, visual, drawText);
    }
  }

  static void _frame(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    void Function(String, double, double, double, String) drawText,
  ) {
    if (!visual.isChart || visual.chart.ground == null) {
      canvas.fillRect(x, y, w, h, 'FFFFFF');
      canvas.strokeRect(x, y, w, h, '8FAADC');
    }
    if (visual.title.isNotEmpty) {
      drawText(
        visual.title,
        x + 6,
        y + 14,
        10,
        visual.isChart ? visual.chart.ink ?? '1F4E79' : '1F4E79',
      );
    }
  }

  static ({double x, double y, double w, double h}) _plot(
    double x,
    double y,
    double w,
    double h,
  ) {
    return (x: x + 10, y: y + 22, w: w - 20, h: h - 40);
  }

  /// Builds an image resource from original pixels and authored tone.
  static PdfEmbeddedImage? embedPicture(
    Uint8List bytes,
    PictureAdjust picture, {
    required String Function() nextName,
    required bool interpolateAlpha,
    bool reuseAcrossPages = false,
  }) {
    final raster = PdfImageCodec.decode(
      bytes,
      brightness: picture.brightness,
      contrast: picture.contrast,
    );
    if (raster == null) return null;
    return PdfEmbeddedImage(
      name: nextName(),
      width: raster.width,
      height: raster.height,
      bytes: raster.jpegBytes ?? raster.rgb,
      jpeg: raster.isJpeg,
      maskBytes: raster.alpha,
      interpolate: interpolateAlpha && raster.alpha != null,
      reuseAcrossPages: reuseAcrossPages,
    );
  }

  static void _picture(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    List<PdfEmbeddedImage> images,
    void Function(String, double, double, double, String) drawText,
    String Function()? nextImageName,
    PdfPictureResolver? resolvePicture,
    bool interpolateAlpha,
    Uint8List? alternateSvg,
    PdfChartText? drawStyledText,
    ChartTextMeasure? measure,
  ) {
    final adj = visual.picture;
    final bytes = visual.imageBytes;
    if (adj.cropLeft == 0 &&
        adj.cropTop == 0 &&
        adj.cropRight == 0 &&
        adj.cropBottom == 0 &&
        adj.rotationDeg == 0 &&
        adj.brightness == 0 &&
        adj.contrast == 1 &&
        adj.transparency == 0 &&
        adj.borderWidth == 0 &&
        !adj.flipH &&
        !adj.flipV &&
        !adj.shadow &&
        adj.outerShadow == null) {
      final svg = alternateSvg == null
          ? null
          : OfficePdfSvg.tryParse(alternateSvg);
      if (svg != null) {
        svg.paint(canvas, x, y, w, h);
        return;
      }
    }
    final PdfEmbeddedImage? image;
    if (bytes == null) {
      image = null;
    } else if (resolvePicture != null) {
      image = resolvePicture(bytes, adj, interpolateAlpha);
    } else {
      image = embedPicture(
        bytes,
        adj,
        nextName: nextImageName ?? () => 'Im${images.length + 1}',
        interpolateAlpha: interpolateAlpha,
      );
      if (image != null) images.add(image);
    }
    final drawing = image == null && bytes != null
        ? OfficeMetafile.of(bytes)
        : null;
    if (image == null && drawing == null) {
      canvas.fillRect(x, y, w, h, 'F3F6FB');
      canvas.strokeRect(x, y, w, h, '8FAADC');
      drawText(
        visual.title.isEmpty ? 'Picture' : visual.title,
        x + 8,
        y + h / 2,
        11,
        '595959',
      );
      return;
    }
    void paint(double x, double y, double w, double h) {
      if (drawing == null) return canvas.drawImage(image!.name, x, y, w, h);
      _metafile(
        canvas,
        drawing,
        math.Rectangle(x, y, w, h),
        (png) {
          const plain = _plainPicture;
          if (resolvePicture != null) {
            return resolvePicture(png, plain(), false)?.name;
          }
          final part = embedPicture(
            png,
            plain(),
            nextName: nextImageName ?? () => 'Im${images.length + 1}',
            interpolateAlpha: false,
          );
          if (part != null) images.add(part);
          return part?.name;
        },
        drawStyledText ??
            (text, x, y, size, color, _, _) => drawText(text, x, y, size, color),
        measure,
      );
    }

    if (adj.shadow) {
      canvas.save();
      canvas.setFillColor('B0B0B0');
      canvas.rect(x + 2.5, y + 2.5, w, h);
      canvas.fill();
      canvas.restore();
    }
    if (adj.transparency > 0) {
      canvas.save();
      canvas.setAlpha(1 - adj.transparency);
    }
    final double cropLeft = adj.cropLeft.clamp(0.0, 0.99);
    final double cropTop = adj.cropTop.clamp(0.0, 0.99);
    final double cropRight = adj.cropRight.clamp(0.0, 0.99);
    final double cropBottom = adj.cropBottom.clamp(0.0, 0.99);
    if (cropLeft > 0 || cropTop > 0 || cropRight > 0 || cropBottom > 0) {
      final double keepW = (1 - cropLeft - cropRight).clamp(0.01, 1.0);
      final double keepH = (1 - cropTop - cropBottom).clamp(0.01, 1.0);
      final double fullW = w / keepW;
      final double fullH = h / keepH;
      canvas.save();
      canvas.clipRect(x, y, w, h);
      paint(
        x - cropLeft * fullW,
        y - cropTop * fullH,
        fullW,
        fullH,
      );
      canvas.restore();
    } else {
      paint(x, y, w, h);
    }
    if (adj.transparency > 0) {
      // Picture transparency affects its pixels, not the authored border.
      // Restore the caller's state rather than assuming it was fully opaque.
      canvas.restore();
    }
    if (adj.borderWidth > 0 && adj.borderColor.isNotEmpty) {
      canvas.save();
      canvas.setLineWidth(adj.borderWidth);
      canvas.strokeRect(x, y, w, h, adj.borderColor);
      canvas.restore();
    }
  }

  static PictureAdjust _plainPicture() => PictureAdjust();

  /// Draws a metafile in [box], with [embed] for the names of its pictures.
  static void _metafile(
    PdfCanvas canvas,
    OfficeMetafile drawing,
    math.Rectangle<double> box,
    String? Function(Uint8List png) embed,
    PdfChartText drawText,
    ChartTextMeasure? measure,
  ) {
    final sx = box.width / drawing.width;
    final sy = box.height / drawing.height;
    double x(double value) => box.left + (value - drawing.left) * sx;
    double y(double value) => box.top + (value - drawing.top) * sy;
    final scale = math.sqrt((sx * sy).abs());
    void trace(List<MetafileStep> steps) {
      for (final (:op, :at) in steps) {
        switch (op) {
          case 'M':
            canvas.moveTo(x(at[0]), y(at[1]));
          case 'L':
            canvas.lineTo(x(at[0]), y(at[1]));
          case 'C':
            canvas.curveTo(
              x(at[0]),
              y(at[1]),
              x(at[2]),
              y(at[3]),
              x(at[4]),
              y(at[5]),
            );
          default:
            canvas.closePath();
        }
      }
    }

    canvas
      ..save()
      ..clipRect(box.left, box.top, box.width, box.height);
    for (final mark in drawing.marks) {
      canvas.endText();
      if (mark.clips.isNotEmpty) {
        canvas.save();
        for (final clip in mark.clips) {
          trace(clip.steps);
          canvas.clip(evenOdd: clip.evenOdd);
        }
      }
      switch (mark) {
        case MetafileShape(:final steps, :final fill, :final stroke):
          if (fill != null) canvas.setFillColor(fill);
          if (stroke != null) {
            final wide = math.max(.25, stroke.width * scale);
            canvas
              ..setStrokeColor(stroke.color)
              ..setLineWidth(wide)
              ..setLineCap(stroke.round ? 1 : 0)
              ..setLineJoin(stroke.round ? 1 : 0);
            if (stroke.dashes.isNotEmpty) {
              canvas.setDash([for (final dash in stroke.dashes) dash * wide]);
            }
          }
          trace(steps);
          if (fill != null && stroke != null) {
            canvas.fillAndStroke(evenOdd: mark.evenOdd);
          } else if (fill != null) {
            canvas.fill(evenOdd: mark.evenOdd);
          } else {
            canvas.stroke();
          }
          if (stroke != null) {
            if (stroke.dashes.isNotEmpty) canvas.resetDash();
            canvas
              ..setLineCap(0)
              ..setLineJoin(0);
          }
        case MetafileImage(:final png, :final place):
          if (embed(png) case final name?) {
            canvas.drawImage(
              name,
              x(place.left),
              y(place.top),
              place.width * sx,
              place.height * sy,
            );
          }
        case MetafileText():
          final size = mark.size * sy;
          final (left, base) = (x(mark.x), y(mark.y));
          final wide =
              measure?.call(mark.text, size, mark.bold, mark.family) ??
              mark.text.length * size / 2;
          canvas.save();
          // Letters are squeezed with the picture.
          if ((sx - sy).abs() > .01 * sy) {
            canvas.scaleAround(left, base, sx / sy, 1);
          }
          if (mark.angle != 0) canvas.rotateAround(left, base, mark.angle);
          drawText(
            mark.text,
            left - mark.anchor * wide,
            base,
            size,
            mark.color,
            mark.bold,
            mark.family,
          );
          canvas.restore();
      }
      if (mark.clips.isNotEmpty) canvas.restore();
    }
    canvas.restore();
  }

  static void _column(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    void Function(String, double, double, double, String) drawText,
  ) {
    _frame(canvas, x, y, w, h, visual, drawText);
    final List<ChartPoint> pts = visual.points;
    if (pts.isEmpty) {
      return;
    }
    final plot = _plot(x, y, w, h);
    final double maxV = pts.fold<double>(
      1,
      (double m, ChartPoint p) => math.max(m, p.value),
    );
    const double gap = 8;
    final double barW = (plot.w - gap * (pts.length + 1)) / pts.length;
    for (int i = 0; i < pts.length; i++) {
      final double bh = plot.h * (pts[i].value / maxV);
      final double bx = plot.x + gap + i * (barW + gap);
      canvas.fillRect(bx, plot.y + plot.h - bh, barW, bh, pts[i].color);
      drawText(pts[i].label, bx, plot.y + plot.h + 10, 7, '595959');
    }
  }

  static void _bar(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    void Function(String, double, double, double, String) drawText,
  ) {
    _frame(canvas, x, y, w, h, visual, drawText);
    final List<ChartPoint> pts = visual.points;
    if (pts.isEmpty) {
      return;
    }
    final plot = _plot(x, y, w, h);
    final double maxV = pts.fold<double>(
      1,
      (double m, ChartPoint p) => math.max(m, p.value),
    );
    final double gap = 6;
    final double barH = (plot.h - gap * (pts.length + 1)) / pts.length;
    for (int i = 0; i < pts.length; i++) {
      final double bw = plot.w * (pts[i].value / maxV);
      final double by = plot.y + gap + i * (barH + gap);
      canvas.fillRect(plot.x, by, bw, barH, pts[i].color);
      drawText(pts[i].label, plot.x + 4, by + barH * 0.7, 7, 'FFFFFF');
    }
  }

  static void _pie(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    void Function(String, double, double, double, String) drawText,
    ChartTextMeasure? measure,
    PdfChartText? styled,
    PdfChartText? drawWorksheetPiePercentage,
  ) {
    final layout = OfficePieLayout(visual, w, h, measure: measure);
    _chartFrame(
      canvas,
      x,
      y,
      w,
      h,
      visual,
      inset: visual.chart.spreadsheetPieLayout,
    );
    final chartText =
        styled ??
        (
          String text,
          double x,
          double y,
          double size,
          String color,
          bool bold,
          String? family,
        ) => drawText(text, x, y, size, color);
    for (final (index, title) in layout.titleLines.indexed) {
      final size = layout.titleSize;
      final family = visual.chart.titleFamily;
      final bold = visual.chart.titleBold;
      final advance =
          measure?.call(title, size, bold, family) ??
          title.runes.length * size * .5;
      chartText(
        title,
        x + math.max(10, (w - advance) / 2),
        y + visual.chartTitleLineTop(index, size) + size,
        size,
        '222222',
        bold,
        family,
      );
    }
    final cx = x + layout.cx;
    final cy = y + layout.cy;
    final worksheet = visual.chart.spreadsheetPieLayout;
    // Keep adjoining slice edges on the same subpoint coordinates.
    final pathPrecision = worksheet ? 5 : 3;
    // The title painter can leave a text object open. The slices are paths.
    canvas.endText();
    final hole = layout.radius * visual.chart.holeSize.clamp(10, 90) / 100;
    final transparentHole = visual.chart.ring && visual.chart.ground != null;
    if (transparentHole) {
      canvas.save();
      canvas.rect(x, y, w, h);
      _circle(canvas, cx, cy, hole);
      canvas.closePath();
      canvas.clip(evenOdd: true);
    }
    // White lines keep several rings apart.
    final separated = visual.chart.ring && visual.importedRings != null;
    if (separated) {
      canvas.save();
      canvas.setStrokeColor('FFFFFF');
      canvas.setLineWidth(1.2);
    }
    for (final slice in layout.slices) {
      if (slice.sweep == 0) continue;
      final radius = slice.radius;
      canvas.setFillColor(slice.point.color);
      final startX = cx + radius * math.cos(slice.start);
      final startY = cy + radius * math.sin(slice.start);
      if (worksheet) {
        canvas.moveTo(startX, startY, precision: pathPrecision);
      } else {
        canvas.moveTo(cx, cy);
        canvas.lineTo(startX, startY);
      }
      const quarterTurn = math.pi / 2;
      final segments = (slice.sweep / quarterTurn).ceil();
      // Excel draws complete quarter arcs before the final partial arc.
      final step = worksheet ? quarterTurn : slice.sweep / segments;
      for (var i = 0; i < segments; i++) {
        final start = slice.start + i * step;
        final end = slice.start + math.min((i + 1) * step, slice.sweep);
        final t = 4 / 3 * math.tan((end - start) / 4);
        final sx = math.cos(start);
        final sy = math.sin(start);
        final ex = math.cos(end);
        final ey = math.sin(end);
        canvas.curveTo(
          cx + radius * (sx - t * sy),
          cy + radius * (sy + t * sx),
          cx + radius * (ex + t * ey),
          cy + radius * (ey - t * ex),
          cx + radius * ex,
          cy + radius * ey,
          precision: pathPrecision,
        );
      }
      if (worksheet) canvas.lineTo(cx, cy, precision: pathPrecision);
      canvas.closePath();
      if (separated) {
        canvas.fillAndStroke();
      } else {
        canvas.fill();
      }
    }
    if (separated) canvas.restore();
    if (transparentHole) {
      canvas.restore();
    } else if (visual.chart.ring) {
      canvas.setFillColor('FFFFFF');
      _circle(canvas, cx, cy, hole);
      canvas.fill();
    }
    final drawLabel = worksheet && visual.chart.showPercent
        ? drawWorksheetPiePercentage ?? chartText
        : chartText;
    for (final label in layout.dataLabels) {
      final size = visual.chart.dataLabelSize ?? 9;
      drawLabel(
        label.text,
        x + label.x - label.width / 2,
        y + label.y + size / 3,
        size,
        visual.chart.dataLabelColor ??
            (visual.chart.spreadsheetPieLayout ? '000000' : '222222'),
        visual.chart.dataLabelBold,
        visual.chart.dataLabelFamily,
      );
    }
    for (final entry in layout.legend) {
      final left = x + entry.x;
      final top = y + entry.y;
      canvas.save();
      canvas.clipRect(left, top, entry.width, layout.legendRowHeight);
      canvas.fillRect(
        left + layout.legendKeyX,
        top + layout.legendKeyY,
        layout.legendKeySize,
        layout.legendKeySize,
        entry.point.color,
      );
      chartText(
        entry.point.label,
        left + layout.legendTextX,
        top + layout.legendBaseline,
        layout.legendSize,
        '333333',
        false,
        visual.chart.legendFamily,
      );
      canvas.restore();
    }
  }

  /// The path of a circle.
  static void _circle(PdfCanvas canvas, double x, double y, double radius) {
    const quarter = 0.5522847498;
    canvas.moveTo(x + radius, y);
    for (final (c, s) in const [(1, 0), (0, 1), (-1, 0), (0, -1)]) {
      canvas.curveTo(
        x + radius * (c - quarter * s),
        y + radius * (s + quarter * c),
        x + radius * (-s + quarter * c),
        y + radius * (c + quarter * s),
        x - radius * s,
        y + radius * c,
      );
    }
  }

  static void _chartFrame(
    PdfCanvas canvas,
    double x,
    double y,
    double width,
    double height,
    OfficeVisual visual, {
    required bool inset,
  }) {
    if (visual.chart.ground != null) return;
    canvas.fillRect(x, y, width, height, 'FFFFFF');
    if (!inset || width <= 1 || height <= 1) {
      canvas.strokeRect(x, y, width, height, 'D0D0D0');
      return;
    }
    // Worksheet drawing anchors clip at the frame edge. Keep the full
    // one-point border within that clip when the page is scaled down.
    canvas.save();
    canvas.setLineWidth(1);
    canvas.strokeRect(x + .5, y + .5, width - 1, height - 1, 'D9D9D9');
    canvas.restore();
  }

  static void _line(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    void Function(String, double, double, double, String) drawText,
    ChartTextMeasure? measure,
    PdfChartText? styled,
    List<PdfEmbeddedImage> images,
    String Function()? nextImageName,
    String? axisLocale,
    ({double x, double y})? worksheetPageOrigin,
  ) {
    final imported = visual.importedLineChart;
    if (imported != null && w >= 90 && h >= 70) {
      _importedLine(
        canvas,
        x,
        y,
        w,
        h,
        visual,
        imported,
        drawText,
        measure,
        styled,
        images,
        nextImageName,
        axisLocale,
        worksheetPageOrigin,
      );
      return;
    }
    _frame(canvas, x, y, w, h, visual, drawText);
    final List<ChartPoint> pts = visual.points;
    if (pts.isEmpty) {
      return;
    }
    final plot = _plot(x, y, w, h);
    final double maxV = pts.fold<double>(
      1,
      (double m, ChartPoint p) => math.max(m, p.value),
    );
    canvas.endText();
    canvas.setStrokeColor(pts.first.color);
    canvas.setLineWidth(1.4);
    for (int i = 0; i < pts.length; i++) {
      final double px =
          plot.x +
          (pts.length == 1 ? plot.w / 2 : i * (plot.w / (pts.length - 1)));
      final double py = plot.y + plot.h - (pts[i].value / maxV) * plot.h;
      if (i == 0) {
        canvas.moveTo(px, py);
      } else {
        canvas.lineTo(px, py);
      }
    }
    canvas.stroke();
  }

  static void _importedLine(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    OfficeLineChart chart,
    void Function(String, double, double, double, String) drawText,
    ChartTextMeasure? measure,
    PdfChartText? styled,
    List<PdfEmbeddedImage> images,
    String Function()? nextImageName,
    String? axisLocale,
    ({double x, double y})? worksheetPageOrigin,
  ) {
    _chartFrame(
      canvas,
      x,
      y,
      w,
      h,
      visual,
      inset: chart.usesWorksheetLayout(visual.chart),
    );
    final chartText =
        styled ??
        (
          String text,
          double x,
          double y,
          double size,
          String color,
          bool bold,
          String? family,
        ) => drawText(text, x, y, size, color);
    final titleSize = visual.chart.titleSize ?? 11;
    final titleLines = visual.chartTitleLines(w, titleSize, measure: measure);
    final family = visual.chart.titleFamily;
    final bold = visual.chart.titleBold;
    for (final (index, title) in titleLines.indexed) {
      final advance =
          measure?.call(title, titleSize, bold, family) ??
          title.runes.length * titleSize * .5;
      chartText(
        title,
        x + math.max(10, (w - advance) / 2),
        y + visual.chartTitleLineTop(index, titleSize) + titleSize,
        titleSize,
        '222222',
        bold,
        family,
      );
    }
    final legendLayout = OfficeLineLegendLayout(
      chart,
      visual.chart,
      width: w,
      height: h,
      measure: measure,
    );
    final legend = legendLayout.grid;
    final ticks = chart.axisTicks;
    final limits = (min: ticks.first, max: ticks.last);
    final axisSize = chart.axisLabelSize ?? 7;
    final axisFamily = chart.axisLabelFamily;
    double axisWidth(String label) =>
        measure?.call(label, axisSize, false, axisFamily) ??
        label.runes.length * axisSize * .515;
    final signed = limits.min < 0 && limits.max > 0;
    final insets = chart.worksheetInsets(
      visual.chart,
      titleHeight: titleSize * titleLines.length,
      legendHeight: legend.height,
      widestAxisLabel: ticks
          .map((value) => axisWidth(chart.axisLabel(value, locale: axisLocale)))
          .reduce(math.max),
      signed: signed,
    );
    final left =
        x +
        (insets?.left ??
            (visual.chart.showAxes
                ? (visual.chart.valueTitle.isEmpty ? 48 : 63)
                : 10));
    final top =
        y +
        (insets?.top ??
            (titleLines.isEmpty ? 8 : titleSize * titleLines.length + 13));
    final plotW = x + w - (insets?.right ?? 18) - left;
    final bottom = y + h - (insets?.bottom ?? (legend.height + 30));
    final plotH = bottom - top;
    if (plotH <= 0 || plotW <= 0) return;
    double category(int index) => left + chart.categoryFraction(index) * plotW;
    double ordinate(double value) =>
        bottom - OfficeLineChart.valueFraction(value, limits) * plotH;

    final pageOrigin = worksheetPageOrigin;
    double pageAlignedY(double value) => pageOrigin == null
        ? value
        : (pageOrigin.y + value).roundToDouble() - pageOrigin.y;

    canvas.endText();
    canvas.setLineWidth(insets == null ? .5 : 1);
    for (final (tick, value) in ticks.indexed) {
      final py = ordinate(value);
      if (visual.chart.showGridlines || (tick == 0 && visual.chart.showAxes)) {
        canvas.endText();
        canvas.setStrokeColor(
          insets != null
              ? '878787'
              : tick == 0
              ? '808080'
              : 'D0D0D0',
        );
        // Native worksheet printing aligns interior gridlines to page
        // points. The plot bounds and a signed zero axis retain their geometry.
        final gridY =
            tick > 0 && tick < ticks.length - 1 && !(signed && value == 0)
            ? pageAlignedY(py)
            : py;
        canvas.moveTo(left, gridY);
        canvas.lineTo(left + plotW, gridY);
        canvas.stroke();
      }
      if (visual.chart.showAxes) {
        final label = chart.axisLabel(value, locale: axisLocale);
        chartText(
          label,
          left -
              (insets == null ? 5 : 8) -
              (insets == null ? label.runes.length * 3.6 : axisWidth(label)),
          py + (insets == null ? 2 : axisSize * .3),
          axisSize,
          '444444',
          false,
          axisFamily,
        );
      }
    }
    if (insets != null) {
      canvas.endText();
      canvas.setStrokeColor('878787');
      canvas.moveTo(left, top);
      canvas.lineTo(left, bottom);
      canvas.stroke();
    }
    if (visual.chart.showAxes) {
      final categoryY = chart.labelsAtZero && limits.min < 0 && limits.max > 0
          ? ordinate(0)
          : bottom;
      for (final index in chart.labelIndices) {
        final label = chart.categories[index];
        chartText(
          label,
          category(index) -
              (insets == null ? label.length * 1.8 : axisWidth(label) / 2),
          categoryY + (insets == null ? 11 : 14),
          axisSize,
          '444444',
          false,
          axisFamily,
        );
      }
      final title = visual.chart.categoryTitle;
      final overlayBaseline = legendLayout.categoryTitleBaselineFromBottom;
      chartText(
        title,
        left +
            (plotW -
                    (insets == null
                        ? title.runes.length * 3.6
                        : (measure?.call(title, axisSize, true, axisFamily) ??
                              axisWidth(title)))) /
                2,
        overlayBaseline != null
            ? y + h + overlayBaseline
            : bottom +
                  (insets == null
                      ? 21
                      : chart.labelsAtZero && signed
                      ? 11.5
                      : 31.5),
        insets == null ? 7 : axisSize,
        '444444',
        insets != null,
        insets == null ? null : axisFamily,
      );
      final valueTitle = visual.chart.valueTitle;
      if (valueTitle.isNotEmpty) {
        final axisX = x + (insets == null ? 11 : 22.5);
        final axisY = top + plotH / 2;
        canvas.save();
        canvas.rotateAround(axisX, axisY, -90);
        chartText(
          valueTitle,
          axisX -
              (insets == null
                  ? valueTitle.runes.length * 1.8
                  : (measure?.call(valueTitle, axisSize, true, axisFamily) ??
                            axisWidth(valueTitle)) /
                        2),
          axisY,
          insets == null ? 7 : axisSize,
          '444444',
          insets != null,
          insets == null ? null : axisFamily,
        );
        canvas.restore();
      }
    }
    canvas.save();
    canvas.clipRect(left - 3, top - 3, plotW + 6, plotH + 6);
    if (insets != null) {
      canvas.setLineCap(1);
      canvas.setLineJoin(1);
    }
    final markerImages = <(int, String), String>{};
    for (final (seriesIndex, series) in chart.series.indexed) {
      final color = series.color ?? series.points.first.color;
      canvas.setStrokeColor(color);
      final width = chart.lineWidth(seriesIndex, 1.5);
      if (width > 0) {
        canvas.setLineWidth(
          insets == null ? width : math.max(1.0, width.roundToDouble()),
        );
        chart.traceSeries(
          seriesIndex,
          category: category,
          ordinate: ordinate,
          moveTo: canvas.moveTo,
          lineTo: canvas.lineTo,
          curveTo: canvas.curveTo,
        );
        canvas.stroke();
      }
      final diameter = chart.markerSize(seriesIndex);
      if (diameter <= 0) continue;
      final markerDiameter = diameter.round();
      final markerKey = (markerDiameter, color);
      // Small worksheet markers use a point-resolution, antialiased swatch.
      // Reuse each swatch and bound the resources used by high-series charts.
      String? image = markerImages[markerKey];
      final rgb = int.tryParse(color, radix: 16);
      if (image == null &&
          insets != null &&
          chart.markerSizes.elementAtOrNull(seriesIndex) != null &&
          diameter == markerDiameter &&
          markerDiameter <= 12 &&
          markerImages.length < 32 &&
          rgb != null) {
        image = nextImageName?.call() ?? 'Im${images.length + 1}';
        images.add(_roundMarkerImage(image, markerDiameter, rgb));
        markerImages[markerKey] = image;
      }
      if (image == null) canvas.setFillColor(color);
      for (final point in series.points) {
        final px = category(point.x!.toInt());
        final py = ordinate(point.value);
        if (image == null) {
          canvas.ellipse(
            px - diameter / 2,
            py - diameter / 2,
            diameter,
            diameter,
          );
          canvas.fill();
        } else {
          final side = diameter + 2;
          final origin = pageOrigin;
          // On the unscaled native grid the bitmap lands on whole printer
          // points. Keep the half-sample offset from the vector line.
          final left = origin == null
              ? px - side / 2
              : (origin.x + px - side / 2 - .5).roundToDouble() - origin.x;
          final top = origin == null
              ? py - side / 2 - .5
              : (origin.y + py - side / 2 - .5).roundToDouble() - origin.y;
          canvas.drawImage(image, left, top, side, side);
        }
      }
    }
    canvas.restore();
    if (visual.chart.showDataLabels) {
      for (final (index, series) in chart.series.indexed) {
        for (final point in series.points) {
          final categoryIndex = point.x!.toInt();
          final label = chart.pointLabel(
            index,
            point.value,
            categoryIndex: categoryIndex,
          );
          if (label.isEmpty) continue;
          final px = category(categoryIndex);
          final style = chart.pointLabelStyle(
            index,
            categoryIndex: categoryIndex,
          );
          final advance =
              measure?.call(label, style.size, style.bold, style.family) ??
              label.runes.length * style.size * .515;
          final worksheet = insets != null;
          final gap = worksheet ? chart.markerSize(index) / 2 + 6 : 4.0;
          final baselineOffset = switch (chart.pointLabelPosition(index)) {
            LineLabelPosition.above => -gap,
            LineLabelPosition.below => gap + style.size * .8,
            _ => style.size * .4,
          };
          chartText(
            label,
            px + chart.pointLabelLeft(index, advance, worksheet: worksheet),
            pageAlignedY(ordinate(point.value) + baselineOffset),
            style.size,
            style.color,
            style.bold,
            style.family,
          );
        }
      }
    }
    for (final entry in legend.entries) {
      final series = chart.series[entry.index];
      final lx = x + legendLayout.leftInset + entry.x;
      final ly = y + h - legend.height - legendLayout.bottomInset + entry.y;
      final mid = ly + legendLayout.keyY;
      final color = series.color ?? series.points.first.color;
      canvas.save();
      canvas.clipRect(lx, ly, entry.width, legend.rowHeight);
      canvas.setStrokeColor(color);
      canvas.setLineWidth(legendLayout.keyWidth);
      canvas.moveTo(lx + legendLayout.keyStart, mid);
      canvas.lineTo(lx + legendLayout.keyEnd, mid);
      canvas.stroke();
      if (!legendLayout.worksheet || chart.markerSize(entry.index) > 0) {
        final radius = legendLayout.markerRadius;
        canvas.setFillColor(color);
        canvas.ellipse(
          lx + legendLayout.keyCenter - radius,
          mid - radius,
          radius * 2,
          radius * 2,
        );
        canvas.fill();
      }
      chartText(
        series.name,
        lx + legendLayout.textInset,
        ly + legend.fontSize + 1,
        legend.fontSize,
        '333333',
        false,
        visual.chart.legendFamily,
      );
      canvas.restore();
    }
  }

  static PdfEmbeddedImage _roundMarkerImage(
    String name,
    int diameter,
    int color,
  ) {
    final side = diameter + 2;
    final mask = Uint8List(side * side);
    final rgb = Uint8List(mask.length * 3);
    final center = side / 2;
    final radiusSquared = diameter * diameter / 4;
    const samples = 16;
    for (var y = 1; y < side - 1; y++) {
      for (var x = 1; x < side - 1; x++) {
        var covered = 0;
        for (var dy = 0; dy < samples; dy++) {
          final sy = y + (dy + .5) / samples - center;
          for (var dx = 0; dx < samples; dx++) {
            final sx = x + (dx + .5) / samples - center;
            if (sx * sx + sy * sy < radiusSquared) covered++;
          }
        }
        if (covered == 0) continue;
        final index = y * side + x;
        mask[index] = (255 * covered / (samples * samples)).round();
        rgb[index * 3] = (color >> 16) & 255;
        rgb[index * 3 + 1] = (color >> 8) & 255;
        rgb[index * 3 + 2] = color & 255;
      }
    }
    return PdfEmbeddedImage(
      name: name,
      width: side,
      height: side,
      bytes: rgb,
      maskBytes: mask,
      interpolate: true,
    );
  }

  static void _process(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    void Function(String, double, double, double, String) drawText,
  ) {
    _frame(canvas, x, y, w, h, visual, drawText);
    final List<ChartPoint> pts = visual.points;
    if (pts.isEmpty) {
      return;
    }
    final double boxW = (w - 20 - (pts.length - 1) * 16) / pts.length;
    final double boxH = h - 40;
    for (int i = 0; i < pts.length; i++) {
      final double bx = x + 10 + i * (boxW + 16);
      final double by = y + 26;
      canvas.setFillColor(pts[i].color);
      canvas.roundedRect(bx, by, boxW, boxH, 4);
      canvas.fill();
      drawText(pts[i].label, bx + 6, by + boxH / 2, 8, 'FFFFFF');
      if (i < pts.length - 1) {
        canvas.setStrokeColor('8FAADC');
        canvas.setLineWidth(1);
        canvas.moveTo(bx + boxW, by + boxH / 2);
        canvas.lineTo(bx + boxW + 16, by + boxH / 2);
        canvas.stroke();
      }
    }
  }

  static void _cycle(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    void Function(String, double, double, double, String) drawText,
  ) {
    _frame(canvas, x, y, w, h, visual, drawText);
    final List<ChartPoint> pts = visual.points;
    if (pts.isEmpty) {
      return;
    }
    final double cx = x + w / 2;
    final double cy = y + h * 0.58;
    final double r = math.min(w, h) * 0.28;
    for (int i = 0; i < pts.length; i++) {
      final double a = -math.pi / 2 + i * (2 * math.pi / pts.length);
      final double px = cx + r * math.cos(a) - 28;
      final double py = cy + r * math.sin(a) - 12;
      canvas.fillRect(px, py, 56, 24, pts[i].color);
      drawText(pts[i].label, px + 4, py + 16, 7, 'FFFFFF');
    }
  }

  static void _hierarchy(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    OfficeVisual visual,
    void Function(String, double, double, double, String) drawText,
  ) {
    _frame(canvas, x, y, w, h, visual, drawText);
    final List<ChartPoint> pts = visual.points;
    if (pts.isEmpty) {
      return;
    }
    canvas.fillRect(x + w / 2 - 40, y + 26, 80, 22, pts.first.color);
    drawText(pts.first.label, x + w / 2 - 34, y + 41, 8, 'FFFFFF');
    if (pts.length == 1) {
      return;
    }
    final double childW = (w - 24) / (pts.length - 1);
    for (int i = 1; i < pts.length; i++) {
      final double bx = x + 12 + (i - 1) * childW;
      canvas.setStrokeColor('8FAADC');
      canvas.moveTo(x + w / 2, y + 48);
      canvas.lineTo(bx + childW / 2, y + 62);
      canvas.stroke();
      canvas.fillRect(bx + 4, y + 62, childW - 8, 22, pts[i].color);
      drawText(pts[i].label, bx + 8, y + 77, 7, 'FFFFFF');
    }
  }
}
