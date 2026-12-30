part of 'office_pdf_export.dart';

/// Two slides stacked on one A4 page. Not a MediaBox swap and not booklet imposition.
Uint8List _twoSlidesPerPage({
  required PmlPresentation deck,
  required PdfDocument pdf,
  required _FontPack pack,
  required _PdfImageBank images,
  required double pageW,
  required double pageH,
  required double slideW,
  required double slideH,
  required int from,
  required int to,
  required List<PdfEmbeddedFace> faces,
  required PdfSaveOptions saveOptions,
}) {
  const double margin = 28;
  const double gap = 22;
  const double caption = 14;
  final double bandH = (pageH - margin * 2 - gap - caption * 2) / 2;
  final double bandW = pageW - margin * 2;
  for (int i = from - 1; i < to; i += 2) {
    final _PageSink sink = _PageSink(pageW, pageH, pack, images);
    sink.canvas.fillRect(0, 0, pageW, pageH, 'FFFFFF');
    final int count = i + 1 < to ? 2 : 1;
    for (int slot = 0; slot < count; slot++) {
      final int index = i + slot;
      final PmlSlide slide = deck.slides[index];
      final double scale = math.min(bandW / slideW, bandH / slideH);
      final double drawnW = slideW * scale;
      final double drawnH = slideH * scale;
      final double ox = margin + (bandW - drawnW) / 2;
      final double oy = margin + slot * (bandH + caption + gap);
      sink.canvas.save();
      sink.canvas.clipRect(ox, oy, drawnW, drawnH);
      sink.canvas.translateScale(ox, oy, scale);
      sink.canvas.fillRect(0, 0, slideW, slideH, _slideBackground(deck, slide));
      for (final PmlShape shape in deck.shapesBehind(slide)) {
        _paintShape(sink, deck, slide, shape);
      }
      for (final PmlShape shape in slide.shapes) {
        _paintShape(sink, deck, slide, shape);
      }
      sink.canvas.restore();
      void linkShapes(Iterable<PmlShape> shapes) {
        for (final PmlShape shape in shapes) {
          if (shape.hyperlinkUrl.isEmpty) {
            continue;
          }
          sink.links.add(
            PdfLinkAnnot(
              x: ox + shape.transform.xPoints * scale,
              y: oy + shape.transform.yPoints * scale,
              width: shape.transform.widthPoints * scale,
              height: shape.transform.heightPoints * scale,
              uri: shape.hyperlinkUrl,
            ),
          );
        }
      }

      linkShapes(deck.shapesBehind(slide));
      linkShapes(slide.shapes);
      sink.drawText(
        '${index + 1} / ${deck.slides.length}',
        ox,
        oy + drawnH + 3,
        8,
        '595959',
      );
      pdf.addOutline(
        PdfOutlineItem(
          title: _slideOutlineTitle(deck, slide, index),
          pageIndex: pdf.pages.length,
        ),
      );
    }
    if (count == 2) {
      final double ruleY = margin + bandH + caption + gap / 2;
      sink.canvas.strokeRect(margin, ruleY, bandW, 0.6, 'E2E8F0');
    }
    sink.finish(pdf);
  }
  if (pdf.pages.isEmpty) {
    pdf.addPage(
      PdfPage(
        width: pageW,
        height: pageH,
        content: PdfCanvas(pageW, pageH).toStream(),
      ),
    );
  }
  return pdf.save(faces: faces, options: saveOptions);
}

