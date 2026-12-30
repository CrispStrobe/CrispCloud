part of 'office_pdf_export.dart';

LaidOutDocument _layoutWord(
  WmlDocument document,
  OfficeFontSet set,
  LaidOutDocument? laidOut,
) {
  WordLink.ensureHeadingBookmarks(document);
  WordToc.refreshEmpty(document);
  WordToc.rebindHeadings(document);
  final WordLayoutEngine engine = WordLayoutEngine(
    font: set.primary ?? (set.embeddable.isEmpty ? null : set.embeddable.first),
    fonts: set.isEmpty ? null : set,
  );
  LaidOutDocument laid = laidOut ?? engine.layout(document);
  if (WordToc.syncPageNumbers(document, laid)) {
    laid = engine.layout(document);
  }
  return laid;
}

({int page, double y})? _pageOfParagraph(
  LaidOutDocument laid,
  int paragraphIndex,
) {
  for (final LaidOutPage page in laid.pages) {
    for (final LaidOutLine line in page.lines) {
      if (line.paragraphIndex == paragraphIndex) {
        return (page: page.index, y: line.y);
      }
    }
  }
  return null;
}

void _collectWordLinks(
  _PageSink sink,
  LaidOutPage page,
  LaidOutDocument laid,
  WmlDocument document,
  Map<int, int> layoutToPdf,
) {
  for (final LaidOutBox box in page.frames) {
    if (box.kind != LaidOutBoxKind.tocEntry || box.paragraphIndex == null) {
      continue;
    }
    final ({int page, double y})? dest = _pageOfParagraph(
      laid,
      box.paragraphIndex!,
    );
    if (dest == null) {
      continue;
    }
    final int? pdfPage = layoutToPdf[dest.page];
    if (pdfPage == null) {
      continue;
    }
    sink.links.add(
      PdfLinkAnnot(
        x: box.x,
        y: box.y,
        width: box.width,
        height: math.max(10, box.height),
        destPage: pdfPage,
        destY: dest.y,
      ),
    );
  }
  void walk(LaidOutLine line) {
    if (line.tocTargetParagraph != null) {
      return;
    }
    _addGlyphLinks(sink, line, laid, document, layoutToPdf);
  }

  for (final LaidOutLine line in page.lines) {
    walk(line);
  }
  for (final LaidOutLine line in page.header) {
    walk(line);
  }
  for (final LaidOutLine line in page.footer) {
    walk(line);
  }
  for (final LaidOutLine line in page.notes) {
    walk(line);
  }
}

void _addWordOutlines(
  PdfDocument pdf,
  WmlDocument document,
  LaidOutDocument laid,
  Map<int, int> layoutToPdf,
) {
  final List<WmlParagraph> paras = document.paragraphs.toList();
  for (int i = 0; i < paras.length; i++) {
    final WmlParagraph para = paras[i];
    final int? level = para.properties.headingLevel;
    if (level == null || level < 1) {
      continue;
    }
    final String title = para.text.trim();
    if (title.isEmpty) {
      continue;
    }
    final ({int page, double y})? dest = _pageOfParagraph(laid, i);
    if (dest == null) {
      continue;
    }
    final int? pdfPage = layoutToPdf[dest.page];
    if (pdfPage == null) {
      continue;
    }
    pdf.addOutline(
      PdfOutlineItem(
        title: title.length > 120 ? '${title.substring(0, 120)}…' : title,
        pageIndex: pdfPage,
        destY: dest.y,
      ),
    );
  }
}

String _slideOutlineTitle(PmlPresentation deck, PmlSlide slide, int index) {
  for (final PmlShape shape in slide.shapes) {
    final String text = deck.resolveText(shape, slide).trim();
    if (text.isNotEmpty) {
      return text.length > 80 ? '${text.substring(0, 80)}…' : text;
    }
  }
  return 'Slide ${index + 1}';
}

