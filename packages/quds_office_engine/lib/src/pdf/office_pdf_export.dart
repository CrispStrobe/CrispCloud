import 'dart:math' as math;
import 'dart:typed_data';

import '../bidi/arabic_shaping.dart';
import '../bidi/line_breaker.dart';
import '../bidi/uax9_bidi.dart';
import '../fonts/font_metrics.dart';
import '../fonts/font_subsetter.dart';
import '../fonts/gpos_mark_to_base.dart';
import '../fonts/office_font_set.dart';
import '../fonts/office_typeface.dart';
import '../fonts/sfnt_parser.dart';
import '../opc/opc_archive.dart';
import '../opc/repair/office_repair.dart';
import '../sheet/formula/formula_eval.dart';
import '../sheet/model/sml_conditional_format.dart';
import '../sheet/model/sml_workbook.dart';
import '../sheet/serial/sheet_print_pictures.dart';
import '../sheet/serial/sheet_serial.dart';
import '../sheet/shared_strings.dart';
import '../sheet/styles/sml_styles.dart';
import '../slide/model/pml_presentation.dart';
import '../slide/serial/slide_serial.dart';
import '../visual/drawingml_visual_io.dart';
import '../visual/office_visual.dart';
import '../word/layout/word_layout.dart';
import '../word/math/omml_layout.dart';
import '../word/model/wml_document.dart';
import '../word/model/wml_run_edit.dart';
import '../word/model/word_link.dart';
import '../word/model/word_toc.dart';
import '../word/model/word_tree.dart';
import '../word/properties/wml_properties.dart';
import '../word/serial/word_deserializer.dart';
import 'file/text/pdf_std14.dart';
import 'office_pdf_visuals.dart';
import 'pdf_canvas.dart';
import 'pdf_document.dart';
import 'pdf_font.dart';
import 'pdf_image.dart';
import 'pdf_save_options.dart';

part 'office_pdf_sheet_header.dart';

typedef _SheetLabelRun = ({
  String text,
  double size,
  String? family,
  bool bold,
  bool italic,
  String color,
  String underline,
  double baselineOffset,
});

/// Print layout for worksheet PDF (Office Print defaults to A4 portrait).
class PdfSheetPrintOptions {
  /// PdfSheetPrintOptions API.
  const PdfSheetPrintOptions({
    this.pageWidth = 595.28,
    this.pageHeight = 841.89,
    this.margin = 36,
    this.showGridlines = true,
    this.showHeadings = true,
    this.fitToPage = false,
    this.useWorksheetPageSetup = false,
    this.paperOverride,
    this.landscapeOverride,
    this.marginOverride,
    this.gridlinesOverride,
    this.headingsOverride,
    this.scalePercentOverride,
    this.fitOverride,
    this.fitWidthOnly = false,
    this.pageBorder = false,
  });

  /// a4Portrait API.
  factory PdfSheetPrintOptions.a4Portrait() => const PdfSheetPrintOptions();

  /// a4Landscape API.
  factory PdfSheetPrintOptions.a4Landscape() =>
      const PdfSheetPrintOptions(pageWidth: 841.89, pageHeight: 595.28);

  /// letter API.
  factory PdfSheetPrintOptions.letter() =>
      const PdfSheetPrintOptions(pageWidth: 612, pageHeight: 792);

  /// pageWidth API.
  final double pageWidth;

  /// pageHeight API.
  final double pageHeight;

  /// margin API.
  final double margin;

  /// showGridlines API.
  final bool showGridlines;

  /// showHeadings API.
  final bool showHeadings;

  /// fitToPage API.
  final bool fitToPage;

  /// Respect the paper, margins and scaling of worksheets that define them.
  final bool useWorksheetPageSetup;

  /// Optional overrides that retain unrelated worksheet print settings.
  final ({double width, double height})? paperOverride;
  final bool? landscapeOverride;
  final double? marginOverride;
  final bool? gridlinesOverride;
  final bool? headingsOverride;
  final int? scalePercentOverride;
  final bool? fitOverride;
  final bool fitWidthOnly;
  final bool pageBorder;
}

/// How a deck is paginated — matching PowerPoint's print what.
enum PdfSlideExportMode { slides, notesPages }