void _paintShape(
  _PageSink sink,
  PmlPresentation deck,
  PmlSlide slide,
  PmlShape shape,
) {
  final double x = shape.transform.xPoints;
  final double y = shape.transform.yPoints;
  final double w = shape.transform.widthPoints;
  final double h = shape.transform.heightPoints;
  sink.canvas.save();
  if (shape.transform.rotationDegrees.abs() > 0.05) {
    sink.canvas.rotateAround(
      x + w / 2,
      y + h / 2,
      shape.transform.rotationDegrees,
    );
  }
  if (shape.table != null) {
    _paintSlideTable(sink, shape.table!, x, y, w, h);
  } else if (shape.visual != null) {
    OfficePdfVisuals.paint(
      sink.canvas,
      x,
      y,
      w,
      h,
      shape.visual!,
      sink.images,
      drawText: sink.drawText,
      measureChartText: sink.measureChartText,
      drawChartText: sink.drawChartText,
      nextImageName: sink.nextImageName,
      resolvePicture: sink.resolvePicture,
    );
  } else {
    // A connector is a single stroke. Its legacy fill color is a fallback
    // only when no authored stroke exists, never a second wider underlay.
    final flipped =
        shape.preset != PmlShapePreset.connector &&
        (shape.transform.flipH || shape.transform.flipV);
    if (flipped) {
      sink.canvas
        ..save()
        ..scaleAround(
          x + w / 2,
          y + h / 2,
          shape.transform.flipH ? -1 : 1,
          shape.transform.flipV ? -1 : 1,
        );
    }
    if (shape.preset != PmlShapePreset.connector || shape.strokeColor.isEmpty) {
      final clear = shape.fillOpacity < 1;
      if (clear) {
        sink.canvas
          ..save()
          ..setAlpha(shape.fillOpacity);
      }
      _fillPreset(sink.canvas, shape, x, y, w, h);
      if (clear) sink.canvas.restore();
    }
    if (shape.strokeColor.isNotEmpty) {
      _strokePreset(sink.canvas, shape, x, y, w, h);
    }
    if (flipped) sink.canvas.restore();
    final String text = deck.resolveText(shape, slide);
    if (text.isNotEmpty && shape.textScale > 0) {
      final List<PmlTextParagraph> paragraphs = shape.resolvedRichText;
      if (paragraphs.isNotEmpty && text == shape.text) {
        _paintRichText(sink, shape, paragraphs, x, y, w, h);
      } else {
        final String ink = shape.textColor.isNotEmpty
            ? shape.textColor
            : (shape.fillColor.isEmpty ? '1A1A1A' : _contrast(shape.fillColor));
        final double rawSize = shape.fontSizePt > 0
            ? shape.fontSizePt.clamp(8, 48)
            : (h * 0.22).clamp(10, 28);
        final double size =
            math.min(rawSize, math.max(8, h * 0.55)) * shape.textScale;
        final bool singleLine = !text.contains('\n');
        final double top = singleLine && h < size * 2.8
            ? y + math.max(2, (h - size) / 2)
            : y + math.max(4, size * 0.1);
        _wrapShapeText(
          sink,
          text,
          x + 10,
          top,
          w - 20,
          size,
          ink,
          lineAdvance: shape.textScale == 1 && shape.lineSpacingReduction == 0
              ? null
              : sink.lineHeight(size) * (1 - shape.lineSpacingReduction),
        );
      }
    }
  }
  sink.canvas.restore();
}

/// The path of a free outline or a callout, or false for other shapes.
bool _outline(
  PdfCanvas canvas,
  PmlShape shape,
  double x,
  double y,
  double w,
  double h,
) {
  var (path, width, height) = (shape.path, shape.pathWidth, shape.pathHeight);
  if (PresetPaths.ofShape(shape, w, h) case final own?) {
    (path, width, height) = (
      own,
      math.max(1, (w * 12700).round()),
      math.max(1, (h * 12700).round()),
    );
  } else if (shape.preset != PmlShapePreset.freeform) {
    return false;
  }
  if (path.length < 2) return false;
  final sx = width != null && width > 0 ? w / width : 1 / 12700;
  final sy = height != null && height > 0 ? h / height : 1 / 12700;
  for (final (index, point) in path.indexed) {
    if (point.close) {
      canvas.closePath();
    } else if (index == 0 || point.move) {
      canvas.moveTo(x + point.x * sx, y + point.y * sy);
    } else {
      canvas.lineTo(x + point.x * sx, y + point.y * sy);
    }
  }
  if (width == null) canvas.closePath();
  return true;
}

void _paintGradient(
  PdfCanvas canvas,
  PmlShape shape,
  double x,
  double y,
  double w,
  double h,
) {
  final gradient = shape.gradient!;
  canvas.save();
  final outlined = _outline(canvas, shape, x, y, w, h);
  switch (shape.preset) {
    case _ when outlined:
      break;
    case PmlShapePreset.rect:
      canvas.rect(x, y, w, h);
    case PmlShapePreset.ellipse:
      canvas.ellipse(x, y, w, h);
    default:
      canvas.rect(x, y, w, h);
  }
  canvas.clip();
  final double angle = gradient.angleDegrees;
  final double cx = x + w / 2;
  final double cy = y + h / 2;
  const int steps = 72;
  if (gradient.radial) {
    canvas.fillRect(x, y, w, h, gradient.stops.last.color);
    final double radius = math.sqrt(w * w + h * h) / 2;
    for (var i = steps; i > 0; i--) {
      final double r = radius * i / steps;
      canvas.setFillColor(_gradientColor(gradient, i / steps));
      canvas.ellipse(cx - r, cy - r, r * 2, r * 2);
      canvas.fill();
    }
  } else {
    final double radians = angle * math.pi / 180;
    final double cosine = math.cos(radians).abs();
    final double sine = math.sin(radians).abs();
    // Project the bounds onto the gradient direction, matching the editor.
    // A horizontal gradient spans w, and a vertical one spans h.
    final double span = w * cosine + h * sine;
    final double cross = w * sine + h * cosine;
    canvas.rotateAround(cx, cy, angle);
    for (int i = 0; i < steps; i++) {
      final double t0 = i / steps;
      final double t1 = (i + 1) / steps;
      canvas.setFillColor(_gradientColor(gradient, (t0 + t1) / 2));
      canvas.rect(
        cx - span / 2 + span * t0,
        cy - cross / 2,
        span * (t1 - t0) + 0.35,
        cross,
      );
      canvas.fill();
    }
  }
  canvas.restore();
}