void _addGlyphLinks(
  _PageSink sink,
  LaidOutLine line,
  LaidOutDocument laid,
  WmlDocument document,
  Map<int, int> layoutToPdf,
) {
  WmlHyperlink? current;
  var x0 = 0.0;
  var y0 = 0.0;
  var x1 = 0.0;
  var y1 = 0.0;
  void flush() {
    if (current == null) {
      return;
    }
    sink.addResolvedLink(
      x0,
      y0,
      math.max(8, x1 - x0),
      math.max(8, y1 - y0),
      current!,
      laid,
      document,
      layoutToPdf,
    );
    current = null;
  }

  for (final LaidOutGlyph glyph in line.glyphs) {
    final WmlHyperlink? link = glyph.hyperlink;
    if (link == null || link.displayTarget.isEmpty) {
      flush();
      continue;
    }
    final double top = glyph.y - glyph.fontSize;
    final double bottom = glyph.y + glyph.fontSize * 0.3;
    if (current != null && current!.displayTarget == link.displayTarget) {
      x1 = math.max(x1, glyph.x + glyph.advance);
      y0 = math.min(y0, top);
      y1 = math.max(y1, bottom);
      continue;
    }
    flush();
    current = link;
    x0 = glyph.x;
    x1 = glyph.x + glyph.advance;
    y0 = top;
    y1 = bottom;
  }
  flush();
}

void _collectWordCodepoints(LaidOutDocument laid, Set<int> cps) {
  void line(LaidOutLine item) {
    if (item.overlayText != null) {
      _collectShaped(item.overlayText!, cps);
    }
    if (item.listLabel != null) {
      _collectShaped(item.listLabel!, cps);
    }
    for (final LaidOutGlyph g in item.glyphs) {
      cps.add(g.glyph.codePoint);
      final int? nominal = ArabicShaper.nominalOf(g.glyph.codePoint);
      if (nominal != null) {
        cps.add(nominal);
      }
    }
  }

  for (final LaidOutPage page in laid.pages) {
    for (final LaidOutLine item in page.lines) {
      line(item);
    }
    for (final LaidOutLine item in page.header) {
      line(item);
    }
    for (final LaidOutLine item in page.footer) {
      line(item);
    }
    for (final LaidOutLine item in page.notes) {
      line(item);
    }
    for (final LaidOutBox frame in page.frames) {
      final OfficeVisual? visual = frame.visual;
      if (visual != null) {
        _collectShaped(visual.title, cps);
        for (final point in visual.points) {
          _collectShaped(point.label, cps);
        }
      }
      final LaidOutOmml? omml = frame.omml;
      if (omml != null) {
        for (final LaidOutOmmlItem item in omml.items) {
          if (item is LaidOutOmmlText) {
            _collectShaped(item.text, cps);
          }
        }
      }
    }
  }
}