/// Office-faithful PDF 1.7 export for Word, Excel, and PowerPoint models.
///
/// Word uses the layout engine (pages, tables, headers/footers, visuals).
/// Excel prints each sheet as a paginated grid with evaluated values.
/// PowerPoint emits one landscape page per slide with fills, rotation, and media.
abstract final class OfficePdfExport {
  /// fromBytes API.
  static Uint8List fromBytes(
    Uint8List bytes, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
    String? password,
  }) {
    final OpcPackage package = OfficeRepair.open(bytes, password: password);
    switch (package.kind) {
      case OpcPackageKind.word:
        return word(
          WordDeserializer().read(package),
          font: font,
          fonts: fonts,
          saveOptions: saveOptions,
          title: title,
        );
      case OpcPackageKind.sheet:
        return workbook(
          SheetDeserializer().read(package),
          font: font,
          fonts: fonts,
          saveOptions: saveOptions,
          title: title,
        );
      case OpcPackageKind.slide:
        return presentation(
          SlideDeserializer().read(package),
          font: font,
          fonts: fonts,
          saveOptions: saveOptions,
          title: title,
        );
      case OpcPackageKind.unknown:
        throw const FormatException(
          'Unsupported Office package for PDF export',
        );
    }
  }

  /// word API.
  static Uint8List word(
    WmlDocument document, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
    LaidOutDocument? laidOut,
    int pageFrom = 1,
    int? pageTo,
  }) {
    final OfficeFontSet set = fonts ?? OfficeFontSet.single(font);
    final LaidOutDocument laid = _layoutWord(document, set, laidOut);
    final Set<int> cps = <int>{};
    _collectWordCodepoints(laid, cps);
    final _FontPack pack = _FontPack.build(set, cps);
    final PdfDocument pdf = PdfDocument(title: title);
    final _PdfImageBank images = _PdfImageBank();
    final int from = pageFrom.clamp(1, math.max(1, laid.pages.length));
    final int to = (pageTo ?? laid.pages.length).clamp(from, laid.pages.length);
    final Map<int, int> layoutToPdf = <int, int>{};
    var pdfPageIndex = 0;
    for (final LaidOutPage page
        in laid.pages.skip(from - 1).take(to - from + 1)) {
      layoutToPdf[page.index] = pdfPageIndex++;
      final _PageSink sink = _PageSink(page.width, page.height, pack, images);
      sink.canvas.fillRect(0, 0, page.width, page.height, 'FFFFFF');
      for (final LaidOutBox frame in page.frames) {
        _paintFrame(sink, frame);
      }
      _paintWordBodyLines(sink, page);
      for (final LaidOutLine line in page.header) {
        _paintWordLine(sink, line);
      }
      for (final LaidOutLine line in page.footer) {
        _paintWordLine(sink, line);
      }
      for (final LaidOutLine line in page.notes) {
        _paintWordLine(sink, line);
      }
      _collectWordLinks(sink, page, laid, document, layoutToPdf);
      sink.finish(pdf);
    }
    _addWordOutlines(pdf, document, laid, layoutToPdf);
    if (pdf.pages.isEmpty) {
      pdf.addPage(
        PdfPage(
          width: 595.28,
          height: 841.89,
          content: PdfCanvas(595.28, 841.89).toStream(),
        ),
      );
    }
    return pdf.save(faces: pack.faces, options: saveOptions);
  }

  /// Print a workbook. [workbookFileName] supplies the basename for &F in
  /// worksheet headers and footers.
  static Uint8List workbook(
    SmlWorkbook book, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
    String? workbookFileName,
    PdfSheetPrintOptions options = const PdfSheetPrintOptions(),
    int sheetFrom = 1,
    int? sheetTo,
  }) {
    final OfficeFontSet set = fonts ?? OfficeFontSet.single(font);
    final baseFileName = workbookFileName?.split(RegExp(r'[\\/]')).last ?? '';
    final Set<int> cps = <int>{0x2b, 0x2d, 0x2e, 0x2c};
    for (final SmlWorksheet sheet in book.sheets) {
      _collectShaped(sheet.name, cps);
      for (final SmlCell cell in sheet.allCells) {
        _collectShaped(_sheetDisplay(book, sheet, cell).text, cps);
      }
      for (final SmlDrawing drawing in sheet.drawings) {
        _collectShaped(drawing.visual.title, cps);
        if (drawing.visual.importedLineChart case final chart?) {
          for (final index in chart.labelIndices) {
            _collectShaped(chart.categories[index], cps);
          }
          for (final series in chart.series) {
            _collectShaped(series.name, cps);
          }
          _collectShaped(drawing.visual.chart.categoryTitle, cps);
        }
        for (final point in drawing.visual.points) {
          _collectShaped(point.label, cps);
        }
      }
    }
    for (int i = 0; i < 26; i++) {
      cps.add(65 + i);
    }
    for (int i = 0x30; i <= 0x39; i++) {
      cps.add(i);
    }
    for (final SmlWorksheet sheet in book.sheets) {
      var maxCol = 0;
      for (final SmlCell cell in sheet.allCells) {
        if (cell.ref.col > maxCol) {
          maxCol = cell.ref.col;
        }
      }
      for (int c = 0; c <= maxCol; c++) {
        cps.addAll(SmlCellRef(c, 0).a1.replaceAll(RegExp(r'\d+'), '').runes);
      }
    }
    final normalDigitPoints = _normalDigitWidthPoints(
      book.styles?.normalFont,
      set,
    );
    final measuredPixels = ((normalDigitPoints ?? 0) * 96 / 72).round();
    final digitWidth =
        book.columnMetrics?.maximumDigitWidthPx ??
        (measuredPixels > 0 ? measuredPixels : null);
    final _FontPack pack = _FontPack.build(set, cps);
    final PdfDocument pdf = PdfDocument(title: title);
    final _PdfImageBank images = _PdfImageBank();
    final plans = <(String, _WorksheetPrintPlan)>[];
    var totalPages = 0;
    final int from = sheetFrom.clamp(1, math.max(1, book.sheets.length));
    final int to = (sheetTo ?? book.sheets.length).clamp(
      from,
      book.sheets.length,
    );
    for (int i = from - 1; i < to; i++) {
      final SmlWorksheet sheet = book.sheets[i];
      if (options.useWorksheetPageSetup &&
          sheet.allCells.isEmpty &&
          sheet.drawings.isEmpty &&
          sheet.merges.isEmpty &&
          sheet.printArea == null) {
        continue;
      }
      final plan = _planWorksheetPrint(
        pdf,
        book,
        sheet,
        pack,
        options,
        images,
        digitWidth,
        normalDigitPoints?.round(),
        baseFileName,
      );
      plans.add((sheet.name, plan));
      totalPages += plan.pageCount;
    }
    // The first printed worksheet can set the starting number for the job.
    var pageNumber = plans.firstOrNull?.$2.startPage ?? 1;
    for (final (sheetName, plan) in plans) {
      final pageIndex = pdf.pages.length;
      plan.draw(pageNumber, totalPages);
      pdf.addOutline(PdfOutlineItem(title: sheetName, pageIndex: pageIndex));
      pageNumber += plan.pageCount;
    }
    if (totalPages == 0) {
      final (width, height) = _sheetPaper(options, null);
      final canvas = PdfCanvas(width, height);
      if (options.pageBorder) {
        final margin = (options.marginOverride ?? options.margin).clamp(
          6.0,
          math.min(width, height) / 2 - 1,
        );
        canvas.strokeRect(
          margin,
          margin,
          width - 2 * margin,
          height - 2 * margin,
          '000000',
        );
      }
      pdf.addPage(
        PdfPage(width: width, height: height, content: canvas.toStream()),
      );
    }
    return pdf.save(faces: pack.faces, options: saveOptions);
  }

  /// One landscape page per slide, or two slides stacked on one A4 page.
  static Uint8List presentation(
    PmlPresentation deck, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
    PdfSlideExportMode mode = PdfSlideExportMode.slides,
    int slidesPerPage = 1,
    int slideFrom = 1,
    int? slideTo,
  }) {
    final OfficeFontSet set = fonts ?? OfficeFontSet.single(font);
    final double slideW = deck.slideWidth / 12700;
    final double slideH = deck.slideHeight / 12700;
    final bool notes = mode == PdfSlideExportMode.notesPages;
    if (slidesPerPage != 1 && slidesPerPage != 2) {
      throw ArgumentError('slides per page is 1 or 2, not an N-up sheet');
    }
    final bool pair = slidesPerPage == 2;
    final double pageW = notes || pair ? 595.28 : slideW;
    final double pageH = notes || pair ? 841.89 : slideH;
    final Set<int> cps = <int>{};
    for (final PmlSlide slide in deck.slides) {
      _collectShaped(slide.notes, cps);
      for (final PmlShape shape in <PmlShape>[
        ...slide.backgroundShapes,
        ...slide.shapes,
      ]) {
        _collectShaped(deck.resolveText(shape, slide), cps);
        if (shape.visual != null) {
          _collectShaped(shape.visual!.title, cps);
          for (final point in shape.visual!.points) {
            _collectShaped(point.label, cps);
          }
        }
      }
    }
    for (final PmlShape shape in deck.master.shapes) {
      _collectShaped(shape.text, cps);
    }
    final _FontPack pack = _FontPack.build(set, cps);
    final PdfDocument pdf = PdfDocument(title: title);
    final _PdfImageBank images = _PdfImageBank();
    final int from = slideFrom.clamp(1, math.max(1, deck.slides.length));
    final int to = (slideTo ?? deck.slides.length).clamp(
      from,
      deck.slides.length,
    );
    if (pair) {
      return _twoSlidesPerPage(
        deck: deck,
        pdf: pdf,
        pack: pack,
        images: images,
        pageW: pageW,
        pageH: pageH,
        slideW: slideW,
        slideH: slideH,
        from: from,
        to: to,
        faces: pack.faces,
        saveOptions: saveOptions,
      );
    }
    for (int i = from - 1; i < to; i++) {
      final PmlSlide slide = deck.slides[i];
      final _PageSink sink = _PageSink(pageW, pageH, pack, images);
      sink.canvas.fillRect(0, 0, pageW, pageH, 'FFFFFF');
      final double ox = notes ? 36 : 0;
      final double oy = notes ? 36 : 0;
      final double scale = notes
          ? math.min((pageW - 72) / slideW, 420 / slideH)
          : 1;
      sink.canvas.save();
      if (notes) {
        sink.canvas.clipRect(ox, oy, slideW * scale, slideH * scale);
        sink.canvas.translateScale(ox, oy, scale);
      }
      sink.canvas.fillRect(0, 0, slideW, slideH, _slideBackground(deck, slide));
      for (final PmlShape shape in _slideBackgroundShapes(deck, slide)) {
        _paintShape(sink, deck, slide, shape);
      }
      for (final PmlShape shape in slide.shapes) {
        _paintShape(sink, deck, slide, shape);
      }
      sink.canvas.restore();
      void linkShapes(Iterable<PmlShape> shapes, {required bool scaled}) {
        for (final PmlShape shape in shapes) {
          if (shape.hyperlinkUrl.isEmpty) {
            continue;
          }
          final double x = shape.transform.xPoints;
          final double y = shape.transform.yPoints;
          final double w = shape.transform.widthPoints;
          final double h = shape.transform.heightPoints;
          if (scaled) {
            sink.links.add(
              PdfLinkAnnot(
                x: ox + x * scale,
                y: oy + y * scale,
                width: w * scale,
                height: h * scale,
                uri: shape.hyperlinkUrl,
              ),
            );
          } else {
            sink.links.add(
              PdfLinkAnnot(
                x: x,
                y: y,
                width: w,
                height: h,
                uri: shape.hyperlinkUrl,
              ),
            );
          }
        }
      }

      linkShapes(_slideBackgroundShapes(deck, slide), scaled: notes);
      linkShapes(slide.shapes, scaled: notes);
      if (notes) {
        sink.drawText(
          '${i + 1} / ${deck.slides.length}',
          36,
          36 + slideH * scale + 18,
          9,
          '595959',
        );
        if (slide.notes.isNotEmpty) {
          _wrapShapeText(
            sink,
            slide.notes,
            36,
            36 + slideH * scale + 36,
            pageW - 72,
            11,
            '222222',
          );
        }
      }
      final String outlineTitle = _slideOutlineTitle(deck, slide, i);
      pdf.addOutline(
        PdfOutlineItem(title: outlineTitle, pageIndex: pdf.pages.length),
      );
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
    return pdf.save(faces: pack.faces, options: saveOptions);
  }

  /// Two slides stacked on one A4 page. Not a MediaBox swap and not booklet imposition.
  static Uint8List _twoSlidesPerPage({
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
        sink.canvas.fillRect(
          0,
          0,
          slideW,
          slideH,
          _slideBackground(deck, slide),
        );
        for (final PmlShape shape in _slideBackgroundShapes(deck, slide)) {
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

        linkShapes(_slideBackgroundShapes(deck, slide));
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

  static LaidOutDocument _layoutWord(
    WmlDocument document,
    OfficeFontSet set,
    LaidOutDocument? laidOut,
  ) {
    WordLink.ensureHeadingBookmarks(document);
    WordToc.refreshEmpty(document);
    WordToc.rebindHeadings(document);
    final WordLayoutEngine engine = WordLayoutEngine(
      font:
          set.primary ?? (set.embeddable.isEmpty ? null : set.embeddable.first),
      fonts: set.isEmpty ? null : set,
    );
    LaidOutDocument laid = laidOut ?? engine.layout(document);
    if (WordToc.syncPageNumbers(document, laid)) {
      laid = engine.layout(document);
    }
    return laid;
  }

  static ({int page, double y})? _pageOfParagraph(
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

  static void _collectWordLinks(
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

  static void _addWordOutlines(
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

  static String _slideOutlineTitle(
    PmlPresentation deck,
    PmlSlide slide,
    int index,
  ) {
    for (final PmlShape shape in slide.shapes) {
      final String text = deck.resolveText(shape, slide).trim();
      if (text.isNotEmpty) {
        return text.length > 80 ? '${text.substring(0, 80)}…' : text;
      }
    }
    return 'Slide ${index + 1}';
  }

  static void _addGlyphLinks(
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

  static void _collectWordCodepoints(LaidOutDocument laid, Set<int> cps) {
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

  static void _paintFrame(_PageSink sink, LaidOutBox frame) {
    if (frame.kind == LaidOutBoxKind.tocEntry) {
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
    if (frame.strokeColor.isNotEmpty && frame.strokeColor != '00000000') {
      final bool edges =
          frame.kind == LaidOutBoxKind.tableCell &&
          !(frame.strokeTop &&
              frame.strokeRight &&
              frame.strokeBottom &&
              frame.strokeLeft);
      if (edges || frame.kind == LaidOutBoxKind.tableCell) {
        sink.canvas.setStrokeColor(frame.strokeColor);
        sink.canvas.setLineWidth(frame.strokeWidth.clamp(0.25, 2.0));
        if (frame.strokeTop) {
          sink.canvas.moveTo(frame.x, frame.y);
          sink.canvas.lineTo(frame.x + frame.width, frame.y);
          sink.canvas.stroke();
        }
        if (frame.strokeBottom) {
          sink.canvas.moveTo(frame.x, frame.y + frame.height);
          sink.canvas.lineTo(frame.x + frame.width, frame.y + frame.height);
          sink.canvas.stroke();
        }
        if (frame.strokeLeft) {
          sink.canvas.moveTo(frame.x, frame.y);
          sink.canvas.lineTo(frame.x, frame.y + frame.height);
          sink.canvas.stroke();
        }
        if (frame.strokeRight) {
          sink.canvas.moveTo(frame.x + frame.width, frame.y);
          sink.canvas.lineTo(frame.x + frame.width, frame.y + frame.height);
          sink.canvas.stroke();
        }
      } else {
        sink.canvas.strokeRect(
          frame.x,
          frame.y,
          frame.width,
          frame.height,
          frame.strokeColor,
        );
      }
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
    OfficePdfVisuals.paint(
      sink.canvas,
      frame.x,
      frame.y,
      frame.width,
      frame.height,
      visual,
      sink.images,
      drawText: sink.drawText,
      nextImageName: sink.nextImageName,
    );
  }

  static void _paintOmml(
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

  static void _paintOmmlStroke(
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

  static void _paintWordBodyLines(_PageSink sink, LaidOutPage page) {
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

  static void _paintWordLine(_PageSink sink, LaidOutLine line) {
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
        sink.drawGlyph(line.glyphs[index]);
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

  static double _estimateTextWidth(_PageSink sink, String text, double size) {
    final SfntFont? font = sink.pack.layoutFont;
    if (font != null) {
      return FontMetrics(font: font, fontSizePoints: size).measureText(text);
    }
    return text.length * size * 0.5;
  }

  static void _paintTocLeader(
    _PageSink sink,
    double fromX,
    double toX,
    double y,
  ) {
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

  static void _paintGlyphChrome(_PageSink sink, LaidOutGlyph g) {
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
        sink.canvas.curveTo(
          wx + 0.8,
          base - 1.1,
          wx + 1.6,
          base + 1.1,
          nx,
          base,
        );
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

  /// Sheet CSS-pixel sizes → PDF points (96 CSS dpi).
  static double _sheetPxToPt(double px) => px * 72 / 96;

  static double? _normalDigitWidthPoints(
    SmlNormalFont? normal,
    OfficeFontSet fonts,
  ) {
    if (normal == null) return null;
    final face = fonts.resolve(
      0x30,
      family: normal.family,
      weight: normal.bold ? 700 : 400,
      italic: normal.italic,
    );
    if (face == null ||
        (!face.matches(normal.family) &&
            face.font.familyName.toLowerCase() !=
                normal.family.toLowerCase())) {
      return null;
    }
    final metrics = FontMetrics(
      font: face.font,
      fontSizePoints: normal.sizePoints,
    );
    var width = 0.0;
    for (var digit = 0x30; digit <= 0x39; digit++) {
      if (face.font.glyphIdFor(digit) == 0) return null;
      width = math.max(width, metrics.characterWidth(digit));
    }
    return width.isFinite && width > 0 ? width : null;
  }

  static (double, double) _sheetPaper(
    PdfSheetPrintOptions options,
    SmlPageSetup? setup,
  ) {
    if (options.paperOverride == null && options.landscapeOverride == null) {
      if (setup == null) return (options.pageWidth, options.pageHeight);
      return setup.orientation == SmlPageOrientation.landscape
          ? (setup.paperHeightIn * 72, setup.paperWidthIn * 72)
          : (setup.paperWidthIn * 72, setup.paperHeightIn * 72);
    }
    final paper = options.paperOverride;
    final baseWidth =
        paper?.width ??
        (setup == null ? options.pageWidth : setup.paperWidthIn * 72);
    final baseHeight =
        paper?.height ??
        (setup == null ? options.pageHeight : setup.paperHeightIn * 72);
    final landscape =
        options.landscapeOverride ??
        (setup == null
            ? options.pageWidth > options.pageHeight
            : setup.orientation == SmlPageOrientation.landscape);
    final pageW = landscape
        ? math.max(baseWidth, baseHeight)
        : math.min(baseWidth, baseHeight);
    final pageH = landscape
        ? math.min(baseWidth, baseHeight)
        : math.max(baseWidth, baseHeight);
    return (pageW, pageH);
  }

  static _WorksheetPrintPlan _planWorksheetPrint(
    PdfDocument pdf,
    SmlWorkbook book,
    SmlWorksheet sheet,
    _FontPack pack,
    PdfSheetPrintOptions options,
    _PdfImageBank images,
    int? digitWidth,
    int? digitPoints,
    String workbookFileName,
  ) {
    final conditionalFormats = SmlConditionalResolver(
      sheet: sheet,
      workbook: book,
    );
    final setup = options.useWorksheetPageSetup ? sheet.pageSetup : null;
    final (pageW, pageH) = _sheetPaper(options, setup);
    double margin(double? inches, double extent) {
      final override = options.marginOverride;
      if (override != null) return override.clamp(0, extent / 2 - 20);
      return inches != null &&
              inches.isFinite &&
              inches >= 0 &&
              inches * 72 < extent / 2
          ? inches * 72
          : options.margin;
    }

    final left = margin(setup?.marginLeftIn, pageW);
    final right = margin(setup?.marginRightIn, pageW);
    final top = margin(setup?.marginTopIn, pageH);
    final bottom = margin(setup?.marginBottomIn, pageH);
    final showHeadings =
        options.headingsOverride ??
        setup?.printHeadings ??
        options.showHeadings;
    final showGridlines =
        options.gridlinesOverride ??
        setup?.printGridlines ??
        options.showGridlines;
    final gutter = showHeadings ? 28.0 : 0.0;
    final band = setup == null ? 18.0 : 0.0;
    final headingH = showHeadings ? 14.0 : 0.0;

    final filter = switch (sheet.autoFilter) {
      final active? when active.enabled => active,
      _ => null,
    };
    final filteredRows = <int, bool>{};
    bool rowHidden(int row) =>
        sheet.isRowHidden(row) ||
        (filter != null &&
            row > filter.range.minRow &&
            row <= filter.range.maxRow &&
            filteredRows.putIfAbsent(
              row,
              () => filter.isRowHidden(sheet, row),
            ));

    final authoredRows = options.useWorksheetPageSetup && book.package != null;
    // An inferred native print range starts at A1, including empty leading
    // rows and columns. An explicit print area supplies its own origin.
    final useGridOrigin = authoredRows && setup != null;
    final area = sheet.printArea;
    final fixedCols =
        area != null &&
        (area.minCol != 0 || area.maxCol != SmlWorksheet.excelColumnCount - 1);
    final fixedRows =
        area != null &&
        (area.minRow != 0 || area.maxRow != SmlWorksheet.excelRowCount - 1);
    var minCol = area?.minCol ?? 0;
    var maxCol = fixedCols ? area.maxCol : 0;
    var minRow = area?.minRow ?? 0;
    var maxRow = fixedRows ? area.maxRow : 0;
    if (!fixedCols || !fixedRows) {
      var found = false;
      void include(int c0, int r0, int c1, int r1) {
        if (fixedCols && (c1 < minCol || c0 > maxCol) ||
            fixedRows && (r1 < minRow || r0 > maxRow)) {
          return;
        }
        if (!fixedCols) {
          minCol = !found && area == null && !useGridOrigin
              ? c0
              : math.min(minCol, c0);
          maxCol = math.max(maxCol, c1);
        }
        if (!fixedRows) {
          minRow = !found && area == null && !useGridOrigin
              ? r0
              : math.min(minRow, r0);
          maxRow = math.max(maxRow, r1);
        }
        found = true;
      }

      for (final cell in sheet.allCells) {
        if (sheet.isColumnHidden(cell.ref.col) || rowHidden(cell.ref.row)) {
          continue;
        }
        if (cell.hasContent ||
            (options.useWorksheetPageSetup &&
                (cell.fillRgb.isNotEmpty ||
                    cell.borderRgb.isNotEmpty ||
                    book.styles?.bordersAt(cell.styleIndex) != null))) {
          include(cell.ref.col, cell.ref.row, cell.ref.col, cell.ref.row);
        }
      }
      for (final drawing in sheet.drawings) {
        final end = drawing.twoCellEnd;
        include(
          drawing.col,
          drawing.row,
          end == null
              ? drawing.col + 4
              : math.max(drawing.col, end.col - (end.colEmu == 0 ? 1 : 0)),
          end == null
              ? drawing.row + 8
              : math.max(drawing.row, end.row - (end.rowEmu == 0 ? 1 : 0)),
        );
      }
      for (final merge in sheet.merges) {
        // A merge across an entire axis paints within the occupied extent.
        // Its far edge should not pull the whole grid into a print job.
        include(
          merge.c0,
          merge.r0,
          merge.c0 == 0 && merge.c1 == SmlWorksheet.excelColumnCount - 1
              ? merge.c0
              : merge.c1,
          merge.r0 == 0 && merge.r1 == SmlWorksheet.excelRowCount - 1
              ? merge.r0
              : merge.r1,
        );
      }
      if (!found && area == null) {
        maxCol = 4;
        maxRow = 12;
      }
    }

    double printColumnWidth(int col) {
      if (sheet.isColumnHidden(col)) return 0;
      if (setup != null && digitPoints != null && digitPoints > 0) {
        // Excel's macOS print layout quantizes the Normal digit in points,
        // then rounds each native character width in that coordinate space.
        final native = sheet.unchangedNativeColumnWidth(col);
        if (native != null) {
          return math.max(4, (native * digitPoints).roundToDouble());
        }
        if (book.package != null && !sheet.columnWidths.containsKey(col)) {
          // Excel adds five print points after measuring the base width in
          // whole-point Normal digits. The worksheet grid uses pixel padding.
          final digits = sheet.nativeBaseColumnWidth ?? 8;
          return (digits * digitPoints + 5).toDouble();
        }
      }
      return math.max(
        4,
        _sheetPxToPt(sheet.columnWidth(col, projectedDigitWidthPx: digitWidth)),
      );
    }

    final bool rtl = sheet.rightToLeft;
    final fit = options.fitOverride ?? setup?.fitToPage ?? options.fitToPage;
    final fitWidth = options.fitOverride == true ? 1 : setup?.fitToWidth ?? 1;
    bool wraps(SmlCell cell, String text) =>
        text.contains('\n') ||
        (cell.wrapText ?? book.styles?.wrapAt(cell.styleIndex) ?? false);

    bool canOverflow(SmlCell cell, bool numeric, bool wrap) =>
        !rtl &&
        !numeric &&
        !wrap &&
        (cell.horizontalAlign == SmlHAlign.general ||
            cell.horizontalAlign == SmlHAlign.left);

    final normalFont = book.styles?.normalFont;
    final normalFontFamily = normalFont?.family.trim().toLowerCase();
    // Each indent level is three whole-point spaces in Excel's Normal font.
    final indentStep =
        3 *
        pack
            .widthOf(
              0x20,
              normalFont?.sizePoints ?? 11,
              family: normalFont?.family,
              weight: normalFont?.bold == true ? 700 : 400,
              italic: normalFont?.italic ?? false,
            )
            .round();
    double indentation(SmlCell cell) {
      if (cell.horizontalAlign != SmlHAlign.left &&
          cell.horizontalAlign != SmlHAlign.right) {
        return 0;
      }
      return ((book.styles?.indentationAt(cell.styleIndex) ?? 0) * indentStep)
          .toDouble();
    }

    bool nativeWrappedLabel(String text) =>
        authoredRows && _PageSink._winAnsiOnly(text);

    bool simpleInlineLabel(SmlCell cell, String text) =>
        !wraps(cell, text) &&
        !text.contains('\r') &&
        !text.contains('\u00ad') &&
        _PageSink._winAnsiOnly(text);

    bool nativeInlineLabel(SmlCell cell, String text) =>
        authoredRows &&
        simpleInlineLabel(cell, text) &&
        book.styles?.verticalAlignAt(cell.styleIndex) == null;

    _SheetLabelRun plainLabelRun(
      SmlCell cell,
      String text,
      double size,
      String color,
    ) => (
      text: text,
      size: size,
      color: color,
      family: book.styles?.familyAt(cell.styleIndex),
      bold: cell.fontBold,
      italic: book.styles?.italicAt(cell.styleIndex) ?? false,
      underline: book.styles?.underlineAt(cell.styleIndex) ?? 'none',
      baselineOffset: 0,
    );

    List<_SheetLabelRun> richLabelRuns(
      SmlCell cell,
      String text,
      double scale,
      String color, {
      String? conditionalColor,
    }) {
      final rich = cell.richString;
      if (rich == null ||
          rich.runs.isEmpty ||
          (wraps(cell, text)
              ? !_PageSink._winAnsiOnly(text)
              : !simpleInlineLabel(cell, text)) ||
          rich.runs.map((run) => run.text).join() != text) {
        return const [];
      }
      final family = book.styles?.familyAt(cell.styleIndex);
      final italic = book.styles?.italicAt(cell.styleIndex) ?? false;
      final runs = <_SheetLabelRun>[];
      for (final run in rich.runs) {
        if (run.text.isEmpty) continue;
        final base = run.size ?? cell.fontSize;
        final position = run.verticalPosition;
        // Excel reduces and positions scripts in whole points before zoom.
        final scriptSize = math.max(1.0, (base * 2 / 3).floorToDouble());
        final offset = switch (position) {
          SmlRunVerticalPosition.superscript => -(base / 2).floorToDouble(),
          SmlRunVerticalPosition.subscript => (base / 5).floorToDouble(),
          SmlRunVerticalPosition.baseline => 0.0,
        };
        runs.add((
          text: run.text,
          size:
              (position == SmlRunVerticalPosition.baseline
                  ? base
                  : scriptSize) *
              scale,
          family: run.family ?? family,
          bold: run.bold ?? cell.fontBold,
          italic: run.italic ?? italic,
          color: conditionalColor ?? (run.rgb.isEmpty ? color : run.rgb),
          underline: run.underline,
          baselineOffset: offset * scale,
        ));
      }
      return runs;
    }

    double labelWidth(
      String text,
      double size,
      String? family,
      bool bold,
      bool italic,
    ) {
      var width = 0.0;
      for (final cp in text.runes) {
        if (cp < 32) continue;
        width += pack.widthOf(
          cp,
          size,
          family: family,
          weight: bold ? 700 : 400,
          italic: italic,
        );
      }
      return width;
    }

    double worksheetGlyphAdvance(
      _SheetLabelRun run,
      int codePoint,
      double scale,
    ) {
      final width = pack.widthOf(
        codePoint,
        authoredRows ? run.size / scale : run.size,
        family: run.family,
        weight: run.bold ? 700 : 400,
        italic: run.italic,
      );
      // Excel rounds the unscaled glyph advance before applying print zoom.
      return authoredRows ? width.roundToDouble() * scale : width;
    }

    double worksheetRunWidth(_SheetLabelRun run, double scale) {
      var width = 0.0;
      for (final codePoint in run.text.runes) {
        if (codePoint >= 32) {
          width += worksheetGlyphAdvance(run, codePoint, scale);
        }
      }
      return width;
    }

    String cellFill(int col, int row, SmlCell? cell) =>
        conditionalFormats.resolve(SmlCellRef(col, row)).fillRgb ??
        cell?.fillRgb ??
        '';

    bool blocksOverflow(int col, int row, String sourceFill) {
      final neighbor = sheet.rows[row]?.cells[col];
      final fill = cellFill(col, row, neighbor);
      return neighbor?.formula != null ||
          (neighbor?.asString.isNotEmpty ?? false) ||
          sheet.mergeAt(col, row) != null ||
          (fill.isNotEmpty && (!authoredRows || fill != sourceFill));
    }

    final List<double> colPts = <double>[
      for (int c = minCol; c <= maxCol; c++) printColumnWidth(c),
    ];
    final labelOverflow = <int, Map<int, int>>{};
    if (options.useWorksheetPageSetup &&
        area == null &&
        !rtl &&
        (authoredRows || (fit && fitWidth > 0))) {
      // Unwrapped labels in an inferred print area can extend the printable
      // range. This applies to both fitted and fixed-scale worksheet jobs.
      for (final cell in sheet.allCells) {
        if (!cell.hasContent ||
            sheet.isColumnHidden(cell.ref.col) ||
            rowHidden(cell.ref.row)) {
          continue;
        }
        final shown = _sheetDisplay(book, sheet, cell);
        if (shown.text.isEmpty ||
            !canOverflow(cell, shown.number != null, wraps(cell, shown.text)) ||
            sheet.mergeAtRef(cell.ref) != null) {
          continue;
        }
        final family = book.styles?.familyAt(cell.styleIndex);
        final italic = book.styles?.italicAt(cell.styleIndex) ?? false;
        final rich = richLabelRuns(cell, shown.text, 1, shown.color);
        final runs = rich.isEmpty && nativeInlineLabel(cell, shown.text)
            ? [plainLabelRun(cell, shown.text, cell.fontSize, shown.color)]
            : rich;
        final width = runs.isEmpty
            ? labelWidth(
                shown.text,
                cell.fontSize,
                family,
                cell.fontBold,
                italic,
              )
            : runs.fold<double>(
                0,
                (sum, run) => sum + worksheetRunWidth(run, 1),
              );
        final padding = authoredRows && runs.isNotEmpty ? 4.0 : 6.0;
        var remaining =
            width + padding + indentation(cell) - colPts[cell.ref.col - minCol];
        if (remaining <= 0) continue;
        final sourceFill = cellFill(cell.ref.col, cell.ref.row, cell);
        var end = cell.ref.col;
        while (remaining > 0 && end + 1 < SmlWorksheet.excelColumnCount) {
          final col = end + 1;
          if (blocksOverflow(col, cell.ref.row, sourceFill)) break;
          if (col > maxCol) {
            colPts.add(printColumnWidth(col));
            maxCol = col;
          }
          remaining -= colPts[col - minCol];
          end = col;
        }
        if (end > cell.ref.col) {
          (labelOverflow[cell.ref.row] ??= {})[cell.ref.col] = end;
        }
      }
    }
    final fixedPrintPercent =
        options.scalePercentOverride ?? setup?.scale ?? 100;
    final rowMeasure = _PageSink(0, 0, pack, images);
    int nativeLineAdvance(double size) => (size * 1.25 - 1e-9).ceil();
    bool nativeBottomLines(SmlCell cell, String text) =>
        authoredRows &&
        text.contains('\n') &&
        book.styles?.verticalAlignAt(cell.styleIndex) == null;

    double automaticRowHeight(int row, double stored) {
      final sourceRow = sheet.rows[row];
      final layout = sourceRow?.nativeLayout;
      final hasThickBorder =
          (layout?.thickTop ?? false) || (layout?.thickBottom ?? false);
      // Fractional thick-bordered rows round up. Whole-point Calibri 12
      // caches already include a grid allowance that Excel drops in print.
      final cachedGridAllowance =
          hasThickBorder &&
          normalFontFamily == 'calibri' &&
          normalFont?.sizePoints == 12 &&
          stored == stored.roundToDouble();
      var needed = cachedGridAllowance
          ? stored - 1
          : hasThickBorder
          ? (stored + 1e-9).floorToDouble() + 1
          : stored.roundToDouble();
      final cells = sourceRow?.cells;
      if (cells == null) return needed;
      var largestPopulatedFont = 0.0;
      SmlCell? largestCell;
      SmlCell? largestBlank;
      for (final cell in cells.values) {
        if (cell.fontSize > (largestCell?.fontSize ?? 0)) largestCell = cell;
        if (cell.hasContent) {
          largestPopulatedFont = math.max(largestPopulatedFont, cell.fontSize);
        } else if (cell.fontSize > (largestBlank?.fontSize ?? 0)) {
          largestBlank = cell;
        }
      }
      // This font combination uses a 15-point single-line print row even
      // when Excel caches 16 points for the worksheet grid.
      if (normalFontFamily == 'aptos narrow' &&
          normalFont?.sizePoints == 11 &&
          largestCell != null &&
          largestCell.fontSize == 12 &&
          book.styles?.familyAt(largestCell.styleIndex)?.trim().toLowerCase() ==
              'franklin gothic book' &&
          needed == 16 &&
          !hasThickBorder &&
          cells.values.every(
            (cell) =>
                !cell.hasContent ||
                (!wraps(cell, cell.asString) && cell.richString == null),
          )) {
        return 15;
      }
      if (largestPopulatedFont > 0 &&
          largestBlank != null &&
          largestBlank.fontSize > largestPopulatedFont) {
        final style = largestBlank.styleIndex;
        final family = book.styles?.familyAt(style);
        // A taller styled blank can set the row's minimum height.
        // The native row already accounts for blanks in its Normal font.
        if (!(cachedGridAllowance &&
            largestBlank.fontSize == normalFont?.sizePoints &&
            family?.trim().toLowerCase() == normalFontFamily)) {
          final blankHeight = rowMeasure.lineHeight(
            largestBlank.fontSize,
            family: family,
            bold: largestBlank.fontBold,
            italic: book.styles?.italicAt(style) ?? false,
          );
          needed = math.max(needed, (blankHeight + 2).ceilToDouble());
        }
      }
      // Excel refits uniform, top-aligned Arial rows at the print widths.
      // The cached grid height can reflect a narrower, earlier layout.
      final refitTopAlignedArial =
          !hasThickBorder &&
          (largestBlank?.fontSize ?? 0) <= largestPopulatedFont &&
          cells.values.every(
            (cell) =>
                !cell.hasContent ||
                (cell.fontSize == largestPopulatedFont &&
                    book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                        'arial' &&
                    book.styles?.verticalAlignAt(cell.styleIndex) ==
                        SmlVAlign.top &&
                    cell.richString == null &&
                    cell.ref.col >= minCol &&
                    cell.ref.col <= maxCol &&
                    !sheet.isColumnHidden(cell.ref.col) &&
                    sheet.mergeAtRef(cell.ref) == null),
          );
      var refittedHeight = 0.0;
      for (final cell in cells.values) {
        final col = cell.ref.col;
        if (col < minCol || col > maxCol || !cell.hasContent) continue;
        if (sheet.isColumnHidden(col)) continue;
        // Excel keeps the cached height when wrapped text sits in a merge.
        if (sheet.mergeAtRef(cell.ref) != null) continue;
        final shown = _sheetDisplay(book, sheet, cell);
        if (shown.text.isEmpty || !wraps(cell, shown.text)) continue;
        final width = colPts[col - minCol];
        final family = book.styles?.familyAt(cell.styleIndex);
        final italic = book.styles?.italicAt(cell.styleIndex) ?? false;
        final rich = richLabelRuns(cell, shown.text, 1, shown.color);
        final native = nativeWrappedLabel(shown.text);
        final padding = native
            ? (cell.horizontalAlign == SmlHAlign.right ? 5 : 4)
            : 6;
        final lines = rowMeasure.lineCount(
          shown.text,
          cell.fontSize,
          maxWidth: math.max(1.0, width - padding - indentation(cell)),
          nativeScale: native ? 1 : null,
          family: family,
          bold: cell.fontBold,
          italic: italic,
          forceLayout: true,
          richRuns: rich,
          preserveFinalEmptyLine: true,
        );
        var lineHeight = rowMeasure.lineHeight(
          cell.fontSize,
          family: family,
          bold: cell.fontBold,
          italic: italic,
        );
        var largest = cell.fontSize;
        for (final run in rich) {
          largest = math.max(largest, run.size);
          lineHeight = math.max(
            lineHeight,
            rowMeasure.lineHeight(
                  run.size,
                  family: run.family,
                  bold: run.bold,
                  italic: run.italic,
                ) +
                run.baselineOffset.abs(),
          );
        }
        final lineBox = (lineHeight + 3).ceil();
        // Explicit lines at the default bottom alignment share the print
        // baseline spacing. The first line carries the row's outside padding.
        final explicitLines =
            nativeBottomLines(cell, shown.text) &&
            lines == '\n'.allMatches(shown.text).length + 1;
        // Centered Calibri labels use the print line advance for the whole
        // block. Charging a padded line box per line makes auto rows too tall.
        final centeredCalibri =
            native &&
            rich.isEmpty &&
            lines > 1 &&
            family?.trim().toLowerCase() == 'calibri' &&
            book.styles?.verticalAlignAt(cell.styleIndex) == SmlVAlign.center;
        final measured = centeredCalibri
            ? lines * nativeLineAdvance(largest)
            : cachedGridAllowance && native && lines == 1
            ? nativeLineAdvance(largest) + 1
            : explicitLines
            ? lineBox + (lines - 1) * nativeLineAdvance(largest)
            : lines * lineBox;
        if (refitTopAlignedArial) {
          refittedHeight = math.max(
            refittedHeight,
            (native ? lines * nativeLineAdvance(largest) + 2 : measured)
                .toDouble(),
          );
        }
        needed = math.max(needed, measured.toDouble());
      }
      return math.min(409.5, refittedHeight > 0 ? refittedHeight : needed);
    }

    double? columnDefaultRowHeight() {
      final styles = book.styles;
      final columns = sheet.columnProperties;
      if (styles == null || columns.length != SmlWorksheet.excelColumnCount) {
        return null;
      }
      final style = int.tryParse(columns[0]?['style'] ?? '');
      if (style == null || style < 0 || style >= styles.cellXfsFontId.length) {
        return null;
      }
      final fontId = styles.cellXfsFontId[style];
      for (var col = 1; col < SmlWorksheet.excelColumnCount; col++) {
        final other = int.tryParse(columns[col]?['style'] ?? '');
        if (other == null ||
            other < 0 ||
            other >= styles.cellXfsFontId.length ||
            styles.cellXfsFontId[other] != fontId) {
          return null;
        }
      }
      // When all columns inherit the same font, Excel uses that font's
      // metrics for default-height rows, including empty rows.
      final family = styles.familyAt(style)?.trim().toLowerCase();
      final size = styles.sizeAt(style);
      final bold = styles.boldAt(style);
      final italic = styles.italicAt(style);
      if (family == null ||
          (family == normalFont?.family.trim().toLowerCase() &&
              size == normalFont?.sizePoints &&
              bold == normalFont?.bold &&
              italic == normalFont?.italic)) {
        return null;
      }
      final stored = _sheetPxToPt(sheet.effectiveDefaultRowHeightPx);
      if (family == 'arial narrow') {
        // Excel's automatic print heights for these font sizes, in points.
        // The cached grid height can differ from the printed row height.
        const heights = <num, double>{
          8: 11,
          9: 12,
          10: 13,
          11: 14,
          12: 16,
          13: 17,
          14: 18,
          15: 19,
          16: 20,
        };
        return heights[size] ?? stored.roundToDouble();
      }
      final face = pack.set.resolve(
        65,
        family: family,
        weight: bold ? 700 : 400,
        italic: italic,
      );
      if (face?.family.trim().toLowerCase() != family) {
        return stored.roundToDouble();
      }
      return rowMeasure
          .lineHeight(size, family: family, bold: bold, italic: italic)
          .roundToDouble();
    }

    final styledDefaultRowHeight = authoredRows
        ? columnDefaultRowHeight()
        : null;
    // These Normal fonts use Excel print heights independently of the
    // cached worksheet grid height.
    const calibriRowHeights = <num, double>{
      9: 12,
      10: 14,
      11: 14,
      12: 15,
      13: 16,
      14: 18,
      15: 19,
      16: 20,
    };
    final normalDefaultRowHeight = switch (normalFontFamily) {
      'aptos narrow' => (normalFont!.sizePoints * 1.25).roundToDouble(),
      'calibri' => calibriRowHeights[normalFont!.sizePoints],
      _ => null,
    };
    double printRowHeight(int row) {
      final pixels = sheet.rowHeightAt(row);
      final points = _sheetPxToPt(pixels);
      if (authoredRows &&
          pixels > 0 &&
          sheet.hasImportedAutomaticRowHeight(row)) {
        return automaticRowHeight(row, points);
      }
      final usesSheetDefault =
          (pixels - sheet.effectiveDefaultRowHeightPx).abs() < 1e-8;
      // A worksheet-wide custom row height is an authored dimension.
      // Preserve it before print scaling, including explicit matching rows.
      if (!authoredRows ||
          (usesSheetDefault && sheet.importedDefaultRowHeightIsCustom)) {
        return points;
      }
      // Excel rounds the automatic worksheet default to whole print points.
      if (usesSheetDefault &&
          sheet.importedDefaultRowHeightPx != null &&
          !sheet.rowHeights.containsKey(row)) {
        return styledDefaultRowHeight ??
            normalDefaultRowHeight ??
            points.roundToDouble();
      }
      return (points + 1e-9).floorToDouble();
    }

    final rowPts = [
      for (int row = minRow; row <= maxRow; row++)
        rowHidden(row) ? 0.0 : math.max(4.0, printRowHeight(row)),
    ];

    final double usableW = pageW - left - right - gutter;
    final double usableH =
        pageH - top - bottom - band - (setup == null ? 16 : 0);
    var scale = fixedPrintPercent.clamp(10, 400) / 100;
    if (fit) {
      final authoredFit =
          authoredRows &&
          setup?.fitToPage == true &&
          options.fitOverride == null;
      var repeatedWidth = 0.0;
      if (sheet.printTitleCols case final titles? when authoredFit) {
        for (var col = titles.minCol; col <= titles.maxCol; col++) {
          repeatedWidth += printColumnWidth(col);
        }
      }
      // Excel reserves the title strip on each fitted horizontal page.
      final needW =
          colPts.fold<double>(0, (a, b) => a + b) + repeatedWidth * fitWidth;
      final needH = rowPts.fold<double>(0, (a, b) => a + b);
      final fitHeight = options.fitWidthOnly
          ? 0
          : options.fitOverride == true
          ? 1
          : setup?.fitToHeight ?? 1;
      scale = 1;
      if (fitWidth > 0 && needW > 0) {
        // Excel allows a two-point horizontal clearance on each authored
        // fit-to-page band before rounding the scale to a whole percentage.
        final width = switch (options.fitOverride) {
          true => usableW - 0.01,
          null when authoredFit && fitHeight > 0 => math.max(0.0, usableW - 2),
          _ => usableW,
        };
        scale = math.min(scale, width * fitWidth / needW);
      }
      if (fitHeight > 0 && needH > 0) {
        final height = options.fitOverride == true ? usableH - 0.01 : usableH;
        scale = math.min(scale, (height - headingH) * fitHeight / needH);
        if (options.fitOverride == true && showHeadings) {
          scale = math.min(scale, height / (needH + rowPts.first));
        }
      }
      if (authoredFit && fitHeight > 0) {
        // Excel rounds down the scale for an authored width and height.
        // A width-only job retains its continuous scale and row pagination.
        scale = (scale * 100 + 1e-9).floor() / 100;
      }
      // Saved Excel fit settings paginate once they reach the 10% floor.
      final minimum = switch (options.fitOverride) {
        true => 1e-9,
        null when authoredFit => 0.10,
        _ => 0.01,
      };
      scale = math.max(minimum, scale);
    }
    // At small print scales the usual device-space insets can consume
    // the whole cell. Shrink those insets with the worksheet.
    final cellInset = authoredRows ? math.min(1.0, 2 * scale) : 1.0;
    for (int i = 0; i < colPts.length; i++) {
      colPts[i] *= scale;
    }
    for (int i = 0; i < rowPts.length; i++) {
      rowPts[i] *= scale;
    }
    final columnOffsets = <double>[0];
    for (final width in colPts) {
      columnOffsets.add(columnOffsets.last + width);
    }

    final rowOffsets = <double>[0];
    if (sheet.drawings.any((drawing) => drawing.twoCellEnd != null)) {
      for (final height in rowPts) {
        rowOffsets.add(rowOffsets.last + height);
      }
    }
    final nativeDrawings =
        <SmlDrawing, ({double x, double y, double right, double bottom})>{};
    for (final drawing in sheet.drawings) {
      final end = drawing.twoCellEnd;
      if (end == null) continue;
      // A custom print area may omit the starting or ending cell. Project
      // out-of-area markers from the nearest edge so the visible slice prints.
      double markerPosition(
        int cell,
        int first,
        List<double> offsets,
        double Function(int) gridPosition,
      ) {
        final index = cell - first;
        final edge = index.clamp(0, offsets.length - 1);
        return offsets[edge] +
            _sheetPxToPt(gridPosition(cell) - gridPosition(first + edge)) *
                scale;
      }

      final x =
          markerPosition(drawing.col, minCol, columnOffsets, sheet.columnLeft) +
          _sheetPxToPt(drawing.offsetX) * scale;
      final y =
          markerPosition(drawing.row, minRow, rowOffsets, sheet.rowTop) +
          _sheetPxToPt(drawing.offsetY) * scale;
      final right =
          markerPosition(end.col, minCol, columnOffsets, sheet.columnLeft) +
          DrawingmlVisualIo.emuToPoints(end.colEmu) * scale;
      final bottom =
          markerPosition(end.row, minRow, rowOffsets, sheet.rowTop) +
          DrawingmlVisualIo.emuToPoints(end.rowEmu) * scale;
      if (right > x && bottom > y) {
        nativeDrawings[drawing] = (x: x, y: y, right: right, bottom: bottom);
      }
    }

    final SmlRange? titleRows = sheet.printTitleRows;
    final int titleR0 = titleRows == null
        ? -1
        : titleRows.minRow.clamp(minRow, maxRow);
    final int titleR1 = titleRows == null
        ? -1
        : titleRows.maxRow.clamp(minRow, maxRow);
    final bool hasTitleRows = titleR0 >= 0 && titleR1 >= titleR0;
    var titleRowsHeight = 0.0;
    if (hasTitleRows) {
      for (int r = titleR0; r <= titleR1; r++) {
        titleRowsHeight += rowPts[r - minRow];
      }
    }
    final int dataMinRow = hasTitleRows
        ? math.max(minRow, titleR1 + 1)
        : minRow;
    final List<double> dataRowPts = <double>[
      for (int r = dataMinRow; r <= maxRow; r++) rowPts[r - minRow],
    ];

    // Excel ignores the saved orthogonal span of a manual break and applies
    // it across the print area. Fit-to-page replaces manual pagination.
    final useManualBreaks = options.useWorksheetPageSetup && !fit;
    final firstPackedRow = dataRowPts.isEmpty ? minRow : dataMinRow;
    final List<({int start, int end})> colBands = _packSheetAxis(
      colPts,
      usableW,
      breaksBefore: useManualBreaks
          ? sheet.importedColumnPageBreaks
                .map((column) => column - minCol)
                .toSet()
          : const <int>{},
    );
    final double headingReserve = showHeadings
        ? math.max(12.0, rowPts.isEmpty ? 16.0 : rowPts.first)
        : 0;
    // Excel's native 100% pagination truncates the paper height and each
    // margin to whole points. Keep the actual margins for placement.
    final rowBudget =
        useGridOrigin &&
            !fit &&
            scale == 1 &&
            options.marginOverride == null &&
            options.paperOverride == null
        ? (pageH.floor() - (top + 1e-9).floor() - (bottom + 1e-9).floor())
              .toDouble()
        : usableH;
    final List<({int start, int end})> rowBands = _packSheetAxis(
      dataRowPts.isEmpty ? rowPts : dataRowPts,
      rowBudget - headingReserve - titleRowsHeight,
      breaksBefore: useManualBreaks
          ? sheet.importedRowPageBreaks
                .map((row) => row - firstPackedRow)
                .toSet()
          : const <int>{},
    );

    double bandExtent(List<double> sizes, ({int start, int end}) range) {
      var extent = 0.0;
      for (var i = range.start; i <= range.end; i++) {
        extent += sizes[i];
      }
      return extent;
    }

    var pageCount = colBands.length * rowBands.length;
    final SmlHeaderFooter? hf = sheet.headerFooter;
    final headerFooterFont = hf == null ? null : book.styles?.normalFont;

    final pictureTemplates = hf == null
        ? const <String, String>{}
        : <String, String>{
            'LH': hf.headerLeft,
            'CH': hf.headerCenter,
            'RH': hf.headerRight,
            'LF': hf.footerLeft,
            'CF': hf.footerCenter,
            'RF': hf.footerRight,
          };
    final pictureToken = RegExp(r'(?:^|[^&])(?:&&)*&G');
    final printPictures = pictureTemplates.values.any(pictureToken.hasMatch)
        ? SheetPrintPictures.read(book.package, sheet.sourcePartUri)
        : const <SheetPrintPicture>[];
    final headerFooterScale = hf?.scaleWithDocument == true ? scale : 1.0;
    // Excel uses its standard three-quarter-inch horizontal margins when
    // headers and footers are independent of the worksheet margins.
    final independentMargin = math.min(54.0, pageW / 2);
    final headerLeft = hf?.alignWithMargins == false ? independentMargin : left;
    final headerRight = hf?.alignWithMargins == false
        ? independentMargin
        : right;
    final placedPictures =
        <
          ({
            PdfEmbeddedImage image,
            double x,
            double y,
            double width,
            double height,
          })
        >[];
    for (final picture in printPictures) {
      if (!pictureToken.hasMatch(pictureTemplates[picture.slot] ?? '')) {
        continue;
      }
      final raster = PdfImageCodec.decode(picture.part.readBytes());
      if (raster == null) continue;
      final width = picture.width * headerFooterScale;
      final height = picture.height * headerFooterScale;
      final x = switch (picture.slot[0]) {
        'L' => headerLeft,
        'C' => (headerLeft + pageW - headerRight - width) / 2,
        _ => pageW - headerRight - width,
      };
      final y = picture.slot[1] == 'H'
          ? (setup == null ? top : setup.headerMarginIn * 72)
          : pageH -
                (setup == null ? bottom : setup.footerMarginIn * 72) -
                height;
      placedPictures.add((
        image: PdfEmbeddedImage(
          name: images.next(),
          width: raster.width,
          height: raster.height,
          bytes: raster.jpegBytes ?? raster.rgb,
          jpeg: raster.isJpeg,
          maskBytes: raster.alpha,
        ),
        x: x,
        y: y,
        width: width,
        height: height,
      ));
    }

    final acrossThenDown = setup?.printAcrossThenDown ?? true;
    final outerBands = acrossThenDown ? rowBands : colBands;
    final innerBands = acrossThenDown ? colBands : rowBands;
    if (options.useWorksheetPageSetup &&
        area == null &&
        !showHeadings &&
        !showGridlines &&
        hf == null &&
        titleRows == null &&
        sheet.printTitleCols == null &&
        sheet.importedRowPageBreaks.isEmpty &&
        sheet.importedColumnPageBreaks.isEmpty &&
        sheet.drawings.isEmpty &&
        pageCount > 1) {
      var lastMarkedPage = 0;
      void mark(int col, int row) {
        final c = _sheetBandIndex(colBands, col - minCol);
        final r = _sheetBandIndex(rowBands, row - minRow);
        final index = acrossThenDown
            ? r * colBands.length + c
            : c * rowBands.length + r;
        lastMarkedPage = math.max(lastMarkedPage, index);
      }

      bool hasInk(SmlCell cell) =>
          cell.hasContent ||
          (cell.fillRgb.isNotEmpty && cell.fillRgb.toUpperCase() != 'FFFFFF') ||
          cell.borderRgb.isNotEmpty ||
          book.styles?.bordersAt(cell.styleIndex) != null;

      // Preserve every intervening page. Borders and fills on empty cells
      // count, as do continuation pages of a marked merged cell.
      for (final cell in sheet.allCells) {
        if (hasInk(cell) &&
            !sheet.isColumnHidden(cell.ref.col) &&
            !rowHidden(cell.ref.row)) {
          mark(cell.ref.col, cell.ref.row);
        }
      }
      for (final merge in sheet.merges) {
        final anchor = sheet.cellOrNull(merge.origin);
        if (anchor != null && hasInk(anchor)) mark(merge.c1, merge.r1);
      }
      for (final row in labelOverflow.entries) {
        for (final end in row.value.values) {
          mark(end, row.key);
        }
      }
      for (final rule in sheet.conditionalFormats) {
        final range = rule.range;
        if (range.maxCol >= minCol &&
            range.minCol <= maxCol &&
            range.maxRow >= minRow &&
            range.minRow <= maxRow) {
          mark(math.min(range.maxCol, maxCol), math.min(range.maxRow, maxRow));
        }
      }
      pageCount = lastMarkedPage + 1;
    }
    void draw(int startPage, int totalPages) {
      for (var pageIndex = 0; pageIndex < pageCount; pageIndex++) {
        final outer = outerBands[pageIndex ~/ innerBands.length];
        final inner = innerBands[pageIndex % innerBands.length];
        final pageNo = startPage + pageIndex;
        final rb = acrossThenDown ? outer : inner;
        final cb = acrossThenDown ? inner : outer;
        final _PageSink sink = _PageSink(pageW, pageH, pack, images);
        sink.canvas.fillRect(0, 0, pageW, pageH, 'FFFFFF');
        for (final picture in placedPictures) {
          sink.images.add(picture.image);
          sink.canvas.drawImage(
            picture.image.name,
            picture.x,
            picture.y,
            picture.width,
            picture.height,
          );
        }
        void paintHfBand(
          List<String> sections,
          double edge, {
          required bool footer,
        }) {
          final baseSize = headerFooterFont?.sizePoints ?? (footer ? 8.0 : 9.0);
          final initial = (
            size: baseSize,
            color: '000000',
            family: headerFooterFont?.family,
            bold: false,
            italic: false,
          );
          final available = pageW - headerLeft - headerRight;
          for (final (slot, template) in sections.indexed) {
            if (template.isEmpty) continue;
            final lines = _sheetPrintLines(
              template,
              initial,
              sheetName: sheet.name,
              fileName: workbookFileName,
              page: pageNo,
              pageCount: totalPages,
            );
            final heights = [
              for (final line in lines)
                line.fold<double>(
                      line.isEmpty ? baseSize : 0,
                      (max, run) => math.max(max, run.style.size),
                    ) *
                    headerFooterScale,
            ];
            var y = footer
                ? edge - heights.fold(0.0, (sum, height) => sum + height * 1.2)
                : edge;
            for (final (index, line) in lines.indexed) {
              final widths = [
                for (final run in line)
                  sink.measureStyled(
                    run.text,
                    run.style.size * headerFooterScale,
                    family: run.style.family,
                    bold: run.style.bold,
                    italic: run.style.italic,
                  ),
              ];
              final totalWidth = widths.fold(0.0, (sum, width) => sum + width);
              var x =
                  headerLeft +
                  switch (slot) {
                    1 => (available - totalWidth) / 2,
                    2 => available - totalWidth,
                    _ => 0,
                  };
              for (final (indexOfRun, run) in line.indexed) {
                sink.drawText(
                  run.text,
                  x,
                  y + heights[index],
                  run.style.size * headerFooterScale,
                  run.style.color,
                  family: run.style.family,
                  bold: run.style.bold,
                  italic: run.style.italic,
                );
                x += widths[indexOfRun];
              }
              y += heights[index] * 1.2;
            }
          }
        }

        if (hf == null && setup == null) {
          sink.drawText(
            '${sheet.name}  -  ${pageIndex + 1} / $pageCount',
            left,
            top + 10,
            9,
            '595959',
          );
        } else if (hf != null) {
          paintHfBand(
            <String>[hf.headerLeft, hf.headerCenter, hf.headerRight],
            setup == null ? top : setup.headerMarginIn * 72,
            footer: false,
          );
        }
        if (hf != null) {
          paintHfBand(
            <String>[hf.footerLeft, hf.footerCenter, hf.footerRight],
            pageH - (setup == null ? bottom : setup.footerMarginIn * 72),
            footer: true,
          );
        }
        final horizontalInset = setup?.centerHorizontally == true
            ? math.max(0.0, (usableW - bandExtent(colPts, cb)) / 2)
            : 0.0;
        final verticalInset = setup?.centerVertically == true
            ? math.max(
                0.0,
                (usableH -
                        headingH -
                        titleRowsHeight -
                        bandExtent(
                          dataRowPts.isEmpty ? rowPts : dataRowPts,
                          rb,
                        )) /
                    2,
              )
            : 0.0;
        var printLeft = left;
        if (useGridOrigin &&
            options.marginOverride == null &&
            !setup.centerHorizontally &&
            !rtl) {
          if (scale == 1) {
            // Excel starts the grid at the first whole point inside the
            // margin, even when the margin already lands on a whole point.
            printLeft = (left + 1e-9).floorToDouble() + 1;
          } else if (!fit && options.scalePercentOverride == null) {
            if (fixedPrintPercent == 85 || fixedPrintPercent == 90) {
              final marginPoints = (left + 1e-9).floor();
              printLeft = ((marginPoints / scale + 1e-9).floor() + 1) * scale;
            } else if (fixedPrintPercent == 95) {
              printLeft = (left / scale + 1e-9).floor() * scale;
            }
          }
        }
        final rowGutterX =
            (rtl ? pageW - right - gutter : printLeft) +
            (rtl ? -horizontalInset : horizontalInset);
        final gridLeft = (rtl ? left : printLeft + gutter) + horizontalInset;
        final gridRight =
            (rtl ? pageW - right - gutter : pageW - right) - horizontalInset;
        final gridY = top + band + verticalInset;
        final firstCol = minCol + cb.start;
        final lastCol = minCol + cb.end;
        final bandOffset = columnOffsets[cb.start];
        final printedWidth = math.min(
          usableW,
          columnOffsets[cb.end + 1] - bandOffset,
        );
        final printedLeft = rtl ? gridRight - printedWidth : gridLeft;

        double colX(int absCol) {
          final int local = absCol - minCol;
          final offset = columnOffsets[local] - bandOffset;
          return rtl ? gridRight - offset - colPts[local] : gridLeft + offset;
        }

        double colWAt(int absCol) => colPts[absCol - minCol];

        double rowHAt(int absRow) => rowPts[absRow - minRow];

        void paintNativeBorder(
          SmlBorderEdge? edge,
          double x1,
          double y1,
          double x2,
          double y2,
        ) {
          if (edge == null) return;
          sink.canvas.setStrokeColor(edge.color);
          final width = edge.widthPoints * scale;
          sink.canvas.setLineWidth(width);
          if (edge.isDouble) {
            final dx = x1 == x2 ? width : 0.0;
            final dy = y1 == y2 ? width : 0.0;
            sink.canvas.moveTo(x1 - dx, y1 - dy);
            sink.canvas.lineTo(x2 - dx, y2 - dy);
            sink.canvas.moveTo(x1 + dx, y1 + dy);
            sink.canvas.lineTo(x2 + dx, y2 + dy);
          } else {
            sink.canvas.moveTo(x1, y1);
            sink.canvas.lineTo(x2, y2);
          }
          sink.canvas.stroke();
        }

        void paintCellFrame(
          double x,
          double y,
          double spanW,
          double spanH,
          SmlCell? stored,
          SmlConditionalStyle conditional,
        ) {
          final fill = conditional.fillRgb ?? stored?.fillRgb ?? '';
          if (fill.isNotEmpty) {
            sink.canvas.fillRect(x, y, spanW, spanH, fill);
          }
          if (stored != null && stored.borderRgb.isNotEmpty) {
            sink.canvas.setLineWidth(
              stored.borderWidth <= 0 ? 0.75 : stored.borderWidth,
            );
            sink.canvas.strokeRect(x, y, spanW, spanH, stored.borderRgb);
          } else if (showGridlines) {
            sink.canvas.strokeRect(x, y, spanW, spanH, 'D0D0D0');
          }
        }

        void paintNativeBorders(int r0, int r1, double originY) {
          final styles = book.styles;
          if (styles == null) return;
          var y = originY;
          for (int r = r0; r <= r1; r++) {
            final h = rowHAt(r);
            if (h <= 0) continue;
            for (int c = minCol + cb.start; c <= minCol + cb.end; c++) {
              final cell = sheet.rows[r]?.cells[c];
              final edges = cell == null
                  ? null
                  : styles.bordersAt(cell.styleIndex);
              if (edges == null || colWAt(c) <= 0) continue;
              final x = colX(c);
              final endX = x + colWAt(c);
              final endY = y + h;
              final merge = sheet.mergeAt(c, r);
              if (merge == null || c == (rtl ? merge.c1 : merge.c0)) {
                paintNativeBorder(edges.left, x, y, x, endY);
              }
              if (merge == null || c == (rtl ? merge.c0 : merge.c1)) {
                paintNativeBorder(edges.right, endX, y, endX, endY);
              }
              if (merge == null || r == merge.r0) {
                paintNativeBorder(edges.top, x, y, endX, y);
              }
              if (merge == null || r == merge.r1) {
                paintNativeBorder(edges.bottom, x, endY, endX, endY);
              }
            }
            y += h;
          }
        }

        void paintRowRange(int r0, int r1, double originY) {
          var rangeHeight = 0.0;
          for (var r = r0; r <= r1; r++) {
            rangeHeight += rowHAt(r);
          }
          final rangeBottom = math.min(originY + rangeHeight, pageH - bottom);
          var yCursor = originY;
          for (int r = r0; r <= r1; r++) {
            final double h = rowHAt(r);
            if (h <= 0) {
              continue;
            }
            final double y = yCursor;
            yCursor += h;
            // Excel reserves a bottom inset for the tallest font in the row.
            // Formatting on empty cells and cells on other page bands counts.
            final double rowFontSize = authoredRows
                ? sheet.rows[r]?.cells.values.fold<double>(
                        0,
                        (largest, cell) => math.max(largest, cell.fontSize),
                      ) ??
                      0
                : 0;
            final double rowBottomInset = rowFontSize * scale / 4;
            if (showHeadings) {
              sink.canvas.fillRect(rowGutterX, y, gutter, h, 'F2F2F2');
              if (showGridlines) {
                sink.canvas.strokeRect(rowGutterX, y, gutter, h, 'D0D0D0');
              }
              sink.drawText(
                '${r + 1}',
                rowGutterX + 4,
                y + h * 0.75,
                8,
                '595959',
              );
            }
            final overflowingLabels = <void Function()>[];
            final rowOverflow = labelOverflow[r] ?? const <int, int>{};
            for (final c in [
              for (final spill in rowOverflow.entries)
                if (spill.key < firstCol && spill.value >= firstCol) spill.key,
              for (var col = firstCol; col <= lastCol; col++) col,
            ]) {
              final SmlMerge? merge = sheet.mergeAt(c, r);
              final anchor = merge?.c0 ?? c;
              if (merge != null &&
                  (merge.r0 != r ||
                      anchor < minCol ||
                      c != math.max(anchor, firstCol))) {
                continue;
              }
              var spanW = colWAt(anchor);
              var spanH = h;
              if (merge != null) {
                final end = math.min(merge.c1, maxCol) - minCol + 1;
                spanW = columnOffsets[end] - columnOffsets[anchor - minCol];
                spanH = 0;
                final endRow = math.min(merge.r1, maxRow);
                for (var mr = r; mr <= endRow; mr++) {
                  spanH += rowPts[mr - minRow];
                }
              }
              if (spanW <= 0) continue;
              final x = rtl
                  ? colX(anchor) + colWAt(anchor) - spanW
                  : colX(anchor);
              final SmlCell? stored = sheet.rows[r]?.cells[anchor];
              final conditional = conditionalFormats.resolve(
                SmlCellRef(anchor, r),
              );
              final splitMerge =
                  merge != null && (anchor < firstCol || merge.c1 > lastCol);
              if (splitMerge) {
                sink.canvas.save();
                sink.canvas.clipRect(printedLeft, y, printedWidth, spanH);
              }
              if (c >= firstCol) {
                paintCellFrame(x, y, spanW, spanH, stored, conditional);
              }
              if (splitMerge) sink.canvas.restore();
              final shown = stored == null
                  ? null
                  : _sheetDisplay(book, sheet, stored);
              if (shown == null || shown.text.isEmpty) continue;
              // Native fit-to-page jobs can legitimately print below 4 pt.
              // A readability floor here changes wrapping and clips text in
              // cells whose dimensions have already been scaled down.
              final scaledSize = stored!.fontSize * scale;
              final size = authoredRows
                  ? scaledSize
                  : math.max(4.0, scaledSize);
              final _TextAlign align = switch (stored.horizontalAlign) {
                SmlHAlign.left => _TextAlign.left,
                SmlHAlign.center => _TextAlign.center,
                SmlHAlign.right => _TextAlign.right,
                SmlHAlign.general =>
                  shown.number != null ? _TextAlign.right : _TextAlign.auto,
              };
              final wrap = wraps(stored, shown.text);
              final indent = indentation(stored) * scale;
              final leadingIndent = align == _TextAlign.left ? indent : 0.0;
              final trailingIndent = align == _TextAlign.right ? indent : 0.0;
              final vertical = book.styles?.verticalAlignAt(stored.styleIndex);
              final end = rowOverflow[anchor];
              var textSpan = spanW;
              if (end != null) {
                textSpan =
                    columnOffsets[end - minCol + 1] -
                    columnOffsets[anchor - minCol];
              } else if (merge == null &&
                  canOverflow(stored, shown.number != null, wrap)) {
                final sourceFill = conditional.fillRgb ?? stored.fillRgb;
                for (int next = c + 1; next <= lastCol; next++) {
                  if (blocksOverflow(next, r, sourceFill)) break;
                  textSpan += colWAt(next);
                }
              }
              if (indent > 0 && indent >= textSpan - 2 * cellInset) continue;
              if (_worksheetWebLink(stored.hyperlink) case final target?) {
                final linkLeft = math.max(x, printedLeft);
                final linkRight = math.min(
                  x + spanW,
                  printedLeft + printedWidth,
                );
                final linkBottom = math.min(y + spanH, rangeBottom);
                if (linkRight > linkLeft && linkBottom > y) {
                  sink.links.add(
                    PdfLinkAnnot(
                      x: linkLeft,
                      y: y,
                      width: linkRight - linkLeft,
                      height: linkBottom - y,
                      uri: target,
                    ),
                  );
                }
              }
              final splitLabel =
                  splitMerge ||
                  (end != null && (anchor < firstCol || end > lastCol));
              final rawInset = size * 0.28;
              final family = book.styles
                  ?.familyAt(stored.styleIndex)
                  ?.trim()
                  .toLowerCase();
              // Excel quantizes these native single-line baselines before
              // applying the worksheet print scale.
              final printInset = authoredRows && !wrap
                  ? switch (family) {
                      'aptos narrow' => (rawInset / scale).round() * scale,
                      'calibri' => (stored.fontSize / 4).round() * scale,
                      _ => rawInset,
                    }
                  : rawInset;
              final rowInset = authoredRows && family == 'calibri' && !wrap
                  ? (rowBottomInset / scale).round() * scale
                  : rowBottomInset;
              final bottomInset = math.max(
                math.max(2 * cellInset, printInset),
                merge == null || merge.r0 == merge.r1 ? rowInset : 0,
              );
              final cellLeft = x + cellInset;
              final cellRight = x + textSpan - cellInset;
              final clip = splitLabel
                  ? (
                      left: math.max(cellLeft, printedLeft),
                      right: math.min(cellRight, printedLeft + printedWidth),
                    )
                  : authoredRows
                  ? (left: cellLeft, right: cellRight)
                  : null;
              void paintLabel() {
                if (splitLabel) {
                  sink.canvas.save();
                  sink.canvas.clipRect(printedLeft, y, printedWidth, spanH);
                }
                sink.canvas.save();
                sink.canvas.clipRect(
                  cellLeft,
                  y + cellInset,
                  cellRight - cellLeft,
                  spanH - 2 * cellInset,
                );
                final color = conditional.fontRgb ?? shown.color;
                final rich = richLabelRuns(
                  stored,
                  shown.text,
                  scale,
                  shown.color,
                  conditionalColor: conditional.fontRgb,
                );
                final nativePlain =
                    rich.isEmpty && nativeInlineLabel(stored, shown.text);
                final nativeNumeric =
                    nativePlain &&
                    shown.number != null &&
                    align == _TextAlign.right;
                var runs = nativePlain
                    ? [plainLabelRun(stored, shown.text, size, color)]
                    : rich;
                if (!wrap && runs.isNotEmpty) {
                  var width = runs.fold<double>(
                    0,
                    (sum, run) => sum + worksheetRunWidth(run, scale),
                  );
                  final largest = runs.fold<double>(
                    0,
                    (size, run) => math.max(size, run.size),
                  );
                  // The right inset grows with the numeric cell font before
                  // print zoom. Normal-sized amounts keep the existing inset.
                  final inset = nativeNumeric
                      ? math.max(3, (stored.fontSize / 6 + 0.5).ceil())
                      : 2;
                  final padding = authoredRows
                      ? math.max(cellInset, inset * scale)
                      : 3.0;
                  var available = textSpan - padding * 2 - indent;
                  final styles = book.styles;
                  if (nativeNumeric) {
                    final spacer = styles?.numberFormatTrailingSpacer(
                      shown.number!,
                      stored.styleIndex,
                    );
                    if (spacer != null) {
                      final run = runs.single;
                      // The formatted text contains a regular space for this
                      // placeholder. Reserve the authored glyph's width.
                      available +=
                          worksheetGlyphAdvance(run, 0x20, scale) -
                          worksheetGlyphAdvance(
                            run,
                            spacer.runes.single,
                            scale,
                          );
                    }
                  }
                  if (nativeNumeric &&
                      width > available &&
                      styles != null &&
                      styles.numberFormatCodeAt(stored.styleIndex) ==
                          'General') {
                    // A whole number can use the last point of the usual
                    // right inset before General switches to an exponent.
                    if (_sheetGeneralInteger.hasMatch(shown.text) &&
                        width <= available + scale + 1e-9) {
                      available += scale;
                    } else {
                      final decimalExample = styles.format(
                        0.5,
                        stored.styleIndex,
                        locale: book.formulaLocale,
                      );
                      final fitted = _fitSheetGeneralNumber(
                        shown.text,
                        decimalExample.substring(1, decimalExample.length - 1),
                        available,
                        (candidate) => worksheetRunWidth(
                          plainLabelRun(stored, candidate, size, color),
                          scale,
                        ),
                      );
                      runs = [plainLabelRun(stored, fitted, size, color)];
                      width = worksheetRunWidth(runs.single, scale);
                    }
                  }
                  final slack = available - width;
                  var runX =
                      x +
                      padding +
                      leadingIndent +
                      switch (align) {
                        _TextAlign.right => slack,
                        _TextAlign.center => slack / 2,
                        _ => 0,
                      };
                  final baseline =
                      y +
                      switch (vertical) {
                        SmlVAlign.top => largest,
                        SmlVAlign.center => (spanH + largest * 0.65) / 2,
                        _ =>
                          spanH -
                              (nativePlain
                                  ? bottomInset
                                  : math.max(2 * cellInset, largest * 0.28)),
                      };
                  // Use the full source label only when it fits inside this
                  // cell and page. A clipped label exports its visible fragment.
                  final sameBaselineRichLabel =
                      authoredRows &&
                      rich.isNotEmpty &&
                      rich.every(
                        (run) => run.size == largest && run.baselineOffset == 0,
                      );
                  final canPreserveLabel = nativePlain || sameBaselineRichLabel;
                  final preserveLabel =
                      canPreserveLabel &&
                      !splitLabel &&
                      runX >= cellLeft &&
                      runX + width <= cellRight;
                  if (preserveLabel) {
                    // Keep neighboring runs in reading order even when
                    // synthetic bold draws parts of the label twice.
                    sink.canvas.beginActualText(
                      nativePlain ? runs.single.text : shown.text,
                    );
                  }
                  for (final run in runs) {
                    final start = runX;
                    final fragment =
                        canPreserveLabel &&
                            !preserveLabel &&
                            shown.number == null
                        ? <({int codePoint, double x, double advance})>[]
                        : null;
                    void emit(int codePoint, double x, double advance) {
                      sink._emit(
                        oldGid: 0,
                        codePoint: codePoint,
                        x: x,
                        y: baseline + run.baselineOffset,
                        size: run.size,
                        color: run.color,
                        family: run.family,
                        bold: run.bold,
                        italic: run.italic,
                        advance: advance,
                      );
                    }

                    for (final codePoint in run.text.runes) {
                      if (codePoint < 32) continue;
                      final advance = worksheetGlyphAdvance(
                        run,
                        codePoint,
                        scale,
                      );
                      final x = runX;
                      runX += advance;
                      if (clip != null &&
                          !sink._sheetGlyphIntersects(
                            codePoint,
                            x,
                            advance,
                            clip,
                            size: run.size,
                            family: run.family,
                            bold: run.bold,
                            italic: run.italic,
                          )) {
                        continue;
                      }
                      if (fragment == null) {
                        emit(codePoint, x, advance);
                      } else {
                        fragment.add((
                          codePoint: codePoint,
                          x: x,
                          advance: advance,
                        ));
                      }
                    }
                    if (fragment != null && fragment.isNotEmpty) {
                      sink.canvas.beginActualText(
                        String.fromCharCodes(
                          fragment.map((glyph) => glyph.codePoint),
                        ),
                      );
                      for (final glyph in fragment) {
                        emit(glyph.codePoint, glyph.x, glyph.advance);
                      }
                      sink.canvas.endActualText();
                    }
                    _paintSheetRunUnderline(sink, run, start, runX, baseline);
                  }
                  if (preserveLabel) sink.canvas.endActualText();
                } else {
                  final textVertical =
                      vertical ??
                      (authoredRows && wrap ? SmlVAlign.bottom : null);
                  final largest = rich.fold<double>(
                    stored.fontSize * scale,
                    (largest, run) => math.max(largest, run.size),
                  );
                  final lineAdvance = authoredRows
                      ? nativeLineAdvance(
                              rich.isEmpty ? stored.fontSize : largest / scale,
                            ) *
                            scale
                      : math.max(size, largest) * 1.1;
                  final authoredLineBottom =
                      nativeBottomLines(stored, shown.text) &&
                          sheet.hasImportedAutomaticRowHeight(r) &&
                          (merge == null || merge.r0 == merge.r1)
                      ? y + spanH - math.max(cellInset, rowBottomInset)
                      : null;
                  final native = wrap && nativeWrappedLabel(shown.text);
                  final leftInset =
                      (native ? 2 * scale : 3 * cellInset) + leadingIndent;
                  final rightInset =
                      (native
                          ? (align == _TextAlign.right ? 3 : 2) * scale
                          : 3 * cellInset) +
                      trailingIndent;
                  sink.drawText(
                    shown.text,
                    x + leftInset,
                    textVertical != null
                        ? y + cellInset
                        : wrap
                        ? y + size
                        : y + spanH - bottomInset,
                    size,
                    conditional.fontRgb ?? shown.color,
                    maxWidth: textSpan - leftInset - rightInset,
                    nativeScale: native ? scale : null,
                    align: align,
                    lineAdvance: wrap ? lineAdvance : null,
                    authoredLineBottom: authoredLineBottom,
                    richRuns: rich,
                    sheetClip: clip,
                    wrapText: !authoredRows || wrap,
                    bold: stored.fontBold,
                    family: book.styles?.familyAt(stored.styleIndex),
                    italic: book.styles?.italicAt(stored.styleIndex) ?? false,
                    cellBox: textVertical == null
                        ? null
                        : (
                            alignment: textVertical,
                            height: spanH - 2 * cellInset,
                            wrap: wrap,
                          ),
                  );
                }
                sink.canvas.restore();
                if (splitLabel) sink.canvas.restore();
              }

              // Neighboring fills must be painted before text that spills
              // across them.
              if (textSpan > spanW) {
                overflowingLabels.add(paintLabel);
              } else {
                paintLabel();
              }
            }
            for (final paint in overflowingLabels) {
              paint();
            }
          }
        }

        if (showHeadings) {
          if (gutter > 0) {
            sink.canvas.fillRect(rowGutterX, gridY, gutter, headingH, 'F2F2F2');
          }
          for (int c = minCol + cb.start; c <= minCol + cb.end; c++) {
            final double x = colX(c);
            final double w = colWAt(c);
            sink.canvas.fillRect(x, gridY, w, headingH, 'F2F2F2');
            if (showGridlines) {
              sink.canvas.strokeRect(x, gridY, w, headingH, 'D0D0D0');
            }
            sink.drawText(
              SmlCellRef(c, 0).a1.replaceAll(RegExp(r'\d+'), ''),
              x + 4,
              gridY + headingH * 0.75,
              8,
              '595959',
            );
          }
        }

        var bodyY = gridY + headingH;
        if (hasTitleRows) {
          paintRowRange(titleR0, titleR1, bodyY);
          bodyY += titleRowsHeight;
        }
        final int bandStartAbs = dataRowPts.isEmpty
            ? minRow + rb.start
            : dataMinRow + rb.start;
        final int bandEndAbs = dataRowPts.isEmpty
            ? minRow + rb.end
            : dataMinRow + rb.end;
        paintRowRange(bandStartAbs, bandEndAbs, bodyY);
        if (hasTitleRows) {
          paintNativeBorders(titleR0, titleR1, gridY + headingH);
        }
        paintNativeBorders(bandStartAbs, bandEndAbs, bodyY);

        for (final SmlDrawing drawing in sheet.drawings) {
          final native = nativeDrawings[drawing];
          if (native != null) {
            final x = rtl
                ? gridRight + bandOffset - native.right
                : gridLeft + native.x - bandOffset;
            final y = bodyY + native.y - rowOffsets[bandStartAbs - minRow];
            final width = native.right - native.x;
            final height = native.bottom - native.y;
            final clipLeft = math.max(x, printedLeft);
            final clipTop = math.max(y, bodyY);
            final clipRight = math.min(x + width, printedLeft + printedWidth);
            final clipBottom = math.min(
              y + height,
              math.min(
                pageH - bottom,
                bodyY +
                    rowOffsets[bandEndAbs - minRow + 1] -
                    rowOffsets[bandStartAbs - minRow],
              ),
            );
            if (clipRight <= clipLeft || clipBottom <= clipTop) continue;
            sink.canvas.save();
            sink.canvas.clipRect(
              clipLeft,
              clipTop,
              clipRight - clipLeft,
              clipBottom - clipTop,
            );
            sink.canvas.translateScale(x, y, scale);
            OfficePdfVisuals.paint(
              sink.canvas,
              0,
              0,
              drawing.visual.isPicture
                  ? width / scale
                  : math.max(40, width / scale),
              drawing.visual.isPicture
                  ? height / scale
                  : math.max(40, height / scale),
              drawing.visual,
              sink.images,
              drawText: sink.drawText,
              measureChartText: sink.measureChartText,
              drawChartText: sink.drawChartText,
              nextImageName: sink.nextImageName,
            );
            sink.canvas.restore();
            continue;
          }
          if (drawing.col < minCol + cb.start ||
              drawing.col > minCol + cb.end ||
              drawing.row < bandStartAbs ||
              drawing.row > bandEndAbs) {
            continue;
          }
          var yOff = bodyY;
          for (int r = bandStartAbs; r < drawing.row; r++) {
            yOff += rowHAt(r);
          }
          final double x = colX(drawing.col);
          final double y = yOff;
          final double remainW = pageW - right - x;
          final double remainH = pageH - bottom - y;
          if (remainW <= 0 || remainH <= 0) continue;

          // The chart renderer reserves 40 points for its frame and labels.
          // Clip that minimum-sized frame if the anchor is near a page edge.
          sink.canvas.save();
          sink.canvas.clipRect(x, y, remainW, remainH);
          OfficePdfVisuals.paint(
            sink.canvas,
            x,
            y,
            drawing.visual.width.clamp(40, math.max(40, remainW - 4)),
            drawing.visual.height.clamp(40, math.max(40, remainH - 4)),
            drawing.visual,
            sink.images,
            drawText: sink.drawText,
            measureChartText: sink.measureChartText,
            drawChartText: sink.drawChartText,
            nextImageName: sink.nextImageName,
          );
          sink.canvas.restore();
        }
        if (options.pageBorder) {
          final x = math.max(6.0, left);
          final y = math.max(6.0, top);
          sink.canvas.strokeRect(
            x,
            y,
            math.max(1, pageW - x - math.max(6.0, right)),
            math.max(1, pageH - y - math.max(6.0, bottom)),
            '000000',
          );
        }
        sink.finish(pdf);
      }
    }

    return (
      pageCount: pageCount,
      startPage: setup?.useFirstPageNumber == true
          ? setup?.firstPageNumber
          : null,
      draw: draw,
    );
  }

  static final _invalidSheetUrlCharacter = RegExp(r'[\x00-\x20\x7f\\]');

  static String? _worksheetWebLink(String? target) {
    if (target == null || _invalidSheetUrlCharacter.hasMatch(target)) {
      return null;
    }
    final uri = Uri.tryParse(target);
    return uri != null &&
            (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty
        ? target
        : null;
  }

  static void _paintSheetRunUnderline(
    _PageSink sink,
    _SheetLabelRun run,
    double from,
    double to,
    double baseline,
  ) {
    final lines = switch (run.underline) {
      'single' || 'singleAccounting' => 1,
      'double' || 'doubleAccounting' => 2,
      _ => 0,
    };
    if (lines == 0 || to <= from) return;
    sink.canvas.setStrokeColor(run.color);
    sink.canvas.setLineWidth(math.max(0.3, run.size / 18));
    final offset = math.max(0.65, run.size / 8);
    for (var line = 1; line <= lines; line++) {
      final at = baseline + run.baselineOffset + offset * line;
      sink.canvas.moveTo(from, at);
      sink.canvas.lineTo(to, at);
      sink.canvas.stroke();
    }
  }

  /// Packs variable-size axis segments into bands that fit [budget].
  static List<({int start, int end})> _packSheetAxis(
    List<double> sizes,
    double budget, {
    required Set<int> breaksBefore,
  }) {
    if (sizes.isEmpty) {
      return <({int start, int end})>[(start: 0, end: 0)];
    }
    final double limit = math.max(sizes.first, budget);
    final List<({int start, int end})> bands = <({int start, int end})>[];
    var start = 0;
    var used = 0.0;
    for (int i = 0; i < sizes.length; i++) {
      final double next = sizes[i];
      // A fit calculation scales each segment independently. Its accumulated
      // width can exceed the same budget by a fraction of a point.
      if (i > start &&
          (breaksBefore.contains(i) || used + next > limit + 1e-7)) {
        bands.add((start: start, end: i - 1));
        start = i;
        used = 0;
      }
      used += next;
    }
    bands.add((start: start, end: sizes.length - 1));
    return bands;
  }

  static int _sheetBandIndex(List<({int start, int end})> bands, int offset) {
    var lo = 0;
    var hi = bands.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (offset > bands[mid].end) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  static final _sheetGeneralInteger = RegExp(r'^-?\d+$');
  static final _sheetGeneralDecimal = RegExp(r'^-?[0-9]+\.(\d+)$');
  static final _sheetFractionZeros = RegExp(r'\.?0+$');

  static String _fitSheetGeneralNumber(
    String text,
    String separator,
    double available,
    double Function(String) measure,
  ) {
    final invariant = text.replaceFirst(separator, '.');
    final value = double.tryParse(invariant);
    if (value == null || !value.isFinite || value == 0) return text;
    // Keep as much precision as the column allows. Print formatting leaves
    // the stored value intact.
    final decimal = _sheetGeneralDecimal.firstMatch(invariant);
    if (decimal != null) {
      for (var digits = decimal[1]!.length - 1; digits >= 0; digits--) {
        final fixed = value.toStringAsFixed(digits);
        final trimmed = digits == 0
            ? fixed
            : fixed.replaceFirst(_sheetFractionZeros, '');
        if (trimmed == '0' || trimmed == '-0') break;
        final candidate = trimmed.replaceFirst('.', separator);
        if (measure(candidate) <= available + 1e-9) return candidate;
      }
    }
    // Integers that are too wide, or decimals that would round to zero,
    // can use General's narrower scientific notation.
    for (var digits = 14; digits >= 0; digits--) {
      final parts = value.toStringAsExponential(digits).split('e');
      final coefficient = digits == 0
          ? parts.first
          : parts.first.replaceFirst(_sheetFractionZeros, '');
      final exponent = int.parse(parts.last);
      final sign = exponent < 0 ? '-' : '+';
      final magnitude = exponent.abs().toString().padLeft(2, '0');
      final candidate =
          '${coefficient.replaceFirst('.', separator)}E$sign$magnitude';
      if (measure(candidate) <= available + 1e-9) return candidate;
    }
    return text;
  }

  static ({String text, String color, num? number}) _sheetDisplay(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCell cell,
  ) {
    final Object? value = cell.formula != null && cell.formula!.isNotEmpty
        ? FormulaEvaluator.evaluateCell(book, sheet, cell)
        : cell.value;
    if (value == null) {
      return (text: '', color: '222222', number: null);
    }
    final num? number = value is num ? value : null;
    final String ink = cell.fontRgb.isNotEmpty ? cell.fontRgb : '222222';
    if (book.styles != null) {
      final String formatted = book.styles!.format(
        value,
        cell.styleIndex,
        locale: book.formulaLocale,
        uses1904Dates: book.uses1904Dates,
      );
      if (formatted.startsWith('RED:')) {
        return (text: formatted.substring(4), color: 'C00000', number: number);
      }
      return (text: formatted, color: ink, number: number);
    }
    if (value is num) {
      if (value == value.roundToDouble()) {
        return (text: '${value.round()}', color: ink, number: value);
      }
      return (text: value.toStringAsFixed(2), color: ink, number: value);
    }
    return (text: value.toString(), color: ink, number: null);
  }

  static void _paintShape(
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
        nextImageName: sink.nextImageName,
      );
    } else {
      // A connector is a single stroke. Its legacy fill color is a fallback
      // only when no authored stroke exists, never a second wider underlay.
      if (shape.preset != PmlShapePreset.connector ||
          shape.strokeColor.isEmpty) {
        _fillPreset(
          sink.canvas,
          shape.preset,
          x,
          y,
          w,
          h,
          shape.fillColor,
          shape.path,
          shape.transform.flipH,
          shape.transform.flipV,
          gradient: shape.gradient,
        );
      }
      if (shape.strokeColor.isNotEmpty) {
        _strokePreset(
          sink.canvas,
          shape.preset,
          x,
          y,
          w,
          h,
          shape.strokeColor,
          shape.strokeWidth <= 0 ? 1 : shape.strokeWidth,
          shape.path,
          shape.transform.flipH,
          shape.transform.flipV,
        );
      }
      final String text = deck.resolveText(shape, slide);
      if (text.isNotEmpty && shape.textScale > 0) {
        final List<PmlTextParagraph> paragraphs = shape.resolvedRichText;
        if (paragraphs.isNotEmpty && text == shape.text) {
          _paintRichText(sink, shape, paragraphs, x, y, w, h);
        } else {
          final String ink = shape.textColor.isNotEmpty
              ? shape.textColor
              : (shape.fillColor.isEmpty
                    ? '1A1A1A'
                    : _contrast(shape.fillColor));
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

  static void _paintGradient(
    PdfCanvas canvas,
    PmlShapePreset preset,
    double x,
    double y,
    double w,
    double h,
    PmlGradientFill gradient,
    List<PmlPathPoint> path,
  ) {
    canvas.save();
    switch (preset) {
      case PmlShapePreset.rect:
        canvas.rect(x, y, w, h);
      case PmlShapePreset.roundRect:
        canvas.roundedRect(x, y, w, h, math.min(8, math.min(w, h) / 4));
      case PmlShapePreset.ellipse:
        canvas.ellipse(x, y, w, h);
      case PmlShapePreset.triangle:
        canvas.moveTo(x + w / 2, y);
        canvas.lineTo(x + w, y + h);
        canvas.lineTo(x, y + h);
        canvas.closePath();
      case PmlShapePreset.diamond:
      case PmlShapePreset.hexagon:
      case PmlShapePreset.pentagon:
      case PmlShapePreset.homePlate:
      case PmlShapePreset.chevron:
      case PmlShapePreset.parallelogram:
      case PmlShapePreset.trapezoid:
        _shapePath(canvas, preset, x, y, w, h);
      case PmlShapePreset.downArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.down);
      case PmlShapePreset.upArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.up);
      case PmlShapePreset.leftArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.left);
      case PmlShapePreset.rightArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.right);
      case PmlShapePreset.connector:
        canvas.rect(x, y, w, h);
      case PmlShapePreset.freeform:
        if (path.length >= 2) {
          canvas.moveTo(x + path.first.x / 12700, y + path.first.y / 12700);
          for (final point in path.skip(1)) {
            canvas.lineTo(x + point.x / 12700, y + point.y / 12700);
          }
          canvas.closePath();
        } else {
          canvas.rect(x, y, w, h);
        }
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

  static String _gradientColor(PmlGradientFill gradient, double t) {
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

  static void _shapePath(
    PdfCanvas canvas,
    PmlShapePreset preset,
    double x,
    double y,
    double w,
    double h,
  ) {
    switch (preset) {
      case PmlShapePreset.diamond:
        canvas.moveTo(x + w / 2, y);
        canvas.lineTo(x + w, y + h / 2);
        canvas.lineTo(x + w / 2, y + h);
        canvas.lineTo(x, y + h / 2);
      case PmlShapePreset.hexagon:
        canvas.moveTo(x + w * 0.25, y);
        canvas.lineTo(x + w * 0.75, y);
        canvas.lineTo(x + w, y + h / 2);
        canvas.lineTo(x + w * 0.75, y + h);
        canvas.lineTo(x + w * 0.25, y + h);
        canvas.lineTo(x, y + h / 2);
      case PmlShapePreset.pentagon:
        // A regular pentagon normalized to its bounding rectangle.
        final double inset = (3 - math.sqrt(5)) / 4;
        canvas.moveTo(x, y + h * inset * 2);
        canvas.lineTo(x + w / 2, y);
        canvas.lineTo(x + w, y + h * inset * 2);
        canvas.lineTo(x + w * (1 - inset), y + h);
        canvas.lineTo(x + w * inset, y + h);
      case PmlShapePreset.homePlate:
        final double head = math.min(w, h) / 2;
        canvas.moveTo(x, y);
        canvas.lineTo(x + w - head, y);
        canvas.lineTo(x + w, y + h / 2);
        canvas.lineTo(x + w - head, y + h);
        canvas.lineTo(x, y + h);
      case PmlShapePreset.chevron:
        canvas.moveTo(x, y);
        canvas.lineTo(x + w * 0.75, y);
        canvas.lineTo(x + w, y + h / 2);
        canvas.lineTo(x + w * 0.75, y + h);
        canvas.lineTo(x, y + h);
        canvas.lineTo(x + w * 0.25, y + h / 2);
      case PmlShapePreset.parallelogram:
        canvas.moveTo(x + w * 0.25, y);
        canvas.lineTo(x + w, y);
        canvas.lineTo(x + w * 0.75, y + h);
        canvas.lineTo(x, y + h);
      case PmlShapePreset.trapezoid:
        canvas.moveTo(x + w * 0.2, y);
        canvas.lineTo(x + w * 0.8, y);
        canvas.lineTo(x + w, y + h);
        canvas.lineTo(x, y + h);
      case PmlShapePreset.rect:
      case PmlShapePreset.roundRect:
      case PmlShapePreset.ellipse:
      case PmlShapePreset.triangle:
      case PmlShapePreset.connector:
      case PmlShapePreset.freeform:
      case PmlShapePreset.downArrow:
      case PmlShapePreset.upArrow:
      case PmlShapePreset.leftArrow:
      case PmlShapePreset.rightArrow:
        canvas.rect(x, y, w, h);
    }
    canvas.closePath();
  }

  static void _arrowPath(
    PdfCanvas canvas,
    double x,
    double y,
    double w,
    double h,
    _ArrowDirection direction,
  ) {
    final bool vertical =
        direction == _ArrowDirection.down || direction == _ArrowDirection.up;
    final double shaft = (vertical ? w : h) * 0.48;
    final double head = (vertical ? h : w) * 0.48;
    void point(double px, double py) => canvas.lineTo(px, py);
    void move(double px, double py) => canvas.moveTo(px, py);
    switch (direction) {
      case _ArrowDirection.down:
        final double left = x + (w - shaft) / 2;
        final double bottom = y + h - head;
        move(left, y);
        point(left + shaft, y);
        point(left + shaft, bottom);
        point(x + w, bottom);
        point(x + w / 2, y + h);
        point(x, bottom);
        point(left, bottom);
      case _ArrowDirection.up:
        final double left = x + (w - shaft) / 2;
        final double top = y + head;
        move(left, y + h);
        point(left + shaft, y + h);
        point(left + shaft, top);
        point(x + w, top);
        point(x + w / 2, y);
        point(x, top);
        point(left, top);
      case _ArrowDirection.left:
        final double top = y + (h - shaft) / 2;
        final double right = x + w - head;
        move(x + w, top);
        point(x + w, top + shaft);
        point(right, top + shaft);
        point(right, y + h);
        point(x, y + h / 2);
        point(right, y);
        point(right, top);
      case _ArrowDirection.right:
        final double top = y + (h - shaft) / 2;
        final double left = x + head;
        move(x, top);
        point(x, top + shaft);
        point(left, top + shaft);
        point(left, y + h);
        point(x + w, y + h / 2);
        point(left, y);
        point(left, top);
    }
    canvas.closePath();
  }

  static void _strokePreset(
    PdfCanvas canvas,
    PmlShapePreset preset,
    double x,
    double y,
    double w,
    double h,
    String stroke,
    double width,
    List<PmlPathPoint> path,
    bool flipH,
    bool flipV,
  ) {
    canvas.setStrokeColor(stroke);
    canvas.setLineWidth(width.clamp(0.25, 8.0));
    switch (preset) {
      case PmlShapePreset.roundRect:
        canvas.roundedRect(x, y, w, h, 8);
        canvas.stroke();
      case PmlShapePreset.ellipse:
        canvas.ellipse(x, y, w, h);
        canvas.stroke();
      case PmlShapePreset.triangle:
        canvas.moveTo(x + w / 2, y);
        canvas.lineTo(x + w, y + h);
        canvas.lineTo(x, y + h);
        canvas.closePath();
        canvas.stroke();
      case PmlShapePreset.connector:
        canvas.moveTo(flipH ? x + w : x, flipV ? y + h : y);
        canvas.lineTo(flipH ? x : x + w, flipV ? y : y + h);
        canvas.stroke();
      case PmlShapePreset.downArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.down);
        canvas.stroke();
      case PmlShapePreset.upArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.up);
        canvas.stroke();
      case PmlShapePreset.leftArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.left);
        canvas.stroke();
      case PmlShapePreset.rightArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.right);
        canvas.stroke();
      case PmlShapePreset.diamond:
      case PmlShapePreset.hexagon:
      case PmlShapePreset.pentagon:
      case PmlShapePreset.homePlate:
      case PmlShapePreset.chevron:
      case PmlShapePreset.parallelogram:
      case PmlShapePreset.trapezoid:
        _shapePath(canvas, preset, x, y, w, h);
        canvas.stroke();
      case PmlShapePreset.freeform:
        if (path.length >= 2) {
          canvas.moveTo(x + path.first.x / 12700, y + path.first.y / 12700);
          for (int i = 1; i < path.length; i++) {
            canvas.lineTo(x + path[i].x / 12700, y + path[i].y / 12700);
          }
          canvas.closePath();
          canvas.stroke();
        } else {
          canvas.rect(x, y, w, h);
          canvas.stroke();
        }
      case PmlShapePreset.rect:
        canvas.rect(x, y, w, h);
        canvas.stroke();
    }
  }

  static void _paintSlideTable(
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

  static void _fillPreset(
    PdfCanvas canvas,
    PmlShapePreset preset,
    double x,
    double y,
    double w,
    double h,
    String fill,
    List<PmlPathPoint> path,
    bool flipH,
    bool flipV, {
    PmlGradientFill? gradient,
  }) {
    if (gradient != null &&
        gradient.stops.length >= 2 &&
        preset != PmlShapePreset.connector) {
      _paintGradient(canvas, preset, x, y, w, h, gradient, path);
      return;
    }
    if (fill.isEmpty) {
      return;
    }
    canvas.setFillColor(fill);
    switch (preset) {
      case PmlShapePreset.roundRect:
        canvas.roundedRect(x, y, w, h, 8);
        canvas.fill();
      case PmlShapePreset.ellipse:
        canvas.ellipse(x, y, w, h);
        canvas.fill();
      case PmlShapePreset.triangle:
        canvas.moveTo(x + w / 2, y);
        canvas.lineTo(x + w, y + h);
        canvas.lineTo(x, y + h);
        canvas.closePath();
        canvas.fill();
      case PmlShapePreset.connector:
        canvas.setStrokeColor(fill);
        canvas.setLineWidth(1.6);
        canvas.moveTo(flipH ? x + w : x, flipV ? y + h : y);
        canvas.lineTo(flipH ? x : x + w, flipV ? y : y + h);
        canvas.stroke();
      case PmlShapePreset.downArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.down);
        canvas.fill();
      case PmlShapePreset.upArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.up);
        canvas.fill();
      case PmlShapePreset.leftArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.left);
        canvas.fill();
      case PmlShapePreset.rightArrow:
        _arrowPath(canvas, x, y, w, h, _ArrowDirection.right);
        canvas.fill();
      case PmlShapePreset.diamond:
      case PmlShapePreset.hexagon:
      case PmlShapePreset.pentagon:
      case PmlShapePreset.homePlate:
      case PmlShapePreset.chevron:
      case PmlShapePreset.parallelogram:
      case PmlShapePreset.trapezoid:
        _shapePath(canvas, preset, x, y, w, h);
        canvas.fill();
      case PmlShapePreset.freeform:
        if (path.length >= 2) {
          canvas.moveTo(x + path.first.x / 12700, y + path.first.y / 12700);
          for (int i = 1; i < path.length; i++) {
            canvas.lineTo(x + path[i].x / 12700, y + path[i].y / 12700);
          }
          canvas.closePath();
          canvas.fill();
        } else {
          canvas.rect(x, y, w, h);
          canvas.fill();
        }
      case PmlShapePreset.rect:
        canvas.rect(x, y, w, h);
        canvas.fill();
    }
  }

  static List<PmlShape> _slideBackgroundShapes(
    PmlPresentation deck,
    PmlSlide slide,
  ) {
    // Resolved decorations already exclude hidden master shapes. Layout
    // decorations remain visible even when the slide hides its master.
    if (slide.backgroundShapesResolved || slide.backgroundShapes.isNotEmpty) {
      if (slide.inheritsMasterBackground && deck.master.hasAuthoredBackground) {
        // Direct master edits take effect before a native save, without
        // deleting imported snapshots or overriding local slide/layout fills.
        return [
          for (final shape in slide.backgroundShapes)
            if (!shape.isBackgroundFill) shape,
        ];
      }
      return slide.backgroundShapes;
    }
    return slide.showMasterShapes ? deck.master.shapes : const <PmlShape>[];
  }

  static String _slideBackground(PmlPresentation deck, PmlSlide slide) {
    return slide.resolveBackground(deck.master.background);
  }

  static double _slideLineAdvance(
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
    return base *
        math.max(0, paragraph.lineSpacing - shape.lineSpacingReduction);
  }

  static void _paintRichText(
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
              !(run?.fontFamily.toLowerCase().contains(
                    'microsoft sans serif',
                  ) ??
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
    double paragraphHeight(
      PmlTextParagraph paragraph,
      double top, {
      bool paint = false,
    }) => _paintRichParagraph(
      sink,
      shape,
      paragraph,
      x + insets.left,
      top,
      width,
      fallbackSize,
      fallbackColor,
      sizeScale,
      paint: paint,
    );
    final double total = paragraphs.fold<double>(
      0,
      (height, paragraph) => height + paragraphHeight(paragraph, 0),
    );
    double cy = y + insets.textTop(h, total, shape.textAnchor);
    for (final PmlTextParagraph paragraph in paragraphs) {
      cy += paragraphHeight(paragraph, cy, paint: true);
    }
  }

  // The dry run and painting share this layout path so anchoring uses exactly
  // the advances that are emitted, including blank, mixed and numeric lines.
  static double _paintRichParagraph(
    _PageSink sink,
    PmlShape shape,
    PmlTextParagraph paragraph,
    double x,
    double y,
    double width,
    double fallbackSize,
    String fallbackColor,
    double sizeScale, {
    required bool paint,
  }) {
    final PmlTextRun? run = _firstRichRun(paragraph);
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
    final double cy = y + paragraph.spaceBeforePt;
    final double px = x + paragraph.marginLeftPt;
    final double maxWidth = math.max(8, width - paragraph.marginLeftPt);
    final _TextAlign align = switch (paragraph.align) {
      PmlTextAlign.center => _TextAlign.center,
      PmlTextAlign.right => _TextAlign.right,
      PmlTextAlign.left || PmlTextAlign.justify => _TextAlign.left,
    };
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
    } else if (_hasMixedRichStyles(paragraph)) {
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
    return paragraph.spaceBeforePt + height + paragraph.spaceAfterPt;
  }

  static bool _hasMixedRichStyles(PmlTextParagraph paragraph) {
    String? first;
    for (final PmlTextRun run in paragraph.runs) {
      if (run.text.trim().isEmpty) continue;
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

  static double _paintStyledParagraph(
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
    bool paint = true,
  }) {
    final List<_RichWord> words = <_RichWord>[];
    var segments = <_RichSegment>[];
    var spaceBefore = false;
    var pendingSpace = false;
    var pendingBreak = false;
    for (final PmlTextRun run in paragraph.runs) {
      // The paragraph fallback is already scaled by the caller.
      final double size = run.fontSizePt > 0
          ? run.fontSizePt * sizeScale
          : fallbackSize;
      final String color = run.color.isEmpty ? fallbackColor : run.color;
      final bool bold =
          run.bold &&
          !run.fontFamily.toLowerCase().contains('microsoft sans serif');
      for (final int cp in run.text.runes) {
        final String ch = String.fromCharCode(cp);
        if (ch == '\n') {
          if (segments.isNotEmpty) {
            words.add(_RichWord(segments, spaceBefore, pendingBreak));
            segments = <_RichSegment>[];
          }
          pendingBreak = true;
          pendingSpace = false;
          continue;
        }
        if (ch.trim().isEmpty) {
          if (segments.isNotEmpty) {
            words.add(_RichWord(segments, spaceBefore, pendingBreak));
            segments = <_RichSegment>[];
            pendingBreak = false;
          }
          pendingSpace = true;
          continue;
        }
        if (segments.isEmpty) {
          spaceBefore = pendingSpace;
          pendingSpace = false;
        }
        if (segments.isNotEmpty &&
            segments.last.matches(
              size,
              color,
              bold,
              run.italic,
              run.fontFamily,
            )) {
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
            ),
          );
        }
        if (ch == '-') {
          words.add(_RichWord(segments, spaceBefore, pendingBreak));
          segments = <_RichSegment>[];
          pendingBreak = false;
          spaceBefore = false;
        }
      }
    }
    if (segments.isNotEmpty) {
      words.add(_RichWord(segments, spaceBefore, pendingBreak));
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
      if (line.isNotEmpty && lineWidth + wordWidth > maxWidth) {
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
      for (final _RichWord word in current) {
        final _RichSegment? first = word.segments.isEmpty
            ? null
            : word.segments.first;
        if (word.spaceBefore && first != null) {
          cx += sink.spaceWidth(
            first.size,
            bold: first.bold,
            italic: first.italic,
            family: first.family,
          );
        }
        for (final _RichSegment segment in word.segments) {
          if (paint) {
            sink.drawText(
              segment.text,
              cx,
              cy + segment.size,
              segment.size,
              segment.color,
              bold: segment.bold,
              italic: segment.italic,
              family: segment.family.isEmpty ? null : segment.family,
              baseLevel: paragraph.rightToLeft ? 1 : 0,
            );
          }
          cx += sink.measureStyled(
            segment.text,
            segment.size,
            bold: segment.bold,
            italic: segment.italic,
            family: segment.family,
            baseLevel: paragraph.rightToLeft ? 1 : 0,
          );
        }
      }
      cy += height;
    }
    return cy - y;
  }

  static PmlTextRun? _firstRichRun(PmlTextParagraph paragraph) {
    for (final PmlTextRun run in paragraph.runs) {
      if (run.text.isNotEmpty) return run;
    }
    return paragraph.runs.isEmpty ? null : paragraph.runs.first;
  }

  static String _paragraphText(PmlTextParagraph paragraph) =>
      paragraph.runs.map((PmlTextRun run) => run.text).join();

  static void _wrapShapeText(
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

  static void _collectShaped(String text, Set<int> cps) {
    if (text.isEmpty) {
      return;
    }
    cps.addAll(text.runes);
    for (final ShapedChar shaped in ArabicShaper.shape(text)) {
      cps.add(shaped.codePoint);
    }
  }

  static String _contrast(String hex) {
    final int rgb =
        int.tryParse(hex.replaceAll('#', ''), radix: 16) ?? 0x4472C4;
    final int r = (rgb >> 16) & 0xFF;
    final int g = (rgb >> 8) & 0xFF;
    final int b = rgb & 0xFF;
    return (0.299 * r + 0.587 * g + 0.114 * b) < 140 ? 'FFFFFF' : '1A1A1A';
  }
}

typedef _WorksheetPrintPlan = ({
  int pageCount,
  int? startPage,
  void Function(int startPage, int totalPages) draw,
});

enum _ArrowDirection { down, up, left, right }

class _RichSegment {
  _RichSegment({
    required this.text,
    required this.size,
    required this.color,
    required this.bold,
    required this.italic,
    required this.family,
  });

  String text;
  final double size;
  final String color;
  final bool bold;
  final bool italic;
  final String family;

  bool matches(
    double size,
    String color,
    bool bold,
    bool italic,
    String family,
  ) =>
      this.size == size &&
      this.color == color &&
      this.bold == bold &&
      this.italic == italic &&
      this.family == family;
}

class _RichWord {
  _RichWord(this.segments, this.spaceBefore, this.breakBefore);

  final List<_RichSegment> segments;
  final bool spaceBefore;
  final bool breakBefore;

  double get size => segments.isEmpty ? 0 : segments.first.size;

  double width(_PageSink sink) {
    var result = 0.0;
    for (final _RichSegment segment in segments) {
      result += sink.measureStyled(
        segment.text,
        segment.size,
        bold: segment.bold,
        italic: segment.italic,
        family: segment.family,
      );
    }
    return result;
  }
}

/// Line placement inside `maxWidth`; [auto] puts RTL lines on the right.
enum _TextAlign { auto, left, center, right }

// PDF character codes continue to select the existing shaped outlines. A
// marked replacement carries the separate logical source when joining,
// mirroring, bidi reordering or synthetic text changes those codes. Keeping
// this on the complete line preserves order across differently styled runs.
String? _wordLineActualText(LaidOutLine line) {
  if (line.glyphs.isEmpty) return null;
  final logical = List<LaidOutGlyph>.of(line.glyphs)
    ..sort((a, b) {
      final bySource = a.glyph.logicalIndex.compareTo(b.glyph.logicalIndex);
      return bySource != 0
          ? bySource
          : a.displayOffset.compareTo(b.displayOffset);
    });
  final source = line.sourceText ?? line.sourceParagraph?.text;
  final out = StringBuffer();
  var sourceEnd = logical.first.glyph.logicalIndex;
  if (source != null &&
      line.isParagraphStart &&
      _invisibleSourceRange(source, 0, sourceEnd)) {
    out.write(source.substring(0, sourceEnd));
  }
  final displays = <(int, int, String)>{};
  for (final glyph in logical) {
    final start = glyph.glyph.logicalIndex;
    final end = glyph.logicalEnd;
    if (source != null &&
        sourceEnd < start &&
        _invisibleSourceRange(source, sourceEnd, start)) {
      // A sparse host layout must not borrow visible text from another run.
      // Only omitted source controls and unselected soft hyphens bridge gaps.
      out.write(source.substring(sourceEnd, start));
    }
    if (glyph.displayText case final String display) {
      if (displays.add((start, end, display))) {
        // Generated note labels retain their displayed number; synthetic
        // capitals and discretionary hyphens retain their authored source.
        out.write(glyph.actualText ?? display);
      }
    } else if (source != null &&
        start >= 0 &&
        end >= start &&
        end <= source.length) {
      out.write(source.substring(start, end));
    } else if (glyph.glyph.codePoint >= 32) {
      out.writeCharCode(glyph.glyph.codePoint);
    }
    sourceEnd = math.max(sourceEnd, end);
  }
  if (source != null && sourceEnd >= 0 && sourceEnd <= source.length) {
    final end = _afterOmittedLineEnd(source, sourceEnd);
    out.write(source.substring(sourceEnd, end));
  }
  final text = out.toString();
  final painted = String.fromCharCodes(
    line.glyphs
        .where((glyph) => glyph.glyph.codePoint >= 32)
        .map((glyph) => glyph.glyph.codePoint),
  );
  // A positioned run can sit on a different visible baseline from its
  // neighbors while retaining its place in the same logical source line.
  // Preserve that order for extraction instead of letting geometry reorder it.
  return text == painted &&
          line.glyphs.every((glyph) => glyph.positionHalfPoints == 0)
      ? null
      : text;
}

String? _brokenLineActualText(
  String source,
  BrokenLine line, {
  required bool first,
  bool preservePaintedText = false,
}) {
  var start = line.logicalStart;
  final end = line.logicalEnd;
  if (start < 0 || end < start || end > source.length) return null;
  if (first && _invisibleSourceRange(source, 0, start)) start = 0;
  final text = source.substring(start, _afterOmittedLineEnd(source, end));
  final painted = String.fromCharCodes(
    line.glyphs
        .where((glyph) => glyph.codePoint >= 32)
        .map((glyph) => glyph.codePoint),
  );
  return !preservePaintedText && text == painted ? null : text;
}

// Preserve logical source order for visible shaped glyphs. Avoid taking a
// single substring across bidi runs, which can contain off-page characters.
String? _sheetFragmentActualText(String source, Iterable<ShapedGlyph> glyphs) {
  final ordered = glyphs.toList();
  ordered.sort((a, b) => a.logicalIndex.compareTo(b.logicalIndex));
  final text = StringBuffer();
  var end = 0;
  for (final glyph in ordered) {
    final start = glyph.logicalIndex;
    if (start < 0 || start >= source.length || glyph.isDiscretionaryHyphen) {
      continue;
    }
    final cp = source.codeUnitAt(start);
    final length = glyph.sourceLength ?? (cp >= 0xd800 && cp <= 0xdbff ? 2 : 1);
    final next = math.min(source.length, start + length);
    if (next <= end) continue;
    text.write(source.substring(math.max(start, end), next));
    end = next;
  }
  final logical = text.toString();
  return logical.isEmpty ? null : logical;
}

bool _invisibleSourceRange(String source, int start, int end) =>
    start >= 0 &&
    end >= start &&
    end <= source.length &&
    source.substring(start, end).runes.every(_omittedSourceControl);

bool _omittedSourceControl(int codePoint) =>
    codePoint == 0x00ad || Uax9Bidi.isInvisibleFormat(codePoint);

int _afterOmittedLineEnd(String source, int start) {
  var end = start;
  while (end < source.length) {
    final cp = source.codeUnitAt(end);
    // These spaces are trimmed by LineBreaker; they still separate authored
    // words when copied across a visual wrap. Tabs retain their own glyph.
    if (!_omittedSourceControl(cp) &&
        cp != 0x20 &&
        cp != 0x2000 &&
        cp != 0x3000) {
      break;
    }
    end++;
  }
  return end;
}

class _FontPack {
  _FontPack(this.set, this.codePoints, this.layoutFont);

  final OfficeFontSet set;
  final Set<int> codePoints;
  final SfntFont? layoutFont;
  final List<PdfEmbeddedFace> faces = <PdfEmbeddedFace>[];
  final Map<(SfntFont, double), FontMetrics> _metrics = {};

  double kerningOf(int leftCp, int rightCp, double size) {
    final SfntFont? font = fontFor(leftCp);
    if (font == null || font.unitsPerEm <= 0) return 0;
    final int left = font.glyphIdFor(leftCp);
    final int right = font.glyphIdFor(rightCp);
    if (left == 0 || right == 0) return 0;
    return font.kerningForGlyphs(left, right) * size / font.unitsPerEm;
  }

  SfntFont? fontFor(
    int cp, {
    String? family,
    int weight = 400,
    bool italic = false,
  }) {
    final face = set.faceFor(
      cp,
      family: family,
      weight: weight,
      italic: italic,
    );
    if (face != null) return face;
    final nominal = ArabicShaper.nominalOf(cp);
    return nominal == null
        ? null
        : set.faceFor(nominal, family: family, weight: weight, italic: italic);
  }

  int glyphIdOf(
    int cp, {
    String? family,
    int weight = 400,
    bool italic = false,
  }) {
    final face = fontFor(cp, family: family, weight: weight, italic: italic);
    if (face == null) return 0;
    final gid = face.glyphIdFor(cp);
    return gid != 0 ? gid : face.glyphIdFor(ArabicShaper.nominalOf(cp) ?? cp);
  }

  double widthOf(
    int cp,
    double size, {
    String? family,
    int weight = 400,
    bool italic = false,
  }) {
    final face = fontFor(cp, family: family, weight: weight, italic: italic);
    if (face == null || size <= 0) {
      final byte = PdfStd14.winAnsiByte(cp);
      return byte == null
          ? size * 0.5
          : PdfStd14.width('Helvetica', byte) / 1000 * size;
    }
    final gid = glyphIdOf(cp, family: family, weight: weight, italic: italic);
    return _metrics
        .putIfAbsent((
          face,
          size,
        ), () => FontMetrics(font: face, fontSizePoints: size))
        .advanceWidth(gid);
  }

  static _FontPack build(OfficeFontSet set, Set<int> cps) =>
      _FontPack(set, <int>{
        ...cps,
        for (final cp in cps)
          if (ArabicShaper.nominalOf(cp) case final int nominal) nominal,
      }, set.faceFor(0x20) ?? set.embeddable.firstOrNull);

  /// Embed only faces actually painted, always choosing the same source face
  /// that supplied layout metrics. Looking up a character in any existing
  /// subset first would erase family and style differences for shared glyphs.
  ({PdfEmbeddedFace embedded, OfficeFontFace face})? faceForCodePoint(
    int cp, {
    String? family,
    int weight = 400,
    bool italic = false,
  }) {
    final choice = set.resolve(
      cp,
      family: family,
      weight: weight,
      italic: italic,
    );
    if (choice == null) return null;
    for (final embedded in faces) {
      if (identical(embedded.source, choice.font) &&
          embedded.subset.unicodeToNewGlyph.containsKey(cp)) {
        return (embedded: embedded, face: choice);
      }
    }
    final alreadyEncoded = <int>{
      for (final embedded in faces)
        if (identical(embedded.source, choice.font))
          ...embedded.subset.unicodeToNewGlyph.keys,
    };
    final used = <int>{cp};
    for (final point in codePoints) {
      if (used.length == PdfCidEncoding.maxCharacters) break;
      if (!alreadyEncoded.contains(point) &&
          choice.font.glyphIdFor(point) != 0) {
        used.add(point);
      }
    }
    // A late generated label gets a new immutable subset if its character was
    // not collected initially. A resource also contains at most 65535 Unicode
    // mappings; larger repertoires use another resource with distinct CIDs.
    // Never renumber character codes already emitted to PDF.
    final subset = FontSubsetter(choice.font).subset(used);
    final embedded = PdfEmbeddedFace(
      subset: subset,
      source: choice.font,
      encoding: PdfCidEncoding.fromSubset(subset),
      // F2 is reserved for the Standard 14 Helvetica fallback.
      resourceName: faces.isEmpty ? 'F1' : 'F${faces.length + 2}',
    );
    faces.add(embedded);
    return (embedded: embedded, face: choice);
  }
}

class _PdfImageBank {
  var _n = 0;

  /// next API.
  String next() => 'Im${++_n}';
}

class _PageSink {
  _PageSink(this.width, this.height, this.pack, this._images)
    : canvas = PdfCanvas(width, height);

  /// width API.
  final double width;

  /// height API.
  final double height;

  /// pack API.
  final _FontPack pack;
  final _PdfImageBank _images;

  /// canvas API.
  final PdfCanvas canvas;

  /// images API.
  final List<PdfEmbeddedImage> images = <PdfEmbeddedImage>[];

  /// links API.
  final List<PdfLinkAnnot> links = <PdfLinkAnnot>[];

  /// nextImageName API.
  String nextImageName() => _images.next();

  /// addResolvedLink API.
  void addResolvedLink(
    double x,
    double y,
    double width,
    double height,
    WmlHyperlink link,
    LaidOutDocument laid,
    WmlDocument document,
    Map<int, int> layoutToPdf,
  ) {
    if (link.isWeb) {
      links.add(
        PdfLinkAnnot(x: x, y: y, width: width, height: height, uri: link.url),
      );
      return;
    }
    if (link.isFile) {
      links.add(
        PdfLinkAnnot(x: x, y: y, width: width, height: height, file: link.file),
      );
      return;
    }
    if (!link.isInternal) {
      return;
    }
    final int? para = WordLink.paragraphIndexForAnchor(document, link.anchor!);
    if (para == null) {
      return;
    }
    final ({int page, double y})? dest = OfficePdfExport._pageOfParagraph(
      laid,
      para,
    );
    if (dest == null) {
      return;
    }
    final int? pdfPage = layoutToPdf[dest.page];
    if (pdfPage == null) {
      return;
    }
    links.add(
      PdfLinkAnnot(
        x: x,
        y: y,
        width: width,
        height: height,
        destPage: pdfPage,
        destY: dest.y,
      ),
    );
  }

  bool _sheetGlyphIntersects(
    int codePoint,
    double x,
    double advance,
    ({double left, double right}) clip, {
    required double size,
    required String? family,
    required bool bold,
    required bool italic,
  }) {
    final left = clip.left;
    final right = clip.right;
    if (right <= left) return false;
    if (x >= left && x + advance <= right) return true;
    final face = pack.set.resolve(
      codePoint,
      family: family,
      weight: bold ? 700 : 400,
      italic: italic,
    );
    if (face != null) {
      final font = face.font;
      final glyph = font.glyphIdFor(codePoint);
      final glyf = font.tables['glyf'];
      final offsets = font.glyphOffsets;
      if (glyf != null && glyph + 1 < offsets.length && font.unitsPerEm > 0) {
        final start = offsets[glyph];
        final end = offsets[glyph + 1];
        if (end == start) return x < right && x + advance > left;
        if (start >= 0 && end - start >= 10 && end <= glyf.length) {
          final bounds = ByteData.sublistView(
            font.bytes,
            glyf.offset + start,
            glyf.offset + start + 10,
          );
          final shear = italic && !face.italic ? 0.25 : 0.0;
          final units = size / font.unitsPerEm;
          final min = (bounds.getInt16(2) + shear * bounds.getInt16(4)) * units;
          final max = (bounds.getInt16(6) + shear * bounds.getInt16(8)) * units;
          final embolden = bold && face.weight < 600
              ? math.max(0.35, size * 0.05)
              : 0.0;
          // Leave room for rasterizers to round a glyph touching the clip.
          const edgeAllowance = 0.5;
          return x + min < right + edgeAllowance &&
              x + max + embolden > left - edgeAllowance;
        }
      }
    }
    // Keep nearby overhang when an installed glyph's bounds are unavailable.
    final allowance = size * 0.25;
    return x - allowance < right && x + advance + allowance > left;
  }

  /// drawGlyph API.
  void drawGlyph(LaidOutGlyph g) {
    _emit(
      oldGid: g.glyph.glyphId,
      codePoint: g.glyph.codePoint,
      x: g.x,
      y: g.y,
      size: g.fontSize,
      color: g.color,
      italic: g.italic,
      bold: g.bold,
      family: g.fontFamily,
      advance: g.advance,
    );
  }

  /// drawText API.
  void drawText(
    String text,
    double x,
    double y,
    double size,
    String color, {
    double? maxWidth,
    _TextAlign align = _TextAlign.auto,
    bool bold = false,
    bool italic = false,
    String? family,
    int? baseLevel,
    double? lineAdvance,
    double? authoredLineBottom,
    double? nativeScale,
    List<_SheetLabelRun> richRuns = const [],
    bool wrapText = true,
    ({double left, double right})? sheetClip,
    ({SmlVAlign alignment, double height, bool wrap})? cellBox,
  }) {
    if (text.isEmpty || size <= 0) {
      return;
    }
    if (pack.layoutFont != null ||
        _needsAuthoredLtr(text, baseLevel) ||
        lineAdvance != null ||
        cellBox != null ||
        sheetClip != null ||
        richRuns.isNotEmpty) {
      final styles = _sheetRunStyles(richRuns);
      final List<BrokenLine> lines = _layoutLines(
        text,
        size,
        maxWidth: !wrapText || cellBox?.wrap == false ? 1e9 : maxWidth ?? 1e9,
        bold: bold,
        italic: italic,
        family: family,
        baseLevel: baseLevel,
        justify: cellBox == null,
        runStyles: styles,
        nativeScale: nativeScale,
        preserveFinalEmptyLine: cellBox?.wrap == true,
      );
      final advance = lineAdvance ?? size * 1.25;
      var cy = y;
      if (authoredLineBottom != null &&
          lines.length == '\n'.allMatches(text).length + 1) {
        cy = authoredLineBottom - (lines.length - 1) * advance;
      } else if (cellBox != null) {
        final font = pack.fontFor(
          0x41,
          family: family,
          weight: bold ? 700 : 400,
          italic: italic,
        );
        final metrics = font == null
            ? null
            : FontMetrics(font: font, fontSizePoints: size);
        var ascent = metrics?.typographicAscender ?? size * 0.8;
        var lineHeight = metrics?.typographicLineHeight ?? size;
        for (final run in richRuns) {
          final face = pack.fontFor(
            0x41,
            family: run.family,
            weight: run.bold ? 700 : 400,
            italic: run.italic,
          );
          final runMetrics = face == null
              ? null
              : FontMetrics(font: face, fontSizePoints: run.size);
          ascent = math.max(
            ascent,
            (runMetrics?.typographicAscender ?? run.size * 0.8) -
                run.baselineOffset,
          );
          lineHeight = math.max(
            lineHeight,
            (runMetrics?.typographicLineHeight ?? run.size) +
                run.baselineOffset.abs(),
          );
        }
        final slack = math.max(
          0.0,
          cellBox.height - lineHeight - math.max(0, lines.length - 1) * advance,
        );
        cy +=
            ascent +
            switch (cellBox.alignment) {
              SmlVAlign.top => 0,
              SmlVAlign.center => slack / 2,
              SmlVAlign.bottom => slack,
            };
      }
      for (int i = 0; i < lines.length; i++) {
        final BrokenLine line = lines[i];
        if (line.glyphs.isEmpty) {
          cy += advance;
          continue;
        }
        final bool rtl = line.glyphs.any((ShapedGlyph g) => g.level.isOdd);
        var cx = x;
        if (maxWidth != null) {
          final double slack = maxWidth - line.width;
          cx += switch (align) {
            _TextAlign.auto => rtl ? slack : 0,
            _TextAlign.left => 0,
            _TextAlign.center => slack / 2,
            _TextAlign.right => slack,
          };
        }
        Set<ShapedGlyph>? hidden;
        if (sheetClip != null) {
          var glyphX = cx;
          for (final glyph in line.glyphs) {
            if (glyph.codePoint < 32) continue;
            final style = styles.isEmpty ? null : styles[glyph.logicalIndex];
            if (!_sheetGlyphIntersects(
              glyph.codePoint,
              glyphX + glyph.paintDx,
              glyph.advance,
              sheetClip,
              size: style?.size ?? size,
              family: style?.family ?? family,
              bold: style?.bold ?? bold,
              italic: style?.italic ?? italic,
            )) {
              (hidden ??= {}).add(glyph);
            }
            glyphX += glyph.advance;
          }
        }
        final logicalText = hidden == null
            ? _brokenLineActualText(
                text,
                line,
                first: i == 0,
                // A native worksheet label is still one string when it
                // paints as individually positioned glyphs.
                preservePaintedText: sheetClip != null && !wrapText,
              )
            : _sheetFragmentActualText(
                text,
                line.glyphs.where(
                  (glyph) => glyph.codePoint >= 32 && !hidden!.contains(glyph),
                ),
              );
        if (logicalText != null) canvas.beginActualText(logicalText);
        _SheetLabelRun? active;
        var runStart = cx;
        for (final g in line.glyphs) {
          if (g.codePoint < 32) continue;
          final style = styles.isEmpty ? null : styles[g.logicalIndex];
          if (style != active) {
            if (active != null) {
              OfficePdfExport._paintSheetRunUnderline(
                this,
                active,
                runStart,
                cx,
                cy,
              );
            }
            active = style;
            runStart = cx;
          }
          if (hidden?.contains(g) != true) {
            _emit(
              oldGid: g.glyphId,
              codePoint: g.codePoint,
              x: cx + g.paintDx,
              y: cy - g.paintDy + (style?.baselineOffset ?? 0),
              size: style?.size ?? size,
              color: style?.color ?? color,
              bold: style?.bold ?? bold,
              italic: style?.italic ?? italic,
              family: style?.family ?? family,
              advance: g.advance,
            );
          }
          cx += g.advance;
        }
        if (active != null) {
          OfficePdfExport._paintSheetRunUnderline(
            this,
            active,
            runStart,
            cx,
            cy,
          );
        }
        if (logicalText != null) canvas.endActualText();
        cy += advance;
      }
      return;
    }
    if (_winAnsiOnly(text)) {
      canvas.showLatin(x: x, y: y, fontSize: size, text: text, color: color);
      return;
    }
    var cx = x;
    for (final int cp in text.runes) {
      if (cp < 32) continue;
      final advance = pack.widthOf(
        cp,
        size,
        family: family,
        weight: bold ? 700 : 400,
        italic: italic,
      );
      _emit(
        oldGid: 0,
        codePoint: cp,
        x: cx,
        y: y,
        size: size,
        color: color,
        family: family,
        bold: bold,
        italic: italic,
        advance: advance,
      );
      cx += advance;
    }
  }

  void _emit({
    required int oldGid,
    required int codePoint,
    required double x,
    required double y,
    required double size,
    required String color,
    bool italic = false,
    bool bold = false,
    String? family,
    double? advance,
  }) {
    // Controls and lam-alef's zero-width shaping placeholder are not missing
    // printable characters.
    if (codePoint < 32) return;
    final int? nominal = ArabicShaper.nominalOf(codePoint);
    var selected = pack.faceForCodePoint(
      codePoint,
      family: family,
      weight: bold ? 700 : 400,
      italic: italic,
    );
    var drawable = codePoint;
    if (selected == null && nominal != null) {
      selected = pack.faceForCodePoint(
        nominal,
        family: family,
        weight: bold ? 700 : 400,
        italic: italic,
      );
      if (selected != null) drawable = nominal;
    }
    if (selected != null) {
      final face = selected.embedded;
      final cid =
          face.encoding?.unicodeToCid[drawable] ??
          face.subset.unicodeToNewGlyph[drawable] ??
          0;
      if (cid != 0) {
        if (pack.set.faces.isNotEmpty) {
          pack.set.diagnostics?.reportSubstitution(
            family,
            selected.face.family,
          );
        }
        canvas.showGlyph(
          x: x,
          y: y,
          fontSize: size,
          glyphId: cid,
          color: color,
          // Real bold/italic cuts already carry their own outlines. Simulate
          // only an unavailable style, retaining legacy single-face behavior.
          italic: italic && !selected.face.italic,
          bold: bold && selected.face.weight < 600,
          fontName: face.resourceName,
        );
        return;
      }
    }
    if (_isWinAnsi(codePoint)) {
      pack.set.diagnostics?.reportSubstitution(family, 'Helvetica');
      canvas.showLatin(
        x: x,
        y: y,
        fontSize: size,
        text: String.fromCharCode(codePoint),
        color: color,
      );
      return;
    }
    pack.set.diagnostics?.reportMissing(nominal ?? codePoint);
    // Keep the layout advance and make missing coverage visible even when no
    // fallback font can draw U+FFFD. The host can localize a coverage warning
    // from the bounded diagnostics without parsing a PDF.
    final boxWidth = math.max(size * 0.25, (advance ?? size * 0.5) * 0.8);
    canvas.save();
    canvas.setLineWidth(math.max(0.35, size * 0.04));
    canvas.strokeRect(x, y - size * 0.75, boxWidth, size * 0.75, color);
    canvas.restore();
  }

  static bool _isWinAnsi(int cp) => PdfStd14.winAnsiByte(cp) != null;

  static bool _winAnsiOnly(String text) {
    for (final int cp in text.runes) {
      if (cp == 0x0A || cp == 0x0D) {
        continue;
      }
      if (!_isWinAnsi(cp)) {
        return false;
      }
    }
    return true;
  }

  static final RegExp _letters = RegExp(r'\p{L}', unicode: true);

  static bool _needsAuthoredLtr(String text, int? baseLevel) =>
      baseLevel == 0 && !_letters.hasMatch(text);

  // The line breaker reports authored UTF-16 offsets after wrapping.
  static List<_SheetLabelRun> _sheetRunStyles(List<_SheetLabelRun> runs) => [
    for (final run in runs)
      for (var offset = 0; offset < run.text.length; offset++) run,
  ];

  /// Use one line plan for numeric drawing, wrapping, alignment and height.
  /// A nonpainting LTR override keeps explicitly LTR number groups in authored
  /// order; the breaker otherwise resolves their separating spaces as RTL.
  /// The override character is removed from every source offset, so
  /// it cannot leak into PDF text extraction or the document's authored text.
  List<BrokenLine> _layoutLines(
    String text,
    double size, {
    required double maxWidth,
    bool bold = false,
    bool italic = false,
    String? family,
    int? baseLevel,
    bool justify = true,
    List<_SheetLabelRun> runStyles = const [],
    double? nativeScale,
    bool preserveFinalEmptyLine = false,
  }) {
    final bool anchor = runStyles.isEmpty && _needsAuthoredLtr(text, baseLevel);
    final SfntFont? layoutFont = pack.layoutFont;
    double advance(
      int cp,
      double size,
      String? family,
      bool bold,
      bool italic,
    ) {
      final width = pack.widthOf(
        cp,
        size / (nativeScale ?? 1),
        family: family,
        weight: bold ? 700 : 400,
        italic: italic,
      );
      return nativeScale == null ? width : width.roundToDouble() * nativeScale;
    }

    final List<BrokenLine> lines = LineBreaker.breakLines(
      text: anchor ? '\u202d$text' : text,
      baseLevel: baseLevel,
      maxWidth: maxWidth,
      widthOf: (cp) => advance(cp, size, family, bold, italic),
      glyphIdOf: (int cp) => pack.glyphIdOf(
        cp,
        family: family,
        weight: bold ? 700 : 400,
        italic: italic,
      ),
      widthAt: runStyles.isEmpty
          ? null
          : (cp, offset) {
              final style = runStyles[offset];
              return advance(
                cp,
                style.size,
                style.family,
                style.bold,
                style.italic,
              );
            },
      // These slide paragraphs are left/center/right aligned, not justified.
      // Their measured width must match the advances that are actually drawn.
      justify: anchor ? false : justify,
      balanceLines: runStyles.isEmpty && nativeScale == null,
      breakLongWords: anchor || nativeScale != null,
      preserveFinalEmptyLine: preserveFinalEmptyLine,
      markAttachOf: layoutFont == null
          ? null
          : GposMarkToBase.fnFor(
              layoutFont,
              size,
              faceFor: (int cp) => pack.fontFor(
                cp,
                family: family,
                weight: bold ? 700 : 400,
                italic: italic,
              ),
            ),
    );
    if (!anchor) return lines;
    return <BrokenLine>[
      for (final BrokenLine line in lines)
        BrokenLine(
          glyphs: <ShapedGlyph>[
            for (final ShapedGlyph glyph in line.glyphs)
              ShapedGlyph(
                codePoint: glyph.codePoint,
                glyphId: glyph.glyphId,
                advance: glyph.advance,
                logicalIndex: math.max(0, glyph.logicalIndex - 1),
                level: glyph.level,
                isSpace: glyph.isSpace,
                paintDx: glyph.paintDx,
                paintDy: glyph.paintDy,
                isDiscretionaryHyphen: glyph.isDiscretionaryHyphen,
                sourceLength: glyph.sourceLength,
              ),
          ],
          width: line.width,
          logicalStart: math.max(0, line.logicalStart - 1),
          logicalEnd: math.max(0, line.logicalEnd - 1),
          justificationRatio: line.justificationRatio,
        ),
    ];
  }

  double lineHeight(
    double size, {
    bool bold = false,
    bool italic = false,
    String? family,
  }) {
    final SfntFont? font = pack.fontFor(
      65,
      family: family,
      weight: bold ? 700 : 400,
      italic: italic,
    );
    if (font == null || font.unitsPerEm <= 0) return size * 1.25;
    final double ratio =
        (font.ascender - font.descender + font.lineGap) / font.unitsPerEm;
    return size * math.max(1.0, ratio);
  }

  /// Number of laid-out lines for [text] at [size].
  int lineCount(
    String text,
    double size, {
    double? maxWidth,
    bool bold = false,
    bool italic = false,
    String? family,
    int? baseLevel,
    bool forceLayout = false,
    double? nativeScale,
    List<_SheetLabelRun> richRuns = const [],
    bool preserveFinalEmptyLine = false,
  }) {
    if (!forceLayout &&
        richRuns.isEmpty &&
        pack.layoutFont == null &&
        !_needsAuthoredLtr(text, baseLevel)) {
      return math.max(1, text.split('\n').length);
    }
    return math.max(
      1,
      _layoutLines(
        text,
        size,
        maxWidth: maxWidth ?? 1e9,
        bold: bold,
        italic: italic,
        family: family,
        baseLevel: baseLevel,
        runStyles: _sheetRunStyles(richRuns),
        justify: richRuns.isEmpty && nativeScale == null,
        nativeScale: nativeScale,
        preserveFinalEmptyLine: preserveFinalEmptyLine,
      ).length,
    );
  }

  double measureChartText(
    String text,
    double size,
    bool bold,
    String? family,
  ) => measureStyled(text, size, bold: bold, family: family);

  void drawChartText(
    String text,
    double x,
    double y,
    double size,
    String color,
    bool bold,
    String? family,
  ) => drawText(text, x, y, size, color, bold: bold, family: family);

  /// Advance width of a single space for line layout.
  double spaceWidth(
    double size, {
    bool bold = false,
    bool italic = false,
    String? family,
  }) => pack.widthOf(
    32,
    size,
    family: family,
    weight: bold ? 700 : 400,
    italic: italic,
  );

  /// Measure using the actual run face rather than the regular fallback.
  double measureStyled(
    String text,
    double size, {
    bool bold = false,
    bool italic = false,
    String? family,
    int? baseLevel,
  }) {
    final List<BrokenLine> lines = _layoutLines(
      text,
      size,
      baseLevel: baseLevel,
      maxWidth: 1e9,
      bold: bold,
      italic: italic,
      family: family,
      justify: false,
    );
    return lines.fold<double>(0, (width, line) => math.max(width, line.width));
  }

  /// measure API.
  double measure(String text, double size) {
    final lines = LineBreaker.breakLines(
      text: text,
      maxWidth: 1e9,
      widthOf: (cp) => pack.widthOf(cp, size),
      glyphIdOf: pack.glyphIdOf,
      justify: false,
    );
    return lines.fold<double>(0, (width, line) => math.max(width, line.width));
  }

  /// finish API.
  void finish(PdfDocument pdf) {
    canvas.endText();
    pdf.addPage(
      PdfPage(
        width: width,
        height: height,
        content: canvas.toStream(),
        images: List<PdfEmbeddedImage>.from(images),
        links: List<PdfLinkAnnot>.from(links),
        extGStates: canvas.alphaStates,
      ),
    );
  }
}