String _gradientColor(PmlGradientFill gradient, double t) {
  final List<PmlGradientStop> stops = gradient.stops;
  if (t <= stops.first.position) return stops.first.color;
  if (t >= stops.last.position) return stops.last.color;
  for (int i = 1; i < stops.length; i++) {
    if (t <= stops[i].position) {
      final PmlGradientStop a = stops[i - 1];
      final PmlGradientStop b = stops[i];
      final double span = (b.position - a.position).abs();
      final double f = span < 0.0001 ? 0 : (t - a.position) / span;
      final int ca = int.tryParse(a.color, radix: 16) ?? 0;
      final int cb = int.tryParse(b.color, radix: 16) ?? ca;
      int mix(int shift) {
        final int va = (ca >> shift) & 0xFF;
        final int vb = (cb >> shift) & 0xFF;
        return (va + (vb - va) * f).round().clamp(0, 255);
      }

      return ((mix(16) << 16) | (mix(8) << 8) | mix(0))
          .toRadixString(16)
          .padLeft(6, '0')
          .toUpperCase();
    }
  }
  return stops.last.color;
}

void _strokePreset(
  PdfCanvas canvas,
  PmlShape shape,
  double x,
  double y,
  double w,
  double h,
) {
  final width = shape.strokeWidth <= 0 ? 1.0 : shape.strokeWidth;
  canvas.setStrokeColor(shape.strokeColor);
  canvas.setLineWidth(width.clamp(0.25, 8.0));
  final dashed = shape.strokeDashes.any((length) => length > 0);
  if (dashed) {
    canvas.setDash([for (final length in shape.strokeDashes) length * width]);
  }
  _strokeLine(canvas, shape, x, y, w, h);
  if (dashed) canvas.resetDash();
}

void _strokeLine(
  PdfCanvas canvas,
  PmlShape shape,
  double x,
  double y,
  double w,
  double h,
) {
  final (flipH, flipV) = (shape.transform.flipH, shape.transform.flipV);
  if (endedLine(shape, x, y, w, h) case (:final line, :final ends)?) {
    void draw(List<(double, double)> points) {
      canvas.moveTo(points.first.$1, points.first.$2);
      for (final (x, y) in points.skip(1)) {
        canvas.lineTo(x, y);
      }
    }

    draw(line);
    canvas.stroke();
    canvas.setFillColor(shape.strokeColor);
    for (final end in ends) {
      draw(end);
      canvas.closePath();
      canvas.fill();
    }
    return;
  }
  if (_outline(canvas, shape, x, y, w, h)) {
    canvas.stroke();
    return;
  }
  switch (shape.preset) {
    case PmlShapePreset.ellipse:
      canvas.ellipse(x, y, w, h);
      canvas.stroke();
    case PmlShapePreset.connector:
      canvas.moveTo(flipH ? x + w : x, flipV ? y + h : y);
      canvas.lineTo(flipH ? x : x + w, flipV ? y : y + h);
      canvas.stroke();
    default:
      canvas.rect(x, y, w, h);
      canvas.stroke();
  }
}

void _paintSlideTable(
  _PageSink sink,
  PmlTable table,
  double x,
  double y,
  double w,
  double h,
) {
  sink.canvas.setStrokeColor('1F1F1F');
  sink.canvas.setLineWidth(0.8);
  sink.canvas.rect(x, y, w, h);
  sink.canvas.stroke();
  for (int row = 0; row < table.rowCount; row++) {
    for (int col = 0; col < table.colCount; col++) {
      final PmlTableCell cell = table.cellAt(row, col);
      final ({double x, double y, double width, double height}) box = table
          .cellBounds(x: x, y: y, width: w, height: h, row: row, col: col);
      if (cell.fillColor.isNotEmpty) {
        sink.canvas.setFillColor(cell.fillColor);
        sink.canvas.rect(box.x, box.y, box.width, box.height);
        sink.canvas.fill();
      }
      sink.canvas.setStrokeColor('6B6B6B');
      sink.canvas.setLineWidth(0.5);
      sink.canvas.rect(box.x, box.y, box.width, box.height);
      sink.canvas.stroke();
      if (cell.text.isNotEmpty) {
        final String ink = cell.textColor.isNotEmpty
            ? cell.textColor
            : '1A1A1A';
        final double size = (box.height * 0.28).clamp(8, 14);
        _wrapShapeText(
          sink,
          cell.text,
          box.x + 4,
          box.y + 3,
          box.width - 8,
          size,
          ink,
        );
      }
    }
  }
}