void _paintFrame(_PageSink sink, LaidOutBox frame) {
  if (frame.kind == LaidOutBoxKind.tocEntry) {
    return;
  }
  final dash = frame.columnSeparatorDash;
  final color = frame.fillColor;
  if (dash.isNotEmpty && color != null) {
    final center = frame.x + frame.width / 2;
    sink.canvas
      ..save()
      ..setStrokeColor(color)
      ..setLineWidth(frame.width)
      ..setLineCap(0)
      ..setDash(dash)
      ..moveTo(center, frame.y)
      ..lineTo(center, frame.y + frame.height)
      ..stroke()
      ..restore();
    return;
  }
  if (frame.fillColor != null && frame.fillColor!.isNotEmpty) {
    sink.canvas.fillRect(
      frame.x,
      frame.y,
      frame.width,
      frame.height,
      frame.fillColor!,
    );
  }
  if (frame.kind == LaidOutBoxKind.tableCell) {
    for (final segment in frame.tableBorderSegments()) {
      sink.canvas.setStrokeColor(segment.color);
      sink.canvas.setLineWidth(segment.weight);
      sink.canvas.moveTo(segment.x1, segment.y1);
      sink.canvas.lineTo(segment.x2, segment.y2);
      sink.canvas.stroke();
    }
  } else if (frame.strokeColor.isNotEmpty && frame.strokeColor != '00000000') {
    sink.canvas.strokeRect(
      frame.x,
      frame.y,
      frame.width,
      frame.height,
      frame.strokeColor,
    );
  }
  final LaidOutOmml? omml = frame.omml;
  if (omml != null) {
    _paintOmml(sink, frame.x, frame.y, omml);
    return;
  }
  final OfficeVisual? visual = frame.visual;
  if (visual == null) {
    return;
  }
  final picture = visual.picture;
  final rotate = visual.isPicture && picture.rotationDeg.abs() > 0.05;
  final flip = visual.isPicture && (picture.flipH || picture.flipV);
  if (rotate || flip) {
    final cx = frame.x + frame.width / 2;
    final cy = frame.y + frame.height / 2;
    sink.canvas.save();
    if (rotate) sink.canvas.rotateAround(cx, cy, picture.rotationDeg);
    if (flip) {
      sink.canvas.scaleAround(
        cx,
        cy,
        picture.flipH ? -1 : 1,
        picture.flipV ? -1 : 1,
      );
    }
  }
  OfficePdfVisuals.paint(
    sink.canvas,
    frame.x,
    frame.y,
    frame.width,
    frame.height,
    visual,
    sink.images,
    drawText: sink.drawText,
    measureChartText: sink.measureChartText,
    drawChartText: sink.drawChartText,
    nextImageName: sink.nextImageName,
    resolvePicture: sink.resolvePicture,
  );
  if (rotate || flip) sink.canvas.restore();
}

void _paintOmml(
  _PageSink sink,
  double originX,
  double originY,
  LaidOutOmml omml,
) {
  for (final LaidOutOmmlItem item in omml.items) {
    final double x = originX + item.x;
    final double y = originY + item.y;
    switch (item) {
      case LaidOutOmmlText():
        sink.drawText(
          item.text,
          x,
          y + item.fontSize * 0.85,
          item.fontSize,
          '1F4E79',
        );
      case LaidOutOmmlRule():
        sink.canvas.setStrokeColor('1F4E79');
        sink.canvas.setLineWidth(item.height);
        sink.canvas.moveTo(x, y);
        sink.canvas.lineTo(x + item.width, y);
        sink.canvas.stroke();
      case LaidOutOmmlStroke():
        _paintOmmlStroke(sink.canvas, x, y, item);
      case LaidOutOmmlSlot():
        if (item.empty) {
          sink.canvas.setStrokeColor('B4C7E7');
          sink.canvas.setDash(<double>[2, 2]);
          sink.canvas.strokeRect(x, y, item.width, item.height, 'B4C7E7');
          sink.canvas.resetDash();
        }
    }
  }
}

void _paintOmmlStroke(
  PdfCanvas canvas,
  double x,
  double y,
  LaidOutOmmlStroke item,
) {
  canvas.setStrokeColor('1F4E79');
  canvas.setLineWidth(1.1);
  switch (item.kind) {
    case OmmlStrokeKind.radical:
      canvas.moveTo(x, y + item.height * 0.55);
      canvas.lineTo(x + item.width * 0.12, y + item.height);
      canvas.lineTo(x + item.width * 0.22, y);
      canvas.lineTo(x + item.width, y);
      canvas.stroke();
    case OmmlStrokeKind.parenLeft:
    case OmmlStrokeKind.braceLeft:
      canvas.moveTo(x + item.width, y);
      canvas.curveTo(
        x,
        y + item.height * 0.2,
        x,
        y + item.height * 0.8,
        x + item.width,
        y + item.height,
      );
      canvas.stroke();
    case OmmlStrokeKind.parenRight:
    case OmmlStrokeKind.braceRight:
      canvas.moveTo(x, y);
      canvas.curveTo(
        x + item.width,
        y + item.height * 0.2,
        x + item.width,
        y + item.height * 0.8,
        x,
        y + item.height,
      );
      canvas.stroke();
  }
}