void _fillPreset(
  PdfCanvas canvas,
  PmlShape shape,
  double x,
  double y,
  double w,
  double h,
) {
  final fill = shape.fillColor;
  final (flipH, flipV) = (shape.transform.flipH, shape.transform.flipV);
  if ((shape.gradient?.stops.length ?? 0) >= 2 &&
      shape.preset != PmlShapePreset.connector) {
    _paintGradient(canvas, shape, x, y, w, h);
    return;
  }
  if (fill.isEmpty) {
    return;
  }
  canvas.setFillColor(fill);
  if (_outline(canvas, shape, x, y, w, h)) {
    canvas.fill();
    return;
  }
  switch (shape.preset) {
    case PmlShapePreset.ellipse:
      canvas.ellipse(x, y, w, h);
      canvas.fill();
    case PmlShapePreset.connector:
      canvas.setStrokeColor(fill);
      canvas.setLineWidth(1.6);
      canvas.moveTo(flipH ? x + w : x, flipV ? y + h : y);
      canvas.lineTo(flipH ? x : x + w, flipV ? y : y + h);
      canvas.stroke();
    default:
      canvas.rect(x, y, w, h);
      canvas.fill();
  }
}

String _slideBackground(PmlPresentation deck, PmlSlide slide) {
  return slide.resolveBackground(deck.master.background);
}

double _slideLineAdvance(
  _PageSink sink,
  PmlTextParagraph paragraph,
  PmlShape shape,
  double size, {
  bool bold = false,
  bool italic = false,
  String? family,
}) {
  final double? fixed = paragraph.lineSpacingPt;
  if (fixed != null && fixed.isFinite) return math.max(0, fixed);
  final double base = shape.textScale == 1 && shape.lineSpacingReduction == 0
      ? size * 1.25
      : sink.lineHeight(size, bold: bold, italic: italic, family: family);
  return base * math.max(0, paragraph.lineSpacing - shape.lineSpacingReduction);
}

void _paintRichText(
  _PageSink sink,
  PmlShape shape,
  List<PmlTextParagraph> paragraphs,
  double x,
  double y,
  double w,
  double h,
) {
  final insets = shape.textInsets;
  // Retain native overflow for zero-height/autofit boxes and a bounded
  // minimum wrapping width when the margins consume the shape rectangle.
  final double width = math.max(8, insets.contentWidth(w));
  final String fallbackColor = shape.textColor.isEmpty
      ? '000000'
      : shape.textColor;
  final double fallbackSize = shape.fontSizePt > 0 ? shape.fontSizePt : 12;
  double fitScale = 1;
  final List<PmlTextParagraph> visible = <PmlTextParagraph>[
    for (final PmlTextParagraph paragraph in paragraphs)
      if (_paragraphText(paragraph).trim().isNotEmpty) paragraph,
  ];
  if (visible.length == 1 && h < fallbackSize * shape.textScale * 3) {
    final PmlTextParagraph paragraph = visible.single;
    final PmlTextRun? run = _firstRichRun(paragraph);
    final double size =
        ((run?.fontSizePt ?? 0) > 0
            ? run!.fontSizePt
            : (paragraph.defaultFontSizePt > 0
                  ? paragraph.defaultFontSizePt
                  : fallbackSize)) *
        shape.textScale;
    final String text = _paragraphText(paragraph);
    if (!text.contains('\t') && !text.contains('\n')) {
      final double natural = sink.measureStyled(
        text,
        size,
        bold:
            (run?.bold ?? false) &&
            !(run?.fontFamily.toLowerCase().contains('microsoft sans serif') ??
                false),
        italic: run?.italic ?? false,
        family: (run?.fontFamily ?? '').isEmpty ? null : run!.fontFamily,
        baseLevel: paragraph.rightToLeft ? 1 : 0,
      );
      final double available = math.max(8, width - paragraph.marginLeftPt);
      if (natural > available) {
        fitScale = (available / natural).clamp(0.75, 1.0);
      }
    }
  }
  final double sizeScale = fitScale * shape.textScale;
  final markers = PmlNumbering.markersOf(paragraphs);
  double paragraphHeight(int index, double top, {bool paint = false}) =>
      _paintRichParagraph(
        sink,
        shape,
        paragraphs[index],
        markers[index],
        x + insets.left,
        top,
        width,
        fallbackSize,
        fallbackColor,
        sizeScale,
        first: index == 0,
        paint: paint,
      );
  final total = [
    for (var index = 0; index < paragraphs.length; index++)
      paragraphHeight(index, 0),
  ].fold(0.0, (height, own) => height + own);
  var cy = y + insets.textTop(h, total, shape.displayTextAnchor);
  for (var index = 0; index < paragraphs.length; index++) {
    cy += paragraphHeight(index, cy, paint: true);
  }
}

// The dry run and painting share this layout path so anchoring uses exactly
// the advances that are emitted, including blank, mixed and numeric lines.
double _paintRichParagraph(
  _PageSink sink,
  PmlShape shape,
  PmlTextParagraph source,
  String? marker,
  double x,
  double y,
  double width,
  double fallbackSize,
  String fallbackColor,
  double sizeScale, {
  required bool first,
  required bool paint,
}) {
  var paragraph = source;
  final PmlTextRun? run = _firstRichRun(paragraph);
  final symbol = marker == null || paragraph.numbering != null
      ? null
      : PmlNumbering.symbol(marker, paragraph.bulletFont);
  final markerFont = symbol == null ? paragraph.bulletFont : null;
  if (marker != null && paragraph.indentPt == 0) {
    // Without a place of its own, it is the beginning of the text.
    paragraph = paragraph.copy()
      ..runs.insert(
        0,
        PmlTextRun(
          text: symbol ?? marker,
          fontSizePt: run?.fontSizePt ?? 0,
          bold: paragraph.numbering != null && (run?.bold ?? false),
          color: paragraph.bulletColor ?? run?.color ?? '',
          fontFamily: markerFont ?? run?.fontFamily ?? '',
        ),
      );
  }
  final String text = _paragraphText(paragraph);
  final double unscaledSize = (run?.fontSizePt ?? 0) > 0
      ? run!.fontSizePt
      : (paragraph.defaultFontSizePt > 0
            ? paragraph.defaultFontSizePt
            : fallbackSize);
  final double size = unscaledSize * sizeScale;
  final bool bold =
      (run?.bold ?? false) &&
      !(run?.fontFamily.toLowerCase().contains('microsoft sans serif') ??
          false);
  final bool italic = run?.italic ?? false;
  final String? family = (run?.fontFamily ?? '').isEmpty
      ? null
      : run!.fontFamily;
  final String color = (run?.color ?? '').isNotEmpty
      ? run!.color
      : fallbackColor;
  final double lineAdvance = _slideLineAdvance(
    sink,
    paragraph,
    shape,
    size,
    bold: bold,
    italic: italic,
    family: family,
  );
  final natural = size * 1.2;
  final before = first
      ? 0.0
      : paragraph.spaceBeforePt + natural * paragraph.spaceBeforeLineRatio;
  final double cy = y + before;
  final double px = x + paragraph.marginLeftPt;
  final double maxWidth = math.max(
    8,
    width - paragraph.marginLeftPt - paragraph.marginRightPt,
  );
  final _TextAlign align = switch (paragraph.align) {
    PmlTextAlign.center => _TextAlign.center,
    PmlTextAlign.right => _TextAlign.right,
    PmlTextAlign.left || PmlTextAlign.justify =>
      paragraph.rightToLeft ? _TextAlign.right : _TextAlign.left,
  };
  if (paint && marker != null && paragraph.indentPt != 0) {
    final label = symbol ?? marker;
    final labelBold = paragraph.numbering != null && bold;
    final labelFamily = markerFont ?? family;
    final labelWidth = sink.measureStyled(
      label,
      size,
      bold: labelBold,
      family: labelFamily,
    );
    // It hangs before the text, and never reaches into it.
    final hang = paragraph.indentPt < 0
        ? math.min(paragraph.indentPt, -labelWidth - size * .1)
        : paragraph.indentPt;
    sink.drawText(
      label,
      paragraph.rightToLeft
          ? x + width - paragraph.marginRightPt - hang - labelWidth
          : px + hang,
      cy + size,
      size,
      paragraph.bulletColor ?? color,
      bold: labelBold,
      family: labelFamily,
      baseLevel: paragraph.rightToLeft ? 1 : 0,
    );
  }
  final firstIndent = marker == null ? paragraph.indentPt : 0.0;
  double height;
  if (text.trim().isEmpty) {
    height = lineAdvance;
  } else if (text.contains('\t')) {
    final List<String> parts = text.split('\t');
    var cx = px;
    var lines = 1;
    final double tab = paragraph.defaultTabPt <= 0
        ? 72
        : paragraph.defaultTabPt;
    for (final String part in parts) {
      if (part.isNotEmpty) {
        final double remaining = math.max(8, px + maxWidth - cx);
        lines = math.max(
          lines,
          sink.lineCount(
            part,
            size,
            maxWidth: remaining,
            bold: bold,
            italic: italic,
            family: family,
            baseLevel: paragraph.rightToLeft ? 1 : 0,
            forceLayout: true,
          ),
        );
        if (paint) {
          sink.drawText(
            part,
            cx,
            cy + size,
            size,
            color,
            maxWidth: remaining,
            align: _TextAlign.left,
            bold: bold,
            italic: italic,
            family: family,
            baseLevel: paragraph.rightToLeft ? 1 : 0,
            lineAdvance: lineAdvance,
          );
        }
        cx += sink.measureStyled(
          part,
          size,
          bold: bold,
          italic: italic,
          family: family,
          baseLevel: paragraph.rightToLeft ? 1 : 0,
        );
      }
      final double offset = math.max(0, cx - px);
      cx = math.min(px + maxWidth, px + ((offset / tab).floor() + 1) * tab);
    }
    height = lines * lineAdvance;
  } else if (firstIndent != 0 || _hasMixedRichStyles(paragraph)) {
    height = _paintStyledParagraph(
      sink,
      paragraph,
      px,
      cy,
      maxWidth,
      align,
      size,
      fallbackColor,
      sizeScale,
      shape,
      firstIndent: firstIndent,
      paint: paint,
    );
  } else {
    final int lines = sink.lineCount(
      text,
      size,
      maxWidth: maxWidth,
      bold: bold,
      italic: italic,
      family: family,
      baseLevel: paragraph.rightToLeft ? 1 : 0,
      forceLayout: true,
    );
    if (paint) {
      sink.drawText(
        text,
        px,
        cy + size,
        size,
        color,
        maxWidth: maxWidth,
        align: align,
        bold: bold,
        italic: italic,
        family: family,
        baseLevel: paragraph.rightToLeft ? 1 : 0,
        lineAdvance: lineAdvance,
      );
    }
    height = lines * lineAdvance;
  }
  return before +
      height +
      paragraph.spaceAfterPt +
      natural * paragraph.spaceAfterLineRatio;
}