void _paintWordBodyLines(_PageSink sink, LaidOutPage page) {
  final fixedCells = page.frames.where((box) {
    final table = box.table;
    final row = box.tableRow;
    return box.kind == LaidOutBoxKind.tableCell &&
        box.paragraphIndex != null &&
        box.height > 0 &&
        table != null &&
        row != null &&
        row >= 0 &&
        row < table.rows.length &&
        table.rows[row].exactHeight != null;
  }).toList();
  final frameOwners = <WmlParagraph, WmlFrame>{
    if (fixedCells.isNotEmpty)
      for (final box in page.frames)
        if (box.frame case final frame?)
          for (final paragraph in WordTree.paragraphs(frame.blocks))
            paragraph: frame,
  };
  for (final line in page.lines) {
    final owner = frameOwners[line.sourceParagraph];
    final clips = fixedCells.where((cell) {
      final start = cell.paragraphIndex!;
      final end = cell.paragraphEnd ?? start;
      return line.paragraphIndex >= start &&
          line.paragraphIndex <= end &&
          (owner == null ||
              WordTree.descendants(owner.blocks).contains(cell.table));
    });
    final clipped = clips.isNotEmpty;
    if (clipped) {
      sink.canvas.save();
      for (final cell in clips) {
        sink.canvas.clipRect(cell.x, cell.y, cell.width, cell.height);
      }
    }
    _paintWordLine(sink, line);
    if (clipped) sink.canvas.restore();
  }
}

void _paintWordLine(_PageSink sink, LaidOutLine line) {
  if (line.listLabel != null && line.isParagraphStart) {
    final double markerX = line.listMarkerX != 0
        ? line.listMarkerX
        : line.x - 14;
    final double baseline = line.glyphs.isNotEmpty
        ? line.glyphs.first.y
        : line.y + line.height * 0.78;
    final double size = line.glyphs.isNotEmpty
        ? line.glyphs.first.fontSize
        : 10;
    sink.drawText(line.listLabel!.trim(), markerX, baseline, size, '000000');
  }
  if (line.overlayText != null &&
      line.overlayText!.isNotEmpty &&
      line.glyphs.isEmpty) {
    final text = line.overlayText!;
    final baseline = line.overlayBaseline;
    final paragraph = line.sourceParagraph;
    final run = baseline != null && paragraph != null
        ? WmlRunEdit.propsAt(paragraph, 0)
        : null;
    sink.drawText(
      text,
      line.x,
      line.y + (baseline ?? 11),
      baseline == null ? 10 : line.overlaySize,
      baseline == null ? '333333' : line.overlayColor ?? '000000',
      bold: baseline != null && line.overlayBold,
      italic: run?.italic ?? false,
      family: run == null
          ? null
          : OfficeTypeface.familyForRun(run, text.runes.first),
    );
    return;
  }
  for (final LaidOutGlyph g in line.glyphs) {
    if (g.highlight != null && g.highlight!.isNotEmpty) {
      sink.canvas.fillRect(
        g.x,
        g.y - g.fontSize * 0.85,
        g.advance,
        g.fontSize * 1.05,
        g.highlight!,
      );
    }
  }
  final logicalText = _wordLineActualText(line);
  if (logicalText != null) sink.canvas.beginActualText(logicalText);
  for (var i = 0; i < line.glyphs.length;) {
    final glyph = line.glyphs[i];
    // The laid-out picture supplies the ink. Its replacement character
    // reserves a position in the text, even when the picture is transparent.
    if (glyph.glyph.codePoint == 0xfffc) {
      i++;
      continue;
    }
    final actualText = logicalText == null ? glyph.actualText : null;
    var end = i + 1;
    if (actualText != null) {
      while (end < line.glyphs.length &&
          line.glyphs[end].actualText == actualText &&
          line.glyphs[end].glyph.logicalIndex == glyph.glyph.logicalIndex &&
          line.glyphs[end].sourceEnd == glyph.sourceEnd) {
        end++;
      }
      sink.canvas.beginActualText(actualText);
    }
    for (var index = i; index < end; index++) {
      sink.drawGlyph(line.glyphs[index], horizontalScale: line.horizontalScale);
      _paintGlyphChrome(sink, line.glyphs[index]);
    }
    if (actualText != null) sink.canvas.endActualText();
    i = end;
  }
  if (logicalText != null) sink.canvas.endActualText();
  if (line.overlayText != null &&
      line.overlayText!.isNotEmpty &&
      line.glyphs.isNotEmpty) {
    final double pageNumW = _estimateTextWidth(sink, line.overlayText!, 10);
    final double pageNumX = WordToc.pageNumberX(
      pageWidth: sink.width,
      marginRight: 72,
      numberWidth: pageNumW,
    );
    if (line.tocLeader) {
      final double titleEnd = line.glyphs.isEmpty
          ? line.x + line.width
          : line.glyphs.last.x + line.glyphs.last.advance;
      _paintTocLeader(
        sink,
        titleEnd + 4,
        WordToc.leaderEndX(
          pageWidth: sink.width,
          marginRight: 72,
          numberWidth: pageNumW,
        ),
        line.y + 11,
      );
    }
    final double x = line.tocLeader ? pageNumX : line.x + line.width + 8;
    sink.drawText(line.overlayText!, x, line.y + 11, 10, '333333');
  }
}