bool _hasMixedRichStyles(PmlTextParagraph paragraph) {
  String? first;
  for (final PmlTextRun run in paragraph.runs) {
    if (run.text.trim().isEmpty) continue;
    if (run.underline || run.strike || run.baseline != 0) return true;
    final String key =
        '${run.fontSizePt}|${run.bold}|${run.italic}|${run.color}|${run.fontFamily}';
    if (first == null) {
      first = key;
    } else if (first != key) {
      return true;
    }
  }
  return false;
}

double _paintStyledParagraph(
  _PageSink sink,
  PmlTextParagraph paragraph,
  double x,
  double y,
  double maxWidth,
  _TextAlign align,
  double fallbackSize,
  String fallbackColor,
  double sizeScale,
  PmlShape shape, {
  double firstIndent = 0,
  bool paint = true,
}) {
  final List<_RichWord> words = <_RichWord>[];
  var segments = <_RichSegment>[];
  var spaceBefore = false;
  PmlTextRun? spaceRun;
  PmlTextRun? pendingRun;
  var pendingSpace = false;
  var pendingBreak = false;
  for (final PmlTextRun run in paragraph.runs) {
    // The paragraph fallback is already scaled by the caller.
    final double size =
        (run.fontSizePt > 0 ? run.fontSizePt * sizeScale : fallbackSize) *
        (run.baseline == 0 ? 1 : 2 / 3);
    final String color = run.color.isEmpty ? fallbackColor : run.color;
    final bool bold =
        run.bold &&
        !run.fontFamily.toLowerCase().contains('microsoft sans serif');
    for (final int cp in run.text.runes) {
      final String ch = String.fromCharCode(cp);
      if (ch == '\n') {
        if (segments.isNotEmpty) {
          words.add(_RichWord(segments, spaceBefore, pendingBreak, spaceRun));
          segments = <_RichSegment>[];
        }
        pendingBreak = true;
        pendingSpace = false;
        continue;
      }
      if (ch.trim().isEmpty) {
        if (segments.isNotEmpty) {
          words.add(_RichWord(segments, spaceBefore, pendingBreak, spaceRun));
          segments = <_RichSegment>[];
          pendingBreak = false;
        }
        pendingSpace = true;
        pendingRun = run;
        continue;
      }
      if (segments.isEmpty) {
        spaceBefore = pendingSpace;
        spaceRun = pendingRun;
        pendingSpace = false;
      }
      if (segments.isNotEmpty &&
          segments.last.matches(
            size,
            color,
            bold,
            run.italic,
            run.fontFamily,
          ) &&
          _sameLines(segments.last.run, run)) {
        segments.last.text += ch;
      } else {
        segments.add(
          _RichSegment(
            text: ch,
            size: size,
            color: color,
            bold: bold,
            italic: run.italic,
            family: run.fontFamily,
            run: run,
          ),
        );
      }
      if (ch == '-') {
        words.add(_RichWord(segments, spaceBefore, pendingBreak, spaceRun));
        segments = <_RichSegment>[];
        pendingBreak = false;
        spaceBefore = false;
      }
    }
  }
  if (segments.isNotEmpty) {
    words.add(_RichWord(segments, spaceBefore, pendingBreak, spaceRun));
  }
  if (words.isEmpty) return 0;

  final List<List<_RichWord>> lines = <List<_RichWord>>[];
  var line = <_RichWord>[];
  var lineWidth = 0.0;
  for (final _RichWord word in words) {
    if (word.breakBefore && line.isNotEmpty) {
      lines.add(line);
      line = <_RichWord>[];
      lineWidth = 0;
    }
    final _RichSegment? first = word.segments.isEmpty
        ? null
        : word.segments.first;
    final double gap = word.spaceBefore && first != null
        ? sink.spaceWidth(
            first.size,
            bold: first.bold,
            italic: first.italic,
            family: first.family,
          )
        : 0;
    final double wordWidth = gap + word.width(sink);
    final room = lines.isEmpty ? maxWidth - firstIndent : maxWidth;
    if (line.isNotEmpty && lineWidth + wordWidth > room) {
      lines.add(line);
      line = <_RichWord>[];
      lineWidth = 0;
    }
    line.add(word);
    lineWidth += wordWidth;
  }
  if (line.isNotEmpty) lines.add(line);

  var cy = y;
  for (final List<_RichWord> current in lines) {
    var width = 0.0;
    var height = 0.0;
    for (final _RichWord word in current) {
      final _RichSegment? first = word.segments.isEmpty
          ? null
          : word.segments.first;
      if (word.spaceBefore && first != null) {
        width += sink.spaceWidth(
          first.size,
          bold: first.bold,
          italic: first.italic,
          family: first.family,
        );
      }
      width += word.width(sink);
      for (final _RichSegment segment in word.segments) {
        height = math.max(
          height,
          _slideLineAdvance(
            sink,
            paragraph,
            shape,
            segment.size,
            bold: segment.bold,
            italic: segment.italic,
            family: segment.family.isEmpty ? null : segment.family,
          ),
        );
      }
    }
    var cx = x;
    if (align == _TextAlign.center) {
      cx += (maxWidth - width) / 2;
    } else if (align == _TextAlign.right) {
      cx += maxWidth - width;
    }
    if (identical(current, lines.first)) {
      cx += switch (align) {
        _TextAlign.center => firstIndent / 2,
        _TextAlign.right => paragraph.rightToLeft ? -firstIndent : 0,
        _ => firstIndent,
      };
    }
    // Letters of all sizes stand on one line.
    final baseline =
        cy +
        current
            .expand((word) => word.segments)
            .fold(0.0, (size, segment) => math.max(size, segment.size));
    for (final (:segment, :run, :text, :level) in _inVisualOrder(
      current,
      paragraph.rightToLeft ? 1 : 0,
    )) {
      final family = segment.family.isEmpty ? null : segment.family;
      final advance = text == null
          ? sink.spaceWidth(
              segment.size,
              bold: segment.bold,
              italic: segment.italic,
              family: segment.family,
            )
          : sink.measureStyled(
              text,
              segment.size,
              bold: segment.bold,
              italic: segment.italic,
              family: segment.family,
              baseLevel: level & 1,
            );
      final raised = baseline - segment.size * 1.5 * (run?.baseline ?? 0);
      if (paint && text != null) {
        sink.drawText(
          text,
          cx,
          raised,
          segment.size,
          segment.color,
          bold: segment.bold,
          italic: segment.italic,
          family: family,
          baseLevel: level & 1,
        );
      }
      if (paint && run != null) {
        for (final (drawn, offset) in [
          (run.underline, .12),
          (run.strike, -.28),
        ]) {
          if (!drawn) continue;
          sink.canvas
            ..setStrokeColor(segment.color)
            ..setLineWidth(segment.size / 18)
            ..moveTo(cx, raised + segment.size * offset)
            ..lineTo(cx + advance, raised + segment.size * offset)
            ..stroke();
        }
      }
      cx += advance;
    }
    cy += height;
  }
  return cy - y;
}

bool _sameLines(PmlTextRun? a, PmlTextRun b) =>
    a != null &&
    a.underline == b.underline &&
    a.strike == b.strike &&
    a.baseline == b.baseline;

/// The words of a line from left to right, which is not the way they are read
/// if some of them are in Arabic or Hebrew. Pieces without a text are spaces.
List<({_RichSegment segment, PmlTextRun? run, String? text, int level})>
_inVisualOrder(List<_RichWord> line, int baseLevel) {
  final letters = <int>[];
  final owners = <_RichSegment>[];
  final spaces = <bool>[];
  final runs = <PmlTextRun?>[];
  for (final (index, word) in line.indexed) {
    if (word.segments.isEmpty) continue;
    if (word.spaceBefore && index > 0) {
      letters.add(0x20);
      owners.add(word.segments.first);
      spaces.add(true);
      runs.add(word.spaceRun);
    }
    for (final segment in word.segments) {
      for (final letter in segment.text.runes) {
        letters.add(letter);
        owners.add(segment);
        spaces.add(false);
        runs.add(segment.run);
      }
    }
  }
  final levels = Uax9Bidi.embeddingLevels(letters, baseLevel: baseLevel);
  final pieces =
      <({_RichSegment segment, PmlTextRun? run, String? text, int level})>[];
  for (var at = 0; at < letters.length;) {
    var end = at + 1;
    while (!spaces[at] &&
        end < letters.length &&
        !spaces[end] &&
        identical(owners[end], owners[at]) &&
        levels[end] == levels[at]) {
      end++;
    }
    pieces.add((
      segment: owners[at],
      run: runs[at],
      text: spaces[at] ? null : String.fromCharCodes(letters.sublist(at, end)),
      level: levels[at],
    ));
    at = end;
  }
  return [
    for (final index in Uax9Bidi.visualOrder([
      for (final piece in pieces) piece.level,
    ]))
      pieces[index],
  ];
}

PmlTextRun? _firstRichRun(PmlTextParagraph paragraph) {
  for (final PmlTextRun run in paragraph.runs) {
    if (run.text.isNotEmpty) return run;
  }
  return paragraph.runs.isEmpty ? null : paragraph.runs.first;
}

String _paragraphText(PmlTextParagraph paragraph) =>
    paragraph.runs.map((PmlTextRun run) => run.text).join();