double _estimateTextWidth(_PageSink sink, String text, double size) {
  final SfntFont? font = sink.pack.layoutFont;
  if (font != null) {
    return FontMetrics(font: font, fontSizePoints: size).measureText(text);
  }
  return text.length * size * 0.5;
}

void _paintTocLeader(_PageSink sink, double fromX, double toX, double y) {
  if (toX - fromX < 8) {
    return;
  }
  sink.canvas.setStrokeColor('999999');
  sink.canvas.setLineWidth(0.6);
  sink.canvas.setDash(<double>[0.8, 2.2]);
  sink.canvas.moveTo(fromX, y);
  sink.canvas.lineTo(toX, y);
  sink.canvas.stroke();
  sink.canvas.resetDash();
}

void _paintGlyphChrome(_PageSink sink, LaidOutGlyph g) {
  if (g.strike) {
    sink.canvas.setStrokeColor(g.color);
    sink.canvas.setLineWidth(0.7);
    final double mid = g.y - g.fontSize * 0.35;
    sink.canvas.moveTo(g.x, mid);
    sink.canvas.lineTo(g.x + g.advance, mid);
    sink.canvas.stroke();
  }
  if (g.underline == WmlUnderline.none) {
    return;
  }
  sink.canvas.setStrokeColor(g.color);
  final WmlUnderline u = g.underline;
  final double width = u.isHeavy ? 1.4 : 0.7;
  sink.canvas.setLineWidth(width);
  if (u.isWavy) {
    var wx = g.x;
    final double base = g.y + 1.4;
    sink.canvas.moveTo(wx, base);
    while (wx < g.x + g.advance) {
      final double nx = math.min(wx + 2.4, g.x + g.advance);
      sink.canvas.curveTo(wx + 0.8, base - 1.1, wx + 1.6, base + 1.1, nx, base);
      wx = nx;
    }
    sink.canvas.stroke();
    return;
  }
  if (u == WmlUnderline.double) {
    sink.canvas.moveTo(g.x, g.y + 1.1);
    sink.canvas.lineTo(g.x + g.advance, g.y + 1.1);
    sink.canvas.stroke();
    sink.canvas.moveTo(g.x, g.y + 3.4);
    sink.canvas.lineTo(g.x + g.advance, g.y + 3.4);
    sink.canvas.stroke();
    return;
  }
  // Word underlines spaces only for continuous styles, not for "words".
  if (u == WmlUnderline.words && g.glyph.codePoint == 0x20) return;
  final List<num> dash = u.dashPattern;
  if (dash.isNotEmpty) {
    sink.canvas.setDash(<double>[for (final num d in dash) d * width * 1.6]);
  }
  sink.canvas.moveTo(g.x, g.y + 1.2);
  sink.canvas.lineTo(g.x + g.advance, g.y + 1.2);
  sink.canvas.stroke();
  if (dash.isNotEmpty) sink.canvas.resetDash();
}