void _wrapShapeText(
  _PageSink sink,
  String text,
  double x,
  double y,
  double maxWidth,
  double size,
  String color, {
  double? lineAdvance,
}) {
  final SfntFont? layoutFont = sink.pack.layoutFont;
  if (layoutFont != null) {
    var cy = y;
    for (final String para in text.split('\n')) {
      if (para.isEmpty) {
        cy += lineAdvance ?? size * 1.25;
        continue;
      }
      final List<BrokenLine> lines = LineBreaker.breakLines(
        text: para,
        maxWidth: maxWidth,
        widthOf: (int cp) => sink.pack.widthOf(cp, size),
        glyphIdOf: sink.pack.glyphIdOf,
        markAttachOf: GposMarkToBase.fnFor(
          layoutFont,
          size,
          faceFor: sink.pack.fontFor,
        ),
        glyphFormOf: GsubForms.fnFor(
          faceOf: (glyph) => sink.pack.fontFor(glyph.codePoint),
          sizeOf: (_) => size,
        ),
      );
      for (var lineIndex = 0; lineIndex < lines.length; lineIndex++) {
        final line = lines[lineIndex];
        if (line.glyphs.isEmpty) {
          cy += lineAdvance ?? size * 1.25;
          continue;
        }
        final bool rtl = line.glyphs.any((ShapedGlyph g) => g.level.isOdd);
        var cx = rtl ? x + maxWidth - line.width : x;
        // Tm d=-1 grows glyphs up the flipped page; y is the baseline.
        final double baseline = cy + size;
        final logicalText = _brokenLineActualText(
          para,
          line,
          first: lineIndex == 0,
        );
        if (logicalText != null) sink.canvas.beginActualText(logicalText);
        for (final ShapedGlyph g in line.glyphs) {
          if (g.codePoint < 32) {
            continue;
          }
          sink.drawGlyph(
            LaidOutGlyph(
              glyph: g,
              x: cx + g.paintDx,
              y: baseline - g.paintDy,
              color: color,
              fontSize: size,
              bold: false,
              underline: WmlUnderline.none,
            ),
          );
          cx += g.advance;
        }
        if (logicalText != null) sink.canvas.endActualText();
        cy += lineAdvance ?? size * 1.35;
      }
    }
    return;
  }
  var cy = y;
  for (final String paragraph in text.split('\n')) {
    if (paragraph.isEmpty) {
      cy += lineAdvance ?? size * 1.25;
      continue;
    }
    final List<String> words = paragraph
        .split(RegExp(r'\s+'))
        .where((String word) => word.isNotEmpty)
        .toList(growable: false);
    var line = '';
    for (final String word in words) {
      final String next = line.isEmpty ? word : '$line $word';
      if (sink.measure(next, size) > maxWidth && line.isNotEmpty) {
        sink.drawText(line, x, cy + size, size, color);
        line = word;
        cy += lineAdvance ?? size * 1.25;
      } else {
        line = next;
      }
    }
    if (line.isNotEmpty) {
      sink.drawText(line, x, cy + size, size, color);
    }
    cy += lineAdvance ?? size * 1.35;
  }
}

/// The letters of a chart, or of the title of a picture.
void _collectVisual(OfficeVisual visual, Set<int> cps, {String? locale}) {
  _collectShaped(visual.title, cps);
  if (visual.importedLineChart case final chart?) {
    for (final value in chart.axisTicks) {
      _collectShaped(chart.axisLabel(value, locale: locale), cps);
    }
    for (final index in chart.labelIndices) {
      _collectShaped(chart.categories[index], cps);
    }
    for (final series in chart.series) {
      _collectShaped(series.name, cps);
    }
    _collectShaped(visual.chart.categoryTitle, cps);
  }
  if (visual.importedBarChart case final chart?) {
    for (final label in chart.axisLabels(
      chart.axisTicks,
      localeOverride: locale,
    )) {
      _collectShaped(label, cps);
    }
    for (final label in chart.categories) {
      _collectShaped(label, cps);
    }
    for (final series in chart.series) {
      _collectShaped(series.name, cps);
    }
  }
  for (final point in visual.points) {
    _collectShaped(point.label, cps);
  }
}

/// The letters of a shape on a slide, also those before its paragraphs and
/// in its table.
void _collectSlideShape(PmlShape shape, String text, Set<int> cps) {
  _collectShaped(text, cps);
  final paragraphs = shape.resolvedRichText;
  for (final (index, marker) in PmlNumbering.markersOf(paragraphs).indexed) {
    if (marker == null) continue;
    _collectShaped(marker, cps);
    final symbol = PmlNumbering.symbol(marker, paragraphs[index].bulletFont);
    if (symbol != null) _collectShaped(symbol, cps);
  }
  for (final row in shape.table?.rows ?? const <List<PmlTableCell>>[]) {
    for (final cell in row) {
      _collectShaped(cell.text, cps);
    }
  }
  if (shape.visual case final visual?) _collectVisual(visual, cps);
}
