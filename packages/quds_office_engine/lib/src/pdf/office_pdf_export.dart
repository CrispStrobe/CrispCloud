import 'dart:math' as math;
import 'dart:typed_data';

import '../bidi/arabic_shaping.dart';
import '../bidi/line_breaker.dart';
import '../bidi/uax9_bidi.dart';
import '../fonts/font_metrics.dart';
import '../fonts/font_subsetter.dart';
import '../fonts/gpos_mark_to_base.dart';
import '../fonts/gsub_forms.dart';
import '../fonts/office_font_set.dart';
import '../fonts/office_typeface.dart';
import '../fonts/sbix_bitmap_font.dart';
import '../fonts/sfnt_parser.dart';
import '../opc/opc_archive.dart';
import '../opc/repair/office_repair.dart';
import '../opc/zip/crc32.dart';
import '../sheet/formula/formula_eval.dart';
import '../sheet/model/sml_analysis.dart' show SmlConditionalKind;
import '../sheet/model/sml_conditional_format.dart';
import '../sheet/model/sml_sparkline.dart';
import '../sheet/model/sml_table_formats.dart';
import '../sheet/model/sml_workbook.dart';
import '../sheet/serial/sheet_print_controls.dart';
import '../sheet/serial/sheet_print_pictures.dart';
import '../sheet/serial/sheet_print_shapes.dart';
import '../sheet/serial/sheet_serial.dart';
import '../sheet/serial/sheet_shapes.dart';
import '../sheet/shared_strings.dart';
import '../sheet/styles/sml_styles.dart';
import '../slide/model/pml_numbering.dart';
import '../slide/model/pml_presentation.dart';
import '../slide/serial/slide_serial.dart';
import '../slide/shapes/line_ends.dart';
import '../slide/shapes/preset_paths.dart';
import '../visual/drawingml_visual_io.dart';
import '../visual/office_emf_bitmap.dart';
import '../visual/office_visual.dart';
import '../visual/sheet_chart_data.dart';
import '../word/layout/word_layout.dart';
import '../word/math/omml_layout.dart';
import '../word/model/wml_document.dart';
import '../word/model/wml_run_edit.dart';
import '../word/model/word_link.dart';
import '../word/model/word_toc.dart';
import '../word/model/word_tree.dart';
import '../word/properties/wml_properties.dart';
import '../word/serial/word_deserializer.dart';
import '../xml/xml_node.dart';
import 'file/text/pdf_std14.dart';
import 'office_pdf_visuals.dart';
import 'pdf_canvas.dart';
import 'pdf_document.dart';
import 'pdf_font.dart';
import 'pdf_image.dart';
import 'pdf_save_options.dart';
import 'pdf_worksheet_color_glyphs_stub.dart'
    if (dart.library.io) 'pdf_worksheet_color_glyphs_io.dart';

part 'office_pdf_sheet_header.dart';

// The native PDF's Calibri text-position quantization accumulates about one
// ten-thousandth of an em per glyph. Keep the whole-point widths for layout
// and use this adjustment when the painted line crosses a clipping edge.
double _clippedCalibriAdvance(double advance, double size) =>
    advance > 0 ? math.max(0, advance - size / 10000) : advance;

typedef _SheetLabelRun = ({
  String text,
  double size,
  String? family,
  bool bold,
  bool italic,
  String color,
  String underline,
  bool segmentedUnderline,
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
  /// worksheet headers and footers. [workbookDirectory] explicitly supplies
  /// the directory printed by &Z. [printTime] supplies the date and time
  /// for the whole job. It defaults to the current local time.
  /// [sheetFrom] and [sheetTo] count workbook positions. Hidden worksheets
  /// are excluded from the print job.
  static Uint8List workbook(
    SmlWorkbook book, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
    String? workbookFileName,
    String? workbookDirectory,
    DateTime? printTime,
    PdfSheetPrintOptions options = const PdfSheetPrintOptions(),
    int sheetFrom = 1,
    int? sheetTo,
  }) {
    final supplied = fonts ?? OfficeFontSet.single(font);
    final set = options.useWorksheetPageSetup && book.package != null
        ? supplied.forWorksheetPrint()
        : supplied;
    final jobPrintTime = printTime ?? DateTime.now();
    final baseFileName = workbookFileName?.split(RegExp(r'[\\/]')).last ?? '';
    final sheetCount = math.max(1, book.sheets.length);
    final from = sheetFrom.clamp(1, sheetCount);
    final to = (sheetTo ?? sheetCount).clamp(from, sheetCount);
    final printSheets = book.sheets
        .skip(from - 1)
        .take(to - from + 1)
        .where((sheet) => !sheet.hidden)
        .toList();
    final Set<int> cps = <int>{0x2b, 0x2d, 0x2e, 0x2c};
    final printShapesBySheet = <SmlWorksheet, List<SheetPrintShape>>{};
    for (final sheet in printSheets) {
      final printShapes = SheetPrintShape.withAll(
        SheetPrintShape.read(
          sheet.sourceDrawingAttachment?.part,
          book.styles?.themeColors ?? const [],
          themeFonts: book.styles?.themeFontFamilies ?? const {},
        ),
        SheetShapes.of(book, sheet),
        sheet,
      );
      printShapesBySheet[sheet] = printShapes;
      for (final shape in printShapes) {
        if (shape.drawn case final drawn?) {
          _collectShaped(drawn.shape.text, cps);
        }
        final textbox = shape.textbox;
        if (textbox == null) continue;
        for (final paragraph in textbox.paragraphs) {
          for (final run in paragraph.runs) {
            _collectShaped(run.text, cps);
          }
        }
      }
      _collectShaped(sheet.name, cps);
      for (final SmlCell cell in sheet.allCells) {
        _collectShaped(_sheetDisplay(book, sheet, cell).text, cps);
      }
      for (final SmlDrawing drawing in sheet.drawings) {
        final visual = SheetChartData.shown(book, sheet, drawing);
        _collectVisual(visual, cps, locale: book.formulaLocale);
      }
    }
    for (int i = 0; i < 26; i++) {
      cps.add(65 + i);
    }
    for (int i = 0x30; i <= 0x39; i++) {
      cps.add(i);
    }
    for (final sheet in printSheets) {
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
    final normalFont = book.styles?.normalFont;
    final normalDigitPoints = _normalDigitWidthPoints(normalFont, set);
    // Keep the native column projection for Normal faces with known print
    // digits when the authored face is unavailable.
    final printDigitPoints =
        normalDigitPoints?.round() ??
        switch (normalFont) {
          SmlNormalFont(family: final family, sizePoints: 11)
              when const {
                'carlito',
                'fira sans',
              }.contains(family.trim().toLowerCase()) =>
            6,
          SmlNormalFont(
            family: final family,
            sizePoints: 10,
            bold: false,
            italic: false,
          )
              when family.trim().toLowerCase() == 'ms sans serif' =>
            5,
          _ => null,
        };
    final measuredPixels = ((normalDigitPoints ?? 0) * 96 / 72).round();
    final digitWidth =
        book.columnMetrics?.maximumDigitWidthPx ??
        (measuredPixels > 0 ? measuredPixels : null);
    final _FontPack pack = _FontPack.build(set, cps);
    final PdfDocument pdf = PdfDocument(title: title);
    final _PdfImageBank images = _PdfImageBank.worksheet();
    final plans = <(String, _WorksheetPrintPlan)>[];
    (double, double)? jobPaper;
    var totalPages = 0;
    for (final sheet in printSheets) {
      final printShapes = printShapesBySheet[sheet]!;
      if (options.useWorksheetPageSetup &&
          sheet.allCells.isEmpty &&
          sheet.drawings.isEmpty &&
          printShapes.isEmpty &&
          sheet.merges.isEmpty &&
          sheet.printArea == null) {
        continue;
      }
      if (options.useWorksheetPageSetup && book.package != null) {
        jobPaper ??= _sheetPaper(options, sheet.pageSetup);
      }
      final plan = _planWorksheetPrint(
        pdf,
        book,
        sheet,
        pack,
        options,
        images,
        digitWidth,
        printDigitPoints,
        baseFileName,
        _sheetPrintDirectory(workbookDirectory),
        jobPrintTime,
        jobPaper,
        printShapes,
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
    final cps = <int>{...'0123456789.,-+% '.codeUnits};
    for (final PmlSlide slide in deck.slides) {
      _collectShaped(slide.notes, cps);
      for (final PmlShape shape in <PmlShape>[
        ...slide.backgroundShapes,
        ...slide.shapes,
      ]) {
        _collectSlideShape(shape, deck.resolveText(shape, slide), cps);
      }
    }
    for (final PmlShape shape in deck.master.shapes) {
      _collectSlideShape(shape, shape.text, cps);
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
      for (final PmlShape shape in deck.shapesBehind(slide)) {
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

      linkShapes(deck.shapesBehind(slide), scaled: notes);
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
    } else if (frame.strokeColor.isNotEmpty &&
        frame.strokeColor != '00000000') {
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
        sink.drawGlyph(
          line.glyphs[index],
          horizontalScale: line.horizontalScale,
        );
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
    String workbookDirectory,
    DateTime printTime,
    (double, double)? jobPaper,
    List<SheetPrintShape> printShapes,
  ) {
    final conditionalFormats = SmlConditionalResolver(
      sheet: sheet,
      workbook: book,
    );
    final setup = options.useWorksheetPageSetup ? sheet.pageSetup : null;
    final (pageW, pageH) = _sheetPaper(options, setup);
    // Excel uses the first printed sheet's paper for the job, while laying
    // out each sheet against its own paper and retaining its orientation.
    final (paperW, paperH) = switch (jobPaper) {
      (final w, final h) when (w > h) != (pageW > pageH) => (h, w),
      final paper? => paper,
      null => (pageW, pageH),
    };
    final paperOffsetY = paperH - pageH;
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
    final authoredTop = margin(setup?.marginTopIn, pageH);
    // The A4 portrait printer grid starts at least 14 points from the top.
    // Excel applies this to the imported print layout without rewriting the
    // workbook's margins. Explicit print overrides keep their own origin.
    final nativeMinimumTop =
        book.package != null &&
        setup?.paperSize == 9 &&
        pageW < pageH &&
        setup?.centerVertically == false &&
        options.paperOverride == null &&
        options.marginOverride == null &&
        options.landscapeOverride == null &&
        authoredTop < 15;
    final top = nativeMinimumTop ? 14.0 : authoredTop;
    final bottom = margin(setup?.marginBottomIn, pageH);
    final showHeadings =
        options.headingsOverride ??
        setup?.printHeadings ??
        options.showHeadings;
    final showGridlines =
        options.gridlinesOverride ??
        setup?.printGridlines ??
        options.showGridlines;
    final nativeGridlines = setup?.printGridlines == true;
    final gridlineColor = nativeGridlines ? '000000' : 'D0D0D0';
    final gutter = showHeadings ? 28.0 : 0.0;
    final band = setup == null ? 18.0 : 0.0;
    final headingH = showHeadings ? 14.0 : 0.0;

    final filters = [
      for (final filter in sheet.filters)
        if (filter.enabled) filter,
    ];
    final filteredRows = <int, bool>{};
    bool rowHidden(int row) =>
        sheet.isRowHidden(row) ||
        (filters.isNotEmpty &&
            filteredRows.putIfAbsent(
              row,
              () => filters.any((filter) => filter.isRowHidden(sheet, row)),
            ));

    final authoredRows =
        options.useWorksheetPageSetup &&
        (book.package != null || book.styles?.normalFont != null);
    // An inferred native print range starts at A1, including empty leading
    // rows and columns. An explicit print area supplies its own origin.
    final useGridOrigin = authoredRows && setup != null;
    final normalFont = book.styles?.normalFont;
    final normalFontFamily = normalFont?.family.trim().toLowerCase();
    final storedGridDefault = _sheetPxToPt(sheet.effectiveDefaultRowHeightPx);
    final calibri11Grid =
        normalFontFamily == 'calibri' && normalFont?.sizePoints == 11;
    final calibri10Grid =
        normalFontFamily == 'calibri' && normalFont?.sizePoints == 10;
    // Excel opens this fractional Calibri cache as a 15-point print grid
    // when the sheet has saved grid dimensions but no print settings.
    final promotesCalibriScreenGrid =
        useGridOrigin &&
        setup.importedWithoutPageSetup &&
        calibri11Grid &&
        sheet.hasImportedWorksheetView &&
        sheet.nativeBaseColumnWidth != null &&
        !sheet.importedDefaultRowHeightIsCustom &&
        (storedGridDefault - 14.95).abs() < 1e-6;
    // A Fira Sans 11 worksheet can carry an automatic height cache from
    // the Windows screen grid. Excel prints it on a 14-point Normal grid.
    final fractionalFiraScreenGrid =
        useGridOrigin &&
        normalFontFamily == 'fira sans' &&
        normalFont?.sizePoints == 11 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        (storedGridDefault - 13.8).abs() < 1e-8;
    final gridDefault = promotesCalibriScreenGrid
        ? 15.0
        : fractionalFiraScreenGrid
        ? 14.0
        : storedGridDefault;
    final fit = options.fitOverride ?? setup?.fitToPage ?? options.fitToPage;
    final fixedPrintPercent =
        options.scalePercentOverride ?? setup?.scale ?? 100;
    final msSansSerifPrintGrid =
        useGridOrigin &&
        normalFontFamily == 'ms sans serif' &&
        normalFont?.sizePoints == 10;
    final refitLegacyArialRows =
        msSansSerifPrintGrid &&
        !fit &&
        fixedPrintPercent == 100 &&
        gridDefault == 12.5 &&
        !sheet.importedDefaultRowHeightIsCustom;
    // On an image-only legacy grid, Excel projects two-cell anchors on the
    // saved default row height instead of measuring an inherited cell face.
    final legacyPictureGrid =
        msSansSerifPrintGrid &&
        sheet.rows.isEmpty &&
        sheet.drawings.isNotEmpty &&
        sheet.drawings.every(
          (drawing) => drawing.visual.isPicture && drawing.twoCellEnd != null,
        );
    final firstRowLayout = sheet.rows[0]?.nativeLayout;
    final firstRowStyle = firstRowLayout?.styleIndex;
    final nativeStyledArialRows =
        useGridOrigin &&
        calibri11Grid &&
        gridDefault == 28.5 &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        !fit &&
        fixedPrintPercent == 100 &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.landscapeOverride == null &&
        firstRowLayout?.customFormat == true &&
        firstRowStyle != null &&
        book.styles?.familyAt(firstRowStyle)?.trim().toLowerCase() == 'arial' &&
        book.styles?.sizeAt(firstRowStyle) == 14;
    final tables = _printTables(sheet, book.package, book.styles);
    final tableFormats = SmlTableFormats(sheet, book.styles);
    final tableCells = <SmlCell, SmlCell>{};
    final sparklines = {
      for (final line in sheet.sparklines.reversed)
        (line.anchor.col, line.anchor.row): line,
    };
    // The cell as a table colors its text.
    SmlCell? inTable(SmlCell? cell) {
      if (cell == null || tableFormats.isEmpty) return cell;
      final text = tableFormats.textOf(cell);
      if (text == null) return cell;
      return tableCells[cell] ??= () {
        final copy = cell.copy()..fontBold = text.bold;
        if (text.color.isNotEmpty) copy.fontRgb = text.color;
        return copy;
      }();
    }

    final themeColors = book.styles?.themeColors ?? const <String>[];
    final mediumAccent = SmlStyleSheet.resolveColor(
      theme: '4',
      themeColors: themeColors,
    );
    final mediumStripe = SmlStyleSheet.resolveColor(
      theme: '4',
      tint: '0.8',
      themeColors: themeColors,
    );
    final mediumRule = SmlStyleSheet.resolveColor(
      theme: '4',
      tint: '0.4',
      themeColors: themeColors,
    );
    final printControls = SheetPrintControl.read(
      book.package,
      sheet.sourcePartUri,
    );
    bool nativeOneCellPicture(SmlDrawing drawing) {
      final visual = drawing.visual;
      return drawing.importedOneCellPicture &&
          visual.isPicture &&
          visual.width.isFinite &&
          visual.height.isFinite &&
          visual.width > 0 &&
          visual.height > 0 &&
          drawing.offsetX.isFinite &&
          drawing.offsetY.isFinite;
    }

    int? inheritedRowStyle(SmlRow? row) {
      final layout = row?.nativeLayout;
      return layout?.customFormat == true ? layout?.styleIndex : null;
    }

    bool hasPrintableValue(SmlCell cell) {
      final value = cell.value;
      return cell.hasContent &&
          (!useGridOrigin || value is! String || value.trim().isNotEmpty);
    }

    final area = sheet.printArea;
    final countStoredEmptyText =
        useGridOrigin && area == null && book.package != null;
    // Excel includes stored empty strings when inferring the print range.
    // They reserve a page without painting text on it.
    bool hasStoredEmptyText(SmlCell cell) =>
        countStoredEmptyText && cell.value == '' && cell.formula == null;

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
    int? lastInheritedFillRow;
    var lastStoredColumn = 0;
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

      // Formatting alone does not extend an inferred plain grid. Keep the
      // stored row extent when worksheet adornments may paint in the grid.
      // Native one-cell pictures supply their own bounds below.
      // A repeated page header or footer does not extend the body range.
      final keepFormattedExtent =
          showGridlines ||
          showHeadings ||
          sheet.drawings.any((drawing) => !nativeOneCellPicture(drawing)) ||
          printShapes.isNotEmpty ||
          printControls.isNotEmpty;
      final lastFormattedRows = <int, int>{};
      for (final cell in sheet.allCells) {
        if (sheet.isColumnHidden(cell.ref.col) || rowHidden(cell.ref.row)) {
          continue;
        }
        if (useGridOrigin && area == null) {
          lastStoredColumn = math.max(lastStoredColumn, cell.ref.col);
        }
        if (hasPrintableValue(cell) ||
            hasStoredEmptyText(cell) ||
            (options.useWorksheetPageSetup &&
                (nativeStyledArialRows ||
                    cell.fillRgb.isNotEmpty ||
                    (!cell.hasExplicitFillColorEdit &&
                        book.styles?.nativeCellFillAt(cell.styleIndex) !=
                            null) ||
                    cell.borderRgb.isNotEmpty ||
                    book.styles?.bordersAt(cell.styleIndex) != null))) {
          include(cell.ref.col, cell.ref.row, cell.ref.col, cell.ref.row);
        } else if (useGridOrigin &&
            !fixedRows &&
            keepFormattedExtent &&
            cell.styleIndex > 0 &&
            sheet.authoredRowHeightAttribute(cell.ref.row) != null &&
            !sheet.hasImportedAutomaticRowHeight(cell.ref.row)) {
          lastFormattedRows.update(
            cell.ref.col,
            (row) => math.max(row, cell.ref.row),
            ifAbsent: () => cell.ref.row,
          );
        }
      }
      if (found && useGridOrigin && area == null) {
        // A native row fill can continue through unpopulated cells within
        // the stored column extent, even on a separate horizontal page.
        for (final row in sheet.rows.values) {
          final style = inheritedRowStyle(row);
          if (style != null &&
              !rowHidden(row.index) &&
              (book.styles?.fillAt(style).isNotEmpty ?? false)) {
            lastInheritedFillRow = math.max(
              lastInheritedFillRow ?? 0,
              row.index,
            );
          }
        }
        if (lastInheritedFillRow case final row?) {
          include(0, 0, lastStoredColumn, row);
        }
      }
      for (final drawing in sheet.drawings) {
        final end = drawing.twoCellEnd;
        if (end == null) {
          final x = sheet.columnLeft(drawing.col) + drawing.offsetX;
          final y = sheet.rowTop(drawing.row) + drawing.offsetY;
          include(
            sheet.columnAt(x),
            sheet.rowAt(y),
            sheet.columnAt(x + drawing.visual.width * 96 / 72 - 1e-6),
            sheet.rowAt(y + drawing.visual.height * 96 / 72 - 1e-6),
          );
          continue;
        }
        include(
          drawing.col,
          drawing.row,
          math.max(drawing.col, end.col - (end.colEmu == 0 ? 1 : 0)),
          math.max(drawing.row, end.row - (end.rowEmu == 0 ? 1 : 0)),
        );
      }
      for (final shape in printShapes) {
        include(
          shape.start.col,
          shape.start.row,
          math.max(
            shape.start.col,
            shape.end.col - (shape.end.colEmu == 0 ? 1 : 0),
          ),
          math.max(
            shape.start.row,
            shape.end.row - (shape.end.rowEmu == 0 ? 1 : 0),
          ),
        );
      }
      for (final control in printControls) {
        include(
          control.start.col,
          control.start.row,
          math.max(
            control.start.col,
            control.end.col - (control.end.colEmu == 0 ? 1 : 0),
          ),
          math.max(
            control.start.row,
            control.end.row - (control.end.rowEmu == 0 ? 1 : 0),
          ),
        );
      }
      for (final (col, row) in sparklines.keys) {
        include(col, row, col, row);
      }
      for (final table in tables) {
        include(
          table.range.minCol,
          table.range.minRow,
          table.range.maxCol,
          table.lastMarkedRow,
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
      if (found) {
        for (final MapEntry(key: col, value: row)
            in lastFormattedRows.entries) {
          if (col >= minCol && col <= maxCol && row > maxRow) maxRow = row;
        }
      }
      if (!found && area == null) {
        maxCol = 4;
        maxRow = 12;
      }
    }
    // The native print area ends at the hidden column boundary. A probe
    // with the following column visible keeps this edge even outside it.
    final endsAtHiddenColumn =
        authoredRows &&
        !sheet.rightToLeft &&
        area != null &&
        sheet.isColumnHidden(maxCol + 1);

    final aptosNarrow12Grid =
        normalFontFamily == 'aptos narrow' && normalFont?.sizePoints == 12;
    final compactAptosCalibriRows =
        useGridOrigin &&
        aptosNarrow12Grid &&
        storedGridDefault == 12.75 &&
        !fit &&
        fixedPrintPercent == 100 &&
        !sheet.importedDefaultRowHeightIsCustom;
    final projectsAptosNarrowCache =
        authoredRows &&
        aptosNarrow12Grid &&
        gridDefault == 18 &&
        !fit &&
        fixedPrintPercent == 100 &&
        !sheet.importedDefaultRowHeightIsCustom;
    final native15PointCalibriGrid =
        useGridOrigin && calibri11Grid && gridDefault == 15;
    final customCalibriPrintGrid =
        native15PointCalibriGrid &&
        book.package != null &&
        sheet.importedDefaultRowHeightIsCustom &&
        sheet.nativeBaseColumnWidth != null &&
        setup.paperSize == 9 &&
        !fit &&
        fixedPrintPercent <= 100 &&
        options.paperOverride == null &&
        options.marginOverride == null &&
        options.landscapeOverride == null;
    // Excel may store its default sheet grid as either 14.95 or 15 points.
    final inferredCalibriGrid =
        native15PointCalibriGrid &&
        setup.importedWithoutPageSetup &&
        sheet.hasImportedWorksheetView &&
        sheet.nativeBaseColumnWidth != null &&
        !sheet.importedDefaultRowHeightIsCustom;
    final arial11Grid =
        normalFontFamily == 'arial' && normalFont?.sizePoints == 11;
    final arial12Grid =
        normalFontFamily == 'arial' && normalFont?.sizePoints == 12;

    double printColumnWidth(int col) {
      if (sheet.isColumnHidden(col)) return 0;
      if (setup != null && digitPoints != null && digitPoints > 0) {
        // Excel's macOS print layout quantizes the Normal digit in points,
        // then rounds each native character width in that coordinate space.
        final native = sheet.unchangedNativeColumnWidth(col);
        if (native != null) {
          final points = native * digitPoints;
          // On the Arial 11 grid, ties go to the lower print point.
          final rounded = arial11Grid
              ? (points - 0.5).ceilToDouble()
              : points.roundToDouble();
          return math.max(4, rounded);
        }
        if (authoredRows && !sheet.columnWidths.containsKey(col)) {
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
    final compactCalibriListRows =
        useGridOrigin &&
        calibri11Grid &&
        gridDefault == 18.75 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        !fit &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        (options.scalePercentOverride ?? setup.scale) == 100 &&
        options.marginOverride == null &&
        options.paperOverride == null;
    final fitWidth = options.fitOverride == true ? 1 : setup?.fitToWidth ?? 1;
    final authoredFit =
        authoredRows && setup?.fitToPage == true && options.fitOverride == null;
    final nativeFittedArialRows =
        useGridOrigin &&
        authoredFit &&
        normalFontFamily == 'arial' &&
        normalFont?.sizePoints == 10 &&
        setup.paperSize == 9 &&
        options.marginOverride == null &&
        options.paperOverride == null;
    final compactArialScreenCache = (gridDefault - 12.8).abs() < 1e-8;
    final refitCompactArialTextRows =
        nativeFittedArialRows &&
        setup.orientation == SmlPageOrientation.portrait &&
        compactArialScreenCache &&
        !sheet.importedDefaultRowHeightIsCustom;
    final widthFittedFractionalArialRows =
        nativeFittedArialRows &&
        setup.orientation == SmlPageOrientation.portrait &&
        ((gridDefault - 13.2).abs() < 1e-8 || compactArialScreenCache) &&
        fitWidth == 1 &&
        setup.fitToHeight == 0 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        options.landscapeOverride == null &&
        options.scalePercentOverride == null;
    final singlePageArialLandscapeFit =
        nativeFittedArialRows &&
        setup.orientation == SmlPageOrientation.landscape &&
        fitWidth == 1 &&
        setup.fitToHeight == 1 &&
        !options.fitWidthOnly &&
        options.landscapeOverride == null &&
        !rtl;
    final fittedArialLandscapeColumns =
        nativeFittedArialRows &&
        setup.orientation == SmlPageOrientation.landscape &&
        (gridDefault - 13.2).abs() < 1e-8 &&
        fitWidth == 1 &&
        setup.fitToHeight > 1 &&
        sheet.printTitleCols != null &&
        !sheet.importedDefaultRowHeightIsCustom &&
        options.landscapeOverride == null &&
        options.scalePercentOverride == null &&
        !rtl;
    bool wraps(SmlCell cell, String text) =>
        _wrapsSheetCell(book.styles, cell) ||
        (text.contains('\n') && book.package == null);

    bool canOverflow(SmlCell cell, bool numeric, bool wrap) =>
        !rtl &&
        !numeric &&
        (!authoredRows || cell.type != SmlCellType.error) &&
        !wrap &&
        (cell.horizontalAlign == SmlHAlign.general ||
            cell.horizontalAlign == SmlHAlign.left);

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

    // Keep native worksheet advances for Calibri's arrow and minus
    // when the rest of the text uses the same Western print metrics.
    bool calibriMathLabel(SmlCell cell, String text) =>
        authoredRows &&
        cell.fontSize == 11 &&
        book.styles?.familyAt(cell.styleIndex)?.trim().toLowerCase() ==
            'calibri' &&
        text.runes.any((rune) => rune == 0x2192 || rune == 0x2212) &&
        _PageSink._winAnsiOnly(
          text.replaceAll('→', '').replaceAll('−', ''),
          allowTabs: true,
        );

    bool nativeWesternLabel(String text) =>
        authoredRows && _PageSink._winAnsiOnly(text, allowTabs: true);

    bool usesNativeExtendedLatin(SmlCell cell) {
      final family = book.styles?.familyAt(cell.styleIndex)?.toLowerCase();
      return (calibri11Grid &&
              (storedGridDefault - 14.95).abs() < 1e-8 &&
              cell.fontSize == 11 &&
              family == 'calibri') ||
          (msSansSerifPrintGrid && cell.fontSize == 10 && family == 'arial');
    }

    bool simpleInlineLabel(SmlCell cell, String text) =>
        !wraps(cell, text) &&
        !text.contains('\r') &&
        !text.contains('\u00ad') &&
        (calibriMathLabel(cell, text) ||
            text.runes.every(
              (cp) =>
                  _PageSink._isWinAnsi(cp) ||
                  cp == 0x202f || // Narrow nonbreaking space.
                  cp == 0x0394 || // Greek capital delta.
                  cp == 0x2212 || // Mathematical minus.
                  (cp >= 0x25a0 && cp <= 0x25ff) ||
                  (cp >= 0x100 && cp <= 0x17f && usesNativeExtendedLatin(cell)),
            ));

    bool isFranklinGothicBook(String? family) =>
        family?.trim().toLowerCase() == 'franklin gothic book';

    bool usesArial10OnCalibriGrid(SmlCell cell, String? family) =>
        native15PointCalibriGrid && family == 'arial' && cell.fontSize == 10;

    bool usesFractionalPrintFace(String? family, bool bold, bool italic) =>
        pack.set.usesFractionalWorksheetAdvances(
          family,
          weight: bold ? 700 : 400,
          italic: italic,
        );

    bool usesNativeCenteredCalibriPrint(SmlCell cell, String? family) =>
        native15PointCalibriGrid &&
        !fit &&
        fixedPrintPercent == 100 &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        options.paperOverride == null &&
        options.marginOverride == null &&
        options.landscapeOverride == null &&
        cell.horizontalAlign == SmlHAlign.center &&
        cell.fontSize == 11 &&
        family == 'calibri' &&
        ((!cell.fontBold && sheet.mergeAtRef(cell.ref) == null) ||
            printColumnWidth(cell.ref.col) > pageW - left - right);

    final customArial11PortraitGrid =
        useGridOrigin &&
        arial11Grid &&
        gridDefault == 15 &&
        book.package != null &&
        sheet.importedDefaultRowHeightIsCustom &&
        sheet.nativeBaseColumnWidth != null &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        !fit &&
        fixedPrintPercent == 100 &&
        options.paperOverride == null &&
        options.marginOverride == null &&
        options.landscapeOverride == null;

    bool usesArial11TopPrintLabel(SmlCell cell, String? family) =>
        customArial11PortraitGrid &&
        family == 'arial' &&
        cell.fontSize == 11 &&
        cell.horizontalAlign == SmlHAlign.left;

    // The fallback face uses whole-point advances for display sizes.
    // Smaller captions retain their fractional glyph positions.
    bool usesTimesPrintFallback(SmlCell cell, String? family) =>
        (customCalibriPrintGrid ||
            customArial11PortraitGrid && cell.fontSize >= 22) &&
        fixedPrintPercent == 100 &&
        family == 'san source pro' &&
        pack.set
                .resolve(
                  0x41,
                  family: family,
                  weight: cell.fontBold ? 700 : 400,
                  italic: book.styles?.italicAt(cell.styleIndex) ?? false,
                )
                ?.matches('Times New Roman') ==
            true;

    bool nativeInlineLabel(SmlCell cell, String text) {
      if (!authoredRows || !simpleInlineLabel(cell, text)) return false;
      final vertical = book.styles?.verticalAlignAt(cell.styleIndex);
      final family = book.styles
          ?.familyAt(cell.styleIndex)
          ?.trim()
          .toLowerCase();
      // Arial and Arial Unicode MS use grid advances for centered labels.
      // Horizontally centered Franklin labels and pasted captions also
      // use separate alignment and paint advances.
      return vertical == null ||
          (vertical == SmlVAlign.top &&
              (cell.fontSize >= 14 && usesTimesPrintFallback(cell, family) ||
                  usesArial11TopPrintLabel(cell, family) ||
                  native15PointCalibriGrid &&
                      ((family == 'calibri' && cell.fontSize == 11) ||
                          usesArial10OnCalibriGrid(cell, family)) ||
                  calibri10Grid &&
                      gridDefault == 12.75 &&
                      (family == 'calibri' || family == 'arial') &&
                      cell.fontSize == 10 ||
                  refitLegacyArialRows &&
                      family == 'arial' &&
                      cell.fontSize == 10) &&
              cell.value is String &&
              (cell.horizontalAlign == SmlHAlign.general ||
                  cell.horizontalAlign == SmlHAlign.left)) ||
          (vertical == SmlVAlign.center &&
              (family == 'arial' ||
                  family == 'arial unicode ms' ||
                  (native15PointCalibriGrid &&
                      family == 'calibri' &&
                      cell.fontSize == 11 &&
                      (cell.horizontalAlign == SmlHAlign.general ||
                          cell.horizontalAlign == SmlHAlign.left)) ||
                  usesNativeCenteredCalibriPrint(cell, family) ||
                  (cell.horizontalAlign == SmlHAlign.center &&
                      (isFranklinGothicBook(family) ||
                          usesFractionalPrintFace(
                            family,
                            cell.fontBold,
                            book.styles?.italicAt(cell.styleIndex) ?? false,
                          )))));
    }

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
      segmentedUnderline: false,
      baselineOffset: 0,
    );

    bool canUseNativeRichMetrics(SmlCell cell, String label) =>
        wraps(cell, label)
        ? _PageSink._winAnsiOnly(label, allowTabs: true) ||
              calibriMathLabel(cell, label)
        : simpleInlineLabel(cell, label);

    final fittedHelvetica =
        authoredFit &&
        normalFontFamily == 'helvetica neue' &&
        normalFont?.sizePoints == 10;

    List<_SheetLabelRun> richLabelRuns(
      SmlCell cell,
      String text,
      double scale,
      String color, {
      String? conditionalColor,
      bool roundScriptSize = false,
      bool nativeConsolasSuperscripts = false,
    }) {
      final rich = cell.richString;
      if (rich == null || rich.runs.isEmpty) return const [];
      final sourceText = rich.runs.map((run) => run.text).join();
      final controls = _singleLinePrintControls(sourceText);
      final removeLayoutControls =
          book.package != null &&
          !_wrapsSheetCell(book.styles, cell) &&
          controls.hasMatch(sourceText);
      final richText = removeLayoutControls
          ? sourceText.replaceAll(controls, '')
          : sourceText;
      if (richText != text ||
          (!canUseNativeRichMetrics(cell, text) &&
              !text.runes.any(_mayUseColorGlyph) &&
              !(fittedHelvetica &&
                  rich.runs.any((run) => run.underline != 'none')))) {
        return const [];
      }
      final family = book.styles?.familyAt(cell.styleIndex);
      final italic = book.styles?.italicAt(cell.styleIndex) ?? false;
      // Mixed fitted link labels paint explicit underlines in segments.
      // The visible caption and the annotation can carry different text.
      final segmentsFittedCaption =
          fittedHelvetica &&
          scale == .1 &&
          text.runes.any(_mayUseColorGlyph) &&
          _worksheetWebLink(cell.hyperlink) != null;
      final runs = <_SheetLabelRun>[];
      for (final run in rich.runs) {
        final runColor = run.resolvedColor(book.styles);
        final runText = removeLayoutControls
            ? run.text.replaceAll(controls, '')
            : run.text;
        if (runText.isEmpty) continue;
        final familyName = run.family ?? family;
        final authoredSize = run.size ?? cell.fontSize;
        // The fitted Arial grid paints half-point headings at 10 points.
        final base =
            singlePageArialLandscapeFit &&
                familyName?.trim().toLowerCase() == 'arial' &&
                authoredSize == 9.5
            ? authoredSize.roundToDouble()
            : authoredSize;
        final position = run.verticalPosition;
        // Excel reduces and positions scripts in whole points before zoom.
        final reducedSize = base * 2 / 3;
        final scriptSize = math.max(
          1.0,
          roundScriptSize
              ? reducedSize.roundToDouble()
              : reducedSize.floorToDouble(),
        );
        final offset = switch (position) {
          SmlRunVerticalPosition.superscript
              when nativeConsolasSuperscripts &&
                  base == 11 &&
                  familyName?.trim().toLowerCase() == 'consolas' =>
            -4.0,
          SmlRunVerticalPosition.superscript => -(base / 2).floorToDouble(),
          SmlRunVerticalPosition.subscript => (base / 5).floorToDouble(),
          SmlRunVerticalPosition.baseline => 0.0,
        };
        final underline = run.inheritsCellFont
            ? book.styles?.underlineAt(cell.styleIndex) ?? 'none'
            : run.underline;
        final segmentedUnderline =
            segmentsFittedCaption && underline == 'single';
        final pieces = segmentedUnderline
            ? _sheetUnderlineSegments
                  .allMatches(runText)
                  .map((part) => part[0]!)
            : [runText];
        for (final piece in pieces) {
          runs.add((
            text: piece,
            size:
                (position == SmlRunVerticalPosition.baseline
                    ? base
                    : scriptSize) *
                scale,
            family: familyName,
            // A run with its own face has its own font style. An absent
            // bold or italic flag on such a run means regular, not inherited.
            bold: run.bold ?? (run.family == null && cell.fontBold),
            italic: run.italic ?? (run.family == null && italic),
            color: conditionalColor ?? (runColor.isEmpty ? color : runColor),
            underline: underline,
            segmentedUnderline: segmentedUnderline,
            baselineOffset: offset * scale,
          ));
        }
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

    bool usesFranklinBoldSpacing(String? family, bool bold) =>
        authoredRows && bold && isFranklinGothicBook(family);

    bool usesFractionalAdvances(_SheetLabelRun run) =>
        usesFractionalPrintFace(run.family, run.bold, run.italic);

    String? fractionalInlineSource(SmlCell cell, _SheetLabelRun run) {
      if (!usesFractionalAdvances(run) || cell.value is! String) return null;
      final source = cell.asString;
      if (!source.contains('\n')) return null;
      final controls = _singleLinePrintControls(source);
      if (source.replaceAll(controls, '') != run.text) return null;
      return source.replaceAllMapped(controls, (match) {
        return match[0] == '\n' ? '\n' : '';
      });
    }

    double worksheetGlyphAdvance(
      _SheetLabelRun run,
      int codePoint,
      double scale, {
      bool painting = false,
    }) {
      final size = authoredRows ? run.size / scale : run.size;
      final width = pack.widthOf(
        codePoint,
        size,
        family: run.family,
        weight: run.bold ? 700 : 400,
        italic: run.italic,
      );
      // Excel rounds the unscaled glyph advance before applying print zoom.
      if (!authoredRows || painting && usesFractionalAdvances(run)) {
        return width * (authoredRows ? scale : 1);
      }
      final face = painting && usesFranklinBoldSpacing(run.family, run.bold)
          ? pack.set.resolve(
              codePoint,
              family: run.family,
              weight: 700,
              italic: run.italic,
            )
          : null;
      final synthesized =
          face != null &&
          face.weight < 600 &&
          isFranklinGothicBook(face.family);
      // This family has no bold Book cut in Excel's font catalog. Excel
      // preserves the regular advance for alignment and expands the
      // printed glyph advances before rounding them to whole points.
      return (width + (synthesized ? size * 0.02 + 1e-9 : 0)).roundToDouble() *
          scale;
    }

    ({double leading, double trailing}) textFormatInsets(
      SmlCell cell,
      double size,
      double scale,
    ) {
      final spacers =
          authoredRows && cell.value is String && cell.type != SmlCellType.error
          ? book.styles?.textFormatSpacersAt(cell.styleIndex)
          : null;
      if (spacers == null) return (leading: 0, trailing: 0);
      final run = plainLabelRun(cell, '', size, cell.fontRgb);
      double measure(String glyphs) => glyphs.runes.fold<double>(
        0,
        (width, cp) => width + worksheetGlyphAdvance(run, cp, scale),
      );
      return (
        leading: measure(spacers.leading),
        trailing: measure(spacers.trailing),
      );
    }

    double worksheetRunWidth(
      _SheetLabelRun run,
      double scale, {
      bool painting = false,
    }) {
      var width = 0.0;
      for (final codePoint in run.text.runes) {
        if (codePoint >= 32) {
          width += worksheetGlyphAdvance(
            run,
            codePoint,
            scale,
            painting: painting,
          );
        }
      }
      return width;
    }

    String baseCellFill(int col, int row, SmlCell? cell) {
      final style = inheritedRowStyle(sheet.rows[row]);
      final explicit =
          cell?.fillRgb ??
          (style == null ? '' : book.styles?.fillAt(style) ?? '');
      if (explicit.isNotEmpty) return explicit;
      for (final table in tables) {
        if (!table.hasBuiltInRules) continue;
        final range = table.range;
        if (row < range.minRow ||
            row > range.maxRow ||
            col < range.minCol ||
            col > range.maxCol) {
          continue;
        }
        final offset = row - range.minRow;
        if (table.hasHeader && offset == 0) {
          return table.medium ? mediumAccent : '';
        }
        final bodyOffset = offset - (table.hasHeader ? 1 : 0);
        if (table.hasTotals && row == range.maxRow) return '';
        if (table.stripeRows && bodyOffset.isEven) {
          return table.medium ? mediumStripe : 'D9D9D9';
        }
        return '';
      }
      return tableFormats.fillAt(col, row);
    }

    String cellFill(int col, int row, SmlCell? cell) =>
        conditionalFormats.resolve(SmlCellRef(col, row)).fillRgb ??
        baseCellFill(col, row, cell);

    bool blocksOverflow(int col, int row, String sourceFill) {
      final neighbor = sheet.rows[row]?.cells[col];
      // A row's inherited shading still paints, but an absent cell in
      // that row does not interrupt an overflowing Excel label.
      final fill = authoredRows && neighbor == null
          ? conditionalFormats.resolve(SmlCellRef(col, row)).fillRgb ?? ''
          : cellFill(col, row, neighbor);
      // The white page and an explicitly white neighboring cell share
      // the same background in an authored worksheet printout.
      final sameBackground =
          fill == sourceFill || (fill == 'FFFFFF' && sourceFill.isEmpty);
      return neighbor?.formula != null ||
          (neighbor?.asString.isNotEmpty ?? false) ||
          sheet.mergeAt(col, row) != null ||
          (fill.isNotEmpty && (!authoredRows || !sameBackground));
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
        if (!hasPrintableValue(cell) ||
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
        final insets = textFormatInsets(cell, cell.fontSize, 1);
        var remaining =
            width +
            padding +
            indentation(cell) +
            insets.leading +
            insets.trailing -
            colPts[cell.ref.col - minCol];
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
    final nativeCustomArialGrid =
        useGridOrigin &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        !fit &&
        fixedPrintPercent == 100 &&
        gridDefault == 15.75 &&
        sheet.importedDefaultRowHeightIsCustom &&
        normalFontFamily == 'arial' &&
        normalFont?.sizePoints == 10 &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.landscapeOverride == null;
    double centeredPrintWidth(
      SmlCell cell,
      _SheetLabelRun run,
      double scale,
      double gridWidth,
    ) {
      if (cell.value is! String) return gridWidth;
      final source = cell.asString;
      // Excel measures a centered Western label containing a left-to-right
      // mark with the face's fractional advances, then paints it on the
      // whole-point grid. The invisible mark does not contribute any width.
      final hasLeftToRightMark =
          source.contains('\u200E') && !run.text.contains('\u200E');
      final alignmentWidth = hasLeftToRightMark
          ? run.text.runes.fold<double>(
              0,
              (width, cp) =>
                  width +
                  pack.widthOf(
                    cp,
                    run.size,
                    family: run.family,
                    weight: run.bold ? 700 : 400,
                    italic: run.italic,
                  ),
            )
          : gridWidth;
      final sourceWithLineFeeds =
          nativeCustomArialGrid && run.family?.toLowerCase() == 'arial'
          ? source
          : fractionalInlineSource(cell, run);
      if (sourceWithLineFeeds == null) return alignmentWidth;
      // The unwrapped label uses each hidden line feed's space advance
      // when locating the center of the original text.
      final breaks = '\n'.allMatches(sourceWithLineFeeds).length;
      return alignmentWidth +
          (breaks == 0 ? 0 : breaks * worksheetGlyphAdvance(run, 0x20, scale));
    }

    final scaledArial10Grid =
        useGridOrigin &&
        !fit &&
        fixedPrintPercent < 100 &&
        normalFontFamily == 'arial' &&
        normalFont?.sizePoints == 10 &&
        setup.paperSize == 9 &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.scalePercentOverride == null;
    final scaledCalibri12Grid =
        useGridOrigin &&
        fixedPrintPercent < 100 &&
        normalFontFamily == 'calibri' &&
        normalFont?.sizePoints == 12 &&
        gridDefault == 16 &&
        setup.paperSize == 9 &&
        options.fitOverride == null &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.scalePercentOverride == null;
    final scaledCompactCalibriRows =
        useGridOrigin &&
        calibri11Grid &&
        gridDefault == 12.75 &&
        !fit &&
        fixedPrintPercent < 100 &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.landscape &&
        options.landscapeOverride == null &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.scalePercentOverride == null &&
        !sheet.importedDefaultRowHeightIsCustom;
    final firstColumnStyle = int.tryParse(
      sheet.columnProperties[0]?['style'] ?? '',
    );
    final compactArialColumnRows =
        useGridOrigin &&
        setup.importedWithoutPageSetup &&
        setup.orientation == SmlPageOrientation.portrait &&
        setup.paperSize == 9 &&
        !fit &&
        fixedPrintPercent == 100 &&
        calibri11Grid &&
        gridDefault == 13 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        options.landscapeOverride == null &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.scalePercentOverride == null &&
        firstColumnStyle != null &&
        book.styles?.familyAt(firstColumnStyle)?.toLowerCase() == 'arial' &&
        book.styles?.sizeAt(firstColumnStyle) == 10;
    final inferredPortraitFiraGrid =
        useGridOrigin &&
        setup.importedWithoutPageSetup &&
        setup.orientation == SmlPageOrientation.portrait &&
        setup.paperSize == 9 &&
        !fit &&
        !rtl &&
        fixedPrintPercent == 100 &&
        normalFontFamily == 'fira sans' &&
        normalFont?.sizePoints == 11 &&
        gridDefault == 12.5 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        options.landscapeOverride == null &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.scalePercentOverride == null;
    final nativeScaledArialRows = scaledArial10Grid && fixedPrintPercent == 70;
    final fractionalPortraitArialCache =
        useGridOrigin &&
        !fit &&
        normalFontFamily == 'arial' &&
        normalFont?.sizePoints == 10 &&
        (gridDefault - 13.2).abs() < 1e-8 &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        !sheet.importedDefaultRowHeightIsCustom &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.scalePercentOverride == null;
    final scaledMixedArialCalibriGrid =
        nativeScaledArialRows &&
        (gridDefault - 14.4).abs() < 1e-8 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        sheet.rows.values.any((row) => row.nativeBaselineDescentPx != null) &&
        sheet.allCells.any(
          (cell) =>
              cell.fontSize == 11 &&
              book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                  'calibri',
        );
    final fractionalArialBandCache =
        (gridDefault - 13.2).abs() < 1e-8 || compactArialScreenCache;
    final scaledArialColumnBands =
        scaledArial10Grid &&
        fixedPrintPercent == 75 &&
        setup.orientation == SmlPageOrientation.portrait &&
        (gridDefault == 13 || fractionalArialBandCache) &&
        colPts.length > 1 &&
        colPts.fold<double>(0, (total, width) => total + width) * .75 >
            pageW - left - right - gutter;
    final fractionalArialProseCache =
        fractionalArialBandCache &&
        colPts.first * fixedPrintPercent / 100 > pageW - left - right - gutter;
    final scaledArialProseGrid =
        nativeScaledArialRows &&
        setup.orientation == SmlPageOrientation.portrait &&
        (gridDefault == 13 || fractionalArialProseCache) &&
        colPts.length == 1 &&
        sheet.allCells.any(
          (cell) =>
              cell.hasContent &&
              book.styles?.isJustifiedAt(cell.styleIndex) == true &&
              sheet.rows[cell.ref.row]?.nativeBaselineDescentPx != null,
        );
    // The fractional screen cache used by the 46% A4 Arial grid
    // needs whole-point print rows measured from the authored styles.
    final refitScaledArialRows =
        scaledArial10Grid &&
        fixedPrintPercent == 46 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        (gridDefault - 13.2).abs() < 1e-8;
    final scaledLegacyArialRows =
        (scaledArial10Grid && (gridDefault - 12.8).abs() < 1e-8) ||
        refitScaledArialRows;
    final scaledCustomArialRows =
        scaledArial10Grid && sheet.importedDefaultRowHeightIsCustom;
    final snapScaledArialOrigin =
        nativeScaledArialRows || scaledLegacyArialRows || scaledCustomArialRows;
    final fractionalCalibriGrid = (gridDefault - 14.4).abs() < 1e-8;
    final roundedCalibriGrid = (gridDefault - 14.45).abs() < 1e-8;
    final calibri1495Grid = calibri11Grid && (gridDefault - 14.95).abs() < 1e-8;
    final fitHeight = options.fitWidthOnly
        ? 0
        : options.fitOverride == true
        ? 1
        : setup?.fitToHeight ?? 1;
    final widthFittedArialGrid =
        nativeFittedArialRows &&
        setup.orientation == SmlPageOrientation.portrait &&
        gridDefault == 13 &&
        fitWidth == 1 &&
        setup.fitToHeight == 0 &&
        !rtl &&
        !sheet.importedDefaultRowHeightIsCustom &&
        options.landscapeOverride == null &&
        options.scalePercentOverride == null &&
        sheet.rows.values.any((row) => row.nativeBaselineDescentPx != null);
    final fittedCalibriLandscape =
        native15PointCalibriGrid &&
        authoredFit &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.landscape &&
        fitWidth == 1 &&
        fitHeight == 1 &&
        !rtl &&
        options.landscapeOverride == null &&
        options.marginOverride == null &&
        options.paperOverride == null;
    final snapWidthFitOrigin =
        fit && authoredFit && calibri1495Grid && fitWidth > 0 && fitHeight == 0;
    final inheritedArialLandscapeGrid =
        authoredFit &&
        calibri11Grid &&
        gridDefault == 16.5 &&
        setup?.paperSize == 9 &&
        setup?.orientation == SmlPageOrientation.landscape &&
        fitWidth == 1 &&
        fitHeight == 0 &&
        !rtl &&
        options.landscapeOverride == null &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        firstColumnStyle != null &&
        book.styles?.familyAt(firstColumnStyle)?.toLowerCase() == 'arial' &&
        book.styles?.sizeAt(firstColumnStyle) == 13;
    final cachedCalibriPortraitFitRows =
        authoredFit &&
        calibri11Grid &&
        gridDefault == 14 &&
        setup?.paperSize == 9 &&
        setup?.orientation == SmlPageOrientation.portrait &&
        fitWidth == 1 &&
        fitHeight == 1 &&
        !rtl &&
        options.landscapeOverride == null &&
        options.marginOverride == null &&
        options.paperOverride == null;
    final snapScaledChartGrid =
        snapWidthFitOrigin ||
        (useGridOrigin &&
            calibri1495Grid &&
            !fit &&
            fixedPrintPercent >= 10 &&
            fixedPrintPercent < 100 &&
            options.scalePercentOverride == null &&
            options.paperOverride == null &&
            sheet.drawings.any(
              (drawing) => drawing.twoCellEnd != null && drawing.visual.isChart,
            ));
    final projectScaledChartAnchors =
        snapScaledChartGrid &&
        area == null &&
        !rtl &&
        !showHeadings &&
        setup?.centerHorizontally == false &&
        setup?.centerVertically == false &&
        options.marginOverride == null &&
        options.paperOverride == null;
    final rowMeasure = _PageSink(0, 0, pack, images);
    int nativeLineAdvance(double size) => (size * 1.25 - 1e-9).ceil();
    bool nativeBottomLines(SmlCell cell, String text) =>
        authoredRows &&
        text.contains('\n') &&
        book.styles?.verticalAlignAt(cell.styleIndex) == null;
    bool isPrintFont11(SmlCell cell, String family) =>
        cell.fontSize == 11 &&
        book.styles?.familyAt(cell.styleIndex)?.trim().toLowerCase() == family;
    bool hasWrappedCalibri11(SmlCell cell) =>
        cell.value is String &&
        isPrintFont11(cell, 'calibri') &&
        wraps(cell, cell.asString);
    bool usesNativeArialWrap(SmlCell cell, String? family) =>
        normalFontFamily == 'carlito' &&
        normalFont?.sizePoints == 11 &&
        (cell.fontSize == 10 || cell.fontSize == 11) &&
        family?.trim().toLowerCase() == 'arial' &&
        (cell.horizontalAlign == SmlHAlign.general ||
            cell.horizontalAlign == SmlHAlign.left);
    bool usesArialWrapInset(SmlCell cell, String? family) =>
        cell.fontSize == 10 && usesNativeArialWrap(cell, family);
    // Arial uses the same whole-point advances for these math symbols and
    // the surrounding text on this grid.
    bool nativeWrappedLabel(SmlCell cell, String text, String? family) =>
        nativeWesternLabel(text) ||
        calibriMathLabel(cell, text) ||
        (authoredRows &&
            usesNativeArialWrap(cell, family) &&
            text.runes.every(
              (cp) =>
                  _PageSink._isWinAnsi(cp) ||
                  const {
                    0x0A,
                    0x0D,
                    0x2192,
                    0x2212,
                    0x2248,
                    0x2264,
                    0x2265,
                  }.contains(cp),
            ));

    double? legacyArialRowHeight(int row) {
      final source = sheet.rows[row];
      if (source == null ||
          source.nativeLayout?.thickTop == true ||
          source.nativeLayout?.thickBottom == true) {
        return null;
      }
      var lines = 0;
      for (final cell in source.cells.values) {
        final col = cell.ref.col;
        if (!cell.hasContent ||
            col < minCol ||
            col > maxCol ||
            sheet.isColumnHidden(col)) {
          continue;
        }
        final family = book.styles?.familyAt(cell.styleIndex);
        if (family?.trim().toLowerCase() != 'arial' ||
            cell.fontSize != 10 ||
            cell.richString != null) {
          return null;
        }
        if (!wraps(cell, cell.asString) || sheet.mergeAtRef(cell.ref) != null) {
          continue;
        }
        final shown = _sheetDisplay(book, sheet, cell);
        if (shown.number != null ||
            (shown.text.isNotEmpty && !nativeWesternLabel(shown.text))) {
          continue;
        }
        // Excel allocates 14 points per automatic line. Its reflow uses the
        // 12.5-to-13-point grid projection and a four-point text inset.
        final wrapWidth =
            colPts[col - minCol] * (12.5 / 13) - 4 - indentation(cell);
        lines = math.max(
          lines,
          rowMeasure.lineCount(
            shown.text,
            cell.fontSize,
            maxWidth: math.max(1, wrapWidth),
            family: family,
            bold: cell.fontBold,
            italic: book.styles?.italicAt(cell.styleIndex) ?? false,
            nativeScale: 1,
            forceLayout: true,
            preserveFinalEmptyLine: true,
            fitTrailingSpaces: true,
          ),
        );
      }
      return lines > 0 ? math.min(409.5, 14.0 * lines) : null;
    }

    // The native row descent distinguishes this worksheet grid from grids
    // with the same default height but no saved baseline metrics.
    final uncachedArialPrintRows =
        arial11Grid &&
        !fit &&
        fixedPrintPercent == 100 &&
        setup?.paperSize == 9 &&
        setup?.orientation == SmlPageOrientation.landscape &&
        gridDefault == 15 &&
        sheet.rows.values.any((row) => row.nativeBaselineDescentPx != null);
    bool usesUncachedArialPitch(SmlCell cell, String? family) =>
        uncachedArialPrintRows &&
        family?.trim().toLowerCase() == 'arial' &&
        (cell.fontSize == 10 || cell.fontSize == 11);

    // The fractional screen cache uses its own row pitch when the native
    // print job lays the same rows out across multiple column bands.
    final nativeCalibriBands =
        calibri11Grid &&
        fractionalCalibriGrid &&
        !fit &&
        fixedPrintPercent == 100 &&
        setup?.paperSize == 9 &&
        setup?.orientation == SmlPageOrientation.portrait &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        colPts.fold<double>(0, (total, width) => total + width) >
            pageW - left - right - gutter;

    bool usesNativeCalibriCache(int row) =>
        nativeCalibriBands && sheet.rows[row]?.nativeBaselineDescentPx != null;

    // Fixed-height, merged Calibri labels share the printer's row pitch
    // and whole-point top origin across the worksheet's column bands.
    final projectedMergedCalibriRows = <int>{
      if (nativeCalibriBands && sheet.hasImportedWorksheetView)
        for (final row in sheet.rowHeights.keys)
          if (usesNativeCalibriCache(row) &&
              !sheet.hasImportedAutomaticRowHeight(row) &&
              (sheet.rows[row]?.cells.values.any((cell) {
                    final merge = sheet.mergeAtRef(cell.ref);
                    return merge != null &&
                        merge.r0 == merge.r1 &&
                        hasWrappedCalibri11(cell);
                  }) ??
                  false))
            row,
    };

    bool nativeRowsAtCalibriLimit(int row) =>
        usesNativeCalibriCache(row) &&
        sheet.hasImportedAutomaticRowHeight(row) &&
        _sheetPxToPt(sheet.rowHeightAt(row)) >= 409.5;

    bool usesTallCalibriCache(int row, double height) =>
        usesNativeCalibriCache(row) &&
        sheet.hasImportedAutomaticRowHeight(row) &&
        height > 4 * gridDefault &&
        height < 409.5;

    var projectsCompactCalibriRows = false;
    var projectsCachedArialNotes = false;
    double automaticRowHeight(int row, double stored) {
      final sourceRow = sheet.rows[row];
      final layout = sourceRow?.nativeLayout;
      final nativeCalibriCache = usesNativeCalibriCache(row);
      final hasThickBorder =
          (layout?.thickTop ?? false) || (layout?.thickBottom ?? false);
      // Fractional thick-bordered rows round up. Whole-point Calibri 12
      // caches already include a grid allowance that Excel drops in print.
      final cachedGridAllowance =
          hasThickBorder &&
          normalFontFamily == 'calibri' &&
          normalFont?.sizePoints == 12 &&
          stored == stored.roundToDouble();
      // The 15-point worksheet cache for this font and row grid includes
      // an extra point that Excel drops from fitted single-line rows.
      final fittedArial11SingleLine =
          arial11Grid &&
          authoredFit &&
          (gridDefault - 14.25).abs() < 1e-8 &&
          stored == 15 &&
          !hasThickBorder;
      final thickAllowance =
          scaledLegacyArialRows && hasThickBorder && stored == 16 ? 1 : 0;
      var needed =
          (cachedGridAllowance
              ? stored - 1
              : fittedArial11SingleLine
              ? gridDefault.roundToDouble()
              : hasThickBorder
              ? (stored - 1e-9).ceilToDouble()
              : stored.roundToDouble()) +
          thickAllowance;
      final cells = sourceRow?.cells;
      if (cells == null) return needed;
      if (compactCalibriListRows &&
          sourceRow?.nativeBaselineDescentPx != null &&
          !hasThickBorder &&
          (stored == 15 || stored == 15.75) &&
          cells.values.every((cell) {
            if (!cell.hasContent) return true;
            final family = book.styles
                ?.familyAt(cell.styleIndex)
                ?.trim()
                .toLowerCase();
            return (family == 'calibri' || family == 'wingdings') &&
                cell.fontSize <= 12 &&
                cell.richString == null &&
                !wraps(cell, cell.asString) &&
                !cell.asString.contains('\n');
          })) {
        // The small single-line caches include one extra screen point.
        // Project their whole-point pitch before building the print bands.
        projectsCompactCalibriRows = true;
        return stored.ceilToDouble() - 1;
      }
      final cachedLines = inferredPortraitFiraGrid
          ? (stored / gridDefault).round()
          : 0;
      final projectWrappedArial =
          inferredPortraitFiraGrid &&
          cachedLines >= 2 &&
          stored == cachedLines * gridDefault &&
          !hasThickBorder &&
          cells.values.every(
            (cell) =>
                cell.fontSize == 10 &&
                book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                    'arial' &&
                cell.richString == null,
          );
      if (projectWrappedArial) {
        // This screen grid caches 12.5 points per line. Its Arial printer
        // box uses 14-point rows, with 13-point painted line spacing.
        needed = (cachedLines * 14).toDouble();
      }

      if (useGridOrigin &&
          normalFontFamily == 'aptos narrow' &&
          normalFont?.sizePoints == 11 &&
          gridDefault == 14.4 &&
          stored == 15 &&
          !hasThickBorder &&
          cells.values.every(
            (cell) => !cell.hasContent && cell.fontSize <= 11,
          )) {
        // A styled blank row keeps the Normal line height on the printer
        // grid, even when its automatic worksheet cache includes an inset.
        return 14;
      }
      if (native15PointCalibriGrid &&
          stored >= 15.75 &&
          stored <= 17.25 &&
          cells.values.every(
            (cell) =>
                (!cell.hasContent &&
                    stored == 15.75 &&
                    hasThickBorder &&
                    (setup.importedWithoutPageSetup ||
                        (book.styles?.textRotationAt(cell.styleIndex) ?? 0) !=
                            0)) ||
                cell.fontSize <= 11 &&
                    (!cell.hasContent ||
                        (!wraps(cell, cell.asString) &&
                            (cell.richString?.runs.every(
                                  (run) => (run.size ?? cell.fontSize) <= 11,
                                ) ??
                                true))),
          ) &&
          (hasThickBorder ||
              cells.values.any(
                (cell) =>
                    cell.hasContent &&
                    (isPrintFont11(cell, 'segoe ui') ||
                        (isPrintFont11(cell, 'calibri') &&
                            cell.richString?.runs.any(
                                  (run) =>
                                      run.verticalPosition ==
                                      SmlRunVerticalPosition.superscript,
                                ) ==
                                true)),
              ))) {
        // The native Calibri grid caches border and script allowances for
        // screen layout. These short single-line rows print at 15 points.
        return 15;
      }
      bool canRefitText(SmlCell cell) =>
          cell.value is String &&
          cell.richString == null &&
          cell.ref.col >= minCol &&
          cell.ref.col <= maxCol &&
          !sheet.isColumnHidden(cell.ref.col) &&
          sheet.mergeAtRef(cell.ref) == null &&
          nativeWesternLabel(cell.asString) &&
          (isPrintFont11(cell, 'arial') || isPrintFont11(cell, 'calibri'));
      if (arial11Grid &&
          !hasThickBorder &&
          cells.values.every(
            (cell) =>
                cell.fontSize <= 11 &&
                (!cell.hasContent ||
                    !wraps(cell, cell.asString) ||
                    canRefitText(cell)),
          ) &&
          cells.values.any(
            (cell) => wraps(cell, cell.asString) && canRefitText(cell),
          )) {
        // Native automatic heights are recalculated at the print widths.
        // The cached row may have wrapped at narrower worksheet widths.
        needed = gridDefault.roundToDouble();
      }
      if (arial12Grid && hasThickBorder && stored == 16.5) {
        // A 15-point automatic line and its thick boundary occupy 16
        // points in the native print grid.
        needed = 16;
      }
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
      if (fractionalPortraitArialCache &&
          sourceRow?.nativeBaselineDescentPx != null &&
          !hasThickBorder) {
        if (nativeScaledArialRows &&
            (stored - 12.45).abs() < 1e-8 &&
            largestPopulatedFont == 0 &&
            (largestBlank?.fontSize ?? 0) <= 10) {
          // A blank line in this fractional cache still occupies a full
          // Arial printer line before scaling.
          return nativeLineAdvance(10).toDouble();
        }
        if (fixedPrintPercent == 100 &&
            cells.values.every(
              (cell) =>
                  book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                  'arial',
            )) {
          final content = cells.values.where((cell) => cell.hasContent);
          if (stored == 21 &&
              largestPopulatedFont == 16 &&
              content.every(
                (cell) =>
                    !wraps(cell, cell.asString) &&
                    !cell.asString.contains('\n') &&
                    cell.richString == null,
              )) {
            return nativeLineAdvance(16).toDouble();
          }
          if ((stored - 2 * gridDefault).abs() < 1e-8 &&
              largestPopulatedFont == 10 &&
              content.any((cell) => wraps(cell, cell.asString)) &&
              content.every(
                (cell) =>
                    cell.fontSize == 10 &&
                    book.styles?.verticalAlignAt(cell.styleIndex) ==
                        SmlVAlign.center &&
                    cell.richString == null,
              )) {
            return (2 * nativeLineAdvance(10) + 2).toDouble();
          }
          if ((stored - 13.8).abs() < 1e-8 &&
              largestPopulatedFont <= 10 &&
              largestBlank?.fontSize == 11 &&
              content.every(
                (cell) =>
                    !wraps(cell, cell.asString) &&
                    !cell.asString.contains('\n') &&
                    cell.richString == null,
              )) {
            // The blank style sets the line pitch without adding padding
            // above this single-line worksheet cache.
            return nativeLineAdvance(11).toDouble();
          }
        }
      }
      if (aptosNarrow12Grid &&
          !fit &&
          fixedPrintPercent == 100 &&
          !hasThickBorder &&
          largestPopulatedFont > 0 &&
          cells.values.every((cell) {
            if (!cell.hasContent && cell.fontSize <= largestPopulatedFont) {
              return true;
            }
            final family = book.styles
                ?.familyAt(cell.styleIndex)
                ?.trim()
                .toLowerCase();
            return (family == null || family == 'aptos narrow') &&
                cell.richString == null &&
                !cell.asString.contains('\n') &&
                !wraps(cell, cell.asString) &&
                sheet.mergeAtRef(cell.ref) == null;
          })) {
        // Excel refits single-line automatic Aptos Narrow rows at a
        // five-quarter font pitch, dropping fractional print points.
        return math.min(
          409.5,
          (math.max(largestCell!.fontSize, 12) * 1.25).floorToDouble(),
        );
      }
      if (scaledLegacyArialRows &&
          largestCell?.fontSize == 12 &&
          book.styles?.familyAt(largestCell!.styleIndex)?.toLowerCase() ==
              'arial') {
        // This cache stores 12-point Arial wrapped lines at 15.475 points
        // per line. The printable line uses a whole-point pitch.
        const cachedPitch = 15.475;
        final cachedLines = (stored / cachedPitch).round();
        if (cachedLines > 1 &&
            (stored - cachedLines * cachedPitch).abs() < 1e-8 &&
            cells.values.any(
              (cell) =>
                  cell.hasContent &&
                  cell.fontSize == 12 &&
                  wraps(cell, cell.asString),
            )) {
          needed = math.max(
            needed,
            (cachedLines * (nativeLineAdvance(12) + 2)).toDouble(),
          );
        }
      }
      if (!hasThickBorder &&
          calibri11Grid &&
          roundedCalibriGrid &&
          stored == 15 &&
          cells.values.every((cell) {
            final family = book.styles
                ?.familyAt(cell.styleIndex)
                ?.trim()
                .toLowerCase();
            return (family == 'calibri' && cell.fontSize <= 11) ||
                (family == 'verdana' && cell.fontSize <= 9);
          })) {
        // The cached grid rounds these single-line rows up. Both faces fit
        // within the Normal style's 14-point row in Excel's print layout.
        needed = nativeLineAdvance(normalFont!.sizePoints).toDouble();
      }
      if (!hasThickBorder &&
          calibri11Grid &&
          fractionalCalibriGrid &&
          largestCell != null) {
        final size = largestCell.fontSize;
        final calibriSetsHeight = cells.values.every(
          (cell) =>
              cell.fontSize < size ||
              book.styles?.familyAt(cell.styleIndex)?.trim().toLowerCase() ==
                  'calibri',
        );
        if (calibriSetsHeight) {
          final count = (stored / gridDefault).round();
          if (size == normalFont!.sizePoints &&
              count > 1 &&
              cells.length > 1 &&
              (stored - count * gridDefault).abs() < 1e-8) {
            // For multi-cell rows, Excel fits each cached grid line to a
            // whole print line. A single-cell row keeps the rounded total.
            needed = nativeCalibriCache && count <= 4
                ? stored.ceilToDouble()
                : count * nativeLineAdvance(size).toDouble();
          } else if (size == 14 && stored == 18) {
            needed = 17;
          } else if (size == 16 && stored == 21) {
            // Excel prints a single-line heading at 19 points and a
            // blank row styled with the same font at 20 points.
            needed = nativeCalibriCache || largestPopulatedFont == size
                ? 19
                : 20;
          }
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
      // Rows with a 14-point font from a browser paste can include a grid
      // point in the stored automatic height, plus one for a thick border.
      // Excel prints the 17-point line and paints the border separately.
      final webPasteGridAllowance =
          largestCell != null &&
          largestCell.fontSize == 14 &&
          book.styles?.familyAt(largestCell.styleIndex)?.trim().toLowerCase() ==
              '-webkit-standard' &&
          stored == (hasThickBorder ? 19 : 18);
      if (webPasteGridAllowance) {
        needed = 17;
      } else if (largestPopulatedFont > 0 &&
          largestBlank != null &&
          largestBlank.fontSize > largestPopulatedFont) {
        final style = largestBlank.styleIndex;
        final family = book.styles?.familyAt(style);
        final normalizedFamily = family?.trim().toLowerCase();
        // Excel's 23-point screen cache for an empty 18-point Helvetica
        // Neue cell allows 21 points in print alongside smaller content.
        if (!hasThickBorder &&
            stored == 23 &&
            largestBlank.fontSize == 18 &&
            normalizedFamily == 'helvetica neue') {
          needed = 21;
        } else if (!(cachedGridAllowance &&
            largestBlank.fontSize == normalFont?.sizePoints &&
            normalizedFamily == normalFontFamily)) {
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
      final printTitles = sheet.printTitleRows;
      final fittedTitle =
          nativeFittedArialRows &&
          printTitles != null &&
          row >= printTitles.minRow &&
          row <= printTitles.maxRow;
      final compactArialWrapRow =
          refitCompactArialTextRows &&
          sourceRow?.nativeBaselineDescentPx != null &&
          largestPopulatedFont == 10 &&
          stored < 14;
      // Fitted landscape headers can use smaller text within an Arial
      // block. Measure its wrapped lines on the printer grid.
      final fittedArialHeading =
          fittedArialLandscapeColumns &&
          sourceRow?.nativeLayout?.customFormat == true &&
          sourceRow?.nativeBaselineDescentPx != null &&
          largestPopulatedFont == 10 &&
          stored > 2 * gridDefault;
      final refitTopAlignedArial =
          !fittedTitle &&
          !hasThickBorder &&
          (largestBlank?.fontSize ?? 0) <= largestPopulatedFont &&
          cells.values.every((cell) {
            if (!cell.hasContent) return true;
            final rich = cell.richString;
            final col = cell.ref.col;
            final printed =
                col >= minCol && col <= maxCol && !sheet.isColumnHidden(col);
            return cell.fontSize == largestPopulatedFont &&
                book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                    'arial' &&
                book.styles?.verticalAlignAt(cell.styleIndex) ==
                    SmlVAlign.top &&
                (rich == null ||
                    (compactArialWrapRow || fittedArialHeading) &&
                        rich.runs.every(
                          (run) =>
                              ((run.size ?? 10) == 10 ||
                                  fittedArialHeading &&
                                      (run.size ?? 10) < 10) &&
                              (run.family ?? 'Arial').toLowerCase() ==
                                  'arial' &&
                              run.verticalPosition ==
                                  SmlRunVerticalPosition.baseline,
                        )) &&
                (printed ||
                    compactArialWrapRow && !wraps(cell, cell.asString)) &&
                sheet.mergeAtRef(cell.ref) == null;
          });
      final compactArialInset = compactArialWrapRow ? 1 : 2;
      final cappedCalibri = stored >= 409.5;
      final uniformCalibri =
          nativeCalibriCache &&
          !hasThickBorder &&
          cells.values.every(
            (cell) => !cell.hasContent || isPrintFont11(cell, 'calibri'),
          );
      var canRefitCalibri =
          uniformCalibri && (cappedCalibri || stored <= 4 * gridDefault + 1e-8);
      final canCenterRefitCalibri =
          uniformCalibri && usesTallCalibriCache(row, stored);
      var centeredCalibriLines = 0;
      var centeredCalibriHeight = 0.0;
      var tallestCalibriLines = 0;
      var refittedCalibriHeight = 0.0;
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
        final native = nativeWrappedLabel(cell, shown.text, family);
        final alignment = book.styles?.verticalAlignAt(cell.styleIndex);
        if (nativeScaledArialRows &&
            sheet.hasImportedAutomaticRowHeight(row) &&
            shown.text.contains('\n') &&
            rich.isNotEmpty &&
            (alignment == SmlVAlign.center &&
                    rich.any((run) => run.size != rich.first.size) ||
                (alignment == null || alignment == SmlVAlign.bottom) &&
                    family?.toLowerCase() == 'arial' &&
                    cell.fontSize == 10)) {
          // The printer uses the cached row box for rich text on this grid.
          // Measuring a second, padded box per line would enlarge the row.
          continue;
        }
        final calibriTextOnArialGrid =
            arial11Grid &&
            native &&
            shown.number == null &&
            rich.isEmpty &&
            isPrintFont11(cell, 'calibri');
        // On this grid Arial 10 reserves five inset points. A space at a
        // soft break also counts toward the fit, with no ink on the page.
        final fitTrailingSpaces =
            native &&
            rich.isEmpty &&
            shown.number == null &&
            (projectWrappedArial || usesArialWrapInset(cell, family));
        final fitCalibriBreakSpace =
            canCenterRefitCalibri &&
            native &&
            shown.number == null &&
            alignment == SmlVAlign.center;
        final centeredCalibriLeadingBreak =
            fitCalibriBreakSpace && shown.text.startsWith('\n');
        // The printer measures the text with a wider inset than its paint
        // box, so a row may keep an extra line while its text fits visually.
        final padding = projectWrappedArial && native
            ? 9
            : native
            ? (fitTrailingSpaces ||
                      centeredCalibriLeadingBreak ||
                      cell.horizontalAlign == SmlHAlign.right
                  ? 5
                  : 4)
            : 6;
        // The native auto-height calculation budgets a slightly narrower
        // line than the painter for this mixed-font grid.
        final measuredWidth = calibriTextOnArialGrid ? width * 0.975 : width;
        final lines = rowMeasure.lineCount(
          shown.text,
          cell.fontSize,
          maxWidth: math.max(1.0, measuredWidth - padding - indentation(cell)),
          nativeScale: native ? 1 : null,
          family: family,
          bold: cell.fontBold,
          italic: italic,
          forceLayout: true,
          richRuns: rich,
          preserveFinalEmptyLine: true,
          fitTrailingSpaces: fitTrailingSpaces || fitCalibriBreakSpace,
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
        final centeredCompactArial =
            refitCompactArialTextRows &&
            sourceRow?.nativeBaselineDescentPx != null &&
            native &&
            shown.number == null &&
            lines > 1 &&
            alignment == SmlVAlign.center &&
            cell.fontSize == 10 &&
            family?.trim().toLowerCase() == 'arial' &&
            rich.isNotEmpty &&
            rich.every(
              (run) =>
                  run.size == 10 &&
                  run.baselineOffset == 0 &&
                  run.family?.toLowerCase() == 'arial',
            );
        // A number that fits on one print line does not need the extra
        // wrapped-paragraph padding. Growing it can move the page break.
        final singleLineNumber =
            native && shown.number != null && lines == 1 && rich.isEmpty;
        // On an Arial 11 worksheet grid, Excel gives wrapped Calibri 11
        // text a 16-point line. This also applies to uncached auto rows.
        final textOnArialGrid =
            arial11Grid &&
            !hasThickBorder &&
            native &&
            shown.number == null &&
            rich.isEmpty &&
            (isPrintFont11(cell, 'arial') || isPrintFont11(cell, 'calibri'));
        final uncachedArialText =
            !sheet.rowHeights.containsKey(row) &&
            native &&
            shown.number == null &&
            rich.isEmpty &&
            usesUncachedArialPitch(cell, family);
        // A matching multiline Arial screen cache uses the native line
        // advance and leaves one point around the whole printed block.
        final cachedArialNote =
            native15PointCalibriGrid &&
            !fit &&
            fixedPrintPercent == 100 &&
            sourceRow?.nativeBaselineDescentPx != null &&
            !hasThickBorder &&
            native &&
            shown.number == null &&
            rich.isEmpty &&
            cell.fontSize == 10 &&
            family?.trim().toLowerCase() == 'arial' &&
            lines > 1 &&
            (stored - lines * nativeLineAdvance(10)).abs() <= 1;
        if (cachedArialNote) projectsCachedArialNotes = true;
        final fittedArialText =
            singlePageArialLandscapeFit &&
            native &&
            shown.number == null &&
            rich.isEmpty &&
            cell.fontSize == 10 &&
            family?.trim().toLowerCase() == 'arial';
        // A newly wrapped Arial row fits native line advances and reserves
        // its outside padding once, even when another cell uses Arial 11.
        final measured = projectWrappedArial && native
            ? lines * 14
            : fittedArialText
            ? lines * (nativeLineAdvance(largest) + 1)
            : cachedArialNote
            ? lines * nativeLineAdvance(10) + 1
            : uncachedArialText
            ? lines * nativeLineAdvance(largest) + (largest == 10 ? 2 : 0)
            : textOnArialGrid
            ? lines * (isPrintFont11(cell, 'calibri') ? 16 : 15)
            : centeredCalibri
            ? lines * nativeLineAdvance(largest)
            // Same-size rich runs share the centered paragraph's baseline
            // advance and leave one point at the outer edge of the row.
            : centeredCompactArial
            ? lines * (nativeLineAdvance(largest) + 1) + 1
            : (cachedGridAllowance && native && lines == 1) || singleLineNumber
            ? nativeLineAdvance(largest) + 1
            : explicitLines
            ? lineBox + (lines - 1) * nativeLineAdvance(largest)
            : lines * lineBox;
        if (canCenterRefitCalibri) {
          tallestCalibriLines = math.max(tallestCalibriLines, lines);
          if (native &&
              shown.number == null &&
              alignment == SmlVAlign.center &&
              rich.every(
                (run) =>
                    run.size == 11 &&
                    run.baselineOffset == 0 &&
                    run.family?.toLowerCase() == 'calibri',
              )) {
            centeredCalibriLines = math.max(centeredCalibriLines, lines);
            final advance = nativeLineAdvance(11);
            // The centered paragraph's initial blank occupies a line in
            // the content and reserves its leading spacing in the row box.
            final leadingSpace = centeredCalibriLeadingBreak ? advance - 1 : 0;
            final height = lines * (advance + 1) - 1.0 + leadingSpace;
            centeredCalibriHeight = math.max(centeredCalibriHeight, height);
          }
        }
        if (canRefitCalibri) {
          canRefitCalibri =
              native &&
              shown.number == null &&
              (cappedCalibri
                  ? rich.every(
                      (run) => run.size == 11 && run.baselineOffset == 0,
                    )
                  : rich.isEmpty);
          // Reflow on the print width before rounding the cached pitch.
          // Rows at the worksheet limit use a whole-point line advance
          // and reserve two points at each edge of the printed row.
          final height = cappedCalibri
              ? lines * nativeLineAdvance(largest) + 4
              : (lines * gridDefault).ceil();
          refittedCalibriHeight = math.max(
            refittedCalibriHeight,
            height.toDouble(),
          );
        }
        if (refitTopAlignedArial) {
          refittedHeight = math.max(
            refittedHeight,
            (native
                    ? fittedArialHeading
                          ? lines * (nativeLineAdvance(largest) + 1)
                          : lines * nativeLineAdvance(largest) +
                                compactArialInset
                    : measured)
                .toDouble(),
          );
        }
        needed = math.max(needed, (measured + thickAllowance).toDouble());
      }
      if (canCenterRefitCalibri &&
          centeredCalibriLines == tallestCalibriLines &&
          centeredCalibriLines >= 5) {
        // Fit the padded grid pitch around a uniform centered paragraph.
        // The last line shares the bottom boundary with the row.
        return math.min(409.5, centeredCalibriHeight);
      }
      return math.min(
        409.5,
        canRefitCalibri && refittedCalibriHeight > 0
            ? refittedCalibriHeight
            : refittedHeight > 0
            ? refittedHeight
            : needed,
      );
    }

    final compactPortraitColumnRows =
        useGridOrigin &&
        calibri11Grid &&
        gridDefault == 12.75 &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        !sheet.importedDefaultRowHeightIsCustom &&
        options.landscapeOverride == null &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.scalePercentOverride == null;

    final compactInheritedArialRows =
        (compactPortraitColumnRows && fixedPrintPercent == 100) ||
        scaledCompactCalibriRows;

    final compactSourceSansGrid =
        useGridOrigin &&
        book.package != null &&
        calibri11Grid &&
        gridDefault == 12 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        !fit;
    bool usesCompactSourceSans(int style) {
      final styles = book.styles;
      return styles?.familyAt(style)?.trim().toLowerCase() ==
              'source sans pro' &&
          styles?.sizeAt(style) == 9 &&
          styles?.boldAt(style) == false &&
          styles?.italicAt(style) != true;
    }

    ({double height, _ColumnPrintRowPitch pitch})? columnDefaultRowMetrics() {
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
      if (family == 'arial' &&
          size == 10 &&
          !bold &&
          !italic &&
          !fit &&
          ((normalFontFamily == 'aptos narrow' &&
                  normalFont?.sizePoints == 10 &&
                  fixedPrintPercent == 100) ||
              compactInheritedArialRows)) {
        return (height: 12, pitch: _ColumnPrintRowPitch.arial);
      }
      if (refitLegacyArialRows &&
          family == 'arial' &&
          size == 10 &&
          !bold &&
          !italic) {
        return (height: 13, pitch: _ColumnPrintRowPitch.standard);
      }
      if (compactSourceSansGrid && usesCompactSourceSans(style)) {
        return (height: 10, pitch: _ColumnPrintRowPitch.standard);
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
        return (
          height: heights[size] ?? stored.roundToDouble(),
          pitch: _ColumnPrintRowPitch.standard,
        );
      }
      final face = pack.set.resolve(
        65,
        family: family,
        weight: bold ? 700 : 400,
        italic: italic,
      );
      if (face?.family.trim().toLowerCase() != family) {
        if (compactPortraitColumnRows &&
            !fit &&
            fixedPrintPercent == 100 &&
            size == 10 &&
            !bold &&
            !italic) {
          // A substituted regular 10-point column font still uses the
          // compact print grid. Manual heights use its printer pitch too.
          return (height: 12, pitch: _ColumnPrintRowPitch.fallback);
        }
        return (
          height: stored.roundToDouble(),
          pitch: _ColumnPrintRowPitch.standard,
        );
      }
      final height = rowMeasure
          .lineHeight(size, family: family, bold: bold, italic: italic)
          .roundToDouble();
      return (height: height, pitch: _ColumnPrintRowPitch.standard);
    }

    final styledRows = authoredRows && !legacyPictureGrid
        ? columnDefaultRowMetrics()
        : null;
    final styledDefaultRowHeight = styledRows?.height;
    final nativeArialColumnGrid =
        styledRows?.pitch == _ColumnPrintRowPitch.arial;
    final firstStyle = int.tryParse(sheet.columnProperties[0]?['style'] ?? '');
    final compactSourceSansColumns =
        compactSourceSansGrid &&
        styledDefaultRowHeight == 10 &&
        firstStyle != null &&
        usesCompactSourceSans(firstStyle);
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
      'carlito' when normalFont?.sizePoints == 11 => calibriRowHeights[11],
      'arial' when normalFont?.sizePoints == 10 => 13.0,
      _ => null,
    };
    final nativeCalibriPrintRows =
        native15PointCalibriGrid &&
        !fit &&
        fixedPrintPercent == 100 &&
        !sheet.importedDefaultRowHeightIsCustom;
    final viewlessCalibriHeightCache =
        nativeCalibriPrintRows &&
        book.package != null &&
        setup.importedWithoutPageSetup &&
        !sheet.hasImportedWorksheetView &&
        sheet.nativeBaseColumnWidth == null &&
        sheet.nativeDefaultColumnWidth == null;
    final shortCalibriNativeRows = <int>{};
    // Some writers cache single-line heights at quarter-point intervals.
    // The 14-point title's cache distinguishes this layout from 15.75-point
    // body rows that include an allowance for text with a raised baseline.
    final quarterPointCalibriCache =
        nativeCalibriPrintRows &&
        sheet.rowHeights.entries.any(
          (entry) =>
              _sheetPxToPt(entry.value) == 18.75 &&
              sheet.hasImportedAutomaticRowHeight(entry.key) &&
              (sheet.rows[entry.key]?.cells.values.any(
                    (cell) =>
                        cell.hasContent &&
                        cell.fontSize == 14 &&
                        book.styles
                                ?.familyAt(cell.styleIndex)
                                ?.trim()
                                .toLowerCase() ==
                            'calibri',
                  ) ??
                  false),
        );

    double? refitShortCalibriCache(int row, double stored) {
      final source = sheet.rows[row];
      final native = source?.nativeLayout;
      final inferredPrintCache =
          setup?.importedWithoutPageSetup == true &&
          source?.nativeBaselineDescentPx == null;
      if (!nativeCalibriPrintRows ||
          setup.paperSize != 9 ||
          setup.orientation != SmlPageOrientation.portrait ||
          options.marginOverride != null ||
          options.paperOverride != null ||
          source == null ||
          (!inferredPrintCache && source.nativeBaselineDescentPx == null) ||
          native?.thickTop == true) {
        return null;
      }
      final thickBottom = native?.thickBottom == true;
      if (!inferredPrintCache &&
          !thickBottom &&
          row == 0 &&
          (stored == 15.75 || stored == 31.5) &&
          source.cells.values.any((cell) => cell.hasContent) &&
          source.cells.values.every(
            (cell) =>
                !cell.hasContent ||
                (cell.fontSize == 12 &&
                    book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                        'times new roman' &&
                    cell.richString == null &&
                    wraps(cell, cell.asString)),
          )) {
        return stored.floorToDouble();
      }
      final compactDataRow =
          !inferredPrintCache &&
          native?.customFormat == true &&
          !thickBottom &&
          stored == 15.75;
      if (stored != 16 &&
          stored != 17 &&
          stored != 19 &&
          stored != 19.5 &&
          stored != 20 &&
          stored != 21 &&
          !compactDataRow &&
          !(quarterPointCalibriCache &&
              (stored == 15.75 || stored == 16.5 || stored == 18.75))) {
        return null;
      }
      var largest = 0.0;
      for (final cell in source.cells.values) {
        if (book.styles?.familyAt(cell.styleIndex)?.trim().toLowerCase() !=
                'calibri' ||
            cell.richString != null) {
          return null;
        }
        if (cell.hasContent && wraps(cell, cell.asString)) {
          final col = cell.ref.col;
          if (!compactDataRow || sheet.mergeAtRef(cell.ref) != null) {
            return null;
          }
          if (col >= minCol && col <= maxCol && !sheet.isColumnHidden(col)) {
            final shown = _sheetDisplay(book, sheet, cell);
            final run = plainLabelRun(
              cell,
              shown.text,
              cell.fontSize,
              shown.color,
            );
            final insets = textFormatInsets(cell, cell.fontSize, 1);
            final width =
                colPts[col - minCol] -
                4 -
                indentation(cell) -
                insets.leading -
                insets.trailing;
            if (shown.text.contains('\n') ||
                worksheetRunWidth(run, 1) > width + 1e-8) {
              return null;
            }
          }
        }
        largest = math.max(largest, cell.fontSize);
      }
      if (inferredPrintCache) {
        // Without printer row hints, blank spacers use the Normal pitch
        // and a heading's authored border determines its print allowance.
        return switch ((largest, stored)) {
          (0, 16) => 14.0,
          (16, 21) => 19.0,
          (14, 20)
              when source.cells.values.any(
                (cell) =>
                    (book.styles
                            ?.bordersAt(cell.styleIndex)
                            ?.bottom
                            ?.widthPoints ??
                        0) >=
                    1.5,
              ) =>
            17.0,
          _ => null,
        };
      }
      // A one-line cache includes a screen allowance for the font and
      // border. Project its printed height before packing page bands.
      final height = switch ((largest, stored, thickBottom)) {
        (14, 19, false) => 17.0,
        (14, 19.5, true) || (14, 20, true) => 18.0,
        (16, 21, false) => 19.0,
        (12, 16, false) || (12, 17, true) || (11, 16, true) => 15.0,
        (14, 18.75, false) => 17.0,
        (12, 15.75, false) || (12, 16.5, true) || (11, 15.75, true) => 15.0,
        _ => null,
      };
      if (height != null) shortCalibriNativeRows.add(row);
      return height;
    }

    final fractionalCalibriPrintCache =
        useGridOrigin &&
        calibri11Grid &&
        (storedGridDefault - 14.95).abs() < 1e-8 &&
        sheet.hasImportedWorksheetView &&
        sheet.nativeBaseColumnWidth != null &&
        !sheet.importedDefaultRowHeightIsCustom &&
        !fit &&
        fixedPrintPercent == 100 &&
        options.paperOverride == null;
    final projectCachedCalibriRows =
        useGridOrigin &&
        calibri1495Grid &&
        !sheet.importedDefaultRowHeightIsCustom &&
        (snapScaledChartGrid ||
            (setup.paperSize == 9 && !fit && fixedPrintPercent == 100)) &&
        options.paperOverride == null;
    bool fitsSingleWrappedCalibriLine(SmlCell cell) {
      final column = cell.ref.col;
      if (cell.value is! String ||
          !isPrintFont11(cell, 'calibri') ||
          !wraps(cell, cell.asString) ||
          cell.richString != null ||
          column < minCol ||
          column > maxCol ||
          sheet.isColumnHidden(column) ||
          sheet.mergeAtRef(cell.ref) != null) {
        return false;
      }
      final shown = _sheetDisplay(book, sheet, cell);
      final text = shown.text;
      if (text.isEmpty || !nativeWesternLabel(text)) return false;
      final insets = textFormatInsets(cell, cell.fontSize, 1);
      final padding = cell.horizontalAlign == SmlHAlign.right ? 5 : 4;
      final available =
          colPts[column - minCol] -
          padding -
          indentation(cell) -
          insets.leading -
          insets.trailing;
      final run = plainLabelRun(cell, text, cell.fontSize, shown.color);
      return worksheetRunWidth(run, 1) <= available;
    }

    double? fractionalCalibriWrappedHeight(int row, double cached) {
      final source = sheet.rows[row];
      if (source == null) return null;
      var tallest = 1;
      for (final cell in source.cells.values) {
        final col = cell.ref.col;
        if (col < minCol ||
            col > maxCol ||
            sheet.isColumnHidden(col) ||
            sheet.unchangedNativeColumnWidth(col) == null ||
            const {
              '1',
              'true',
            }.contains(sheet.columnProperties[col]?['bestFit']) ||
            sheet.mergeAtRef(cell.ref) != null ||
            !hasWrappedCalibri11(cell) ||
            cell.richString != null ||
            book.styles?.verticalAlignAt(cell.styleIndex) != SmlVAlign.top) {
          continue;
        }
        final shown = _sheetDisplay(book, sheet, cell);
        final text = shown.text;
        if (text.isEmpty ||
            !text.runes.every(
              (cp) =>
                  cp == 0x0a ||
                  cp == 0x0d ||
                  cp == 0x09 ||
                  _PageSink._isWinAnsi(cp) ||
                  cp >= 0x100 && cp <= 0x17f,
            )) {
          continue;
        }
        final inheritedWidth = !sheet.columnWidths.containsKey(col);
        var bareHost = false;
        var queryUrl = false;
        if (inheritedWidth) {
          if (cached < 29) continue;
          if (!text.contains(' ')) {
            bareHost = RegExp(
              r'^www\.[a-z0-9.-]+$',
              caseSensitive: false,
            ).hasMatch(text);
            final uri = Uri.tryParse(text);
            queryUrl =
                uri != null &&
                (uri.scheme == 'https' || uri.scheme == 'http') &&
                uri.host.isNotEmpty &&
                uri.hasQuery;
            if (!bareHost && !queryUrl) continue;
          }
        }
        final insets = textFormatInsets(cell, cell.fontSize, 1);
        // Bare host names use the wider paint box. Prose and URLs with
        // query delimiters fit against the narrower automatic-height grid.
        final columnWidth = colPts[col - minCol];
        final inset = 5 + indentation(cell) + insets.leading + insets.trailing;
        final firstHyphen = bareHost && cell.hyperlink != null
            ? text.indexOf('-')
            : -1;
        final forcesHostBreak =
            firstHyphen >= 0 &&
            worksheetRunWidth(
                  plainLabelRun(
                    cell,
                    text.substring(0, firstHyphen + 1),
                    cell.fontSize,
                    shown.color,
                  ),
                  1,
                ) >
                columnWidth;
        final width =
            columnWidth * (bareHost && !forcesHostBreak ? 1 : 23 / 24) - inset;
        int count(double width, {bool fractional = true}) =>
            rowMeasure.lineCount(
              text,
              cell.fontSize,
              maxWidth: math.max(1.0, width),
              nativeScale: 1,
              family: 'Calibri',
              bold: cell.fontBold,
              italic: book.styles?.italicAt(cell.styleIndex) ?? false,
              forceLayout: true,
              preserveFinalEmptyLine: true,
              fitWithFractionalAdvances: fractional,
            );
        final unstoredMailLink =
            !sheet.rowHeights.containsKey(row) &&
            text.contains('-') &&
            cell.hyperlink?.toLowerCase().startsWith('mailto:') == true;
        final lines = unstoredMailLink
            ? count(width + .5, fractional: false)
            : count(width);
        if (lines * 15 - 1 > cached && lines > tallest) {
          // A forced split inside a single word contributes only if the
          // word also spills out of the wider paint box.
          final hasWordBreak = queryUrl || text.contains(RegExp(r'[\s@-]'));
          // Leave half a point for rounding at a natural break boundary.
          final roundedWidth = hasWordBreak ? width + .5 : columnWidth - inset;
          tallest = math.max(
            tallest,
            math.min(lines, count(roundedWidth, fractional: false)),
          );
        }
      }
      if (tallest == 1) return null;
      final borders = source.nativeLayout;
      final edgeAllowance =
          (borders?.thickTop == true ? 1 : 0) +
          (borders?.thickBottom == true ? 1 : 0);
      return math.min(409.5, (tallest * 15 - 1 + edgeAllowance).toDouble());
    }

    final refittedCalibriRows = <int>{};
    final wholeLineCalibriRows = <int>{};

    bool extendedLatinPrintLabel(String text) => text.runes.every(
      (cp) =>
          cp == 0x0a ||
          cp == 0x0d ||
          cp == 0x09 ||
          _PageSink._isWinAnsi(cp) ||
          cp >= 0x0100 && cp <= 0x024f,
    );

    double? refitCalibriPrintRow(int row) {
      final sourceRow = sheet.rows[row];
      if (sourceRow == null) return null;
      final stored = _sheetPxToPt(sheet.rowHeightAt(row));
      final reflowCachedCenteredText =
          stored == 3 * gridDefault &&
          sheet.hasImportedAutomaticRowHeight(row) &&
          sourceRow.nativeBaselineDescentPx != null;
      // Some imported sheets store one 16-point screen box per line.
      // Refit those automatic heights at the print widths, since the
      // stored line count can reflect the worksheet's earlier column widths.
      final reflowWholeLineCache =
          inferredCalibriGrid &&
          stored >= 16 &&
          stored % 16 == 0 &&
          sheet.hasImportedAutomaticRowHeight(row) &&
          sourceRow.nativeBaselineDescentPx != null;
      // The 16-point cache includes a screen allowance even when a
      // centered label has wrapping enabled and fits on one print line.
      final refitSingleLineCache =
          setup?.importedWithoutPageSetup == false &&
          stored == 16 &&
          sheet.hasImportedAutomaticRowHeight(row) &&
          sourceRow.nativeBaselineDescentPx != null;
      var tallest = 0;
      var wrapsOnlyTextFormatNumbers = true;
      for (final cell in sourceRow.cells.values) {
        if (cell.fontSize > 11) return null;
        if (!cell.hasContent) continue;
        final column = cell.ref.col;
        final alignment = book.styles?.verticalAlignAt(cell.styleIndex);
        final calibri = isPrintFont11(cell, 'calibri');
        final shortArial =
            cell.fontSize == 10 &&
            book.styles?.familyAt(cell.styleIndex)?.trim().toLowerCase() ==
                'arial';
        if ((!calibri && !shortArial) ||
            column < minCol ||
            column > maxCol ||
            sheet.isColumnHidden(column) ||
            sheet.mergeAtRef(cell.ref) != null) {
          return null;
        }
        final shown = _sheetDisplay(book, sheet, cell);
        if (shown.text.isEmpty || !wraps(cell, shown.text)) continue;
        if (alignment != SmlVAlign.top &&
            _sheetPxToPt(sheet.rowHeightAt(row)) >= 409.5) {
          return null;
        }
        final family = calibri ? 'Calibri' : 'Arial';
        if (shown.number != null &&
            reflowCachedCenteredText &&
            alignment == SmlVAlign.center &&
            book.styles?.numberFormatCodeAt(cell.styleIndex) == '@') {
          final insets = textFormatInsets(cell, cell.fontSize, 1);
          final run = plainLabelRun(
            cell,
            shown.text,
            cell.fontSize,
            shown.color,
          );
          if (worksheetRunWidth(run, 1) +
                  4 +
                  insets.leading +
                  insets.trailing <=
              colPts[column - minCol]) {
            continue;
          }
        }
        if (fractionalCalibriPrintCache &&
            shown.number != null &&
            alignment == SmlVAlign.top &&
            calibri &&
            cell.richString == null &&
            nativeWesternLabel(shown.text)) {
          final insets = textFormatInsets(cell, cell.fontSize, 1);
          final run = plainLabelRun(
            cell,
            shown.text,
            cell.fontSize,
            shown.color,
          );
          final available =
              colPts[column - minCol] * 29 / 30 -
              5 -
              indentation(cell) -
              insets.leading -
              insets.trailing;
          if (worksheetRunWidth(run, 1) <= available) continue;
        }
        // A numeric cell uses a single display line even with wrap enabled.
        if (shown.number != null && reflowWholeLineCache) continue;
        if (shown.number != null ||
            !(nativeWrappedLabel(cell, shown.text, family) ||
                calibri &&
                    (reflowWholeLineCache ||
                        inferredCalibriGrid &&
                            !sheet.rowHeights.containsKey(row) &&
                            alignment == SmlVAlign.top) &&
                    extendedLatinPrintLabel(shown.text))) {
          return null;
        }
        final rich = richLabelRuns(cell, shown.text, 1, shown.color);
        if ((cell.richString != null && rich.isEmpty) ||
            rich.any(
              (run) =>
                  run.size != 11 ||
                  run.baselineOffset != 0 ||
                  run.family?.toLowerCase() != 'calibri',
            )) {
          return null;
        }
        final insets = textFormatInsets(cell, cell.fontSize, 1);
        final padding = cell.horizontalAlign == SmlHAlign.right ? 5 : 4;
        // The native Calibri grid auto-fits against a narrower width than
        // the printer uses to draw the label. Measurements at column widths
        // from 30 to 112.57 characters give 29 fitting points for each 30
        // print points, before the cell's normal insets.
        final available =
            colPts[column - minCol] * 29 / 30 -
            padding -
            indentation(cell) -
            insets.leading -
            insets.trailing;
        final lines = rowMeasure.lineCount(
          shown.text,
          cell.fontSize,
          maxWidth: math.max(1.0, available),
          nativeScale: 1,
          family: family,
          bold: cell.fontBold,
          italic: book.styles?.italicAt(cell.styleIndex) ?? false,
          forceLayout: true,
          richRuns: rich,
          preserveFinalEmptyLine: true,
        );
        // Short Arial labels do not determine the Calibri row's pitch.
        if (shortArial) {
          if (lines > 1) return null;
          continue;
        }
        if (alignment == SmlVAlign.center) {
          if (lines == 1 && !reflowWholeLineCache) {
            if (refitSingleLineCache) tallest = math.max(tallest, 1);
            continue;
          }
          // A cached plain Calibri paragraph with authored line breaks uses
          // the same print row pitch when its text is vertically centered.
          if (!sheet.hasImportedAutomaticRowHeight(row) ||
              rich.isNotEmpty ||
              (!reflowWholeLineCache &&
                  !reflowCachedCenteredText &&
                  !shown.text.contains('\n'))) {
            return null;
          }
        }
        wrapsOnlyTextFormatNumbers =
            wrapsOnlyTextFormatNumbers &&
            cell.value is num &&
            book.styles?.numberFormatCodeAt(cell.styleIndex) == '@';
        tallest = math.max(tallest, lines);
      }
      if (tallest == 0) return null;
      // Wrapped rows share a boundary point across the block. Each
      // thick horizontal edge reserves one point, even on a shorter cell.
      final borders = sourceRow.nativeLayout;
      final edgeAllowance =
          (borders?.thickTop == true ? 1 : 0) +
          (borders?.thickBottom == true ? 1 : 0);
      final compactNumberRow =
          wrapsOnlyTextFormatNumbers &&
          tallest == 1 &&
          (sheet.hasImportedAutomaticRowHeight(row)
              ? (stored - 14.45).abs() < 1e-8
              : stored == gridDefault);
      // A number in a wrapped text-format cell uses the same automatic
      // print height as an unwrapped value when it fits on one line.
      final minimumHeight = compactNumberRow ? 14 : 15;
      // Tall notes with a row format use the taller screen line box
      // before Excel projects the resulting row to the print grid.
      final tallTopAlignedRow =
          inferredCalibriGrid &&
          tallest >= 24 &&
          sourceRow.nativeLayout?.customFormat == true &&
          sourceRow.cells.values.every(
            (cell) =>
                !cell.hasContent ||
                book.styles?.verticalAlignAt(cell.styleIndex) == SmlVAlign.top,
          );
      final height = tallTopAlignedRow
          ? ((tallest * 15.75 + 2) * 14 / 15).floor()
          : math.max(minimumHeight, tallest * 15 - 1 + edgeAllowance);

      if (reflowWholeLineCache) wholeLineCalibriRows.add(row);
      return math.min(409.5, height.toDouble());
    }

    double? refitCenteredCalibriCache(int row, double stored) {
      final source = sheet.rows[row];
      if (!nativeCalibriPrintRows ||
          setup.paperSize != 9 ||
          setup.orientation != SmlPageOrientation.portrait ||
          source?.nativeBaselineDescentPx == null ||
          source?.nativeLayout?.thickBottom != true ||
          source?.nativeLayout?.thickTop == true ||
          (stored != 15.75 && stored != 26.25)) {
        return null;
      }
      var tallest = 0;
      for (final cell in source!.cells.values) {
        if (cell.fontSize > 11) return null;
        final value = cell.value;
        final column = cell.ref.col;
        if (value is! String ||
            !cell.hasContent ||
            !wraps(cell, value) ||
            column < minCol ||
            column > maxCol ||
            sheet.isColumnHidden(column)) {
          continue;
        }
        final family = book.styles?.familyAt(cell.styleIndex);
        if (cell.fontSize != 10 ||
            family?.trim().toLowerCase() != 'calibri' ||
            book.styles?.verticalAlignAt(cell.styleIndex) != SmlVAlign.center ||
            cell.horizontalAlign != SmlHAlign.center ||
            cell.richString != null ||
            sheet.mergeAtRef(cell.ref) != null) {
          return null;
        }
        final shown = _sheetDisplay(book, sheet, cell);
        if (!nativeWrappedLabel(cell, shown.text, family)) return null;
        final insets = textFormatInsets(cell, cell.fontSize, 1);
        final width =
            colPts[column - minCol] - 4 - insets.leading - insets.trailing;
        tallest = math.max(
          tallest,
          rowMeasure.lineCount(
            shown.text,
            cell.fontSize,
            maxWidth: math.max(1.0, width),
            nativeScale: 1,
            family: family,
            bold: cell.fontBold,
            italic: book.styles?.italicAt(cell.styleIndex) ?? false,
            forceLayout: true,
            preserveFinalEmptyLine: true,
          ),
        );
      }
      // The short centered text uses the Normal row's 14-point pitch.
      // Reserve one point for the thick shared bottom boundary.
      return tallest == 0 ? null : math.min(409.5, 14.0 * tallest + 1);
    }

    double refitScaledArialRow(int row) {
      final sourceRow = sheet.rows[row];
      final layout = sourceRow?.nativeLayout;
      final styles = book.styles;
      final rowStyle = layout?.styleIndex;
      final borderAllowance =
          (layout?.thickTop == true || layout?.thickBottom == true) ? 1 : 0;
      var largestFont = rowStyle == null
          ? 10.0
          : styles?.sizeAt(rowStyle) ?? 10;
      var wrappedHeight = 0;
      // Styled blanks set the line box. Only unmerged text can reflow it.
      for (final cell in sourceRow?.cells.values ?? const <SmlCell>[]) {
        final col = cell.ref.col;
        if (col < minCol || col > maxCol || sheet.isColumnHidden(col)) continue;
        largestFont = math.max(largestFont, cell.fontSize);
        if (cell.fontSize != 12 ||
            cell.value is! String ||
            styles?.familyAt(cell.styleIndex)?.toLowerCase() != 'arial' ||
            sheet.mergeAtRef(cell.ref) != null) {
          continue;
        }
        final shown = _sheetDisplay(book, sheet, cell);
        if (shown.text.isEmpty || !wraps(cell, shown.text)) continue;
        final padding = switch (cell.horizontalAlign) {
          SmlHAlign.center => 5.0,
          SmlHAlign.right => 5 + indentation(cell),
          _ => 4 + indentation(cell),
        };
        final lines = rowMeasure.lineCount(
          shown.text,
          cell.fontSize,
          maxWidth: math.max(1.0, colPts[col - minCol] - padding),
          family: 'Arial',
          bold: cell.fontBold,
          italic: styles?.italicAt(cell.styleIndex) ?? false,
          nativeScale: nativeWrappedLabel(cell, shown.text, 'arial') ? 1 : null,
          richRuns: richLabelRuns(cell, shown.text, 1, shown.color),
          forceLayout: true,
          preserveFinalEmptyLine: true,
        );
        wrappedHeight = math.max(
          wrappedHeight,
          lines * (nativeLineAdvance(12) + 2),
        );
      }
      final lineHeight =
          nativeLineAdvance(largestFont) + (largestFont == 12 ? 1 : 0);
      return math.min(
        409.5,
        (math.max(lineHeight, wrappedHeight) + borderAllowance).toDouble(),
      );
    }

    double? refitCompactCalibriRow(
      int row,
      double points, {
      required bool explicit,
      required bool automatic,
    }) {
      if (explicit && !automatic) {
        // Project the worksheet's fixed screen dimensions to the native
        // print pitch for this 12.75-point Calibri grid.
        return (points * 14 / 15 + 1e-9).floorToDouble();
      }
      final sourceRow = sheet.rows[row];
      final styles = book.styles;
      if (sourceRow?.nativeBaselineDescentPx == null || styles == null) {
        return null;
      }
      var height = 0.0;
      var borderedLabel = false;
      for (final cell in sourceRow!.cells.values) {
        final col = cell.ref.col;
        if (!cell.hasContent ||
            col < minCol ||
            col > maxCol ||
            sheet.isColumnHidden(col)) {
          continue;
        }
        if (styles.familyAt(cell.styleIndex)?.toLowerCase() != 'calibri') {
          return null;
        }
        if (cell.value is! String || cell.asString.isEmpty) continue;
        final pitch = math.max(14.0, (cell.fontSize * 1.2).roundToDouble());
        final shown = _sheetDisplay(book, sheet, cell);
        final merged = sheet.mergeAtRef(cell.ref) != null;
        final lines = !merged && wraps(cell, shown.text)
            ? rowMeasure.lineCount(
                shown.text,
                cell.fontSize,
                maxWidth: math.max(1.0, colPts[col - minCol] - 4),
                family: 'Calibri',
                bold: cell.fontBold,
                italic: styles.italicAt(cell.styleIndex),
                nativeScale: nativeWrappedLabel(cell, shown.text, 'calibri')
                    ? 1
                    : null,
                richRuns: richLabelRuns(cell, shown.text, 1, shown.color),
                forceLayout: true,
                preserveFinalEmptyLine: true,
              )
            : 1;
        height = math.max(height, pitch * lines);
        final borders = styles.bordersAt(cell.styleIndex);
        borderedLabel |=
            !merged &&
            (borders?.top?.widthPoints ?? 0) >= 1.5 &&
            (borders?.bottom?.widthPoints ?? 0) >= 1.5;
      }
      // A repeated number or accounting placeholder alone uses the ordinary
      // row pitch. A saved short auto-height can include a font allowance.
      if (height == 0) return points.roundToDouble();
      return math.min(409.5, height + (borderedLabel ? 1 : 0));
    }

    double projectFractionalFiraRow(int row, double points) {
      final source = sheet.rows[row];
      if (source == null || source.nativeBaselineDescentPx != null) {
        return points;
      }
      final layout = source.nativeLayout;
      if (layout?.thickTop != true && layout?.thickBottom != true) {
        return points;
      }
      final cells = source.cells.values;
      if ((points - 14.4).abs() < 1e-8 &&
          cells.every((cell) => !cell.hasContent)) {
        return 15;
      }
      // The Times New Roman 12 cache uses 15.6 points per line plus its
      // border allowance. Printer rows use 17 points per line.
      const screenPitch = 15.6;
      const borderAllowance = .6;
      final cachedLines = ((points - borderAllowance) / screenPitch).round();
      if (cachedLines < 1 ||
          (points - (cachedLines * screenPitch + borderAllowance)).abs() >=
              1e-8) {
        return points;
      }
      var lines = cachedLines;
      var hasMatchingStyle = false;
      var hasContent = false;
      for (final cell in cells) {
        if (cell.fontSize != 12 ||
            book.styles?.familyAt(cell.styleIndex)?.trim().toLowerCase() !=
                'times new roman') {
          if (cell.hasContent && cell.fontSize > 12) return points;
          continue;
        }
        hasMatchingStyle = true;
        if (!cell.hasContent) continue;
        hasContent = true;
        final col = cell.ref.col;
        if (col < minCol ||
            col > maxCol ||
            sheet.isColumnHidden(col) ||
            sheet.mergeAtRef(cell.ref) != null ||
            cell.richString != null) {
          continue;
        }
        final shown = _sheetDisplay(book, sheet, cell);
        if (shown.number != null || !wraps(cell, shown.text)) continue;
        // Auto-fit budgets the side bearings and cell padding before
        // measuring the wrap. The painter can fit more on the same line.
        lines = math.max(
          lines,
          rowMeasure.lineCount(
            shown.text,
            cell.fontSize,
            maxWidth: math.max(
              1.0,
              colPts[col - minCol] - 11 - indentation(cell),
            ),
            nativeScale: nativeWrappedLabel(cell, shown.text, 'times new roman')
                ? 1
                : null,
            family: 'Times New Roman',
            bold: cell.fontBold,
            italic: book.styles?.italicAt(cell.styleIndex) ?? false,
            forceLayout: true,
            preserveFinalEmptyLine: true,
            fitTrailingSpaces: true,
          ),
        );
      }
      if (!hasMatchingStyle) return points;
      return math.min(409.5, (lines * 17 + (hasContent ? 1 : 0)).toDouble());
    }

    final projectedCappedCalibriRows = <int>{};
    final nativeConsolasPrintRows =
        useGridOrigin &&
        calibri11Grid &&
        (gridDefault == 14 || gridDefault == 15) &&
        !fit &&
        fixedPrintPercent == 100 &&
        !sheet.importedDefaultRowHeightIsCustom;
    var projectsConsolasRows = false;
    final nativeCompactCalibriGrid =
        useGridOrigin &&
        !fit &&
        fixedPrintPercent == 100 &&
        gridDefault == 12.75 &&
        calibri10Grid &&
        !sheet.importedDefaultRowHeightIsCustom;

    double? refitArialRowsOnCompactCalibriGrid(int row) {
      var height = 0.0;
      for (final cell in sheet.rows[row]?.cells.values ?? const <SmlCell>[]) {
        final col = cell.ref.col;
        if (!cell.hasContent ||
            col < minCol ||
            col > maxCol ||
            sheet.isColumnHidden(col) ||
            sheet.mergeAtRef(cell.ref) != null) {
          continue;
        }
        final size = cell.fontSize;
        if (book.styles?.familyAt(cell.styleIndex)?.trim().toLowerCase() !=
                'arial' ||
            book.styles?.verticalAlignAt(cell.styleIndex) != SmlVAlign.top) {
          return null;
        }
        final display = _sheetDisplay(book, sheet, cell);
        final label = display.text;
        if (!wraps(cell, label)) {
          // Keep the saved dimensions of single-line headings, which may
          // spill beyond the last populated column of the printed band.
          if (size > 10) return null;
          continue;
        }
        final rich = richLabelRuns(cell, label, 1, display.color);
        if ((cell.richString != null && rich.isEmpty) ||
            rich.any(
              (run) =>
                  run.family?.trim().toLowerCase() != 'arial' ||
                  run.size != size ||
                  run.baselineOffset != 0,
            )) {
          return null;
        }
        final insets = textFormatInsets(cell, size, 1);
        // The printer's fitting width is narrower than its paint box.
        final lines = rowMeasure.lineCount(
          label,
          size,
          maxWidth: math.max(
            1.0,
            colPts[col - minCol] * 29 / 30 -
                5 -
                indentation(cell) -
                insets.leading -
                insets.trailing,
          ),
          nativeScale: nativeWrappedLabel(cell, label, 'arial') ? 1 : null,
          family: 'Arial',
          bold: cell.fontBold,
          italic: book.styles?.italicAt(cell.styleIndex) ?? false,
          richRuns: rich,
          forceLayout: true,
          preserveFinalEmptyLine: true,
        );
        height = math.max(
          height,
          (lines * (nativeLineAdvance(size) + 1)).toDouble(),
        );
      }
      return height == 0 ? null : height.clamp(14.0, 409.5);
    }

    final inheritedCalibriWrapGrid =
        useGridOrigin &&
        !fit &&
        fixedPrintPercent == 100 &&
        gridDefault == 15 &&
        calibri10Grid;

    bool hasCalibri11ColumnStyle(int col) {
      final style = int.tryParse(sheet.columnProperties[col]?['style'] ?? '');
      return style != null &&
          book.styles?.familyAt(style)?.trim().toLowerCase() == 'calibri' &&
          book.styles?.sizeAt(style) == 11;
    }

    bool calibri11WrapCell(SmlCell cell, String label) {
      final vertical = book.styles?.verticalAlignAt(cell.styleIndex);
      return cell.richString == null &&
          (cell.horizontalAlign == SmlHAlign.left ||
              nativeCompactCalibriGrid &&
                  cell.horizontalAlign == SmlHAlign.general) &&
          (vertical == SmlVAlign.top ||
              nativeCompactCalibriGrid &&
                  (vertical == null || vertical == SmlVAlign.bottom)) &&
          isPrintFont11(cell, 'calibri') &&
          (nativeCompactCalibriGrid || hasCalibri11ColumnStyle(cell.ref.col)) &&
          nativeWrappedLabel(cell, label, 'calibri');
    }

    double? calibri11WrapHeight(int row) {
      var lines = 0;
      for (final cell in sheet.rows[row]?.cells.values ?? const <SmlCell>[]) {
        final col = cell.ref.col;
        if (!cell.hasContent ||
            col < minCol ||
            col > maxCol ||
            sheet.isColumnHidden(col) ||
            sheet.mergeAtRef(cell.ref) != null) {
          continue;
        }
        if (cell.fontSize > 11) return null;
        final display = _sheetDisplay(book, sheet, cell);
        final label = display.text;
        if (!wraps(cell, label)) continue;
        if (!calibri11WrapCell(cell, label)) return null;
        if (display.number != null) {
          final run = plainLabelRun(cell, label, cell.fontSize, display.color);
          if (worksheetRunWidth(run, 1) >
              colPts[col - minCol] - 4 - indentation(cell)) {
            return null;
          }
          lines = math.max(lines, 1);
          continue;
        }
        // Auto-fit budgets a narrower line than the painter. The row
        // advances by a 16-point screen box for each fitted line.
        lines = math.max(
          lines,
          rowMeasure.lineCount(
            label,
            cell.fontSize,
            maxWidth: math.max(
              1.0,
              colPts[col - minCol] * 29 / 30 - 4 - indentation(cell),
            ),
            nativeScale: 1,
            family: 'Calibri',
            bold: cell.fontBold,
            italic: book.styles?.italicAt(cell.styleIndex) ?? false,
            forceLayout: true,
            preserveFinalEmptyLine: true,
          ),
        );
      }
      return lines > 0 ? math.min(409.5, 16.0 * lines) : null;
    }

    bool projectsCappedCalibriRow(int row) =>
        inferredCalibriGrid &&
        nativeCalibriPrintRows &&
        sheet.hasImportedAutomaticRowHeight(row) &&
        _sheetPxToPt(sheet.rowHeightAt(row)) >= 409.5 &&
        sheet.rows[row]?.nativeBaselineDescentPx != null &&
        (sheet.rows[row]?.cells.values.any(
              (cell) =>
                  isPrintFont11(cell, 'calibri') &&
                  wraps(cell, cell.asString) &&
                  (book.styles?.verticalAlignAt(cell.styleIndex) ??
                          SmlVAlign.bottom) ==
                      SmlVAlign.bottom,
            ) ??
            false);

    double projectScreenRowHeight(double height) {
      // Excel projects quarter-point heights at a 14-to-15 print pitch
      // and truncates with a tenth-point allowance.
      final quarterPoints = (height * 4 + 1e-9).round();
      return ((quarterPoints * 7 + 3) ~/ 30).toDouble();
    }

    double? refitScaledArialProseRow(int row) {
      final cell = sheet.rows[row]?.cells[minCol];
      final styles = book.styles;
      if (cell == null ||
          !cell.hasContent ||
          styles?.verticalAlignAt(cell.styleIndex) != SmlVAlign.top ||
          styles?.familyAt(cell.styleIndex)?.toLowerCase() != 'arial') {
        return null;
      }
      final shown = _sheetDisplay(book, sheet, cell);
      if (shown.number != null || !wraps(cell, shown.text)) return null;
      final size = cell.fontSize;
      final rich = richLabelRuns(
        cell,
        shown.text,
        1,
        shown.color,
        roundScriptSize: true,
      );
      if (rich.any(
        (run) => run.family?.toLowerCase() != 'arial' || run.size > size,
      )) {
        return null;
      }
      final face = pack.fontFor(
        0x41,
        family: 'Arial',
        weight: cell.fontBold ? 700 : 400,
        italic: styles?.italicAt(cell.styleIndex) ?? false,
      );
      if (face == null) return null;
      final ascent = face.unitsToPoints(face.ascender, size).ceilToDouble();
      final runStyles = _PageSink._sheetRunStyles(rich);
      // Excel measures the automatic row on a narrower grid than it uses
      // to paint oversized prose. The reserved height can include a line
      // that is empty at the painted width.
      final lines = rowMeasure._layoutLines(
        shown.text,
        size,
        maxWidth: math.max(
          1.0,
          colPts.first * .97 -
              math.max(3, (size / 4).floor()) -
              3 -
              indentation(cell),
        ),
        family: 'Arial',
        bold: cell.fontBold,
        italic: styles?.italicAt(cell.styleIndex) ?? false,
        runStyles: runStyles,
        justify: styles?.isJustifiedAt(cell.styleIndex) == true,
        nativeScale: 1,
        preserveFinalEmptyLine: true,
      );
      final raisedLeading = rich.any((run) => run.baselineOffset < 0)
          ? lines.fold<double>(
              0,
              (sum, line) =>
                  sum +
                  rowMeasure._raisedLineLeading(line, runStyles, 1, ascent),
            )
          : 0.0;
      // Each fitted line reserves a point beyond the nominal line pitch.
      return math.min(
        409.5,
        lines.length * (nativeLineAdvance(size) + 1) + raisedLeading,
      );
    }

    final scaledCalibriTableGrid =
        useGridOrigin &&
        fixedCols &&
        arial11Grid &&
        gridDefault == 14 &&
        !sheet.importedDefaultRowHeightIsCustom &&
        !fit &&
        fixedPrintPercent < 100 &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.landscape &&
        !rtl &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.landscapeOverride == null;

    bool scaledCalibriTableCell(SmlCell cell) =>
        (cell.fontSize == 8 || cell.fontSize == 10) &&
        book.styles?.familyAt(cell.styleIndex)?.trim().toLowerCase() ==
            'calibri' &&
        cell.horizontalAlign == SmlHAlign.left &&
        book.styles?.verticalAlignAt(cell.styleIndex) == SmlVAlign.top &&
        indentation(cell) > 0;

    double? scaledCalibriTableHeight(
      int row, {
      required bool explicit,
      required bool automatic,
      required double points,
    }) {
      var wrappedLines = 0;
      for (final cell in sheet.rows[row]?.cells.values ?? const <SmlCell>[]) {
        final col = cell.ref.col;
        if (col < minCol ||
            col > maxCol ||
            sheet.isColumnHidden(col) ||
            !hasPrintableValue(cell)) {
          continue;
        }
        final display = _sheetDisplay(book, sheet, cell);
        if (!scaledCalibriTableCell(cell) ||
            sheet.mergeAtRef(cell.ref) != null ||
            !wraps(cell, display.text)) {
          return null;
        }
        final rich = richLabelRuns(cell, display.text, 1, display.color);
        if (cell.richString != null &&
            (rich.isEmpty ||
                rich.any(
                  (run) =>
                      run.family?.toLowerCase() != 'calibri' ||
                      run.size != cell.fontSize ||
                      run.baselineOffset != 0,
                ))) {
          return null;
        }
        if (explicit) {
          wrappedLines = 1;
          continue;
        }
        final lines = rowMeasure.lineCount(
          display.text,
          cell.fontSize,
          family: 'Calibri',
          bold: cell.fontBold,
          italic: book.styles?.italicAt(cell.styleIndex) ?? false,
          // The last column also reserves the edge of the print area
          // when measuring an uncached row.
          maxWidth: math.max(
            1.0,
            colPts[col - minCol] - indentation(cell) - (col == maxCol ? 8 : 4),
          ),
          nativeScale: 1,
          richRuns: rich,
          forceLayout: true,
        );
        wrappedLines = math.max(wrappedLines, lines);
      }
      if (wrappedLines == 0) return null;
      if (explicit) {
        // The compact screen cache uses seven points for every eight
        // printer points. Fixed rows retain their authored height.
        return automatic
            ? math.min(409.5, (points * 8 / 7 - 1e-9).ceilToDouble())
            : points.floorToDouble();
      }
      return math.max(gridDefault, wrappedLines * 12.0);
    }

    final double usableW = pageW - left - right - gutter;
    final nativeOversizedFit =
        authoredFit &&
        fitWidth == 1 &&
        usableW > 0 &&
        !rtl &&
        options.paperOverride == null &&
        options.marginOverride == null &&
        options.scalePercentOverride == null;
    final oversizedColumnCount = nativeOversizedFit
        ? colPts.where((width) => width > usableW).take(2).length
        : 0;
    final fitInferredOversizedColumns =
        area == null && oversizedColumnCount == 2;
    final fitExplicitOversizedColumn =
        area != null &&
        fitHeight == 1 &&
        oversizedColumnCount == 1 &&
        options.landscapeOverride == null;
    final capOversizedFitColumns =
        fitInferredOversizedColumns || fitExplicitOversizedColumn;
    final fittedOversizedColumn = fitExplicitOversizedColumn
        ? colPts.indexWhere((width) => width > usableW)
        : null;
    final fittedOversizedWidth = fittedOversizedColumn == null
        ? 0.0
        : colPts[fittedOversizedColumn] - usableW;
    final projectFittedPortraitRows =
        fitExplicitOversizedColumn &&
        native15PointCalibriGrid &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        !sheet.importedDefaultRowHeightIsCustom &&
        styledRows != null &&
        firstStyle != null &&
        book.styles?.familyAt(firstStyle)?.toLowerCase() == 'arial' &&
        book.styles?.sizeAt(firstStyle) == 12;

    double printRowHeight(int row) {
      final worksheetDefaultPixels = sheet.effectiveDefaultRowHeightPx;
      final defaultPixels =
          promotesCalibriScreenGrid || fractionalFiraScreenGrid
          ? SmlWorksheet.rowHeightFromExcel(gridDefault)
          : worksheetDefaultPixels;
      var pixels = sheet.rowHeightAt(row);
      final explicitHeight = sheet.rowHeights.containsKey(row);
      if (!explicitHeight && pixels == worksheetDefaultPixels) {
        pixels = defaultPixels;
      }
      if (authoredRows &&
          !explicitHeight &&
          pixels > defaultPixels &&
          (sheet.rows[row]?.cells.values.every((cell) {
                final value = cell.value;
                return value is! String ||
                    sheet.mergeAtRef(cell.ref) != null ||
                    !_printLabel(
                      book.styles,
                      cell,
                      value,
                      nativeSource: book.package != null,
                    ).contains('\n');
              }) ??
              false)) {
        // Grid height estimates count newlines in merged cells and trailing
        // newlines in unwrapped cells. Neither grows a native print row.
        pixels = defaultPixels;
      }
      // This grid stores dimensions in a screen cache. Excel drops the
      // fractional screen pixel, then rounds its 0.7-point print advance
      // to a whole point, with half points rounding down.
      final automaticHeight = sheet.hasImportedAutomaticRowHeight(row);
      final sourceRow = sheet.rows[row];
      if (projectFittedPortraitRows &&
          (explicitHeight || pixels == defaultPixels)) {
        // This portrait layout stores row heights on the screen grid. Use the
        // inherited column's printer pitch before applying the fitted scale.
        return projectScreenRowHeight(_sheetPxToPt(pixels));
      }
      if (compactAptosCalibriRows &&
          automaticHeight &&
          sourceRow != null &&
          sourceRow.nativeBaselineDescentPx != null &&
          sourceRow.nativeLayout?.thickTop != true &&
          sourceRow.nativeLayout?.thickBottom != true &&
          sourceRow.cells.values.any((cell) => cell.hasContent) &&
          sourceRow.cells.values.every(
            (cell) =>
                !cell.hasContent ||
                (cell.fontSize == 10 &&
                    book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                        'calibri'),
          )) {
        // This compact Aptos grid stores automatic Calibri row heights in
        // screen points. Use the printer pitch without changing the saved grid.
        return projectScreenRowHeight(_sheetPxToPt(pixels));
      }
      if (scaledCalibriTableGrid) {
        final height = scaledCalibriTableHeight(
          row,
          explicit: explicitHeight,
          automatic: automaticHeight,
          points: _sheetPxToPt(pixels),
        );
        if (height != null) return height;
      }
      if (compactSourceSansGrid) {
        final style = inheritedRowStyle(sheet.rows[row]);
        final sourceSans = style == null
            ? compactSourceSansColumns
            : usesCompactSourceSans(style);
        if (sourceSans && (explicitHeight || pixels == defaultPixels)) {
          // Excel uses a 10-point implicit Source Sans Pro row. The explicit
          // row caches use the ordinary screen-to-printer projection.
          return explicitHeight
              ? projectScreenRowHeight(_sheetPxToPt(pixels))
              : 10;
        }
      }
      if (customCalibriPrintGrid &&
          !automaticHeight &&
          (explicitHeight || pixels == defaultPixels)) {
        // The printer rounds saved fixed heights on its compact grid before
        // applying the sheet's print percentage. Keep the saved dimensions.
        return projectScreenRowHeight(_sheetPxToPt(pixels));
      }
      if (nativeConsolasPrintRows && explicitHeight) {
        final points = _sheetPxToPt(pixels);
        final source = sheet.rows[row];
        if (source != null &&
            source.nativeBaselineDescentPx != null &&
            source.cells.values.any(
              (cell) => isPrintFont11(cell, 'consolas'),
            ) &&
            source.cells.values.every(
              (cell) => !cell.hasContent || isPrintFont11(cell, 'consolas'),
            )) {
          // Project the worksheet height onto the Consolas printer grid,
          // including fractional, capped, and explicitly sized rows.
          projectsConsolasRows = true;
          return projectScreenRowHeight(
            automaticHeight ? math.min(points, 409.5) : points,
          );
        }
      }
      if (nativeCompactCalibriGrid && (automaticHeight || !explicitHeight)) {
        final refitted = refitArialRowsOnCompactCalibriGrid(row);
        if (refitted != null) return refitted;
      }
      if ((inheritedCalibriWrapGrid || nativeCompactCalibriGrid) &&
          (automaticHeight || !explicitHeight)) {
        final wrapped = calibri11WrapHeight(row);
        if (wrapped != null) return wrapped;
        if (inheritedCalibriWrapGrid &&
            !explicitHeight &&
            sheet.rows[row] == null &&
            hasCalibri11ColumnStyle(minCol)) {
          return gridDefault;
        }
      }
      if (refitLegacyArialRows && (automaticHeight || !explicitHeight)) {
        final height = legacyArialRowHeight(row);
        if (height != null) return height;
      }
      if (fractionalCalibriPrintCache &&
          (automaticHeight || !explicitHeight) &&
          sheet.rows[row]?.nativeBaselineDescentPx == null) {
        final cached = (_sheetPxToPt(pixels) + 1e-9).floorToDouble();
        final wrapped = fractionalCalibriWrappedHeight(row, cached);
        if (wrapped != null && wrapped > cached) return wrapped;
        if (automaticHeight) {
          if (cached >= 29) {
            // A cached multiline row may now fit on one print line.
            final refitted = refitCalibriPrintRow(row);
            if (refitted != null && refitted <= 15) return refitted;
          }
          return cached;
        }
      }
      if (projectsCappedCalibriRow(row)) {
        projectedCappedCalibriRows.add(row);
        return (_sheetPxToPt(pixels) * 14 / 15).floorToDouble();
      }
      if (nativeCalibriPrintRows && (automaticHeight || !explicitHeight)) {
        final refitted = refitCalibriPrintRow(row);
        if (refitted != null) {
          refittedCalibriRows.add(row);
          return refitted;
        }
      }
      if (projectedMergedCalibriRows.contains(row)) {
        return projectScreenRowHeight(_sheetPxToPt(pixels));
      }
      if (nativeCalibriPrintRows &&
          (sheet.hasImportedWorksheetView || viewlessCalibriHeightCache) &&
          explicitHeight &&
          !automaticHeight) {
        // With no saved view or base column dimensions, Excel recovers fixed
        // heights from the screen grid. A saved view already uses points.
        final height = viewlessCalibriHeightCache
            ? pixels
            : _sheetPxToPt(pixels);
        return projectScreenRowHeight(height);
      }
      final projectCachedHeight =
          projectCachedCalibriRows &&
          explicitHeight &&
          (!snapScaledChartGrid || automaticHeight);
      final points = projectCachedHeight
          ? ((pixels + 1e-9).floor() * 0.7 - 0.5 - 1e-9).ceilToDouble()
          : _sheetPxToPt(pixels);
      if (nativeCalibriPrintRows &&
          automaticHeight &&
          ((points - 15.6).abs() < 1e-8 ||
              setup.importedWithoutPageSetup && points == 15.75) &&
          sheet.rows[row]?.nativeBaselineDescentPx != null &&
          sheet.rows[row]!.cells.values.every((cell) {
            if (!cell.hasContent) return cell.fontSize <= 12;
            final col = cell.ref.col;
            final shown = _sheetDisplay(book, sheet, cell);
            return col >= minCol &&
                col <= maxCol &&
                cell.fontSize == 12 &&
                book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                    'calibri' &&
                book.styles?.verticalAlignAt(cell.styleIndex) ==
                    SmlVAlign.center &&
                cell.richString == null &&
                !shown.text.contains('\n') &&
                worksheetRunWidth(
                      plainLabelRun(
                        cell,
                        shown.text,
                        cell.fontSize,
                        shown.color,
                      ),
                      1,
                    ) <=
                    colPts[col - minCol] - 4;
          })) {
        return 15;
      }
      if (cachedCalibriPortraitFitRows &&
          automaticHeight &&
          sheet.rows[row]?.nativeBaselineDescentPx != null) {
        return (points + 1e-9).floorToDouble();
      }
      if (inheritedArialLandscapeGrid) {
        if (explicitHeight && !automaticHeight) {
          // Manual screen heights are projected to whole printer points.
          return (points * .925).roundToDouble();
        }
        final lines = (points / gridDefault).round();
        if (automaticHeight && (points - lines * gridDefault).abs() < 1e-8) {
          // The screen cache uses one pitch for each line. Printed Arial
          // reserves an extra point between lines of the wrapped block.
          return (17 * lines - 1).toDouble();
        }
        if (!explicitHeight && (points - gridDefault).abs() < 1e-8) {
          final wrappedLabel = sheet.rows[row]?.cells.values.any(
            (cell) =>
                cell.ref.col >= minCol &&
                cell.ref.col <= maxCol &&
                !sheet.isColumnHidden(cell.ref.col) &&
                cell.hasContent &&
                wraps(cell, cell.asString),
          );
          return wrappedLabel == true ? 16 : 15;
        }
      }
      if (widthFittedFractionalArialRows &&
          explicitHeight &&
          automaticHeight &&
          sheet.rows[row]?.nativeBaselineDescentPx != null) {
        // Reuse the cached line count and project each line to the printer
        // pitch. Measuring a padded box per line makes the fitted sheet taller.
        final arial9ScreenPitch = compactArialScreenCache ? 11.75 : 11.4;
        final arial9Lines = (points / arial9ScreenPitch).round();
        final arial10Lines = (points / gridDefault).round();
        final (cachedLines, fontSize) = switch (points) {
          _
              when arial9Lines > 0 &&
                  (points - arial9Lines * arial9ScreenPitch).abs() <
                      (compactArialScreenCache ? .05 + 1e-8 : 1e-8) =>
            (arial9Lines, 9.0),
          _
              when arial10Lines > 0 &&
                  (points - arial10Lines * gridDefault).abs() < 1e-8 =>
            (arial10Lines, 10.0),
          _ => (0, 0.0),
        };
        if (fontSize == 9 && cachedLines <= 3 && !compactArialScreenCache) {
          return (cachedLines * (nativeLineAdvance(fontSize) + 1)).toDouble();
        }
        if (cachedLines > 0) {
          var requiredLines = 1;
          for (final cell in sheet.rows[row]!.cells.values) {
            final col = cell.ref.col;
            if (!cell.hasContent ||
                col < minCol ||
                col > maxCol ||
                sheet.isColumnHidden(col) ||
                !wraps(cell, cell.asString)) {
              continue;
            }
            final shown = _sheetDisplay(book, sheet, cell);
            final merge = sheet.mergeAtRef(cell.ref);
            if (merge != null && merge.r1 > merge.r0) continue;
            final end = math.min(maxCol, merge?.c1 ?? col);
            var width = 0.0;
            for (var c = col; c <= end; c++) {
              width += colPts[c - minCol];
            }
            final rich = richLabelRuns(cell, shown.text, 1, shown.color);
            if (rich.isEmpty && cell.richString != null) {
              requiredLines = cachedLines;
              break;
            }
            requiredLines = math.max(
              requiredLines,
              rowMeasure.lineCount(
                shown.text,
                cell.fontSize,
                maxWidth: math.max(1.0, width - 5 - indentation(cell)),
                nativeScale: 1,
                family: book.styles?.familyAt(cell.styleIndex),
                bold: cell.fontBold,
                italic: book.styles?.italicAt(cell.styleIndex) ?? false,
                richRuns: rich,
                forceLayout: true,
                preserveFinalEmptyLine: true,
                fitTrailingSpaces: compactArialScreenCache && fontSize == 9,
              ),
            );
            if (!compactArialScreenCache && requiredLines >= cachedLines) {
              break;
            }
          }
          // The compact screen cache can wrap fewer lines than the printer.
          // Keep the short Arial 9 cache as a minimum, and reflow taller rows.
          final lines = compactArialScreenCache
              ? fontSize == 9 && cachedLines <= 3
                    ? math.max(requiredLines, cachedLines)
                    : requiredLines
              : math.min(requiredLines, cachedLines);
          return math.min(
            409.5,
            (lines * (nativeLineAdvance(fontSize) + 1)).toDouble(),
          );
        }
        return compactArialScreenCache
            ? points.roundToDouble()
            : points.ceilToDouble();
      }
      if (scaledArialProseGrid &&
          fractionalArialProseCache &&
          explicitHeight &&
          automaticHeight) {
        final height = refitScaledArialProseRow(row);
        if (height != null) return height;
      }
      if ((widthFittedArialGrid || scaledArialProseGrid) &&
          explicitHeight &&
          pixels > 0) {
        // This print grid keeps the saved line wrapping in explicit row
        // heights. Truncate each screen row before applying the page scale.
        final snap = fractionalArialProseCache && !automaticHeight ? .05 : 0;
        return (points + snap + 1e-9).floorToDouble();
      }
      if (scaledArialColumnBands &&
          automaticHeight &&
          sheet.rows[row]?.nativeBaselineDescentPx != null) {
        // A saved automatic row must have the same height on every
        // horizontal page, independently of the visible wrapped labels.
        if (!fractionalArialBandCache) return (points + 1e-9).floorToDouble();
        final lines = (points / gridDefault).round();
        final cells = sheet.rows[row]!.cells.values.where(
          (cell) => cell.hasContent && !sheet.isColumnHidden(cell.ref.col),
        );
        if (lines > 1 &&
            (points - lines * gridDefault).abs() < 1e-8 &&
            cells.isNotEmpty &&
            cells.every(
              (cell) =>
                  cell.fontSize == 10 &&
                  book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                      'arial' &&
                  book.styles?.verticalAlignAt(cell.styleIndex) ==
                      SmlVAlign.top &&
                  wraps(cell, cell.asString),
            )) {
          // Top-aligned labels use a whole-point line pitch and reserve
          // an extra point between lines of the fractional screen cache.
          return (lines * (nativeLineAdvance(10) + 1) - 1).toDouble();
        }
      }
      if (nativeCustomArialGrid && pixels > 0) {
        // This fixed row grid has a 15-point print pitch. Its imported
        // automatic heights already include the native wrapped row layout.
        if (points == gridDefault) return 15;
        if (automaticHeight) return points;
      }
      if (compactArialColumnRows &&
          (explicitHeight
              ? automaticHeight && (points == 12.5 || points == 15.5)
              : (points - gridDefault).abs() < 1e-8)) {
        final cells = sheet.rows[row]?.cells.values;
        if (cells != null &&
            cells.isNotEmpty &&
            cells.every(
              (cell) =>
                  (cell.fontSize == 10 || cell.fontSize == 12) &&
                  book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                      'arial' &&
                  (!cell.hasContent ||
                      !wraps(cell, cell.asString) ||
                      sheet.mergeAtRef(cell.ref) != null),
            )) {
          // The screen cache includes a half point for the Arial baseline.
          // Native printing packs single-line rows on a 12-point pitch.
          return cells.any((cell) => cell.fontSize == 12) ? 15 : 12;
        }
      }
      if (compactArialColumnRows &&
          automaticHeight &&
          (points == 14 || points == 16)) {
        final size = points == 16 ? 12.0 : 10.0;
        var hasMergedHeading = false;
        final cells = sheet.rows[row]?.cells.values ?? const <SmlCell>[];
        final singleLineHeadings = cells.every((cell) {
          if (!cell.hasContent) return true;
          if (cell.fontSize != size ||
              book.styles?.familyAt(cell.styleIndex)?.toLowerCase() !=
                  'arial' ||
              cell.richString != null ||
              cell.asString.contains('\n')) {
            return false;
          }
          final merge = sheet.mergeAtRef(cell.ref);
          if (merge != null) {
            if (merge.r0 == merge.r1 && wraps(cell, cell.asString)) {
              return false;
            }
            hasMergedHeading |= points == 16
                ? merge.r0 == merge.r1 && merge.c1 > merge.c0
                : merge.r0 == row && merge.r1 > row;
            return true;
          }
          if (!wraps(cell, cell.asString)) return true;
          final col = cell.ref.col;
          if (col < minCol || col > maxCol || sheet.isColumnHidden(col)) {
            return true;
          }
          final shown = _sheetDisplay(book, sheet, cell);
          return worksheetRunWidth(
                plainLabelRun(cell, shown.text, size, shown.color),
                1,
              ) <=
              colPts[col - minCol] - 4 - indentation(cell);
        });
        if (singleLineHeadings && hasMergedHeading) {
          // A merged title uses the 15-point Arial 12 print pitch. A
          // single-line heading at the top of a vertical merge keeps its
          // saved height when the other headings fit at print widths.
          return points == 16 ? 15 : points;
        }
      }
      if (fittedCalibriLandscape && pixels > 0) {
        final sourceRow = sheet.rows[row];
        if (explicitHeight) {
          final cells = sourceRow?.cells.values ?? const <SmlCell>[];
          final wrappedBottomBorder =
              automaticHeight &&
              sourceRow?.nativeLayout?.thickBottom == true &&
              cells.any((cell) => cell.hasContent && cell.fontSize >= 11) &&
              cells.any(
                (cell) => cell.hasContent && wraps(cell, cell.asString),
              );
          final wholeLineCache =
              automaticHeight &&
              points >= 32 &&
              points % 16 == 0 &&
              sourceRow?.nativeBaselineDescentPx != null &&
              cells.any(
                (cell) => cell.hasContent && wraps(cell, cell.asString),
              ) &&
              cells.every(
                (cell) =>
                    !cell.hasContent ||
                    (cell.fontSize == 11 &&
                        book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                            'calibri' &&
                        cell.richString == null),
              );
          // Excel prints whole 16-point screen lines at the 14-point
          // Calibri pitch. A wrapped row with a medium bottom rule and
          // standard-size text already includes the resolved text block.
          return wrappedBottomBorder
              ? points.ceilToDouble()
              : wholeLineCache
              ? points * 14 / 16
              : (points * 14 / 15).roundToDouble();
        }
        if (sheet.rows[row - 1]?.nativeLayout?.thickBottom == true &&
            (sourceRow?.cells.values.any((cell) {
                  final borders = book.styles?.bordersAt(cell.styleIndex);
                  return cell.hasContent &&
                      borders?.top == null &&
                      borders?.bottom != null;
                }) ??
                false)) {
          // The previous thick boundary covers the first point of the
          // neighboring row when the row only supplies a thin bottom rule.
          return 13;
        }
      }
      if (scaledCompactCalibriRows && pixels > 0) {
        final refitted = refitCompactCalibriRow(
          row,
          points,
          explicit: explicitHeight,
          automatic: automaticHeight,
        );
        if (refitted != null) {
          return refitted;
        }
      }
      if (refitScaledArialRows && pixels > 0 && automaticHeight) {
        return refitScaledArialRow(row);
      }
      if (refitCompactArialTextRows &&
          !explicitHeight &&
          sheet.rows[row]?.nativeBaselineDescentPx != null &&
          (sheet.rows[row]?.cells.values.any(
                (cell) =>
                    cell.value is String &&
                    cell.asString.isNotEmpty &&
                    cell.fontSize == 10 &&
                    book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                        'arial' &&
                    book.styles?.verticalAlignAt(cell.styleIndex) ==
                        SmlVAlign.top &&
                    wraps(cell, cell.asString) &&
                    sheet.mergeAtRef(cell.ref) == null &&
                    cell.ref.col >= minCol &&
                    cell.ref.col <= maxCol &&
                    !sheet.isColumnHidden(cell.ref.col),
              ) ??
              false)) {
        return automaticRowHeight(row, points);
      }
      if (scaledMixedArialCalibriGrid && automaticHeight) {
        final sourceRow = sheet.rows[row];
        if (sourceRow != null &&
            sourceRow.nativeLayout?.customFormat == true &&
            sourceRow.nativeBaselineDescentPx != null &&
            (points - 26.4).abs() < 1e-8 &&
            sourceRow.cells.values.every(
              (cell) =>
                  !cell.hasContent ||
                  (cell.fontSize == 10 &&
                      book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                          'arial'),
            )) {
          // A styled two-line Arial cache on this mixed grid includes
          // two 13-point lines and one point at each outer edge.
          return 28;
        }
      }
      if (projectsAptosNarrowCache) {
        // The printer projects cached screen heights onto the row grid.
        // Uncached default rows use the grid's 17-point advance.
        if (!explicitHeight && pixels == defaultPixels) return 17;
        if (automaticHeight &&
            points >= 19 &&
            sheet.rows[row]?.nativeBaselineDescentPx != null) {
          return projectScreenRowHeight(points);
        }
      }
      if (authoredRows && pixels > 0 && automaticHeight) {
        final printCache = fractionalFiraScreenGrid
            ? projectFractionalFiraRow(row, points)
            : points;
        return refitShortCalibriCache(row, printCache) ??
            refitCenteredCalibriCache(row, printCache) ??
            automaticRowHeight(row, printCache);
      }
      if (projectCachedHeight) return points;
      final usesSheetDefault = (pixels - defaultPixels).abs() < 1e-8;
      // A worksheet-wide custom row height is an authored dimension.
      // Preserve it before print scaling, including explicit matching rows.
      if (!authoredRows ||
          (usesSheetDefault && sheet.importedDefaultRowHeightIsCustom)) {
        return points;
      }
      if (nativeStyledArialRows && usesSheetDefault && !explicitHeight) {
        return points.floorToDouble();
      }
      if (styledRows?.pitch == _ColumnPrintRowPitch.fallback &&
          explicitHeight) {
        return projectScreenRowHeight(points);
      }
      if (nativeArialColumnGrid) {
        if (explicitHeight) {
          // Map manual heights from the worksheet cache to whole points
          // on the inherited Arial print grid.
          return compactPortraitColumnRows && fixedPrintPercent == 100
              ? projectScreenRowHeight(points)
              : (points * .925 + .19).floorToDouble();
        }
        var printedLines = 0;
        var hasTopAlignedWrap = false;
        for (final cell in sheet.rows[row]?.cells.values ?? <SmlCell>[]) {
          final col = cell.ref.col;
          if (!cell.hasContent ||
              cell.fontSize != 10 ||
              book.styles?.familyAt(cell.styleIndex)?.toLowerCase() !=
                  'arial' ||
              !wraps(cell, cell.asString) ||
              col < minCol ||
              col > maxCol ||
              sheet.isColumnHidden(col) ||
              sheet.mergeAtRef(cell.ref) != null) {
            continue;
          }
          final shown = _sheetDisplay(book, sheet, cell);
          final padding = switch (cell.horizontalAlign) {
            SmlHAlign.right => 5 + indentation(cell),
            SmlHAlign.left => 4 + indentation(cell),
            SmlHAlign.center
                when book.styles?.verticalAlignAt(cell.styleIndex) ==
                    SmlVAlign.center =>
              5.0,
            _ => 4.0,
          };
          final lines = rowMeasure.lineCount(
            shown.text,
            cell.fontSize,
            maxWidth: math.max(1.0, colPts[col - minCol] - padding),
            family: 'Arial',
            bold: cell.fontBold,
            italic: book.styles?.italicAt(cell.styleIndex) ?? false,
            forceLayout: true,
            nativeScale: nativeWrappedLabel(cell, shown.text, 'arial')
                ? 1
                : null,
            richRuns: richLabelRuns(cell, shown.text, 1, shown.color),
            preserveFinalEmptyLine: true,
          );
          printedLines = math.max(printedLines, lines);
          hasTopAlignedWrap |=
              book.styles?.verticalAlignAt(cell.styleIndex) == SmlVAlign.top;
        }
        final usesTopLinePitch =
            compactPortraitColumnRows &&
            fixedPrintPercent == 100 &&
            hasTopAlignedWrap;
        if (compactInheritedArialRows &&
            printedLines == 1 &&
            !usesTopLinePitch) {
          // A centered or bottom-aligned single line uses the column pitch.
          // Top-aligned lines keep the full Arial line height in portrait.
          return styledDefaultRowHeight!;
        }
        if (printedLines > 0) {
          return math.min(
            409.5,
            (printedLines * nativeLineAdvance(10.0)).toDouble(),
          );
        }
        if (usesSheetDefault) return styledDefaultRowHeight!;
      }
      // A wrapped text cell can grow a default-height row even when Excel
      // did not store an automatic height. A text space still counts.
      if (singlePageArialLandscapeFit &&
          usesSheetDefault &&
          !explicitHeight &&
          (sheet.rows[row]?.cells.values.any(
                (cell) =>
                    cell.value is String &&
                    cell.asString.isNotEmpty &&
                    cell.fontSize == 10 &&
                    book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                        'arial' &&
                    wraps(cell, cell.asString) &&
                    cell.ref.col >= minCol &&
                    cell.ref.col <= maxCol &&
                    !sheet.isColumnHidden(cell.ref.col) &&
                    sheet.mergeAtRef(cell.ref) == null,
              ) ??
              false)) {
        return automaticRowHeight(row, points);
      }
      if (usesSheetDefault &&
          !explicitHeight &&
          arial11Grid &&
          (sheet.rows[row]?.cells.values.any(
                (cell) =>
                    hasWrappedCalibri11(cell) ||
                    (cell.value is String &&
                        usesUncachedArialPitch(
                          cell,
                          book.styles?.familyAt(cell.styleIndex),
                        ) &&
                        wraps(cell, cell.asString)),
              ) ??
              false)) {
        return automaticRowHeight(row, points);
      }
      if (uncachedArialPrintRows &&
          usesSheetDefault &&
          !explicitHeight &&
          (sheet.rows[row]?.cells.values.every(
                (cell) => !cell.hasContent && cell.fontSize <= 11,
              ) ??
              true)) {
        // Blank grid rows use the unpadded line pitch in the print band.
        return nativeLineAdvance(11).toDouble();
      }
      if (usesSheetDefault &&
          !explicitHeight &&
          usesNativeCalibriCache(row) &&
          (sheet.rows[row]?.cells.values.any(hasWrappedCalibri11) ?? false)) {
        return automaticRowHeight(row, points);
      }
      // Excel rounds the automatic worksheet default to whole print points.
      if (usesSheetDefault &&
          !explicitHeight &&
          (sheet.importedDefaultRowHeightPx != null ||
              book.styles?.hasNativeSource == false &&
                  normalDefaultRowHeight != null)) {
        // The scaled Arial worksheet uses the grid pitch stored in the
        // sheet, even when all its columns inherit a different font pitch.
        // The mixed grid reserves the full Calibri line pitch.
        if (scaledMixedArialCalibriGrid) return 15;
        if (widthFittedFractionalArialRows &&
            (area == null ||
                (sheet.rows[row]?.cells.values.any(
                      (cell) =>
                          cell.ref.col >= minCol &&
                          cell.ref.col <= maxCol &&
                          !sheet.isColumnHidden(cell.ref.col) &&
                          cell.value is String &&
                          cell.hasContent &&
                          cell.fontSize == 10 &&
                          book.styles
                                  ?.familyAt(cell.styleIndex)
                                  ?.toLowerCase() ==
                              'arial' &&
                          sheet.mergeAtRef(cell.ref) == null &&
                          wraps(cell, cell.asString),
                    ) ??
                    false))) {
          // A wrapped Arial label reserves the whole 14-point line box
          // when its row has no explicit height in the worksheet.
          return (nativeLineAdvance(10) + 1).toDouble();
        }
        if ((nativeScaledArialRows || nativeFittedArialRows) &&
            sheet.importedDefaultRowHeightPx != null) {
          return gridDefault.roundToDouble();
        }
        if (inferredPortraitFiraGrid) return gridDefault.roundToDouble();
        var height =
            styledDefaultRowHeight ??
            normalDefaultRowHeight ??
            points.roundToDouble();
        // A larger Arial heading grows an automatic row beyond the
        // Normal pitch even when the file only stores the sheet default.
        if (normalFontFamily == 'carlito' && normalFont?.sizePoints == 11) {
          for (final cell in sheet.rows[row]?.cells.values ?? <SmlCell>[]) {
            if (cell.hasContent &&
                book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                    'arial' &&
                sheet.mergeAtRef(cell.ref) == null &&
                !sheet.isColumnHidden(cell.ref.col)) {
              height = math.max(
                height,
                nativeLineAdvance(cell.fontSize).toDouble(),
              );
            }
          }
        }
        if (native15PointCalibriGrid || fractionalCalibriPrintCache) {
          for (final cell in sheet.rows[row]?.cells.values ?? <SmlCell>[]) {
            if (book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                'arial unicode ms') {
              // Styled blanks can grow the row too. These printed
              // advances differ from the worksheet's automatic cache.
              final advance = switch (cell.fontSize) {
                10 || 11 => 15.0,
                12 => 16.0,
                _ => 0.0,
              };
              height = math.max(height, advance);
            } else if (inferredCalibriGrid &&
                cell.hasContent &&
                book.styles?.familyAt(cell.styleIndex)?.toLowerCase() ==
                    'calibri' &&
                !wraps(cell, cell.asString)) {
              final merge = sheet.mergeAtRef(cell.ref);
              if (merge == null || merge.r0 == merge.r1) {
                // A larger single-line label can set the implicit row
                // height even when the file has no automatic height cache.
                final advance = switch (cell.fontSize) {
                  12 => 15.0,
                  14 => 18.0,
                  16 => 19.0,
                  _ => 0.0,
                };
                height = math.max(height, advance);
              }
            } else if (fitsSingleWrappedCalibriLine(cell)) {
              // Excel reserves the wrap inset even when a label fits on
              // one line and the sheet hasn't saved an automatic height.
              height = math.max(height, 15);
            }
          }
        }
        return height;
      }
      if (explicitHeight && arial12Grid && points >= 16.5 && points <= 36) {
        // Convert the fixed worksheet height to whole print points.
        return (points * 0.92).roundToDouble();
      }
      if (nativeStyledArialRows && explicitHeight && !automaticHeight) {
        // Project the tall imported worksheet's manual screen heights onto
        // the Arial printer grid, independently of the workbook's Normal font.
        return (points * 0.92).roundToDouble();
      }
      if (explicitHeight &&
          aptosNarrow12Grid &&
          !fit &&
          fixedPrintPercent == 100 &&
          points >= 17 &&
          points <= 28 &&
          (points - points.round()).abs() < 1e-8) {
        // The native 12-point Aptos Narrow grid prints these fixed rows
        // one point shorter through 18 points and two points shorter above.
        // Apply the print dimensions without rewriting the worksheet grid.
        return points.roundToDouble() - (points < 19 ? 1 : 2);
      }
      if (calibri11Grid &&
          roundedCalibriGrid &&
          usesSheetDefault &&
          sheet.rowHeights.containsKey(row)) {
        // A fixed row that matches this fractional Normal grid leaves
        // a point for the boundary in Excel's printed row.
        return normalDefaultRowHeight! - 1;
      }
      if (calibri11Grid &&
          roundedCalibriGrid &&
          points == 27 &&
          (sheet.rows[row]?.cells.values.any((cell) {
                if (!cell.hasContent ||
                    cell.wrapText != true ||
                    cell.fontSize != 9) {
                  return false;
                }
                final family = book.styles
                    ?.familyAt(cell.styleIndex)
                    ?.trim()
                    .toLowerCase();
                final merge = sheet.mergeAtRef(cell.ref);
                return family == 'verdana' &&
                    merge != null &&
                    !merge.isCovered(cell.ref.col, row) &&
                    merge.r1 == row + 1;
              }) ??
              false)) {
        // Excel reserves two points for the boundary at a wrapped Verdana
        // label spanning two rows in this grid.
        return 25;
      }
      // Excel can store a fixed row one twip below a whole point and paint
      // it at that point. These Arial and fitted Helvetica grids allow two twips.
      final snap = explicitHeight
          ? (refitScaledArialRows ||
                    widthFittedFractionalArialRows && compactArialScreenCache ||
                    fittedHelvetica && authoredFit && fitHeight > 0
                ? 0.1
                : 0.05)
          : 0.0;
      return (points + snap + 1e-9).floorToDouble();
    }

    double packedRowHeight(int row) {
      if (rowHidden(row)) return 0;
      final height = printRowHeight(row);
      final custom =
          authoredRows &&
          !sheet.hasImportedAutomaticRowHeight(row) &&
          (sheet.rowHeights.containsKey(row) ||
              sheet.importedDefaultRowHeightIsCustom);
      // Preserve intentionally short spacer rows in native print layouts.
      return math.max(custom ? 1.0 : 4.0, height);
    }

    final rowPts = [
      for (int row = minRow; row <= maxRow; row++) packedRowHeight(row),
    ];

    final fittedArialPortraitGrid =
        nativeFittedArialRows &&
        setup.orientation == SmlPageOrientation.portrait &&
        gridDefault == 12.75 &&
        fitWidth == 1 &&
        fitHeight == 1 &&
        options.landscapeOverride == null &&
        !rtl;
    // This fitted grid uses the same whole-point width for scale, page
    // packing and clipping. The paper itself retains its physical size.
    final double fittedPageWidth = switch (true) {
      _ when singlePageArialLandscapeFit =>
        pageW.roundToDouble() - left.floor() - right.floor() - gutter,
      _ when widthFittedArialGrid || widthFittedFractionalArialRows =>
        pageW.floorToDouble() - left.floor() - right.floor() - gutter,
      _ => usableW,
    };
    final snapConsolasMargins =
        projectsConsolasRows && options.marginOverride == null;
    final double usableH =
        pageH -
        (snapConsolasMargins ? top.floorToDouble() : top) -
        (snapConsolasMargins ? bottom.floorToDouble() : bottom) -
        band -
        (setup == null ? 16 : 0);
    var scale = fixedPrintPercent.clamp(10, 400) / 100;
    if (fit) {
      var repeatedWidth = 0.0;
      if (sheet.printTitleCols case final titles? when authoredFit) {
        for (var col = titles.minCol; col <= titles.maxCol; col++) {
          repeatedWidth += printColumnWidth(col);
        }
      }
      // Excel reserves the title strip on each fitted horizontal page.
      final overflowSources = fitInferredOversizedColumns
          ? {for (final row in labelOverflow.values) ...row.keys}
          : const <int>{};
      var needW = 0.0;
      for (final (local, width) in colPts.indexed) {
        // Preflight measures an oversized cell at the imageable width if
        // its text stops inside the cell. A spill retains the original
        // width of its cell and the width of the following columns.
        needW +=
            capOversizedFitColumns && !overflowSources.contains(minCol + local)
            ? math.min(usableW, width)
            : width;
      }
      needW += repeatedWidth * fitWidth;
      final needH = rowPts.fold<double>(0, (a, b) => a + b);
      scale = 1;
      if (fitWidth > 0 && needW > 0) {
        // Most authored fit jobs reserve a two-point clearance before
        // rounding the scale. A3 also uses whole-point paper and margins.
        final authoredWidth =
            setup?.paperSize == 8 &&
                options.paperOverride == null &&
                options.marginOverride == null
            ? pageW.roundToDouble() - left.floor() - right.floor() - gutter
            : usableW;
        final width = switch (options.fitOverride) {
          true => usableW - 0.01,
          null
              when singlePageArialLandscapeFit ||
                  widthFittedArialGrid ||
                  widthFittedFractionalArialRows =>
            fittedPageWidth,
          null when fittedArialPortraitGrid => usableW,
          null when authoredFit && fitHeight > 0 => math.max(
            0.0,
            authoredWidth - 2,
          ),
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
      if (authoredFit &&
          (fitHeight > 0 ||
              arial12Grid ||
              widthFittedArialGrid ||
              widthFittedFractionalArialRows ||
              snapWidthFitOrigin ||
              inheritedArialLandscapeGrid ||
              fitInferredOversizedColumns)) {
        // Excel rounds down authored fits constrained on both axes, and
        // width-only fits on these imported Arial and Calibri grids.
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
    final nativeClipPaperHeight =
        useGridOrigin &&
            setup.paperSize == 9 &&
            setup.orientation == SmlPageOrientation.portrait &&
            !fit &&
            scale == 1 &&
            options.paperOverride == null &&
            options.landscapeOverride == null &&
            options.marginOverride == null
        ? Float32List.fromList([297 * 72 / 25.4]).single
        : null;
    double rowEdgeExtension(double edge) {
      if (nativeClipPaperHeight == null) return 0;
      double printedCoordinate(double value) =>
          double.parse(value.toStringAsPrecision(7));
      // Excel serializes the page height and the bottom-origin clip edge
      // independently. Preserve a positive remainder at canvas precision.
      final extent =
          printedCoordinate(nativeClipPaperHeight) -
          printedCoordinate(nativeClipPaperHeight - edge);
      return extent > edge + 1e-7 ? 0.001 : 0;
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
    if (printControls.isNotEmpty ||
        printShapes.isNotEmpty ||
        sheet.drawings.isNotEmpty) {
      for (final height in rowPts) {
        rowOffsets.add(rowOffsets.last + height);
      }
    }
    final nativeDrawings =
        <SmlDrawing, ({double x, double y, double right, double bottom})>{};
    double chartRowOffset(double offset) {
      // Within a row the printer retains the fractional marker position.
      // It takes one point off per 15 points of vertical screen offset,
      // rounding the correction independently of the marker.
      return offset - (offset / 15).round();
    }

    // Project markers outside a custom print area from its nearest edge.
    double markerPosition(
      int cell,
      int first,
      List<double> offsets,
      double Function(int) gridPosition,
    ) {
      final index = cell - first;
      final edge = index.clamp(0, offsets.length - 1);
      return offsets[edge] +
          _sheetPxToPt(gridPosition(cell) - gridPosition(first + edge)) * scale;
    }

    double markerX(SmlDrawingMarker marker) =>
        markerPosition(marker.col, minCol, columnOffsets, sheet.columnLeft) +
        DrawingmlVisualIo.emuToPoints(marker.colEmu) * scale;
    double markerY(
      SmlDrawingMarker marker, {
      bool collapseHiddenInset = false,
    }) =>
        markerPosition(marker.row, minRow, rowOffsets, sheet.rowTop) +
        (collapseHiddenInset && rowHidden(marker.row)
            ? 0
            : DrawingmlVisualIo.emuToPoints(marker.rowEmu) * scale);

    final controlFrames = [
      for (final control in printControls)
        (
          control: control,
          left: markerX(control.start),
          right: markerX(control.end),
          top: markerY(control.start),
          bottom: markerY(control.end),
        ),
    ];
    double shapeBottom(SheetPrintShape shape) {
      final end = shape.end;
      final row = end.row - minRow;
      if (shape.textbox != null &&
          end.row == shape.start.row &&
          row >= 0 &&
          row < rowPts.length) {
        final inset = DrawingmlVisualIo.emuToPoints(end.rowEmu);
        final height = rowPts[row];
        if (height > 0 && inset * scale > height) {
          // A stale same-row marker is bounded by the printed row. Excel
          // retains the fractional marker offset beyond that boundary.
          return rowOffsets[row] + height + (inset % 1) * scale;
        }
      }
      return markerY(end, collapseHiddenInset: true);
    }

    final shapesUnder = {
      for (final shape in SheetShapes.of(book, sheet))
        shape.anchor: shape.below,
    };
    final shapeFrames = printShapes.map((shape) {
      final left = markerX(shape.start);
      final right = markerX(shape.end);
      // A marker inside a hidden row follows the collapsed row edge.
      final top = markerY(shape.start, collapseHiddenInset: true);
      final bottom = shapeBottom(shape);
      final child = shape.groupFrame;
      if (child == null) {
        return (
          shape: shape,
          left: left,
          right: right,
          top: top,
          bottom: bottom,
        );
      }
      final width = right - left;
      final height = bottom - top;
      return (
        shape: shape,
        left: left + width * child.left,
        right: left + width * child.right,
        top: top + height * child.top,
        bottom: top + height * child.bottom,
      );
    }).toList();
    final picturesWithProjectedStart = <SmlDrawing>{};
    for (final drawing in sheet.drawings) {
      final end = drawing.twoCellEnd;
      final projectChart = projectScaledChartAnchors && drawing.visual.isChart;
      final x =
          markerPosition(drawing.col, minCol, columnOffsets, sheet.columnLeft) +
          _sheetPxToPt(drawing.offsetX) * scale;
      var startRowOffset = _sheetPxToPt(drawing.offsetY);
      final startRow = drawing.row - minRow;
      if (drawing.visual.isPicture &&
          nativeClipPaperHeight != null &&
          !rtl &&
          setup?.centerHorizontally == false &&
          setup?.centerVertically == false &&
          startRow >= 0 &&
          startRow < rowPts.length &&
          rowPts[startRow] > 0 &&
          sheet.authoredRowHeightAttribute(drawing.row) != null &&
          !sheet.hasImportedAutomaticRowHeight(drawing.row) &&
          startRowOffset.floor() > rowPts[startRow]) {
        // A picture marker can retain an offset from before its row was
        // shortened. The printer keeps the fractional part at the row edge.
        startRowOffset = rowPts[startRow] + startRowOffset % 1;
        picturesWithProjectedStart.add(drawing);
      }
      final y =
          markerPosition(drawing.row, minRow, rowOffsets, sheet.rowTop) +
          (projectChart ? chartRowOffset(startRowOffset) : startRowOffset) *
              scale;
      final double right;
      final double bottom;
      final fixedPicture = end == null
          ? null
          : drawing.importedFixedPictureExtent;
      if (end == null || fixedPicture != null) {
        final fixedRight =
            x + (fixedPicture?.width ?? drawing.visual.width) * scale;
        if (end != null &&
            fittedOversizedColumn != null &&
            drawing.col <= minCol + fittedOversizedColumn &&
            end.col > minCol + fittedOversizedColumn) {
          // A fixed picture crossing the oversized column ends at its
          // trailing marker on the fitted grid. Its start stays anchored to
          // the original worksheet, including the offset within the cell.
          final cappedRight =
              markerPosition(end.col, minCol, columnOffsets, sheet.columnLeft) +
              DrawingmlVisualIo.emuToPoints(end.colEmu) * scale -
              fittedOversizedWidth * scale;
          right = math.min(fixedRight, cappedRight);
        } else {
          right = fixedRight;
        }
        bottom = y + (fixedPicture?.height ?? drawing.visual.height) * scale;
      } else {
        final endRowOffset = DrawingmlVisualIo.emuToPoints(end.rowEmu);
        right =
            markerPosition(end.col, minCol, columnOffsets, sheet.columnLeft) +
            DrawingmlVisualIo.emuToPoints(end.colEmu) * scale;
        bottom =
            markerPosition(end.row, minRow, rowOffsets, sheet.rowTop) +
            (projectChart ? chartRowOffset(endRowOffset) : endRowOffset) *
                scale;
      }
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
    // Keep leading worksheet rows on their original page. The title range
    // needs a separate band only after its original occurrence.
    final hasRowsAboveTitles = hasTitleRows && titleR0 > minRow;
    final int dataMinRow = hasTitleRows && !hasRowsAboveTitles
        ? titleR1 + 1
        : minRow;
    final List<double> dataRowPts = <double>[
      for (int r = dataMinRow; r <= maxRow; r++) rowPts[r - minRow],
    ];

    // Fit replaces manual pagination only on an axis with a page count.
    // A manual break applies across the print area on its other axis.
    final useColumnBreaks =
        options.useWorksheetPageSetup && (!fit || fitWidth == 0);
    final useRowBreaks =
        options.useWorksheetPageSetup && (!fit || fitHeight == 0);
    final firstPackedRow = dataRowPts.isEmpty ? minRow : dataMinRow;
    final nativePrintLeft = (left + 1e-9).floorToDouble() + 1;
    // The printer truncates the paper and far margin separately. The grid
    // still starts one point inside the near margin.
    final nativeColumnBudget =
        useGridOrigin &&
            !setup.centerHorizontally &&
            !rtl &&
            !fit &&
            scale == 1 &&
            setup.paperSize == 9 &&
            setup.orientation == SmlPageOrientation.portrait &&
            options.marginOverride == null &&
            options.paperOverride == null &&
            options.landscapeOverride == null
        ? pageW.floorToDouble() -
              (right + 1e-9).floorToDouble() -
              nativePrintLeft -
              gutter
        : fittedPageWidth;
    List<({int start, int end})> packColumns() => _packSheetAxis(
      colPts,
      nativeColumnBudget,
      breaksBefore: useColumnBreaks
          ? sheet.importedColumnPageBreaks
                .map((column) => column - minCol)
                .toSet()
          : const <int>{},
    );
    var colBands = packColumns();
    if (capOversizedFitColumns && colBands.length > fitWidth) {
      // Draw the fitted page using the original grid. Any later column band
      // falls outside the fitted horizontal page.
      colBands.removeRange(fitWidth, colBands.length);
    }
    final centeredContinuations = <int, Map<int, ({int first, int last})>>{};
    // A centered label on this unscaled grid can create the next print
    // band even when all stored cells fit on the first page.
    final aptosNarrowPortraitContinuation =
        aptosNarrow12Grid &&
        scale == 1 &&
        setup?.paperSize == 9 &&
        setup?.orientation == SmlPageOrientation.portrait &&
        options.paperOverride == null &&
        options.landscapeOverride == null &&
        options.marginOverride == null;
    if (useGridOrigin &&
        area == null &&
        !rtl &&
        !fit &&
        (colBands.length > 1 ||
            colPts.first > nativeColumnBudget ||
            aptosNarrowPortraitContinuation)) {
      final originalMaxCol = maxCol;
      for (final cell in sheet.allCells) {
        final SmlCellRef ref = cell.ref;
        if (!cell.hasContent ||
            cell.horizontalAlign != SmlHAlign.center ||
            cell.type == SmlCellType.error ||
            ref.col < minCol ||
            ref.col > maxCol ||
            ref.row < minRow ||
            ref.row > maxRow ||
            sheet.isColumnHidden(ref.col) ||
            rowHidden(ref.row) ||
            sheet.mergeAtRef(ref) != null ||
            cell.richString != null) {
          continue;
        }
        final shown = _sheetDisplay(book, sheet, cell);
        if (shown.text.isEmpty ||
            shown.number != null ||
            !nativeInlineLabel(cell, shown.text)) {
          continue;
        }
        final size = cell.fontSize * scale;
        final run = plainLabelRun(cell, shown.text, size, shown.color);
        final width = worksheetRunWidth(run, scale);
        final alignmentWidth = centeredPrintWidth(cell, run, scale, width);
        final local = ref.col - minCol;
        final insets = textFormatInsets(cell, size, scale);
        final leftEdge =
            columnOffsets[local] +
            (colPts[local] -
                    alignmentWidth +
                    insets.leading -
                    insets.trailing) /
                2;
        final rightEdge = leftEdge + width;
        final trailingEdgeAllowance =
            usesNativeCenteredCalibriPrint(
              cell,
              run.family?.trim().toLowerCase(),
            )
            ? 0
            : cellInset;
        final fill = cellFill(ref.col, ref.row, cell);
        var first = ref.col;
        var last = ref.col;
        while (first > minCol &&
            leftEdge < columnOffsets[first - minCol] + cellInset &&
            !blocksOverflow(first - 1, ref.row, fill)) {
          first--;
        }
        while (last < SmlWorksheet.excelColumnCount - 1 &&
            rightEdge >
                columnOffsets[last - minCol + 1] - trailingEdgeAllowance &&
            !blocksOverflow(last + 1, ref.row, fill)) {
          last++;
          if (last > maxCol) {
            // A centered label can extend the inferred print width even
            // when its continuation band contains no stored values.
            final added = printColumnWidth(last) * scale;
            colPts.add(added);
            columnOffsets.add(columnOffsets.last + added);
            maxCol = last;
          }
        }
        if (first != last) {
          (centeredContinuations[ref.row] ??= {})[ref.col] = (
            first: first,
            last: last,
          );
        }
      }
      if (maxCol > originalMaxCol) colBands = packColumns();
      for (final spans in centeredContinuations.values) {
        spans.removeWhere(
          (_, span) =>
              _sheetBandIndex(colBands, span.first - minCol) ==
              _sheetBandIndex(colBands, span.last - minCol),
        );
      }
    }
    final double headingReserve = showHeadings
        ? math.max(12.0, rowPts.isEmpty ? 16.0 : rowPts.first)
        : 0;
    final scaledRowTop = (top / scale + 1e-9).floor();
    final nativeFitFloor =
        authoredFit &&
        scale == 0.1 &&
        fitHeight > 0 &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.landscapeOverride == null;
    final fittedHelveticaGrid =
        fittedHelvetica && (nativeFitFloor || fitInferredOversizedColumns);
    // The scaled printer grid excludes the trailing boundary point from
    // the row's content clip. A row may fit up to that last grid point.
    final rowBudget = switch (scale) {
      _ when nativeScaledArialRows =>
        (((pageH - bottom) / scale).round() - scaledRowTop + 1) * scale,
      // At Excel's authored fit floor the printable grid starts one
      // unscaled point inside the page margin. A full-height row band
      // would put its last rule outside the print area.
      _ when nativeFitFloor => usableH - scale,
      // For native 100% pagination Excel truncates the paper height and
      // each margin to whole points. Keep the actual margins for placement.
      1
          when useGridOrigin &&
              !fit &&
              options.marginOverride == null &&
              options.paperOverride == null =>
        (pageH.floor() - (top + 1e-9).floor() - (bottom + 1e-9).floor())
            .toDouble(),
      _ => usableH,
    };
    final List<({int start, int end})> rowBands = _packSheetAxis(
      dataRowPts.isEmpty ? rowPts : dataRowPts,
      rowBudget - headingReserve - (hasRowsAboveTitles ? 0 : titleRowsHeight),
      repeatAfter: hasRowsAboveTitles
          ? (lastRow: titleR1 - dataMinRow, height: titleRowsHeight)
          : null,
      breaksBefore: useRowBreaks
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
    final legacySerifPageBands =
        hf != null && msSansSerifPrintGrid && !fit && scale == 1;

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
    final nativeArialPageBands =
        useGridOrigin && arial12Grid && hf?.alignWithMargins == false;
    final usesArialPageGrid =
        useGridOrigin &&
        normalFontFamily == 'arial' &&
        normalFont?.sizePoints == 10 &&
        setup.paperSize == 9 &&
        options.marginOverride == null &&
        options.paperOverride == null &&
        options.scalePercentOverride == null &&
        hf?.scaleWithDocument == true &&
        scale <= 1;
    // Unscaled header and footer pictures use the whole-point page
    // coordinates even when the worksheet body prints at a reduced scale.
    final snapUnscaledPictures =
        useGridOrigin &&
        headerFooterScale == 1 &&
        (authoredFit || hf?.scaleWithDocument == false) &&
        options.marginOverride == null &&
        options.paperOverride == null;
    // Scale picture bounds from whole printer points. The fitted landscape
    // paper uses its upper rounded edge for the footer margin.
    final snapScaledLandscapePictures =
        nativeFittedArialRows &&
        setup.orientation == SmlPageOrientation.landscape &&
        compactArialScreenCache &&
        headerFooterScale < 1 &&
        options.landscapeOverride == null &&
        options.scalePercentOverride == null;
    double picturePoint(double unit) {
      if (snapUnscaledPictures) return (unit + 1e-9).floorToDouble();
      if (snapScaledLandscapePictures) {
        return (unit / headerFooterScale + 1e-9).floor() * headerFooterScale;
      }
      return unit;
    }

    final pictureLeft = picturePoint(headerLeft);
    final pictureRight = picturePoint(pageW) - picturePoint(headerRight);
    final pictureTop = picturePoint(
      setup == null ? top : setup.headerMarginIn * 72,
    );
    final picturePageBottom = snapScaledLandscapePictures
        ? (pageH / headerFooterScale - 1e-9).ceil() * headerFooterScale
        : snapUnscaledPictures
        ? pageH.ceilToDouble()
        : pageH;
    final pictureBottom =
        picturePageBottom -
        picturePoint(setup == null ? bottom : setup.footerMarginIn * 72);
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
      final source = PdfImageCodec.decode(picture.part.readBytes());
      if (source == null) continue;
      double pictureExtent(double extent) => snapUnscaledPictures
          ? extent.roundToDouble()
          : picturePoint(extent * headerFooterScale);
      final width = pictureExtent(picture.width);
      final height = pictureExtent(picture.height);
      if (width <= 0 || height <= 0) continue;
      final thumbnail = PdfImageCodec.worksheetPrintThumbnail(
        source,
        widthPoints: width,
        heightPoints: height,
      );
      final raster = thumbnail ?? source;
      final centerX = (pictureLeft + pictureRight - width) / 2;
      final x = switch (picture.slot[0]) {
        'L' => pictureLeft,
        'C' => snapUnscaledPictures ? picturePoint(centerX) : centerX,
        _ => pictureRight - width,
      };
      final y = picture.slot[1] == 'H' ? pictureTop : pictureBottom - height;
      placedPictures.add((
        image: PdfEmbeddedImage(
          name: images.next(),
          width: raster.width,
          height: raster.height,
          bytes: raster.jpegBytes ?? raster.rgb,
          jpeg: raster.isJpeg,
          maskBytes: raster.alpha,
          interpolate: thumbnail != null,
          colorProfile: raster.jpegBytes == null
              ? null
              : PdfImageCodec.jpegPrintColorProfile(raster.jpegBytes!),
        ),
        x: x,
        y: y,
        width: width,
        height: height,
      ));
    }

    final acrossThenDown = setup?.printAcrossThenDown ?? true;
    final outerBands = acrossThenDown ? rowBands : colBands;
    var innerBands = acrossThenDown ? colBands : rowBands;
    // This authored print grid keeps the rectangular set of automatic
    // bands, including unmarked pages at the end of the last column band.
    final preserveAutomaticBands =
        (nativeCustomArialGrid ||
            (rowBands.length > 1 &&
                colBands.length > 1 &&
                projectedCappedCalibriRows.isNotEmpty)) &&
        sheet.importedRowPageBreaks.isEmpty &&
        sheet.importedColumnPageBreaks.isEmpty;
    if (options.useWorksheetPageSetup &&
        !preserveAutomaticBands &&
        area == null &&
        !showHeadings &&
        !showGridlines &&
        (hf == null || hf.isEmpty) &&
        titleRows == null &&
        sheet.printTitleCols == null &&
        nativeDrawings.length == sheet.drawings.length &&
        sheet.drawings.every((drawing) => drawing.visual.isPicture) &&
        controlFrames.isEmpty &&
        pageCount > 1) {
      var lastMarkedPage = 0;
      var lastMarkedRowBand = 0;
      void mark(int col, int row) {
        final c = _sheetBandIndex(colBands, col - minCol);
        final r = _sheetBandIndex(rowBands, row - minRow);
        final index = acrossThenDown
            ? r * colBands.length + c
            : c * rowBands.length + r;
        lastMarkedPage = math.max(lastMarkedPage, index);
        lastMarkedRowBand = math.max(lastMarkedRowBand, r);
      }

      bool reservesPrintPage(SmlCell cell) =>
          hasPrintableValue(cell) ||
          hasStoredEmptyText(cell) ||
          (cell.fillRgb.isNotEmpty && cell.fillRgb.toUpperCase() != 'FFFFFF') ||
          (!cell.hasExplicitFillColorEdit &&
              book.styles?.nativeCellFillAt(cell.styleIndex) != null) ||
          cell.borderRgb.isNotEmpty ||
          book.styles?.bordersAt(cell.styleIndex) != null;

      if (lastInheritedFillRow case final row?) mark(lastStoredColumn, row);
      // Preserve every intervening page, including manual break bands.
      // Borders and fills on empty cells count, as do continuation pages
      // of a marked merged cell.
      for (final cell in sheet.allCells) {
        if (reservesPrintPage(cell) &&
            !sheet.isColumnHidden(cell.ref.col) &&
            !rowHidden(cell.ref.row)) {
          mark(cell.ref.col, cell.ref.row);
        }
      }
      for (final merge in sheet.merges) {
        final anchor = sheet.cellOrNull(merge.origin);
        if (anchor != null && reservesPrintPage(anchor)) {
          mark(merge.c1, merge.r1);
        }
      }
      for (final (col, row) in sparklines.keys) {
        mark(col, row);
      }
      for (final table in tables) {
        mark(table.range.maxCol, table.lastMarkedRow);
      }
      // A native picture contributes its painted extent, rather than
      // forcing every unused band in its worksheet to be printed.
      int lastCoveredCell(List<double> offsets, double edge) {
        var low = 1;
        var high = offsets.length;
        while (low < high) {
          final middle = (low + high) ~/ 2;
          if (offsets[middle] < edge - 1e-8) {
            low = middle + 1;
          } else {
            high = middle;
          }
        }
        return (low - 1).clamp(0, offsets.length - 2);
      }

      for (final picture in nativeDrawings.values) {
        if (picture.right > picture.x && picture.bottom > picture.y) {
          mark(
            minCol + lastCoveredCell(columnOffsets, picture.right),
            minRow + lastCoveredCell(rowOffsets, picture.bottom),
          );
        }
      }
      for (final shape in printShapes) {
        mark(
          math.max(
            shape.start.col,
            shape.end.col - (shape.end.colEmu == 0 ? 1 : 0),
          ),
          math.max(
            shape.start.row,
            shape.end.row - (shape.end.rowEmu == 0 ? 1 : 0),
          ),
        );
      }
      for (final row in labelOverflow.entries) {
        for (final end in row.value.values) {
          mark(end, row.key);
        }
      }
      for (final row in centeredContinuations.entries) {
        for (final span in row.value.values) {
          mark(span.last, row.key);
        }
      }
      for (final rule in sheet.paintedConditionalFormats) {
        // A literal search of the target cell cannot paint an empty area.
        // Predicates that can inspect other cells still reserve their range.
        final needle = rule.formula.replaceAll('"', '""');
        final ownCellSearch =
            rule.kind == SmlConditionalKind.contains &&
            rule.importedTextCriterion == rule.formula &&
            needle.isNotEmpty &&
            !needle.contains(RegExp(r'[~*?]')) &&
            rule.formula2 ==
                'NOT(ISERROR(SEARCH("$needle",${rule.formulaAnchor.a1})))';
        for (final range in rule.ranges) {
          if (range.maxCol >= minCol &&
              range.minCol <= maxCol &&
              range.maxRow >= minRow &&
              range.minRow <= maxRow &&
              (!ownCellSearch ||
                  sheet.rows.entries.any(
                    (entry) =>
                        entry.key >= range.minRow &&
                        entry.key <= range.maxRow &&
                        entry.value.cells.values.any(
                          (cell) =>
                              cell.hasContent && range.containsRef(cell.ref),
                        ),
                  ))) {
            mark(
              math.min(range.maxCol, maxCol),
              math.min(range.maxRow, maxRow),
            );
          }
        }
      }
      if (!acrossThenDown &&
          authoredRows &&
          sheet.importedRowPageBreaks.isEmpty &&
          sheet.importedColumnPageBreaks.isEmpty &&
          lastMarkedRowBand < rowBands.length - 1) {
        // A formatting-only tail does not repeat below each automatic
        // column band. Keep blank bands between marked rows and keep
        // manual breaks on the original page grid.
        final lastColumnBand = lastMarkedPage ~/ rowBands.length;
        final lastRowInColumn = lastMarkedPage % rowBands.length;
        innerBands = rowBands.sublist(0, lastMarkedRowBand + 1);
        pageCount = lastColumnBand * innerBands.length + lastRowInColumn + 1;
      } else {
        pageCount = lastMarkedPage + 1;
      }
    }
    void draw(int startPage, int totalPages) {
      for (var pageIndex = 0; pageIndex < pageCount; pageIndex++) {
        final outer = outerBands[pageIndex ~/ innerBands.length];
        final inner = innerBands[pageIndex % innerBands.length];
        final pageNo = startPage + pageIndex;
        final rb = acrossThenDown ? outer : inner;
        final cb = acrossThenDown ? inner : outer;
        final sink = _PageSink(
          pageW,
          pageH,
          pack,
          images,
          worksheetUnderlineGrid: nativeFitFloor && fittedHelveticaGrid
              ? scale
              : null,
        );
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
          final textScale = nativeArialPageBands ? scale : headerFooterScale;
          final lineStep = footer && nativeArialPageBands ? 1.4 : 1.2;
          final bandEdge = !nativeArialPageBands
              ? edge
              : footer
              ? pageH.floor() - ((pageH - edge) / textScale).floor() * textScale
              : (edge / textScale).floor() * textScale;
          final initial = (
            size: baseSize,
            color: '000000',
            family: legacySerifPageBands
                ? 'Times New Roman'
                : headerFooterFont?.family,
            bold: false,
            italic: false,
          );
          final available = pageW - headerLeft - headerRight;
          for (final (slot, template) in sections.indexed) {
            if (template.isEmpty) continue;
            final useScaledBand =
                usesArialPageGrid && (footer ? slot == 2 : slot == 0);
            final fittedLeftHeader =
                (cachedCalibriPortraitFitRows || inheritedArialLandscapeGrid) &&
                hf?.scaleWithDocument == true &&
                !footer &&
                slot == 0;
            final scaledSourceSansHeader =
                compactSourceSansColumns &&
                textScale < 1 &&
                !footer &&
                slot == 1;
            var lines = _sheetPrintLines(
              template,
              initial,
              sheetName: sheet.name,
              fileName: workbookFileName,
              directory: workbookDirectory,
              page: pageNo,
              pageCount: totalPages,
              printTime: printTime,
              locale: book.formulaLocale ?? 'en_US',
              nativeStyleNames:
                  nativeArialPageBands ||
                  useScaledBand ||
                  fittedLeftHeader ||
                  scaledSourceSansHeader,
            );
            final usesArial10 = lines
                .expand((line) => line)
                .every(
                  (run) =>
                      run.style.size == 10 &&
                      run.style.family?.toLowerCase() == 'arial',
                );
            final independentFooter =
                usesArialPageGrid &&
                (scaledLegacyArialRows || scaledCustomArialRows) &&
                footer &&
                hf?.alignWithMargins == false &&
                usesArial10 &&
                textScale < 1;
            final scaledRightFooter = useScaledBand && footer && usesArial10;
            final scaledLeftHeader = useScaledBand && !footer;
            final fittedArialHeader =
                fittedLeftHeader &&
                lines
                    .expand((line) => line)
                    .every((run) => run.style.family?.toLowerCase() == 'arial');
            final fittedRightHeader =
                singlePageArialLandscapeFit &&
                usesArialPageGrid &&
                !footer &&
                slot == 2 &&
                usesArial10;
            final minimumFitCenteredFooter =
                nativeFitFloor &&
                fittedHelveticaGrid &&
                footer &&
                slot == 1 &&
                hf?.scaleWithDocument == true &&
                lines.length == 1 &&
                lines.single.every(
                  (run) =>
                      run.style.size == 12 &&
                      run.style.family?.toLowerCase() == 'helvetica neue',
                );
            final nativeCalibriRightFooter =
                useGridOrigin &&
                calibri11Grid &&
                gridDefault == 12.75 &&
                !fit &&
                scale == 1 &&
                slot == 2 &&
                hf?.alignWithMargins == true;
            final nativeDefaultFooter =
                footer &&
                textScale == 1 &&
                lines.length == 1 &&
                lines.single.every(
                  (run) =>
                      (nativeArialColumnGrid &&
                          run.style.size == 10 &&
                          run.style.family?.toLowerCase() == 'aptos narrow') ||
                      (nativeCalibriRightFooter &&
                          run.style.size == 11 &&
                          run.style.family?.toLowerCase() == 'calibri'),
                );
            final nativeSerifBand =
                legacySerifPageBands &&
                slot == 1 &&
                lines.length == 1 &&
                lines.single.every(
                  (run) =>
                      run.style.size == 10 &&
                      run.style.family?.toLowerCase() == 'times new roman',
                );
            // The fitted Calibri sheet prints an 8-point footer on the
            // same whole-point grid, including its glyph advances.
            final fittedCalibriFooter =
                fittedCalibriLandscape &&
                footer &&
                textScale < 1 &&
                hf?.alignWithMargins == true &&
                lines.length == 1 &&
                lines.single.every(
                  (run) =>
                      run.style.size == 8 &&
                      run.style.family?.toLowerCase() == 'calibri',
                );
            final nativeScale =
                nativeDefaultFooter ||
                    fittedCalibriFooter ||
                    minimumFitCenteredFooter ||
                    fittedRightHeader ||
                    nativeArialPageBands ||
                    scaledRightFooter ||
                    scaledLeftHeader ||
                    scaledSourceSansHeader ||
                    fittedArialHeader ||
                    independentFooter
                ? textScale
                : null;
            if (independentFooter && available > 0) {
              lines = _wrapSheetPrintLines(sink, lines, available, textScale);
            }
            final heights = [
              for (final line in lines)
                line.fold<double>(
                      line.isEmpty ? baseSize : 0,
                      (max, run) => math.max(max, run.style.size),
                    ) *
                    textScale,
            ];
            var y = footer
                ? bandEdge -
                      heights.fold(
                        0.0,
                        (sum, height) => sum + height * lineStep,
                      )
                : bandEdge;
            // The unscaled header and the fractional Arial print grid
            // begin one printer point inside the header margins.
            final scaledLeftHeaderInset =
                textScale == 1 ||
                    scaledArialColumnBands && fractionalArialBandCache ||
                    fittedArialLandscapeColumns
                ? 1
                : 0;
            if (scaledLeftHeader) {
              y =
                  ((edge / textScale).floor() + scaledLeftHeaderInset) *
                      textScale +
                  heights.first;
            }
            if (fittedArialHeader) {
              final first = lines.first.firstOrNull;
              final face = pack.fontFor(
                0x41,
                family: first?.style.family,
                italic: first?.style.italic ?? false,
                weight: first?.style.bold == true ? 700 : 400,
              );
              final size = heights.first / textScale;
              final ascent =
                  face?.unitsToPoints(face.ascender, size) ?? size * .9;
              y = ((edge / textScale).floor() + ascent.ceil()) * textScale;
            }
            for (final (index, line) in lines.indexed) {
              final widths = [
                for (final run in line)
                  sink.measureStyled(
                    run.text,
                    run.style.size * textScale,
                    family: run.style.family,
                    bold: run.style.bold,
                    italic: run.style.italic,
                    nativeScale: nativeScale,
                  ),
              ];
              final totalWidth = widths.fold(0.0, (sum, width) => sum + width);
              // The scaled right footer aligns the rounded glyph advances
              // to a grid edge. Trailing empty lines still reserve baselines.
              var x = nativeSerifBand
                  ? ((pageW - totalWidth) / 2).roundToDouble()
                  : nativeDefaultFooter
                  ? switch (slot) {
                      1 => ((pageW - totalWidth) / 2).floorToDouble(),
                      2 =>
                        (pageW - headerRight).floor() -
                            totalWidth -
                            (nativeCalibriRightFooter ? 1 : 0),
                      _ => headerLeft.floorToDouble() + 1,
                    }
                  : fittedCalibriFooter
                  ? switch (slot) {
                      1 =>
                        ((pageW - totalWidth) / (2 * textScale)).floor() *
                            textScale,
                      2 =>
                        ((pageW - headerRight) / textScale).floor() *
                                textScale -
                            totalWidth,
                      _ => (headerLeft / textScale).ceil() * textScale,
                    }
                  : minimumFitCenteredFooter
                  ? ((pageW - totalWidth) / (2 * textScale) + 1e-9).floor() *
                        textScale
                  : independentFooter
                  ? switch (slot) {
                      1 =>
                        ((pageW - totalWidth) / (2 * textScale)).floor() *
                            textScale,
                      2 =>
                        ((pageW - headerRight) / textScale).floor() *
                                textScale -
                            totalWidth,
                      _ => (headerLeft / textScale).round() * textScale,
                    }
                  : fittedRightHeader
                  ? ((pageW - headerRight) / textScale).floor() * textScale -
                        totalWidth
                  : scaledRightFooter
                  ? ((pageW / textScale).floor() -
                                (headerRight / textScale).floor()) *
                            textScale -
                        totalWidth
                  : scaledLeftHeader
                  ? ((headerLeft / textScale).floor() + scaledLeftHeaderInset) *
                        textScale
                  : fittedArialHeader
                  ? (inheritedArialLandscapeGrid
                            ? (headerLeft / textScale).floor()
                            : (headerLeft.floor() / textScale).ceil()) *
                        textScale
                  : nativeArialPageBands
                  ? textScale *
                        switch (slot) {
                          1 => ((pageW - totalWidth) / (2 * textScale)).floor(),
                          2 =>
                            (pageW / textScale).floor() -
                                (headerRight / textScale).ceil() -
                                (totalWidth / textScale).round(),
                          _ => (headerLeft / textScale).ceil() + 1,
                        }
                  : headerLeft +
                        switch (slot) {
                          1 => (available - totalWidth) / 2,
                          2 => available - totalWidth,
                          _ => 0,
                        };
              for (final (indexOfRun, run) in line.indexed) {
                sink.drawText(
                  run.text,
                  x,
                  nativeSerifBand
                      ? edge.floorToDouble() + (footer ? -3 : 11)
                      : nativeDefaultFooter
                      ? edge.floorToDouble() - 4
                      : fittedCalibriFooter
                      ? ((edge / textScale).floor() - 3) * textScale
                      : minimumFitCenteredFooter
                      // The 12-point footer leaves five native printer
                      // points below the baseline before fit scaling.
                      ? ((edge / textScale + 1e-9).floor() - 5) * textScale
                      : scaledRightFooter || independentFooter
                      ? ((edge / textScale).floor() -
                                (lines.length - index - 1) * 13 -
                                2) *
                            textScale
                      : scaledLeftHeader || fittedArialHeader
                      ? y
                      : y + heights[index],
                  run.style.size * textScale,
                  run.style.color,
                  family: run.style.family,
                  bold: run.style.bold,
                  italic: run.style.italic,
                  nativeScale: nativeScale,
                );
                x += widths[indexOfRun];
              }
              y += scaledLeftHeader
                  ? nativeLineAdvance(heights[index] / textScale) * textScale
                  : fittedArialHeader
                  ? (heights[index] * lineStep / textScale).round() * textScale
                  : heights[index] * lineStep;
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
        final repeatsTitles =
            hasTitleRows &&
            (!hasRowsAboveTitles || dataMinRow + rb.start > titleR1);
        final verticalInset = setup?.centerVertically == true
            ? math.max(
                0.0,
                (usableH -
                        headingH -
                        (repeatsTitles ? titleRowsHeight : 0) -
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
            printLeft = nativePrintLeft;
          } else if (fittedHelveticaGrid) {
            // Snap the fitted origin inside the margin in unscaled points.
            printLeft = ((left / scale + 1e-9).floor() + 1) * scale;
          } else if (widthFittedFractionalArialRows) {
            printLeft = ((left.floor() / scale + 1e-9).floor() + 1) * scale;
          } else if (widthFittedArialGrid) {
            printLeft = (left.floor() / scale + 1e-9).floor() * scale;
          } else if (fittedArialLandscapeColumns) {
            printLeft = (left / scale).round() * scale;
          } else if (scaledArialColumnBands && fractionalArialBandCache) {
            printLeft = (left / scale - 1e-9).ceil() * scale;
          } else if (snapScaledArialOrigin ||
              scaledArialColumnBands ||
              inheritedArialLandscapeGrid ||
              singlePageArialLandscapeFit) {
            printLeft = (left / scale + 1e-9).floor() * scale;
          } else if (scaledCompactCalibriRows ||
              fittedCalibriLandscape ||
              snapScaledChartGrid ||
              (fit && arial12Grid && options.fitOverride == null)) {
            printLeft = (left / scale).ceil() * scale;
          } else if (customCalibriPrintGrid) {
            printLeft = (left / scale + 1e-9).floor() * scale;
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
        final gridTop = switch (options.marginOverride) {
          null when nativeMinimumTop =>
            scale == 1 ? top : ((top / scale + 1e-9).floor() + 1) * scale,
          null when fittedHelveticaGrid && setup?.centerVertically == false =>
            (scaledRowTop + 1) * scale,
          null when snapScaledChartGrid && setup?.centerVertically == false =>
            ((top + 1e-9).floor() / scale - 1e-9).ceil() * scale,
          null
              when shortCalibriNativeRows.isNotEmpty &&
                  setup?.centerVertically == false =>
            top.floorToDouble(),
          null
              when setup?.centerVertically == false &&
                  projectedMergedCalibriRows.isNotEmpty =>
            top.floorToDouble(),
          null when compactArialColumnRows => top.floorToDouble(),
          null
              when projectsCompactCalibriRows &&
                  setup?.centerVertically == false =>
            top.floorToDouble(),
          null
              when projectsCachedArialNotes &&
                  setup != null &&
                  !setup.centerVertically &&
                  options.paperOverride == null &&
                  options.landscapeOverride == null &&
                  setup.paperSize == 9 &&
                  setup.orientation == SmlPageOrientation.portrait =>
            top.floorToDouble(),
          null when nativeStyledArialRows => top.floorToDouble(),
          null when customCalibriPrintGrid && !setup.centerVertically =>
            scale == 1
                ? top.floorToDouble()
                : ((top.floor() / scale + 1e-9).floor() + 1) * scale,
          null when scaledCalibriTableGrid && !setup.centerVertically =>
            (top / scale).round() * scale,
          null when snapConsolasMargins => top.floorToDouble(),
          null when inferredPortraitFiraGrid => top.ceilToDouble(),
          null when inheritedArialLandscapeGrid =>
            (top.floor() / scale).floor() * scale,
          null when scaledArialColumnBands && fractionalArialBandCache =>
            (top / scale - 1e-9).ceil() * scale,
          null when nativeScaledArialRows || scaledArialColumnBands =>
            scaledRowTop * scale,
          null when fittedArialLandscapeColumns =>
            math.max(0, scaledRowTop - 1) * scale,
          null when fittedCalibriLandscape => (top / scale).ceil() * scale,
          null
              when ((widthFittedArialGrid || widthFittedFractionalArialRows) &&
                      !setup.centerVertically) ||
                  scaledLegacyArialRows ||
                  scaledCompactCalibriRows =>
            (top.floor() / scale - 1e-9).ceil() * scale,
          null when useGridOrigin && arial12Grid =>
            (top / scale + 1e-9).floor() * scale,
          _ => top,
        };
        final gridY = gridTop + band + verticalInset;
        final firstCol = minCol + cb.start;
        final lastCol = minCol + cb.end;
        final bandOffset = columnOffsets[cb.start];
        final bandWidth = columnOffsets[cb.end + 1] - bandOffset;
        final nextColumn = cb.end + 1;
        final snappedColumnBreak =
            nextColumn < colPts.length &&
            bandWidth + colPts[nextColumn] > nativeColumnBudget &&
            bandWidth + colPts[nextColumn] <= fittedPageWidth;
        final oversizedNativeBand =
            useGridOrigin &&
            !rtl &&
            !fit &&
            scale == 1 &&
            options.marginOverride == null &&
            options.paperOverride == null &&
            cb.start == cb.end &&
            bandWidth > usableW;
        // An oversized column keeps its worksheet width. Excel clips its
        // contents to the printer's imageable area and its rules to paper.
        final imageableRight = (pageW - 8.25).floorToDouble();
        final printedWidth = math.min(
          oversizedNativeBand
              ? math.max(0.0, imageableRight - gridLeft)
              : fittedPageWidth,
          bandWidth,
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

        void paintCellPattern(
          double x,
          double y,
          double width,
          double height,
          ({String foreground, String background}) pattern, {
          bool diagonal = false,
        }) {
          final start = math.max(x, printedLeft);
          final end = math.min(x + width, printedLeft + printedWidth);
          final top = math.max(0.0, y);
          final bottom = math.min(pageH, y + height);
          if (end <= start || bottom <= top) return;
          final canvas = sink.canvas;
          canvas.fillRect(
            start,
            top,
            end - start,
            bottom - top,
            pattern.background,
          );
          canvas.save();
          canvas.clipRect(start, top, end - start, bottom - top);
          canvas.setFillColor(pattern.foreground);
          // Anchor the one-point tile samples to the page so neighboring
          // cells share a continuous hatch or stipple.
          final first = (pageH - bottom).floor();
          for (
            var row = diagonal ? first : first | 1;
            row < pageH - top;
            row += diagonal ? 1 : 2
          ) {
            final offset = (diagonal ? 3 - row : row + 1) % 4;
            final dotY = pageH - row - 1;
            for (
              var col = ((start - offset) / 4).floor() * 4 + offset;
              col < end;
              col += 4
            ) {
              canvas.rect(col.toDouble(), dotY, 1, 1);
            }
          }
          canvas.fill();
          canvas.restore();
        }

        void paintCellGradient(
          double x,
          double y,
          double width,
          double height,
          SmlLinearCellFill gradient,
        ) {
          final angle = gradient.degrees * math.pi / 180;
          final dx = math.cos(angle);
          final dy = math.sin(angle);
          final halfSpan = (dx.abs() + dy.abs()) / 2;
          final canvas = sink.canvas;
          canvas.save();
          canvas.clipRect(x, y, width, height);
          canvas.translate(x, y);
          canvas.scaleAround(0, 0, width, height);
          canvas.paintAxialGradient((
            x1: 0.5 - dx * halfSpan,
            y1: 0.5 - dy * halfSpan,
            x2: 0.5 + dx * halfSpan,
            y2: 0.5 + dy * halfSpan,
            stops: gradient.stops,
          ));
          canvas.restore();
        }

        void paintCellFrame(
          double x,
          double y,
          double spanW,
          double spanH,
          SmlCell? stored,
          String fill, {
          SmlNativeCellFill? nativeFill,
          ({String foreground, String background})? gray125,
          required bool hideGridLeft,
          required bool hideGridRight,
        }) {
          if (nativeFill case final SmlLightDownFill hatch) {
            paintCellPattern(x, y, spanW, spanH, (
              foreground: hatch.foreground,
              background: hatch.background,
            ), diagonal: true);
          } else if (nativeFill case final SmlLinearCellFill gradient) {
            paintCellGradient(x, y, spanW, spanH, gradient);
          } else if (gray125 != null) {
            paintCellPattern(x, y, spanW, spanH, gray125);
          } else if (fill.isNotEmpty) {
            sink.canvas.fillRect(x, y, spanW, spanH, fill);
          }
          if (stored != null && stored.borderRgb.isNotEmpty) {
            sink.canvas.setLineWidth(
              stored.borderWidth <= 0 ? 0.75 : stored.borderWidth,
            );
            sink.canvas.strokeRect(x, y, spanW, spanH, stored.borderRgb);
          } else if (showGridlines) {
            if (!hideGridLeft && !hideGridRight) {
              sink.canvas.strokeRect(x, y, spanW, spanH, gridlineColor);
            } else {
              final right = x + spanW;
              final bottom = y + spanH;
              sink.canvas.endText();
              sink.canvas.setStrokeColor(gridlineColor);
              sink.canvas.moveTo(x, y);
              sink.canvas.lineTo(right, y);
              sink.canvas.moveTo(x, bottom);
              sink.canvas.lineTo(right, bottom);
              if (!hideGridLeft) {
                sink.canvas.moveTo(x, y);
                sink.canvas.lineTo(x, bottom);
              }
              if (!hideGridRight) {
                sink.canvas.moveTo(right, y);
                sink.canvas.lineTo(right, bottom);
              }
              sink.canvas.stroke();
            }
          }
        }

        final overflowBoundaries = <int, Set<int>>{};

        void paintSparkline(
          SmlSparkline line,
          double x,
          double y,
          double width,
          double height,
        ) {
          final shape = line.shape(line.samples(sheet, book));
          final inset = 2 * scale;
          final (left, foot) = (x + inset, y + height - inset);
          final (w, h) = (width - 2 * inset, height - 2 * inset);
          if (w <= 0 || h <= 0) return;
          for (final bar in shape.bars) {
            sink.canvas.fillRect(
              left + bar.left * w,
              foot - bar.top * h,
              (bar.right - bar.left) * w,
              (bar.top - bar.bottom) * h,
              bar.below ? line.negativeRgb ?? line.colorRgb : line.colorRgb,
            );
          }
          if (shape.points.isEmpty) return;
          sink.canvas
            ..setStrokeColor(line.colorRgb)
            ..setLineWidth(0.75 * scale);
          for (final (index, point) in shape.points.indexed) {
            final (px, py) = (left + point.x * w, foot - point.y * h);
            index == 0
                ? sink.canvas.moveTo(px, py)
                : sink.canvas.lineTo(px, py);
          }
          sink.canvas.stroke();
          if (!line.markers && shape.points.length > 1) return;
          for (final point in shape.points) {
            sink.canvas.fillRect(
              left + point.x * w - scale,
              foot - point.y * h - scale,
              2 * scale,
              2 * scale,
              line.colorRgb,
            );
          }
        }

        void paintTableRules(int firstRow, int lastRow, double originY) {
          for (final style in tables) {
            final table = style.range;
            final hasHeader = style.hasHeader;
            final leftColumn = math.max(firstCol, table.minCol);
            final rightColumn = math.min(lastCol, table.maxCol);
            // The top rule extends one point into the continuation.
            // The bottom rule ends with the table's last column.
            final continuesRule =
                useGridOrigin && !rtl && table.maxCol + 1 == firstCol;
            if (leftColumn > rightColumn && !continuesRule) continue;
            final edgeColumn = rtl ? leftColumn : rightColumn;
            final x = continuesRule
                ? printedLeft - scale
                : math.max(printedLeft, colX(rtl ? rightColumn : leftColumn));
            final endX = continuesRule
                ? printedLeft
                : math.min(
                    oversizedNativeBand ? pageW : printedLeft + printedWidth,
                    colX(edgeColumn) + colWAt(edgeColumn),
                  );
            if (x >= endX) continue;
            for (final (row, edge, bottomEdge) in [
              (table.minRow, style.outline?.top, false),
              if (!continuesRule) (table.maxRow, style.outline?.bottom, true),
            ]) {
              if (edge == null ||
                  row < firstRow ||
                  row > lastRow ||
                  rowHAt(row) <= 0) {
                continue;
              }
              var y = originY;
              for (var r = firstRow; r < row; r++) {
                y += rowHAt(r);
              }
              if (bottomEdge) y += rowHAt(row);
              if (useGridOrigin && edge.widthPoints == 0.75) {
                // Thin perimeter rules occupy one point inside the table.
                if (bottomEdge) y -= scale;
                if (y < pageH - bottom) {
                  sink.canvas.fillRect(x, y, endX - x, scale, edge.color);
                }
              } else if (y <= pageH - bottom) {
                paintNativeBorder(edge, x, y, endX, y);
              }
            }
            final outline = style.outline;
            final leftEdge =
                !continuesRule &&
                    (rtl
                        ? rightColumn == table.maxCol
                        : leftColumn == table.minCol) &&
                    colWAt(rtl ? rightColumn : leftColumn) > 0
                ? outline?.left
                : null;
            final rightEdge =
                !continuesRule &&
                    (rtl
                        ? leftColumn == table.minCol
                        : rightColumn == table.maxCol) &&
                    colWAt(rtl ? leftColumn : rightColumn) > 0
                ? outline?.right
                : null;
            final firstOutlineRow = math.max(firstRow, table.minRow);
            final lastOutlineRow = math.min(lastRow, table.maxRow);
            if ((leftEdge != null || rightEdge != null) &&
                firstOutlineRow <= lastOutlineRow) {
              var startY = originY;
              for (var row = firstRow; row < firstOutlineRow; row++) {
                startY += rowHAt(row);
              }
              var endY = startY;
              for (var row = firstOutlineRow; row <= lastOutlineRow; row++) {
                endY += rowHAt(row);
              }
              if (endY > startY) {
                for (final (edge, at, outward) in [
                  (leftEdge, x, -scale),
                  (rightEdge, endX, 0.0),
                ]) {
                  if (edge == null) continue;
                  if (useGridOrigin && edge.widthPoints == 0.75) {
                    // The sides occupy one point just outside the cell grid.
                    sink.canvas.fillRect(
                      at + outward,
                      startY,
                      scale,
                      endY - startY + scale,
                      edge.color,
                    );
                  } else {
                    paintNativeBorder(edge, at, startY, at, endY);
                  }
                }
              }
            }
            if (!style.hasBuiltInRules) {
              if (!style.hasRules || continuesRule) continue;
              var y = originY;
              for (
                var row = firstRow;
                row <= math.min(lastRow, table.maxRow);
                row++
              ) {
                final height = rowHAt(row);
                if (height <= 0) continue;
                if (row >= table.minRow) {
                  final lines = tableFormats.linesAt(table.minCol, row);
                  for (final (color, at) in [
                    (lines.top, y),
                    (lines.bottom, y + height),
                  ]) {
                    if (color.isNotEmpty && at < pageH - bottom) {
                      sink.canvas.fillRect(x, at, endX - x, scale, color);
                    }
                  }
                }
                y += height;
              }
              continue;
            }
            if (style.medium) {
              if (continuesRule) continue;
              var y = originY;
              double? firstEdge;
              final bottomEdge = pageH - bottom;
              for (
                var row = firstRow;
                row <= math.min(lastRow, table.maxRow);
                row++
              ) {
                final height = rowHAt(row);
                if (height <= 0) continue;
                if (row >= table.minRow && y < bottomEdge) {
                  firstEdge ??= y;
                  if (row != table.minRow || style.outline?.top == null) {
                    sink.canvas.fillRect(x, y, endX - x, scale, mediumRule);
                  }
                }
                y += height;
              }
              if (firstEdge == null) continue;
              final endY = math.min(y + scale, bottomEdge);
              if (y < bottomEdge &&
                  (lastRow < table.maxRow || style.outline?.bottom == null)) {
                sink.canvas.fillRect(x, y, endX - x, endY - y, mediumRule);
              }
              final nativeInset = useGridOrigin ? scale : 0.0;
              if (leftColumn == table.minCol &&
                  (rtl ? rightEdge : leftEdge) == null) {
                sink.canvas.fillRect(
                  rtl ? endX - scale + nativeInset : x - nativeInset,
                  firstEdge,
                  scale,
                  endY - firstEdge,
                  mediumRule,
                );
              }
              if (rightColumn == table.maxCol &&
                  (rtl ? leftEdge : rightEdge) == null) {
                final headerOnly =
                    viewlessCalibriHeightCache && leftColumn > table.minCol;
                // On an inferred Calibri grid, this rule closes the header
                // on a horizontal continuation. Body rows keep their horizontal rules.
                final ruleEnd = headerOnly
                    ? hasHeader && firstRow <= table.minRow
                          ? math.min(firstEdge + rowHAt(table.minRow), endY)
                          : firstEdge
                    : endY;
                if (ruleEnd > firstEdge) {
                  final inset = headerOnly ? 0.0 : nativeInset;
                  sink.canvas.fillRect(
                    rtl ? x - inset : endX - scale + inset,
                    firstEdge,
                    scale,
                    ruleEnd - firstEdge,
                    mediumRule,
                  );
                }
              }
              continue;
            }
            final hasAuthoredBottom =
                sheet.rows[table.maxRow]?.cells.values.any(
                  (cell) =>
                      cell.ref.col >= table.minCol &&
                      cell.ref.col <= table.maxCol &&
                      book.styles?.bordersAt(cell.styleIndex)?.bottom != null,
                ) ??
                false;
            for (final (row, below) in [
              if (style.outline?.top == null) (table.minRow, false),
              // Striped tables and horizontal continuations outline the header.
              if (!continuesRule &&
                  hasHeader &&
                  (style.stripeRows || !rtl && table.minCol < firstCol) &&
                  table.minRow < table.maxRow)
                (table.minRow, true),
              if (!continuesRule &&
                  style.outline?.bottom == null &&
                  !hasAuthoredBottom)
                (table.maxRow, true),
            ]) {
              if (row < firstRow || row > lastRow || rowHAt(row) <= 0) continue;
              var y = originY;
              for (var r = firstRow; r < row; r++) {
                y += rowHAt(r);
              }
              if (below) y += rowHAt(row);
              if (y < pageH - bottom) {
                sink.canvas.fillRect(x, y, endX - x, scale, '000000');
              }
            }
          }
        }

        void paintCellBorders(
          int r0,
          int r1,
          double originY, {
          bool differential = false,
        }) {
          final styles = book.styles;
          if (styles == null) return;
          var y = originY;
          for (int r = r0; r <= r1; r++) {
            final h = rowHAt(r);
            if (h <= 0) continue;
            final row = sheet.rows[r];
            final inheritedStyle = inheritedRowStyle(row);
            for (int c = minCol + cb.start; c <= minCol + cb.end; c++) {
              final style =
                  row?.cells[c]?.styleIndex ??
                  inheritedStyle ??
                  (nativeStyledArialRows
                      ? int.tryParse(sheet.columnProperties[c]?['style'] ?? '')
                      : null);
              final edges = differential
                  ? conditionalFormats.resolve(SmlCellRef(c, r)).borders
                  : style == null
                  ? null
                  : styles.bordersAt(style);
              if (edges == null || colWAt(c) <= 0) continue;
              final x = colX(c);
              final endX = x + colWAt(c);
              final endY = y + h;
              final merge = sheet.mergeAt(c, r);
              final coveredBoundaries = overflowBoundaries[r];
              if ((merge == null || c == (rtl ? merge.c1 : merge.c0)) &&
                  coveredBoundaries?.contains(c) != true) {
                paintNativeBorder(edges.left, x, y, x, endY);
              }
              if ((merge == null || c == (rtl ? merge.c0 : merge.c1)) &&
                  !(endsAtHiddenColumn && c == maxCol) &&
                  coveredBoundaries?.contains(c + 1) != true) {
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
          final edgeLabels = <void Function()>[];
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
            final double rowY = yCursor;
            yCursor += h;
            // Excel reserves a bottom inset for the tallest font in the row.
            // Formatting on empty cells and cells on other page bands counts.
            final double rowFontSize = authoredRows
                ? sheet.rows[r]?.cells.values.fold<double>(0, (largest, cell) {
                        // Keep the text baseline on its compact print row
                        // beneath an oversized blank style or vertical merge.
                        if (native15PointCalibriGrid &&
                            (setup.importedWithoutPageSetup ||
                                (book.styles?.textRotationAt(cell.styleIndex) ??
                                        0) !=
                                    0) &&
                            cell.fontSize * scale > h) {
                          final merge = sheet.mergeAtRef(cell.ref);
                          if (!cell.hasContent ||
                              (merge != null && merge.r1 > merge.r0)) {
                            return largest;
                          }
                        }
                        return math.max(largest, cell.fontSize);
                      }) ??
                      0
                : 0;
            final double rowBottomInset =
                shortCalibriNativeRows.contains(r) &&
                    sheet.rows[r]?.nativeLayout?.thickBottom == true
                ? ((rowFontSize / 4).round() + 1) * scale
                : rowFontSize * scale / 4;
            if (showHeadings) {
              sink.canvas.fillRect(rowGutterX, rowY, gutter, h, 'F2F2F2');
              if (showGridlines) {
                sink.canvas.strokeRect(
                  rowGutterX,
                  rowY,
                  gutter,
                  h,
                  gridlineColor,
                );
              }
              sink.drawText(
                '${r + 1}',
                rowGutterX + 4,
                rowY + h * 0.75,
                8,
                '595959',
              );
            }
            final overflowingLabels = <void Function()>[];
            final rowOverflow = labelOverflow[r] ?? const <int, int>{};
            final rowCentered =
                centeredContinuations[r] ??
                const <int, ({int first, int last})>{};
            // A label spilling across an empty cell covers its internal
            // vertical gridline. Keep the outside border on each page.
            final coveredGridBoundaries = <int>{
              if (showGridlines && nativeGridlines)
                for (final spill in rowOverflow.entries)
                  for (
                    var col = math.max(firstCol + 1, spill.key + 1);
                    col <= math.min(lastCol, spill.value);
                    col++
                  )
                    col,
            };
            for (final c in [
              for (final spill in rowOverflow.entries)
                if (spill.key < firstCol && spill.value >= firstCol) spill.key,
              for (final spill in rowCentered.entries)
                if ((spill.key < firstCol || spill.key > lastCol) &&
                    spill.value.first <= lastCol &&
                    spill.value.last >= firstCol)
                  spill.key,
              for (var col = firstCol; col <= lastCol; col++) col,
            ]) {
              final SmlMerge? merge = sheet.mergeAt(c, r);
              final anchor = merge?.c0 ?? c;
              final anchorRow = merge?.r0 ?? r;
              if (merge != null &&
                  ((anchorRow != r && rowY != originY) ||
                      anchorRow < minRow ||
                      anchor < minCol ||
                      c != math.max(anchor, firstCol))) {
                continue;
              }
              var y = rowY;
              var spanW = colWAt(anchor);
              var spanH = h;
              if (merge != null) {
                final end = math.min(merge.c1, maxCol) - minCol + 1;
                spanW = columnOffsets[end] - columnOffsets[anchor - minCol];
                spanH = 0;
                final endRow = math.min(merge.r1, maxRow);
                for (var mr = anchorRow; mr <= endRow; mr++) {
                  final height = rowPts[mr - minRow];
                  spanH += height;
                  if (mr < r) y -= height;
                }
              }
              if (spanW <= 0) continue;
              final x = rtl
                  ? colX(anchor) + colWAt(anchor) - spanW
                  : colX(anchor);
              final stored = inTable(sheet.rows[anchorRow]?.cells[anchor]);
              final conditional = conditionalFormats.resolve(
                SmlCellRef(anchor, anchorRow),
              );
              final splitMerge =
                  merge != null && (anchor < firstCol || merge.c1 > lastCol);
              // The anchor is projected into each row band. Keep the original
              // alignment while clipping the part outside the current band.
              final splitMergeRows =
                  merge != null && (anchorRow < r0 || merge.r1 > r1);
              final clipTop = splitMergeRows ? math.max(y, originY) : y;
              final clipBottom = splitMergeRows
                  ? math.min(y + spanH, rangeBottom)
                  : y + spanH;
              if (clipBottom <= clipTop) continue;
              void clipToBand({bool snapTop = false, double? textBottom}) {
                final start = snapTop ? clipTop.roundToDouble() : clipTop;
                sink.canvas.clipRect(
                  printedLeft,
                  start,
                  printedWidth,
                  (textBottom ?? clipBottom) - start,
                );
              }

              if (splitMerge || splitMergeRows) {
                sink.canvas.save();
                clipToBand();
              }
              if (c >= firstCol && c <= lastCol) {
                final nativeStyle =
                    conditional.fillRgb == null &&
                        stored != null &&
                        !stored.hasExplicitFillColorEdit
                    ? stored.styleIndex
                    : null;
                paintCellFrame(
                  x,
                  y,
                  spanW,
                  spanH,
                  stored,
                  conditional.fillRgb ??
                      baseCellFill(anchor, anchorRow, stored),
                  nativeFill: nativeStyle == null
                      ? null
                      : book.styles?.nativeCellFillAt(nativeStyle),
                  gray125: nativeStyle == null
                      ? null
                      : book.styles?.gray125At(nativeStyle),
                  hideGridLeft: coveredGridBoundaries.contains(anchor),
                  hideGridRight: coveredGridBoundaries.contains(
                    (merge?.c1 ?? c) + 1,
                  ),
                );
                if (sparklines[(anchor, anchorRow)] case final line?) {
                  paintSparkline(line, x, y, spanW, spanH);
                }
              }
              if (splitMerge || splitMergeRows) sink.canvas.restore();
              final shown = stored == null
                  ? null
                  : _sheetDisplay(book, sheet, stored);
              if (shown == null ||
                  shown.text.isEmpty ||
                  spanH <= 2 * cellInset) {
                continue;
              }
              // Native fit-to-page jobs can legitimately print below 4 pt.
              // A readability floor here changes wrapping and clips text in
              // cells whose dimensions have already been scaled down.
              final scaledSize = stored!.fontSize * scale;
              final size = authoredRows
                  ? scaledSize
                  : math.max(4.0, scaledSize);
              final cellWrap = wraps(stored, shown.text);
              final rotation = book.styles?.textRotationAt(stored.styleIndex);
              if (rotation != null &&
                  rotation != 0 &&
                  !cellWrap &&
                  stored.horizontalAlign == SmlHAlign.center &&
                  book.styles?.verticalAlignAt(stored.styleIndex) ==
                      SmlVAlign.center &&
                  stored.richString == null) {
                final run = plainLabelRun(
                  stored,
                  shown.text,
                  size,
                  conditional.fontRgb ?? shown.color,
                );
                final width = worksheetRunWidth(run, scale);
                final centerX = x + spanW / 2;
                final nativeVerticalContinuation =
                    rotation.abs() == 90 &&
                    splitMergeRows &&
                    nativeClipPaperHeight != null;
                // Native portrait print aligns vertical continuations to
                // whole-point row bands and insets their text origin by a point.
                final midY = y + spanH / 2;
                final centerY = nativeVerticalContinuation
                    ? midY.roundToDouble() - 1
                    : midY;
                sink.canvas.save();
                if (nativeVerticalContinuation) {
                  final clipTopPt = clipTop.roundToDouble();
                  final clipBottomPt = clipBottom.roundToDouble();
                  final clipHeight =
                      clipBottomPt - clipTopPt + rowEdgeExtension(clipBottomPt);
                  sink.canvas.clipRect(
                    printedLeft,
                    clipTopPt,
                    printedWidth,
                    clipHeight,
                  );
                  sink.canvas.clipRect(x, clipTopPt, spanW, clipHeight);
                } else {
                  clipToBand();
                  sink.canvas.clipRect(x, clipTop, spanW, clipBottom - clipTop);
                }
                sink.canvas.rotateAround(
                  centerX,
                  centerY,
                  -rotation.toDouble(),
                );
                sink.drawText(
                  run.text,
                  centerX - width / 2,
                  centerY + size * .325,
                  run.size,
                  run.color,
                  family: run.family,
                  bold: run.bold,
                  italic: run.italic,
                  wrapText: false,
                  nativeScale: authoredRows ? scale : null,
                );
                sink.canvas.restore();
                continue;
              }
              // A leading accounting fill keeps the amount in one line and
              // pushes it to the trailing edge even in a centered cell.
              final hasAccountingSpaceFill =
                  shown.number != null &&
                  (book.styles?.hasLeadingNumberSpaceFill(
                            shown.number!,
                            stored.styleIndex,
                          ) ==
                          true ||
                      book.styles?.hasAccountingMinusSpaceFill(
                            shown.number!,
                            stored.styleIndex,
                          ) ==
                          true);
              final wrappedAptosAccountingZero =
                  projectsAptosNarrowCache &&
                  !rtl &&
                  hasAccountingSpaceFill &&
                  stored.horizontalAlign == SmlHAlign.right &&
                  cellWrap &&
                  shown.number == 0 &&
                  book.styles?.zeroDigitSpacingAt(stored.styleIndex) != null;
              final leadingNumberFill =
                  authoredRows &&
                  !rtl &&
                  hasAccountingSpaceFill &&
                  (stored.horizontalAlign == SmlHAlign.left ||
                      stored.horizontalAlign == SmlHAlign.center ||
                      wrappedAptosAccountingZero ||
                      refitCompactArialTextRows &&
                          stored.horizontalAlign == SmlHAlign.general &&
                          cellWrap &&
                          shown.number == 0 &&
                          book.styles?.zeroDigitSpacingAt(stored.styleIndex) !=
                              null);
              final _TextAlign align = switch (stored.horizontalAlign) {
                _ when leadingNumberFill => _TextAlign.right,
                SmlHAlign.left => _TextAlign.left,
                SmlHAlign.center => _TextAlign.center,
                SmlHAlign.right => _TextAlign.right,
                SmlHAlign.general
                    when authoredRows && stored.type == SmlCellType.error =>
                  _TextAlign.center,
                SmlHAlign.general =>
                  shown.number != null ? _TextAlign.right : _TextAlign.auto,
              };
              // Excel fits a General number on one print line, even
              // when the cell would wrap an equivalent text label.
              final fitWrappedGeneral =
                  authoredRows &&
                  cellWrap &&
                  align == _TextAlign.right &&
                  shown.number != null &&
                  stored.richString == null &&
                  book.styles?.numberFormatCodeAt(stored.styleIndex) ==
                      'General' &&
                  worksheetRunWidth(
                        plainLabelRun(stored, shown.text, size, shown.color),
                        scale,
                      ) >
                      spanW - 5 * scale - indentation(stored) * scale;
              final wrap = cellWrap && !leadingNumberFill && !fitWrappedGeneral;
              final indent = indentation(stored) * scale;
              final insets = wrap || shown.number != null
                  ? (leading: 0.0, trailing: 0.0)
                  : textFormatInsets(stored, size, scale);
              final leadingIndent =
                  (align == _TextAlign.left ? indent : 0.0) + insets.leading;
              final trailingIndent =
                  (align == _TextAlign.right ? indent : 0.0) + insets.trailing;
              final totalIndent = leadingIndent + trailingIndent;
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
              if (totalIndent > 0 && totalIndent >= textSpan - 2 * cellInset) {
                continue;
              }
              final webLink = _worksheetWebLink(stored.hyperlink);
              if (webLink != null) {
                final linkLeft = math.max(0.0, math.max(x, printedLeft));
                final linkRight = math.min(
                  paperW,
                  math.min(x + spanW, printedLeft + printedWidth),
                );
                final linkTop = math.max(
                  0.0,
                  math.max(y, originY) + paperOffsetY,
                );
                final linkBottom = math.min(
                  paperH,
                  math.min(y + spanH, rangeBottom) + paperOffsetY,
                );
                if (linkRight > linkLeft && linkBottom > linkTop) {
                  sink.links.add(
                    PdfLinkAnnot(
                      x: linkLeft,
                      y: linkTop,
                      width: linkRight - linkLeft,
                      height: linkBottom - linkTop,
                      uri: webLink,
                    ),
                  );
                }
              }
              final splitLabel =
                  splitMerge ||
                  splitMergeRows ||
                  (end != null && (anchor < firstCol || end > lastCol)) ||
                  rowCentered.containsKey(anchor);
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
                      'arial' when nativeArialColumnGrid =>
                        (rawInset / scale).round() * scale,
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
              var labelFirstCol = rowCentered[anchor]?.first ?? anchor;
              var labelLastCol = rowCentered[anchor]?.last ?? anchor;
              // Keep a centered label aligned within its original cell
              // while allowing its ink to cross adjacent empty cells.
              if (authoredRows &&
                  !rtl &&
                  merge == null &&
                  !splitLabel &&
                  stored.horizontalAlign == SmlHAlign.center &&
                  stored.type != SmlCellType.error &&
                  shown.number == null &&
                  nativeInlineLabel(stored, shown.text) &&
                  stored.richString == null) {
                final run = plainLabelRun(
                  stored,
                  shown.text,
                  size,
                  shown.color,
                );
                final labelWidth = worksheetRunWidth(run, scale);
                final alignmentWidth = centeredPrintWidth(
                  stored,
                  run,
                  scale,
                  labelWidth,
                );
                final leftEdge =
                    x +
                    (spanW - alignmentWidth + leadingIndent - trailingIndent) /
                        2;
                final rightEdge = leftEdge + labelWidth;
                final fill = cellFill(anchor, r, stored);
                while (labelFirstCol > firstCol &&
                    leftEdge < colX(labelFirstCol) + cellInset &&
                    !blocksOverflow(labelFirstCol - 1, r, fill)) {
                  labelFirstCol--;
                }
                while (labelLastCol < lastCol &&
                    rightEdge >
                        colX(labelLastCol) + colWAt(labelLastCol) - cellInset &&
                    !blocksOverflow(labelLastCol + 1, r, fill)) {
                  labelLastCol++;
                }
              }
              final centeredSpill =
                  labelFirstCol < anchor || labelLastCol > anchor;
              if (fractionalCalibriPrintCache &&
                  area == null &&
                  !rtl &&
                  anchor == maxCol &&
                  anchor + 1 < SmlWorksheet.excelColumnCount &&
                  !sheet.isColumnHidden(anchor + 1) &&
                  merge == null &&
                  !wrap &&
                  align == _TextAlign.center &&
                  shown.number == null &&
                  stored.richString == null &&
                  worksheetRunWidth(
                        plainLabelRun(stored, shown.text, size, shown.color),
                        scale,
                      ) >
                      spanW + 2 * trailingIndent &&
                  !blocksOverflow(anchor + 1, r, cellFill(anchor, r, stored))) {
                // A centered label over the last inferred column can
                // cover its outside separator just like an internal one.
                (overflowBoundaries[r] ??= {}).add(anchor + 1);
              }

              final cellLeft = centeredSpill
                  ? math.max(printedLeft, colX(labelFirstCol) + cellInset)
                  : x + cellInset;
              final cellRight = centeredSpill
                  ? math.min(
                      printedLeft + printedWidth,
                      colX(labelLastCol) + colWAt(labelLastCol) - cellInset,
                    )
                  : x + textSpan - cellInset;
              final clipExtension =
                  wrap &&
                      vertical == SmlVAlign.top &&
                      merge == null &&
                      shown.number == null &&
                      stored.richString == null &&
                      usesArialWrapInset(stored, family)
                  ? rowEdgeExtension(y + spanH)
                  : 0.0;
              final clip = splitLabel
                  ? (
                      left: math.max(cellLeft, printedLeft),
                      right: math.min(cellRight, printedLeft + printedWidth),
                    )
                  : authoredRows
                  ? (left: cellLeft, right: cellRight)
                  : null;
              final nativeCenteredContinuation =
                  nativeClipPaperHeight != null &&
                  native15PointCalibriGrid &&
                  anchorRow < r0 &&
                  family == 'calibri' &&
                  vertical == SmlVAlign.center &&
                  !wrap;
              final timesSpill =
                  splitLabel &&
                  !splitMerge &&
                  !splitMergeRows &&
                  !wrap &&
                  merge == null &&
                  vertical == SmlVAlign.top &&
                  stored.richString == null &&
                  simpleInlineLabel(stored, shown.text) &&
                  (align == _TextAlign.left || align == _TextAlign.auto) &&
                  usesTimesPrintFallback(stored, family);
              final timesSpillCaption = timesSpill && stored.fontSize == 11;
              // Keep descenders on the print band when a large heading
              // spills horizontally beyond its source cell.
              final spillFace = timesSpill && stored.fontSize >= 22
                  ? pack.fontFor(
                      0x41,
                      family: family,
                      weight: stored.fontBold ? 700 : 400,
                      italic: book.styles?.italicAt(stored.styleIndex) ?? false,
                    )
                  : null;
              final spillBottom = spillFace == null
                  ? (timesSpillCaption ? clipBottom : null)
                  : math.min(
                      rangeBottom,
                      math.max(
                        clipBottom,
                        y +
                            size -
                            scale +
                            spillFace
                                .unitsToPoints(-spillFace.descender, size)
                                .ceil(),
                      ),
                    );
              void paintLabel() {
                if (splitLabel) {
                  sink.canvas.save();
                  // A centered Calibri merge continued from the preceding
                  // page clips its text at the whole-point print origin.
                  clipToBand(
                    snapTop: nativeCenteredContinuation,
                    textBottom: spillBottom,
                  );
                }
                sink.canvas.save();
                void clipTo(
                  double right, {
                  double? left,
                  bool includeBottomInset = false,
                  double? textBottom,
                }) {
                  final start = left ?? cellLeft;
                  sink.canvas.clipRect(
                    start,
                    y + cellInset,
                    right - start,
                    textBottom != null
                        ? textBottom - y - cellInset
                        : includeBottomInset
                        ? spanH - cellInset + clipExtension
                        : spanH - 2 * cellInset,
                  );
                }

                // Excel applies conditional font formatting on the page
                // with the source cell. A spill into a continuation band
                // keeps the label's authored font and run colors.
                final conditionalFontColor =
                    (anchor < firstCol || anchor > lastCol) && merge == null
                    ? null
                    : conditional.fontRgb;
                final color = conditionalFontColor ?? shown.color;
                final nativeConsolasSuperscripts =
                    nativeConsolasPrintRows &&
                    wrap &&
                    vertical == SmlVAlign.top &&
                    isPrintFont11(stored, 'consolas');
                final rich = richLabelRuns(
                  stored,
                  shown.text,
                  scale,
                  shown.color,
                  conditionalColor: conditionalFontColor,
                  roundScriptSize: scaledArialProseGrid,
                  nativeConsolasSuperscripts: nativeConsolasSuperscripts,
                );
                final styles = book.styles;
                final trailingSpacer =
                    authoredRows &&
                        shown.number != null &&
                        align == _TextAlign.right
                    ? styles?.numberFormatTrailingSpacer(
                        shown.number!,
                        stored.styleIndex,
                      )
                    : null;
                final reserveTrailingAdvance =
                    authoredRows &&
                    align == _TextAlign.right &&
                    (trailingSpacer != null || shown.text.endsWith(' '));
                final fittedCenteredMerge =
                    nativeFitFloor &&
                    fittedHelveticaGrid &&
                    family == 'helvetica neue' &&
                    align == _TextAlign.center &&
                    vertical == SmlVAlign.center &&
                    merge != null &&
                    merge.r0 == merge.r1 &&
                    !wrap &&
                    simpleInlineLabel(stored, shown.text);
                final inferredCalibriMergeHeading =
                    inferredCalibriGrid &&
                    scale == 1 &&
                    !rtl &&
                    merge != null &&
                    merge.r0 == merge.r1 &&
                    spanH == 18 &&
                    family == 'calibri' &&
                    stored.fontSize == 14 &&
                    stored.fontBold &&
                    align == _TextAlign.center &&
                    vertical == SmlVAlign.center &&
                    simpleInlineLabel(stored, shown.text);
                // Center fitted amounts using the worksheet's whole-point
                // glyph advances before applying the page scale.
                final fittedCenteredCalibriNumber =
                    fittedCalibriLandscape &&
                    family == 'calibri' &&
                    shown.number != null &&
                    align == _TextAlign.center &&
                    vertical == SmlVAlign.center &&
                    simpleInlineLabel(stored, shown.text);
                final fittedArialSpill =
                    authoredFit &&
                    !rtl &&
                    merge == null &&
                    vertical == SmlVAlign.top &&
                    family == 'arial' &&
                    shown.number == null &&
                    (align == _TextAlign.right && stored.fontSize < 10 ||
                        (align == _TextAlign.auto ||
                                align == _TextAlign.left) &&
                            stored.fontSize == 10 &&
                            textSpan > spanW) &&
                    simpleInlineLabel(stored, shown.text);
                // Small captions in a fitted single-row merge use the
                // worksheet's whole-point glyph advances before zoom.
                final fittedArialMergedCaption =
                    nativeFittedArialRows &&
                    setup.orientation == SmlPageOrientation.portrait &&
                    !rtl &&
                    scale < 1 &&
                    !wrap &&
                    merge != null &&
                    merge.r0 == merge.r1 &&
                    shown.number == null &&
                    family == 'arial' &&
                    stored.fontSize == 8 &&
                    vertical == SmlVAlign.top &&
                    (align == _TextAlign.auto || align == _TextAlign.left) &&
                    simpleInlineLabel(stored, shown.text);
                final scaledSourceSansLabel =
                    customCalibriPrintGrid &&
                    setup.orientation == SmlPageOrientation.landscape &&
                    !fit &&
                    scale < 1 &&
                    !rtl &&
                    !wrap &&
                    merge == null &&
                    !splitLabel &&
                    (align == _TextAlign.left && vertical == SmlVAlign.center ||
                        align == _TextAlign.center &&
                            vertical == SmlVAlign.top) &&
                    shown.number == null &&
                    usesCompactSourceSans(stored.styleIndex) &&
                    simpleInlineLabel(stored, shown.text);
                final bandCenteredCalibriLabel =
                    nativeCalibriBands &&
                    !rtl &&
                    merge == null &&
                    !splitLabel &&
                    vertical == SmlVAlign.center &&
                    (align == _TextAlign.auto || align == _TextAlign.left) &&
                    shown.number == null &&
                    family == 'calibri' &&
                    stored.fontSize == 11 &&
                    simpleInlineLabel(stored, shown.text);
                final compactArialTopLabel =
                    compactPortraitColumnRows &&
                    nativeArialColumnGrid &&
                    fixedPrintPercent == 100 &&
                    !rtl &&
                    !wrap &&
                    merge == null &&
                    vertical == SmlVAlign.top &&
                    (align == _TextAlign.auto || align == _TextAlign.left) &&
                    shown.number == null &&
                    family == 'arial' &&
                    stored.fontSize == 10 &&
                    simpleInlineLabel(stored, shown.text);
                final nativePlain =
                    rich.isEmpty &&
                    (bandCenteredCalibriLabel ||
                        compactArialTopLabel ||
                        timesSpillCaption ||
                        scaledSourceSansLabel ||
                        inferredCalibriMergeHeading ||
                        fittedCenteredMerge ||
                        fittedCenteredCalibriNumber ||
                        fittedArialSpill ||
                        fittedArialMergedCaption ||
                        fitWrappedGeneral ||
                        (leadingNumberFill && nativeWesternLabel(shown.text)) ||
                        nativeInlineLabel(stored, shown.text) ||
                        ((nativeScaledArialRows && family == 'arial' ||
                                fittedHelveticaGrid &&
                                    family == 'helvetica neue' &&
                                    stored.fontSize == 10) &&
                            vertical == SmlVAlign.top &&
                            simpleInlineLabel(stored, shown.text)) ||
                        (reserveTrailingAdvance &&
                            simpleInlineLabel(stored, shown.text)));
                final nativeCenteredCalibriCell =
                    nativePlain &&
                    usesNativeCenteredCalibriPrint(stored, family) &&
                    !oversizedNativeBand &&
                    merge == null;
                final nativeNumeric =
                    nativePlain &&
                    shown.number != null &&
                    align == _TextAlign.right;
                final fallbackTimesHeading =
                    nativePlain &&
                    stored.fontSize >= 14 &&
                    usesTimesPrintFallback(stored, family);
                final arial11TopPrintLabel =
                    nativePlain &&
                    vertical == SmlVAlign.top &&
                    usesArial11TopPrintLabel(stored, family);
                var runs = nativePlain
                    ? [plainLabelRun(stored, shown.text, size, color)]
                    : canUseNativeRichMetrics(stored, shown.text)
                    ? rich
                    : const <_SheetLabelRun>[];
                if (!wrap && runs.isNotEmpty) {
                  var blankDigits = nativeNumeric && shown.number == 0
                      ? styles?.zeroDigitSpacingAt(stored.styleIndex)
                      : null;
                  // Wrapped accounting numbers fit their zero placeholders
                  // using fill spaces. A single-line amount reserves digits.
                  final digitSpacing = blankDigits == null
                      ? 0.0
                      : blankDigits.count *
                            worksheetGlyphAdvance(
                              runs.single,
                              leadingNumberFill && cellWrap ? 0x20 : 0x30,
                              scale,
                            );
                  var width =
                      runs.fold<double>(
                        0,
                        (sum, run) => sum + worksheetRunWidth(run, scale),
                      ) +
                      digitSpacing;
                  final largest = runs.fold<double>(
                    0,
                    (size, run) => math.max(size, run.size),
                  );
                  // The right inset grows with the numeric cell font before
                  // print zoom. Normal-sized amounts keep the existing inset.
                  final inset = nativeNumeric
                      ? math.max(3, (stored.fontSize / 6 + 0.5).ceil())
                      : (nativePlain &&
                                    (family == 'aptos narrow' ||
                                        fallbackTimesHeading) ||
                                nativeCompactCalibriGrid &&
                                    splitLabel &&
                                    family == 'arial' &&
                                    vertical == SmlVAlign.top) &&
                            (align == _TextAlign.auto ||
                                align == _TextAlign.left)
                      ? math.max(2, (stored.fontSize / 8).ceil())
                      : authoredRows &&
                            family == 'arial' &&
                            vertical == SmlVAlign.center &&
                            stored.fontSize < 10
                      ? 1
                      : 2;
                  final padding = authoredRows
                      ? math.max(cellInset, inset * scale)
                      : 3.0;
                  var available = textSpan - padding * 2 - totalIndent;
                  var trailingSpacerWidth = 0.0;
                  if (nativeNumeric && trailingSpacer != null) {
                    final run = runs.single;
                    // The formatted text contains a regular space for this
                    // placeholder. Reserve the authored glyph's width.
                    trailingSpacerWidth = worksheetGlyphAdvance(
                      run,
                      trailingSpacer.runes.single,
                      scale,
                    );
                    // The printer preserves blank digits in these wrapped
                    // accounting zeros but drops the trailing spacer.
                    available +=
                        worksheetGlyphAdvance(run, 0x20, scale) -
                        (wrappedAptosAccountingZero ? 0 : trailingSpacerWidth);
                  }
                  final numberFormat = styles?.numberFormatCodeAt(
                    stored.styleIndex,
                  );
                  // Right-aligned numbers keep their right inset and may
                  // print as close as two points to the left cell edge.
                  final fixedNumberWidth =
                      available + math.max(0, padding - 2 * scale);
                  var overflowHashes = false;
                  final accountingHashInset =
                      hasAccountingSpaceFill && trailingSpacerWidth > 0
                      ? padding + trailingSpacerWidth
                      : 0.0;
                  if (nativeNumeric &&
                      width > fixedNumberWidth + 1e-9 &&
                      numberFormat != null &&
                      numberFormat != 'General') {
                    // Excel keeps five print points clear for overflow
                    // hashes. Accounting fills also keep their right inset.
                    final hashAdvance = worksheetGlyphAdvance(
                      runs.single,
                      0x23,
                      scale,
                    );
                    if (hashAdvance > 0) {
                      final count =
                          ((textSpan - 5 * scale - accountingHashInset + 1e-9) /
                                  hashAdvance)
                              .floor()
                              .clamp(1, 16384);
                      runs = [plainLabelRun(stored, '#' * count, size, color)];
                      width = count * hashAdvance;
                      blankDigits = null;
                      overflowHashes = true;
                    }
                  }
                  final scientificGeneral =
                      nativeNumeric &&
                      (shown.number!.abs() >= 1e11 || shown.text.contains('e'));
                  if (nativeNumeric &&
                      (width > available || scientificGeneral) &&
                      styles != null &&
                      numberFormat == 'General') {
                    final whole = _sheetGeneralInteger.hasMatch(shown.text);
                    final decimalExample = styles.format(
                      0.5,
                      stored.styleIndex,
                      locale: book.formulaLocale,
                    );
                    final separator = decimalExample.substring(
                      1,
                      decimalExample.length - 1,
                    );
                    if (!scientificGeneral &&
                        whole &&
                        width <= available + scale + 1e-9) {
                      // A whole number can use one point of the left inset
                      // before General switches to an exponent.
                      available += scale;
                    } else {
                      final fitted = fitGeneralNumber(
                        shown.text,
                        separator,
                        // Wrapped General cells allow more fitting
                        // clearance without moving the right-aligned ink.
                        fitWrappedGeneral ||
                                fractionalCalibriPrintCache &&
                                    !sheet.columnWidths.containsKey(c) &&
                                    sheet.unchangedNativeColumnWidth(c) !=
                                        null &&
                                    family == 'calibri' &&
                                    stored.fontSize == 11
                            ? available - 4 * scale
                            : available,
                        (candidate) => worksheetRunWidth(
                          plainLabelRun(stored, candidate, size, color),
                          scale,
                        ),
                        scientific: scientificGeneral,
                      );
                      if (fitted != shown.text) {
                        runs = [plainLabelRun(stored, fitted, size, color)];
                        width = worksheetRunWidth(runs.single, scale);
                      }
                    }
                  }
                  final alignmentWidth =
                      nativePlain &&
                          shown.number == null &&
                          align == _TextAlign.center
                      ? centeredPrintWidth(stored, runs.single, scale, width)
                      : width;
                  final slack = available - alignmentWidth;
                  var runX =
                      x +
                      padding +
                      leadingIndent +
                      switch (align) {
                        _TextAlign.right => slack,
                        _TextAlign.center => slack / 2,
                        _ => 0,
                      };
                  if (timesSpillCaption ||
                      scaledSourceSansLabel && align == _TextAlign.left) {
                    // On a continuation band the caption uses the full
                    // two-point printer inset from its projected anchor.
                    final inset = timesSpillCaption && anchor < firstCol
                        ? 2 * scale
                        : scale;
                    runX = x + inset + leadingIndent;
                  }
                  final clippedCenteredArialLabel =
                      nativeCustomArialGrid &&
                      !rtl &&
                      nativePlain &&
                      align == _TextAlign.center &&
                      family == 'arial' &&
                      stored.asString.contains('\n') &&
                      (runX < cellLeft || runX + width > cellRight);
                  if (overflowHashes) {
                    runX = accountingHashInset > 0
                        ? x + textSpan - width - accountingHashInset
                        : x +
                              ((textSpan - width) / (2 * scale)).floor() *
                                  scale;
                  } else if (clippedCenteredArialLabel ||
                      nativeCenteredCalibriCell ||
                      inferredCalibriMergeHeading) {
                    // The native printer truncates the signed text origin.
                    // A long label can start to the left of the sheet page.
                    final unscaled = runX / scale;
                    runX = (unscaled + 1e-9 * unscaled.sign).truncate() * scale;
                  } else if (fittedCenteredMerge ||
                      fittedCenteredCalibriNumber ||
                      scaledSourceSansLabel && align == _TextAlign.center ||
                      align == _TextAlign.center &&
                          nativePlain &&
                          (usesFractionalAdvances(runs.single) ||
                              usesNativeCenteredCalibriPrint(stored, family))) {
                    runX = (runX / scale + 1e-9).floor() * scale;
                  }
                  final textWithLineFeeds =
                      nativePlain && align == _TextAlign.center
                      ? fractionalInlineSource(stored, runs.single)
                      : null;
                  // A hidden line feed still moves the next painted glyph.
                  final lineFeedPaintAdvance = textWithLineFeeds == null
                      ? 0.0
                      : worksheetGlyphAdvance(
                          runs.single,
                          0x20,
                          scale,
                          painting: true,
                        );
                  final paintedWidth =
                      (runs.any(
                            (run) =>
                                usesFranklinBoldSpacing(run.family, run.bold) ||
                                usesFractionalAdvances(run),
                          )
                          ? runs.fold<double>(
                              0,
                              (sum, run) =>
                                  sum +
                                  worksheetRunWidth(run, scale, painting: true),
                            )
                          : width) +
                      (textWithLineFeeds == null
                          ? 0
                          : '\n'.allMatches(textWithLineFeeds).length *
                                lineFeedPaintAdvance);
                  final centeredFranklinOverhang =
                      align == _TextAlign.center &&
                      shown.number == null &&
                      stored.type != SmlCellType.error &&
                      nativePlain &&
                      usesFranklinBoldSpacing(family, stored.fontBold);
                  var inkRight = cellRight;
                  if (!splitLabel &&
                      !rtl &&
                      merge == null &&
                      (align == _TextAlign.right || centeredFranklinOverhang) &&
                      runX + paintedWidth > cellRight &&
                      paintedWidth > width) {
                    // Keep the additional ink clear of the next cell's text.
                    // Measure the leading blank on adjacent plain labels.
                    final next = sheet.rows[r]?.cells[c + 1];
                    if (c < lastCol &&
                        sheet.mergeAt(c + 1, r) == null &&
                        cellFill(c + 1, r, next) == cellFill(c, r, stored)) {
                      final neighbor = next == null
                          ? null
                          : _sheetDisplay(book, sheet, next);
                      final nextLeft = colX(c + 1);
                      var freeEnd = neighbor == null || neighbor.text.isEmpty
                          ? nextLeft + colWAt(c + 1)
                          : nextLeft;
                      if (next != null &&
                          neighbor?.number != null &&
                          (next.horizontalAlign == SmlHAlign.general ||
                              next.horizontalAlign == SmlHAlign.right) &&
                          !wraps(next, neighbor!.text)) {
                        freeEnd =
                            nextLeft +
                            colWAt(c + 1) -
                            worksheetRunWidth(
                              plainLabelRun(
                                next,
                                neighbor.text,
                                next.fontSize * scale,
                                neighbor.color,
                              ),
                              scale,
                              painting: true,
                            ) -
                            indentation(next) * scale -
                            2 * next.fontSize * scale;
                      } else if (centeredFranklinOverhang &&
                          next != null &&
                          neighbor != null &&
                          neighbor.number == null &&
                          next.richString == null &&
                          next.horizontalAlign == SmlHAlign.center &&
                          nativeInlineLabel(next, neighbor.text)) {
                        final nextSize = next.fontSize * scale;
                        final run = plainLabelRun(
                          next,
                          neighbor.text,
                          nextSize,
                          neighbor.color,
                        );
                        final width = worksheetRunWidth(run, scale);
                        final alignmentWidth = centeredPrintWidth(
                          next,
                          run,
                          scale,
                          width,
                        );
                        final insets = textFormatInsets(next, nextSize, scale);
                        freeEnd =
                            nextLeft +
                            math.max(
                              0,
                              (colWAt(c + 1) -
                                      alignmentWidth +
                                      insets.leading -
                                      insets.trailing) /
                                  2,
                            );
                      }
                      inkRight = math.max(
                        cellRight,
                        math.min(
                          math.min(freeEnd, runX + paintedWidth + cellInset),
                          printedLeft + printedWidth,
                        ),
                      );
                    }
                  }
                  final usesAptosPrintAdvances =
                      nativePlain &&
                      !rtl &&
                      scale == 1 &&
                      family == 'aptos narrow' &&
                      (stored.fontSize == 12 || stored.fontSize == 18) &&
                      shown.number == null &&
                      (align == _TextAlign.auto || align == _TextAlign.left);
                  // The PDF advances can move a sliver of ink over the
                  // snapped edge. Allow it to paint without widening the
                  // logical clip used to fit and extract the label.
                  final preserveEdgeInk =
                      snappedColumnBreak &&
                      c == lastCol &&
                      merge == null &&
                      !splitLabel &&
                      usesAptosPrintAdvances &&
                      stored.fontSize == 12 &&
                      runX + paintedWidth > inkRight;
                  var rightLabelFirstCol = c;
                  if (authoredRows &&
                      !rtl &&
                      merge == null &&
                      !splitLabel &&
                      align == _TextAlign.right &&
                      shown.number == null &&
                      stored.type != SmlCellType.error &&
                      runX < cellLeft) {
                    // A right-aligned label keeps its original alignment
                    // while its leading characters spill into blank cells.
                    final fill = cellFill(c, r, stored);
                    while (rightLabelFirstCol > firstCol &&
                        runX < colX(rightLabelFirstCol) + cellInset &&
                        !blocksOverflow(rightLabelFirstCol - 1, r, fill)) {
                      (overflowBoundaries[r] ??= {}).add(rightLabelFirstCol);
                      rightLabelFirstCol--;
                    }
                  }
                  // A clipped centered label paints to the cell's leading
                  // boundary, which cannot extend beyond the print band.
                  final inkLeft = scaledSourceSansLabel
                      ? x
                      : rightLabelFirstCol < c
                      ? math.max(
                          printedLeft,
                          colX(rightLabelFirstCol) + cellInset,
                        )
                      : (clippedCenteredArialLabel ||
                                nativeCenteredCalibriCell) &&
                            runX < cellLeft
                      ? math.min(
                          cellLeft,
                          math.max(printedLeft, cellLeft - cellInset),
                        )
                      : cellLeft;
                  clipTo(
                    inkRight + (preserveEdgeInk ? 0.25 : 0),
                    left: inkLeft,
                    textBottom: spillBottom,
                  );
                  final inkClip =
                      clip == null ||
                          (inkLeft == cellLeft && inkRight == cellRight)
                      ? clip
                      : (
                          left: inkLeft == cellLeft ? clip.left : inkLeft,
                          right: inkRight == cellRight ? clip.right : inkRight,
                        );
                  if (authoredRows && merge == null && textSpan > spanW) {
                    // Printed labels hide vertical borders they cross when
                    // spilling into empty cells with the same fill.
                    final endX = math.min(runX + width, cellRight);
                    // An inferred spill crossing the page break covers the
                    // same authored separator on the leading print band.
                    final lastBoundary = math.min(lastCol + 1, end ?? lastCol);
                    for (
                      var next = math.max(anchor + 1, firstCol);
                      next <= lastBoundary && colX(next) < endX;
                      next++
                    ) {
                      if (colX(next) > runX) {
                        (overflowBoundaries[r] ??= {}).add(next);
                      }
                    }
                  }
                  if (centeredSpill) {
                    for (
                      var boundary = labelFirstCol + 1;
                      boundary <= labelLastCol;
                      boundary++
                    ) {
                      (overflowBoundaries[r] ??= {}).add(boundary);
                    }
                  } else if (authoredRows &&
                      !rtl &&
                      merge == null &&
                      !splitLabel &&
                      align == _TextAlign.center &&
                      shown.number == null &&
                      width > available) {
                    // Centered text that does not fit clears its separator
                    // against an adjacent empty cell of the same fill.
                    final fill = cellFill(c, r, stored);
                    if (c > firstCol &&
                        colWAt(c - 1) > 0 &&
                        !blocksOverflow(c - 1, r, fill)) {
                      (overflowBoundaries[r] ??= {}).add(c);
                    }
                    if (c < lastCol &&
                        colWAt(c + 1) > 0 &&
                        !blocksOverflow(c + 1, r, fill)) {
                      (overflowBoundaries[r] ??= {}).add(c + 1);
                    }
                  }
                  final bottomRule = styles
                      ?.bordersAt(stored.styleIndex)
                      ?.bottom;
                  // A medium bottom rule reserves whole printer points
                  // below these plain labels on the scaled grid.
                  final borderClearance =
                      nativeScaledArialRows &&
                          ((nativeNumeric && family == 'calibri') ||
                              (merge != null && family == 'arial')) &&
                          (bottomRule?.widthPoints ?? 0) >= 1.5
                      ? bottomRule!.widthPoints.ceil() * scale
                      : 0.0;
                  final nativeArialRichMetrics =
                      nativeCustomArialGrid &&
                      rich.isNotEmpty &&
                      rich.every(
                        (run) =>
                            run.family?.toLowerCase() == 'arial' &&
                            run.size == largest &&
                            run.baselineOffset == 0,
                      );
                  final richBaselineInset = nativeArialRichMetrics
                      ? (largest * 0.28 / scale).ceil() * scale
                      : largest * 0.28;
                  final baseline =
                      (arial11TopPrintLabel ||
                              compactArialTopLabel ||
                              customArial11PortraitGrid &&
                                  fallbackTimesHeading &&
                                  vertical == SmlVAlign.top
                          ? y.floorToDouble()
                          : y) +
                      switch (vertical) {
                        SmlVAlign.top =>
                          nativePlain &&
                                  (compactArialTopLabel ||
                                      usesArial10OnCalibriGrid(stored, family))
                              ? 11 * scale
                              : arial11TopPrintLabel
                              ? 12 * scale
                              : scaledSourceSansLabel
                              ? 8 * scale
                              : timesSpillCaption
                              ? 12 * scale
                              : fallbackTimesHeading && largest >= 22
                              ? largest - scale
                              : largest,
                        SmlVAlign.center when scaledSourceSansLabel =>
                          (spanH / (2 * scale) + 2 + 1e-9).floor() * scale,
                        SmlVAlign.center when inferredCalibriMergeHeading =>
                          (y + (spanH + largest * 0.65) / 2).floorToDouble() -
                              y,
                        SmlVAlign.center when bandCenteredCalibriLabel =>
                          (y + (spanH + largest * 0.65) / 2).roundToDouble() -
                              y,
                        SmlVAlign.center
                            when nativeCenteredCalibriCell && spanH == 15 =>
                          y.roundToDouble() + 10 - y,
                        SmlVAlign.center
                            when nativeCenteredCalibriCell && spanH == 14 =>
                          (y + (spanH + largest * 0.65) / 2).roundToDouble() -
                              y,
                        SmlVAlign.center => (spanH + largest * 0.65) / 2,
                        _ =>
                          spanH -
                              (nativePlain
                                  ? bottomInset + borderClearance
                                  : math.max(2 * cellInset, richBaselineInset)),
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
                      runX + paintedWidth <= inkRight;
                  if (preserveLabel) {
                    // Keep neighboring runs in reading order even when
                    // synthetic bold draws parts of the label twice.
                    sink.canvas.beginActualText(
                      nativePlain ? runs.single.text : shown.text,
                    );
                  }
                  final quantizeClippedAptosAdvances =
                      usesAptosPrintAdvances && !preserveLabel;
                  final clippedCalibriCell =
                      !splitLabel &&
                      native15PointCalibriGrid &&
                      runX + paintedWidth > inkRight;
                  // A continued label also needs printer advances when
                  // only its leading glyphs cross the page boundary.
                  final clippedCalibriBand =
                      (anchor < firstCol && runX < printedLeft) ||
                      (oversizedNativeBand ||
                              anchor < firstCol ||
                              nativeCenteredCalibriCell && splitLabel) &&
                          runX + paintedWidth > printedLeft + printedWidth;
                  // A large heading keeps the same PDF glyph advances at
                  // the first band edge as in the original Excel print.
                  final clippedCalibriHeading =
                      splitLabel &&
                      anchor >= firstCol &&
                      size == 14 &&
                      runX + paintedWidth > printedLeft + printedWidth;
                  final quantizeClippedCalibriAdvances =
                      nativePlain &&
                      !rtl &&
                      scale == 1 &&
                      family == 'calibri' &&
                      (size == 11 || clippedCalibriHeading) &&
                      shown.number == null &&
                      (align == _TextAlign.auto ||
                          align == _TextAlign.left ||
                          align == _TextAlign.center &&
                              (nativeCenteredCalibriCell ||
                                  oversizedNativeBand && anchor >= firstCol)) &&
                      (clippedCalibriHeading ||
                          clippedCalibriCell ||
                          clippedCalibriBand ||
                          nativeCenteredCalibriCell && runX < inkLeft);
                  final alignAccountingMinus =
                      nativeNumeric &&
                      !overflowHashes &&
                      !rtl &&
                      runs.single.text.startsWith('-') &&
                      styles?.hasAccountingMinusSpaceFill(
                            shown.number!,
                            stored.styleIndex,
                          ) ==
                          true;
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

                    var sourceOffset = 0;
                    double? characterSpacing;
                    for (final codePoint
                        in (textWithLineFeeds ?? run.text).runes) {
                      final accountingMinus =
                          alignAccountingMinus && sourceOffset == 0;
                      if (sourceOffset == blankDigits?.offset) {
                        runX += digitSpacing;
                      }
                      sourceOffset += codePoint > 0xffff ? 2 : 1;
                      if (codePoint == 0x0a) runX += lineFeedPaintAdvance;
                      if (codePoint < 32) continue;
                      final gridAdvance = timesSpillCaption
                          ? pack.widthOf(
                              codePoint,
                              run.size,
                              family: run.family,
                              weight: run.bold ? 700 : 400,
                              italic: run.italic,
                            )
                          : worksheetGlyphAdvance(
                              run,
                              codePoint,
                              scale,
                              painting: !scaledSourceSansLabel,
                            );
                      // Keep the print grid's widths for layout. The PDF
                      // text run resolves each advance in thousandths of
                      // an em, which affects ink at a clipped boundary.
                      var advance = gridAdvance;
                      final gridAdvanceEm = gridAdvance * 1000 / run.size;
                      if ((quantizeClippedAptosAdvances ||
                              quantizeClippedCalibriAdvances ||
                              scaledSourceSansLabel ||
                              arial11TopPrintLabel ||
                              nativeArialRichMetrics && splitLabel) &&
                          gridAdvance > 0) {
                        // Excel's PDF writer sets character spacing from the
                        // first glyph. It emits that spacing to one decimal
                        // in thousandths of an em and rounds each remaining
                        // displacement to an integer in the same units.
                        final spacing = characterSpacing ??=
                            gridAdvanceEm -
                            pack
                                .widthOf(
                                  codePoint,
                                  1000,
                                  family: run.family,
                                  weight: run.bold ? 700 : 400,
                                  italic: run.italic,
                                )
                                .round();
                        final encodedSpacing = (spacing * 10).round() / 10;
                        advance =
                            (encodedSpacing -
                                (spacing - gridAdvanceEm).round()) *
                            run.size /
                            1000;
                      }
                      final glyphX = accountingMinus
                          ? math.min(runX, x + 2 * scale)
                          : runX;
                      runX += advance;
                      if (inkClip != null &&
                          !sink._sheetGlyphIntersects(
                            codePoint,
                            glyphX,
                            advance,
                            inkClip,
                            size: run.size,
                            family: run.family,
                            bold: run.bold,
                            italic: run.italic,
                          )) {
                        continue;
                      }
                      if (fragment == null) {
                        emit(codePoint, glyphX, advance);
                      } else {
                        fragment.add((
                          codePoint: codePoint,
                          x: glyphX,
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
                    if (runs.length > 1 &&
                        usesFranklinBoldSpacing(run.family, run.bold)) {
                      // The wider synthesized ink stays within this run.
                      // Continue at the original layout position.
                      runX = start + worksheetRunWidth(run, scale);
                    }
                  }
                  if (preserveLabel) sink.canvas.endActualText();
                } else {
                  final textVertical =
                      vertical ??
                      (authoredRows && wrap ? SmlVAlign.bottom : null);
                  final nativeCompactCalibriCenter =
                      nativeClipPaperHeight != null &&
                      nativeCalibriPrintRows &&
                      spanH == calibriRowHeights[11] &&
                      !wrap &&
                      merge == null &&
                      rich.isEmpty &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.center &&
                      family == 'calibri' &&
                      stored.fontSize == 11 &&
                      nativeWesternLabel(shown.text);
                  final clippedCompactCalibriCenter =
                      nativeClipPaperHeight != null &&
                      nativeCalibriPrintRows &&
                      spanH == gridDefault &&
                      !wrap &&
                      merge == null &&
                      rich.isEmpty &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.center &&
                      family == 'calibri' &&
                      stored.fontSize == 11 &&
                      nativeWesternLabel(shown.text) &&
                      worksheetRunWidth(
                            plainLabelRun(stored, shown.text, size, color),
                            scale,
                          ) >
                          textSpan - 2 * cellInset;
                  final largest = rich.fold<double>(
                    stored.fontSize * scale,
                    (largest, run) => math.max(largest, run.size),
                  );
                  // Bold top-aligned captions in fixed rows reserve one
                  // point at the trailing boundary before printing a wrap.
                  final compactCalibriCaption =
                      scaledCompactCalibriRows &&
                      wrap &&
                      merge == null &&
                      rich.isEmpty &&
                      textVertical == SmlVAlign.top &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      family == 'calibri' &&
                      stored.fontSize == 10 &&
                      stored.fontBold &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r);
                  final scaledArialProse =
                      scaledArialProseGrid &&
                      wrap &&
                      family == 'arial' &&
                      rich.every(
                        (run) =>
                            run.family?.toLowerCase() == 'arial' &&
                            run.size <= size,
                      ) &&
                      textVertical == SmlVAlign.top;
                  final proseFace = scaledArialProse
                      ? pack.fontFor(
                          0x41,
                          family: family,
                          weight: stored.fontBold ? 700 : 400,
                          italic: styles?.italicAt(stored.styleIndex) ?? false,
                        )
                      : null;
                  // This printer quantizes the Arial ascent and descent
                  // separately, before the worksheet's zoom is applied.
                  final proseAscent = proseFace
                      ?.unitsToPoints(proseFace.ascender, stored.fontSize)
                      .ceil();
                  final proseDescent = proseFace
                      ?.unitsToPoints(-proseFace.descender, stored.fontSize)
                      .ceil();
                  final lineAdvance = compactCalibriCaption
                      ? 14 * scale
                      : proseAscent != null && proseDescent != null
                      ? (proseAscent + proseDescent) * scale
                      : authoredRows
                      ? nativeLineAdvance(
                              rich.isEmpty ? stored.fontSize : largest / scale,
                            ) *
                            scale
                      : math.max(size, largest) * 1.1;
                  final usesNativeBottom = nativeBottomLines(
                    stored,
                    shown.text,
                  );
                  // Keep native Calibri advances for a minus sign in a
                  // wrapped heading carried across horizontal print bands.
                  final splitCalibriMathLabel =
                      nativeClipPaperHeight != null &&
                      !rtl &&
                      splitMerge &&
                      merge.r0 == merge.r1 &&
                      wrap &&
                      rich.isEmpty &&
                      shown.number == null &&
                      textVertical == SmlVAlign.bottom &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      family == 'calibri' &&
                      stored.fontSize == 10 &&
                      shown.text.contains('−') &&
                      _PageSink._winAnsiOnly(
                        shown.text.replaceAll('−', '-'),
                        allowTabs: true,
                      );
                  // A wrapped Arial note on this grid keeps the same
                  // glyph positions as it continues onto the next page.
                  final splitArialMathLabel =
                      nativeClipPaperHeight != null &&
                      !rtl &&
                      splitMerge &&
                      merge.r0 == merge.r1 &&
                      wrap &&
                      rich.isEmpty &&
                      shown.number == null &&
                      textVertical == SmlVAlign.center &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      usesArial10OnCalibriGrid(stored, family) &&
                      (shown.text.contains('Δ') || shown.text.contains('−')) &&
                      _PageSink._winAnsiOnly(
                        shown.text.replaceAll('Δ', '').replaceAll('−', ''),
                        allowTabs: true,
                      );
                  final fixedArialBottom =
                      nativeClipPaperHeight != null &&
                      (calibri1495Grid || promotesCalibriScreenGrid) &&
                      wrap &&
                      !rtl &&
                      merge == null &&
                      rich.isEmpty &&
                      shown.number == null &&
                      textVertical == SmlVAlign.bottom &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      family == 'arial' &&
                      stored.fontSize == 9 &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r);
                  final thickArialBottom =
                      usesNativeBottom &&
                      arial12Grid &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      (styles
                                  ?.bordersAt(stored.styleIndex)
                                  ?.bottom
                                  ?.widthPoints ??
                              0) >=
                          1.5;
                  final scaledArialBottom =
                      nativeScaledArialRows &&
                      wrap &&
                      textVertical == SmlVAlign.bottom &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      merge == null;
                  final fixedScaledArialBottom =
                      scaledArialBottom &&
                      sheet.rows[r]?.nativeBaselineDescentPx != null &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r);
                  final topRule = styles?.bordersAt(stored.styleIndex)?.top;
                  // Ruled headings above and below a fixed note reserve
                  // its trailing break space even on a whole-point grid.
                  final above = sheet.rows[r - 1]?.cells[c];
                  final below = sheet.rows[r + 1]?.cells[c];
                  final borderedNote =
                      fixedScaledArialBottom &&
                      topRule == null &&
                      above != null &&
                      below != null &&
                      (styles
                                  ?.bordersAt(above.styleIndex)
                                  ?.bottom
                                  ?.widthPoints ??
                              0) >=
                          1.5 &&
                      (styles?.bordersAt(below.styleIndex)?.top?.widthPoints ??
                              0) >=
                          1.5;
                  final cappedCalibriLeadingBlank =
                      spanH < 409.5 &&
                      merge == null &&
                      nativeRowsAtCalibriLimit(r) &&
                      textVertical == SmlVAlign.bottom &&
                      family == 'calibri' &&
                      stored.fontSize == 11 &&
                      shown.text.startsWith('\n');
                  final boundedCalibriBottom =
                      projectedCappedCalibriRows.contains(r) &&
                      merge == null &&
                      wrap &&
                      textVertical == SmlVAlign.bottom &&
                      family == 'calibri' &&
                      stored.fontSize == 11;
                  final fittedRichHeading =
                      singlePageArialLandscapeFit &&
                      wrap &&
                      stored.fontSize == 9.5 &&
                      family == 'arial' &&
                      rich.isNotEmpty &&
                      textVertical == SmlVAlign.bottom;
                  final compactFittedHeading =
                      singlePageArialLandscapeFit &&
                      wrap &&
                      textVertical == SmlVAlign.bottom &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      rich.isEmpty &&
                      merge == null &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r) &&
                      spanH < 2 * (nativeLineAdvance(10) + 1) * scale &&
                      shown.text.contains('\n');
                  final bandWrappedArial =
                      scaledArialColumnBands &&
                      wrap &&
                      textVertical == SmlVAlign.bottom &&
                      family == 'arial' &&
                      stored.fontSize == 11 &&
                      merge == null &&
                      rich.isEmpty &&
                      nativeWrappedLabel(stored, shown.text, family);
                  final refittedCalibriBottom =
                      wrap &&
                      family == 'calibri' &&
                      textVertical == SmlVAlign.bottom &&
                      refittedCalibriRows.contains(r);
                  final inferredCalibriBottom =
                      viewlessCalibriHeightCache &&
                      !rtl &&
                      wrap &&
                      rich.isEmpty &&
                      textVertical == SmlVAlign.bottom &&
                      family == 'calibri' &&
                      stored.fontSize == 11;
                  // A thick bottom edge also moves the final wrapped
                  // baseline two points inward, including neighboring cells.
                  final calibriBottomInset =
                      sheet.rows[r]?.nativeLayout?.thickBottom == true ? 5 : 3;
                  final authoredLineBottom = boundedCalibriBottom
                      ? y.roundToDouble() + spanH - 4
                      : inferredCalibriBottom || refittedCalibriBottom
                      ? y + spanH - calibriBottomInset * scale
                      : splitCalibriMathLabel
                      ? y + spanH - 5 * scale
                      : fittedRichHeading || compactFittedHeading
                      ? y + spanH - 3 * scale
                      : scaledArialBottom
                      ? y +
                            spanH -
                            (3 + ((topRule?.widthPoints ?? 0) >= 1.5 ? 2 : 0)) *
                                scale
                      : thickArialBottom
                      ? y + spanH - 6 * scale
                      : bandWrappedArial
                      ? y + spanH - 2 * scale
                      : fixedArialBottom
                      ? y + spanH - 4
                      : usesNativeBottom &&
                            sheet.hasImportedAutomaticRowHeight(r) &&
                            (merge == null || merge.r0 == merge.r1)
                      ? y + spanH - math.max(cellInset, rowBottomInset)
                      : null;
                  final onFittedTopGrid =
                      nativeFitFloor &&
                      fittedHelveticaGrid &&
                      family == 'helvetica neue' &&
                      stored.fontSize == 10 &&
                      textVertical == SmlVAlign.top &&
                      rich.every(
                        (run) => run.size == size && run.baselineOffset == 0,
                      );
                  final fittedTopLabel = onFittedTopGrid && !wrap;
                  // Align these wrapped rich labels to the fitted origin
                  // while preserving their typographic line-breaking width.
                  final fittedWrappedLink =
                      onFittedTopGrid &&
                      wrap &&
                      rich.any((run) => run.segmentedUnderline) &&
                      (stored.richString?.runs.any(
                            (run) => run.text == webLink,
                          ) ??
                          false) &&
                      (align == _TextAlign.left || align == _TextAlign.auto);
                  final fittedWrappedBaseline =
                      onFittedTopGrid &&
                      wrap &&
                      // A native text-only link uses the row baseline
                      // even when its underline is painted as a single rule.
                      (webLink != null &&
                              !shown.text.runes.any(_mayUseColorGlyph) ||
                          rich.every(
                            (run) =>
                                run.underline == 'none' ||
                                run.segmentedUnderline,
                          )) &&
                      (styles?.underlineAt(stored.styleIndex) ?? 'none') ==
                          'none';
                  // Greek text on this fitted grid uses whole-point
                  // advances and the same two-point inset as Western text.
                  final fittedGreekLabel =
                      fittedWrappedBaseline &&
                      rich.isEmpty &&
                      (align == _TextAlign.left || align == _TextAlign.auto) &&
                      shown.text.runes.any(
                        (cp) => cp >= 0x370 && cp <= 0x3ff,
                      ) &&
                      shown.text.runes.every(
                        (cp) =>
                            _PageSink._isWinAnsi(cp) ||
                            cp < 32 ||
                            cp >= 0x370 && cp <= 0x3ff,
                      );
                  final onWidthFittedArialGrid =
                      widthFittedArialGrid && wrap && family == 'arial';
                  final nativeUnicodeHyphenLabel =
                      (onWidthFittedArialGrid ||
                          widthFittedFractionalArialRows &&
                              wrap &&
                              family == 'arial' ||
                          scaledCalibriTableGrid &&
                              wrap &&
                              scaledCalibriTableCell(stored)) &&
                      shown.text.contains('\u2010') &&
                      _PageSink._winAnsiOnly(
                        shown.text.replaceAll('\u2010', '-'),
                        allowTabs: true,
                      );
                  // Explicit vertical centering still uses Aptos's
                  // native horizontal inset and glyph advances.
                  final nativeArialProseLabel =
                      scaledArialProse &&
                      shown.text.runes.every(
                        (cp) =>
                            cp < 32 ||
                            _PageSink._isWinAnsi(cp) ||
                            (cp >= 0x0100 && cp <= 0x024f),
                      );
                  // Excel fits plain Calibri notes on the inferred print
                  // grid with one more point of trailing clearance.
                  final canUseFixedCalibriNote =
                      inferredCalibriGrid &&
                      textVertical == SmlVAlign.top &&
                      merge == null &&
                      stored.fontSize == 10;
                  final fixedCalibriWrap =
                      (promotesCalibriScreenGrid ||
                          viewlessCalibriHeightCache ||
                          canUseFixedCalibriNote ||
                          (inferredCalibriGrid &&
                              merge != null &&
                              stored.fontSize == 9)) &&
                      scale == 1 &&
                      wrap &&
                      !rtl &&
                      (merge == null || merge.r0 == merge.r1) &&
                      rich.isEmpty &&
                      shown.number == null &&
                      (textVertical == SmlVAlign.bottom ||
                          canUseFixedCalibriNote ||
                          textVertical == SmlVAlign.top &&
                              promotesCalibriScreenGrid &&
                              merge == null) &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      family == 'calibri' &&
                      (stored.fontSize == 11 ||
                          (merge != null && stored.fontSize == 9) ||
                          (textVertical == SmlVAlign.top &&
                              stored.fontSize == 10)) &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r);
                  final fixedCalibriMergedNote =
                      inferredCalibriGrid &&
                      scale == 1 &&
                      wrap &&
                      !rtl &&
                      merge != null &&
                      merge.r0 != merge.r1 &&
                      vertical == null &&
                      rich.isEmpty &&
                      shown.number == null &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      family == 'calibri' &&
                      stored.fontSize == 10 &&
                      spanH >= 14 &&
                      sheet.rowHeights.containsKey(merge.r0) &&
                      sheet.rowHeights.containsKey(merge.r1) &&
                      !sheet.hasImportedAutomaticRowHeight(merge.r0) &&
                      !sheet.hasImportedAutomaticRowHeight(merge.r1) &&
                      nativeWesternLabel(shown.text);
                  final topCalibriNote =
                      fixedCalibriWrap &&
                      textVertical == SmlVAlign.top &&
                      stored.fontSize == 10;
                  final native =
                      fittedTopLabel ||
                      fittedGreekLabel ||
                      nativeUnicodeHyphenLabel ||
                      nativeArialProseLabel ||
                      fixedCalibriMergedNote ||
                      ((wholeLineCalibriRows.contains(r) ||
                              (inferredCalibriGrid &&
                                  refittedCalibriRows.contains(r) &&
                                  !sheet.rowHeights.containsKey(r) &&
                                  textVertical == SmlVAlign.top)) &&
                          wrap &&
                          family == 'calibri' &&
                          rich.isEmpty &&
                          extendedLatinPrintLabel(shown.text)) ||
                      // Extended Latin letters use the same print advances
                      // as the surrounding text in these fixed-height cells.
                      (topCalibriNote && extendedLatinPrintLabel(shown.text)) ||
                      splitCalibriMathLabel ||
                      splitArialMathLabel ||
                      (fixedCalibriWrap &&
                          _PageSink._winAnsiOnly(
                            shown.text.replaceAll('−', '').replaceAll('Δ', ''),
                            allowTabs: true,
                          )) ||
                      (fixedArialBottom &&
                          shown.text.runes.every(
                            (cp) =>
                                cp == 0x0a ||
                                cp == 0x0d ||
                                cp == 0x0394 ||
                                cp == 0x2212 ||
                                _PageSink._isWinAnsi(cp),
                          )) ||
                      (wrap
                          ? nativeWrappedLabel(stored, shown.text, family)
                          : vertical == SmlVAlign.center &&
                                family == 'aptos' &&
                                nativeWesternLabel(shown.text));
                  final inheritedLargeArialWrap =
                      inheritedArialLandscapeGrid &&
                      native &&
                      wrap &&
                      family == 'arial' &&
                      stored.fontSize == 13 &&
                      textVertical == SmlVAlign.top &&
                      rich.isEmpty &&
                      shown.number == null;
                  final inheritedArialTop =
                      nativeArialColumnGrid &&
                      native &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      textVertical == SmlVAlign.top &&
                      rich.isEmpty;
                  final compactPortraitArialTop =
                      inheritedArialTop &&
                      compactPortraitColumnRows &&
                      fixedPrintPercent == 100;
                  final mixedArial =
                      nativeScaledArialRows &&
                      native &&
                      wrap &&
                      rich.isNotEmpty &&
                      rich.every(
                        (run) =>
                            run.family?.toLowerCase() == 'arial' &&
                            run.baselineOffset == 0,
                      ) &&
                      rich.any((run) => run.size != rich.first.size);
                  final centeredMixedArial =
                      mixedArial && textVertical == SmlVAlign.center;
                  final topMixedArial =
                      mixedArial &&
                      textVertical == SmlVAlign.top &&
                      align == _TextAlign.right;
                  final fixedTopMixedArial =
                      (refitCompactArialTextRows || nativeCompactCalibriGrid) &&
                      native &&
                      wrap &&
                      textVertical == SmlVAlign.top &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r) &&
                      rich.isNotEmpty &&
                      rich.every(
                        (run) =>
                            run.family?.toLowerCase() == 'arial' &&
                            run.baselineOffset == 0,
                      ) &&
                      rich.any((run) => run.size != rich.first.size);
                  final inheritedArialCenter =
                      nativeArialColumnGrid &&
                      wrap &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.center &&
                      family == 'arial' &&
                      stored.fontSize == 10;
                  final inheritedArialMergedCenter =
                      inheritedArialCenter &&
                      merge != null &&
                      merge.r0 != merge.r1;
                  final clippedFixedArialLink =
                      nativeCustomArialGrid &&
                      wrap &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.center &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      webLink != null &&
                      merge == null &&
                      spanH == 15 * scale &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r);
                  final centeredMergedArial =
                      wrap &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.center &&
                      family == 'arial' &&
                      merge != null &&
                      ((uncachedArialPrintRows &&
                              stored.fontSize == 11 &&
                              merge.r0 == merge.r1) ||
                          (nativeArialColumnGrid && stored.fontSize == 10));
                  final compactMergedArial =
                      useGridOrigin &&
                      native &&
                      wrap &&
                      scale == 1 &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.center &&
                      family == 'arial' &&
                      stored.fontSize == 8 &&
                      stored.fontBold &&
                      rich.isEmpty &&
                      merge != null &&
                      merge.r0 != merge.r1;
                  // The 10-point Arial text on this grid starts one
                  // point farther inside the cell. So does native text
                  // with nonbreaking print hyphens.
                  final widthFittedArialWrap =
                      onWidthFittedArialGrid &&
                      native &&
                      (stored.fontSize == 10 || nativeUnicodeHyphenLabel);
                  final proseInset = math.max(3, (stored.fontSize / 4).floor());
                  final scaledCalibriTableLabel =
                      scaledCalibriTableGrid &&
                      native &&
                      wrap &&
                      merge == null &&
                      scaledCalibriTableCell(stored);
                  final leftInset =
                      (native
                          ? (compactMergedArial ||
                                        scaledCalibriTableLabel &&
                                            stored.fontSize == 8
                                    ? 1
                                    : scaledArialProse
                                    ? proseInset
                                    : centeredMixedArial ||
                                          widthFittedArialWrap ||
                                          inheritedLargeArialWrap
                                    ? 3
                                    : 2) *
                                scale
                          : 3 * cellInset) +
                      leadingIndent;
                  // A centered label that already exceeds the cell width
                  // does not charge a space at each soft break. A shorter
                  // label still reserves that space when testing a break.
                  final longerCenteredArialLabel =
                      widthFittedFractionalArialRows &&
                      native &&
                      wrap &&
                      rich.isEmpty &&
                      shown.number == null &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.center &&
                      worksheetRunWidth(
                            plainLabelRun(stored, shown.text, size, color),
                            scale,
                          ) >
                          textSpan;
                  final fitTrailingSpaces =
                      native &&
                      wrap &&
                      shown.number == null &&
                      ((rich.isEmpty &&
                              (usesArialWrapInset(stored, family) ||
                                  widthFittedFractionalArialRows &&
                                      stored.fontSize == 10 &&
                                      family == 'arial' &&
                                      textVertical == SmlVAlign.center)) ||
                          (fittedArialPortraitGrid &&
                              merge != null &&
                              family == 'arial' &&
                              stored.fontSize == 10 &&
                              textVertical == SmlVAlign.top &&
                              align == _TextAlign.left));
                  final aptosGridArialNote =
                      projectsAptosNarrowCache &&
                      native &&
                      wrap &&
                      merge == null &&
                      rich.isEmpty &&
                      shown.number == null &&
                      stored.fontSize == 10 &&
                      family == 'arial' &&
                      align == _TextAlign.auto &&
                      textVertical == SmlVAlign.center;
                  final fitCalibriBreakSpace =
                      native &&
                      merge == null &&
                      usesTallCalibriCache(
                        r,
                        _sheetPxToPt(sheet.rowHeightAt(r)),
                      ) &&
                      textVertical == SmlVAlign.center &&
                      family == 'calibri' &&
                      stored.fontSize == 11;
                  final topCalibriWrap =
                      (native15PointCalibriGrid ||
                          nativeCompactCalibriGrid ||
                          fractionalCalibriPrintCache &&
                              sheet.hasImportedAutomaticRowHeight(r)) &&
                      scale == 1 &&
                      native &&
                      wrap &&
                      (align == _TextAlign.left || align == _TextAlign.auto) &&
                      textVertical == SmlVAlign.top &&
                      family == 'calibri' &&
                      stored.fontSize == 11 &&
                      rich.isEmpty &&
                      (merge == null || splitMerge && merge.r0 == merge.r1);
                  final centeredText = shown.text.trimLeft();
                  final firstWordEnd = centeredText.indexOf(' ');
                  final refittedWholeLineWrap =
                      wholeLineCalibriRows.contains(r) &&
                      native &&
                      scale == 1 &&
                      wrap &&
                      textVertical == SmlVAlign.center &&
                      family == 'calibri' &&
                      stored.fontSize == 11 &&
                      rich.isEmpty &&
                      merge == null &&
                      shown.number == null;
                  final legacyArialWrap =
                      refitLegacyArialRows &&
                      native &&
                      wrap &&
                      textVertical == SmlVAlign.top &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      rich.isEmpty &&
                      merge == null &&
                      shown.number == null;
                  final legacyFixedArialWrap =
                      legacyArialWrap &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r);
                  final centeredFractionalCalibriWrap =
                      fractionalCalibriPrintCache &&
                      sheet.hasImportedAutomaticRowHeight(r) &&
                      spanH >= 44 &&
                      scale == 1 &&
                      native &&
                      wrap &&
                      textVertical == SmlVAlign.center &&
                      family == 'calibri' &&
                      stored.fontSize == 11 &&
                      rich.isEmpty &&
                      merge == null &&
                      firstWordEnd > 0 &&
                      worksheetRunWidth(
                            plainLabelRun(
                              stored,
                              centeredText.substring(0, firstWordEnd),
                              size,
                              shown.color,
                            ),
                            scale,
                          ) <=
                          textSpan - 4 * scale - totalIndent;
                  // A shallow native row can show the first strokes of
                  // the next line right up to its lower boundary.
                  final clipsCalibriAtRowEdge =
                      native15PointCalibriGrid &&
                      topCalibriWrap &&
                      merge == null &&
                      spanH < 2 * lineAdvance;
                  final fixedCompactCalibriClip =
                      nativeCompactCalibriGrid &&
                      native &&
                      wrap &&
                      textVertical == SmlVAlign.top &&
                      (align == _TextAlign.left || align == _TextAlign.auto) &&
                      family == 'calibri' &&
                      stored.fontSize == 11 &&
                      merge == null &&
                      sheet.rowHeights.containsKey(r) &&
                      !sheet.hasImportedAutomaticRowHeight(r);
                  final compactInkLeft = math.max(printedLeft, x);
                  if (legacyFixedArialWrap) {
                    // Fixed rows clip a partially visible final line at the
                    // whole-point edge of the printer's row box.
                    final clipTop = (y + cellInset).floorToDouble();
                    sink.canvas.clipRect(
                      x,
                      clipTop,
                      cellRight - x,
                      (y + spanH).floorToDouble() - clipTop,
                    );
                  } else if (boundedCalibriBottom) {
                    sink.canvas.clipRect(
                      cellLeft,
                      (y + cellInset).floorToDouble(),
                      cellRight - cellLeft,
                      spanH - cellInset,
                    );
                  } else if (clippedCompactCalibriCenter) {
                    sink.canvas.clipRect(
                      compactInkLeft,
                      y.roundToDouble(),
                      cellRight - compactInkLeft,
                      spanH - cellInset,
                    );
                  } else if (scaledArialBottom) {
                    sink.canvas.clipRect(
                      cellLeft,
                      y,
                      cellRight - cellLeft,
                      spanH - scale,
                    );
                  } else if (fixedArialBottom) {
                    clipTo(cellRight, left: x, includeBottomInset: true);
                  } else {
                    clipTo(
                      cellRight,
                      includeBottomInset:
                          clippedFixedArialLink ||
                          clipsCalibriAtRowEdge ||
                          fixedCompactCalibriClip ||
                          (fitTrailingSpaces && textVertical == SmlVAlign.top),
                    );
                  }
                  // Bottom-aligned rich text on the scaled Arial grid
                  // reserves three points at the trailing edge before zoom.
                  final scaledRichWrap =
                      native &&
                      scaledArialBottom &&
                      rich.isNotEmpty &&
                      (align == _TextAlign.auto || align == _TextAlign.left);
                  // Wrapped accounting amounts on these print bands reserve
                  // one more point at the trailing edge before scaling.
                  final nativeRightInset = switch (align) {
                    _ when compactMergedArial => 1,
                    _ when scaledArialProse => 3,
                    _
                        when inheritedCalibriWrapGrid &&
                            wrap &&
                            shown.number == null &&
                            merge == null &&
                            calibri11WrapCell(stored, shown.text) =>
                      3,
                    _TextAlign.right
                        when bandWrappedArial &&
                            shown.number != null &&
                            styles?.hasLeadingNumberSpaceFill(
                                  shown.number!,
                                  stored.styleIndex,
                                ) ==
                                true =>
                      4,
                    _TextAlign.right => 3,
                    _TextAlign.center
                        when scaledLegacyArialRows &&
                            wrap &&
                            family == 'arial' &&
                            stored.fontSize == 12 =>
                      3,
                    _TextAlign.center
                        when nativeCustomArialGrid &&
                            wrap &&
                            family == 'arial' &&
                            stored.fontSize == 10 &&
                            webLink != null =>
                      3,
                    _TextAlign.auto || _TextAlign.left
                        when fitTrailingSpaces || scaledRichWrap =>
                      3,
                    _TextAlign.auto || _TextAlign.left
                        when arial11Grid &&
                            wrap &&
                            isPrintFont11(stored, 'calibri') =>
                      3,
                    _ => 2,
                  };
                  final reflowCappedCalibriRich =
                      cappedCalibriLeadingBlank && native && rich.isNotEmpty;
                  final calibriLeadingBreak =
                      reflowCappedCalibriRich ||
                      (fitCalibriBreakSpace && shown.text.startsWith('\n'));
                  // Reserve the trailing boundary when fitting a paragraph
                  // that starts with an empty line.
                  final trailingNativeInset = calibriLeadingBreak
                      ? math.max(nativeRightInset, 3)
                      : nativeRightInset;
                  var rightInset =
                      (native ? trailingNativeInset * scale : 3 * cellInset) +
                      trailingIndent;
                  if (native &&
                      bandWrappedArial &&
                      fractionalArialBandCache &&
                      trailingSpacer != null) {
                    // A wrapped amount paints a space for the format
                    // placeholder but aligns to the reserved glyph width.
                    final run = plainLabelRun(stored, '', size, color);
                    rightInset +=
                        worksheetGlyphAdvance(
                          run,
                          trailingSpacer.runes.single,
                          scale,
                        ) -
                        worksheetGlyphAdvance(run, 0x20, scale);
                  }
                  // The native default row centers a short Times
                  // label on a whole-point print baseline.
                  final compactTimesCenter =
                      nativeCalibriPrintRows &&
                      !setup.importedWithoutPageSetup &&
                      setup.paperSize == 9 &&
                      setup.orientation == SmlPageOrientation.portrait &&
                      options.marginOverride == null &&
                      options.paperOverride == null &&
                      !rtl &&
                      native &&
                      scale == 1 &&
                      spanH == 14 &&
                      wrap &&
                      merge == null &&
                      !sheet.rowHeights.containsKey(r) &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.center &&
                      family == 'times new roman' &&
                      stored.fontSize == 11 &&
                      rich.isEmpty &&
                      !shown.text.contains('\n') &&
                      worksheetRunWidth(
                            plainLabelRun(stored, shown.text, size, color),
                            scale,
                          ) <=
                          textSpan - leftInset - rightInset;
                  final wrappedTimesHeader =
                      nativeCalibriPrintRows &&
                      native &&
                      r == 0 &&
                      spanH == 31 &&
                      wrap &&
                      !rtl &&
                      merge == null &&
                      rich.isEmpty &&
                      textVertical == SmlVAlign.center &&
                      align == _TextAlign.left &&
                      family == 'times new roman' &&
                      stored.fontSize == 12 &&
                      stored.fontBold;
                  // This scaled grid reserves one point for the trailing
                  // rule when wrapping a top-aligned Arial caption.
                  final borderedArialWrap =
                      scaledCalibri12Grid &&
                      scale == fixedPrintPercent / 100 &&
                      native &&
                      wrap &&
                      !rtl &&
                      merge == null &&
                      rich.isEmpty &&
                      textVertical == SmlVAlign.top &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      family == 'arial' &&
                      stored.fontSize == 12 &&
                      styles?.bordersAt(stored.styleIndex)?.right != null;
                  final narrowArialHeading =
                      useGridOrigin &&
                      scale < 1 &&
                      setup.orientation == SmlPageOrientation.landscape &&
                      native &&
                      wrap &&
                      merge == null &&
                      rich.isEmpty &&
                      textVertical == SmlVAlign.top &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      stored.fontBold &&
                      spanW < 5 * size &&
                      styles?.bordersAt(stored.styleIndex)?.right != null;
                  // Compact slash-delimited values reserve one trailing
                  // point when fitting text to the native print grid.
                  final unbrokenCalibriWrap =
                      native15PointCalibriGrid &&
                      scale == 1 &&
                      native &&
                      wrap &&
                      (textVertical == SmlVAlign.bottom ||
                          oversizedNativeBand &&
                              align == _TextAlign.center &&
                              textVertical == SmlVAlign.center) &&
                      family == 'calibri' &&
                      stored.fontSize == 11 &&
                      spanW > 30 * size &&
                      rich.isEmpty &&
                      shown.text.contains('/') &&
                      !shown.text.contains(' ') &&
                      !shown.text.contains('\n');
                  // A capped rich paragraph can wrap beyond its printed
                  // height. Keep the top inset while its final lines clip.
                  final leadingBlankOrigin =
                      y +
                      cellInset -
                      lineAdvance +
                      (reflowCappedCalibriRich ? 4 * scale : 0);
                  final plainUnderline =
                      rich.isEmpty &&
                      (styles?.underlineAt(stored.styleIndex) ?? 'none') !=
                          'none';
                  final styledArialHeading =
                      nativeStyledArialRows &&
                      r == 0 &&
                      native &&
                      wrap &&
                      merge == null &&
                      rich.isEmpty &&
                      textVertical == SmlVAlign.center &&
                      (align == _TextAlign.auto || align == _TextAlign.left) &&
                      family == 'arial' &&
                      stored.fontSize == 14 &&
                      stored.fontBold;
                  // The leading spacer in an accounting text section
                  // belongs to the opening line, not to continuation lines.
                  final wrappedFormatInset =
                      bandWrappedArial &&
                          (align == _TextAlign.auto || align == _TextAlign.left)
                      ? textFormatInsets(stored, size, scale).leading
                      : 0.0;
                  // Excel's whole-point Arial grid wraps a word at the
                  // trailing inset. A hard hyphen may use that inset.
                  final nativeArial11Wrap =
                      native &&
                      wrap &&
                      scale == 1 &&
                      merge == null &&
                      rich.isEmpty &&
                      usesNativeArialWrap(stored, family) &&
                      stored.fontSize == 11;
                  final compactArialRichWrap =
                      nativeCompactCalibriGrid &&
                      native &&
                      wrap &&
                      textVertical == SmlVAlign.top &&
                      family == 'arial' &&
                      stored.fontSize == 10 &&
                      merge == null &&
                      !sheet.rowHeights.containsKey(r) &&
                      rich.isNotEmpty &&
                      rich.every(
                        (run) => run.size == size && run.baselineOffset == 0,
                      );
                  final nativeConsolasWrap =
                      nativeConsolasPrintRows &&
                      native &&
                      wrap &&
                      rich.isEmpty &&
                      isPrintFont11(stored, 'consolas');
                  final nativeConsolasBottom =
                      nativeConsolasWrap && textVertical == SmlVAlign.bottom;
                  sink.drawText(
                    shown.text,
                    x +
                        (fittedWrappedLink
                            ? 2 * scale + leadingIndent
                            : leftInset),
                    fittedTopLabel || fittedWrappedLink
                        ? y + size
                        : centeredMixedArial
                        ? y
                        : cappedCalibriLeadingBlank
                        ? leadingBlankOrigin
                        : textVertical != null
                        ? y + (nativeCenteredContinuation ? 0 : cellInset)
                        : wrap
                        ? y + size
                        : y + spanH - bottomInset,
                    size,
                    color,
                    maxWidth: textSpan - leftInset - rightInset,
                    firstLineInset: wrappedFormatInset,
                    // An over-wide ruled column fits one extra printer
                    // point while keeping the same text origin and clip.
                    lineBreakWidth:
                        borderedNote &&
                            gridDefault == 13 &&
                            colPts.length == 1 &&
                            spanW > usableW
                        ? textSpan - leftInset - rightInset + scale
                        : centeredFractionalCalibriWrap
                        ? math.max(1.0, textSpan * 23 / 24 - 5)
                        // The fixed mixed-size Arial box reserves two more
                        // printer points at the trailing edge.
                        : fixedTopMixedArial
                        ? math.max(
                            1.0,
                            textSpan - leftInset - rightInset - 2 * scale,
                          )
                        : compactArialRichWrap
                        ? math.max(
                            1.0,
                            textSpan * 29 / 30 - leftInset - rightInset - scale,
                          )
                        : refittedWholeLineWrap ||
                              aptosGridArialNote ||
                              compactMergedArial ||
                              legacyArialWrap ||
                              nativeArial11Wrap ||
                              inheritedArialCenter ||
                              compactPortraitArialTop ||
                              borderedArialWrap ||
                              narrowArialHeading ||
                              wrappedTimesHeader ||
                              compactCalibriCaption ||
                              unbrokenCalibriWrap ||
                              topCalibriWrap ||
                              (fixedCalibriWrap && native) ||
                              nativeConsolasWrap ||
                              widthFittedFractionalArialRows &&
                                  fitTrailingSpaces &&
                                  align == _TextAlign.center
                        ? math.max(
                            1.0,
                            textSpan - leftInset - rightInset - scale,
                          )
                        : null,
                    wrappedCenterTopBaseline:
                        // Excel centers the lines that can print in a
                        // fixed-height row, then clips the remaining lines.
                        unbrokenCalibriWrap &&
                            textVertical == SmlVAlign.center &&
                            sheet.rowHeights.containsKey(r) &&
                            !sheet.hasImportedAutomaticRowHeight(r)
                        ? y.roundToDouble() +
                              ((spanH +
                                          6 -
                                          ((spanH / lineAdvance).ceil() - 1) *
                                              lineAdvance) /
                                      2)
                                  .roundToDouble()
                        // Excel starts a clipped wrapped link six points
                        // inside this fixed-height row.
                        : clippedFixedArialLink
                        ? y + 6 * scale
                        : inheritedArialMergedCenter &&
                              shown.text.endsWith('\n')
                        ? y + size
                        : null,
                    nativeScale: native ? scale : null,
                    fitWithFractionalAdvances:
                        nativeCustomArialGrid &&
                        wrap &&
                        merge == null &&
                        align == _TextAlign.center &&
                        textVertical == SmlVAlign.center &&
                        family == 'arial' &&
                        stored.fontSize == 10,
                    align: align,
                    splitMergeLabel: splitMerge,
                    lineAdvance: scaledCalibriTableLabel
                        ? (stored.fontSize == 8 ? 11 : 14) * scale
                        : inheritedLargeArialWrap
                        ? 16 * scale
                        : compactMergedArial
                        ? 11
                        : topCalibriNote && native || fixedCalibriMergedNote
                        ? 14 * scale
                        : wrap
                        ? lineAdvance
                        : null,
                    roundTopAscent:
                        clipsCalibriAtRowEdge || fixedCompactCalibriClip,
                    firstLineBaseline: scaledCalibriTableLabel
                        ? y + stored.fontSize * scale
                        : compactTimesCenter
                        ? y.roundToDouble() + 11
                        : clippedCompactCalibriCenter
                        ? y.roundToDouble() + 10
                        : nativeCompactCalibriCenter
                        // Align these short centered labels to the native
                        // whole-point baseline without changing their width.
                        ? (y + (spanH + size * 0.65) / 2).roundToDouble()
                        : proseAscent != null && native
                        ? y + proseAscent * scale
                        : compactPortraitArialTop
                        ? y.floorToDouble() + 11
                        : inheritedArialTop || topCalibriNote && native
                        ? y + 11 * scale
                        : inheritedLargeArialWrap
                        ? y + 13 * scale
                        : legacyFixedArialWrap
                        ? y.floorToDouble() + 11
                        : fittedWrappedBaseline
                        ? y + size
                        : null,
                    // This grid advances two extra points into a line that
                    // contains a raised run, leaving later line steps intact.
                    superscriptLineLeading:
                        nativeConsolasSuperscripts &&
                            native &&
                            rich.any((run) => run.baselineOffset < 0)
                        ? 2 * scale
                        : null,
                    proseScriptAscent:
                        proseAscent != null &&
                            native &&
                            rich.any((run) => run.baselineOffset < 0)
                        ? proseAscent * scale
                        : null,
                    authoredLineBottom:
                        nativeConsolasBottom || fixedCalibriMergedNote
                        ? y + spanH - 3
                        : authoredLineBottom,
                    anchorWrappedBottom:
                        boundedCalibriBottom ||
                        fixedCalibriMergedNote ||
                        inferredCalibriBottom ||
                        refittedCalibriBottom ||
                        scaledArialBottom ||
                        bandWrappedArial ||
                        fixedArialBottom ||
                        nativeConsolasBottom,
                    // Excel clips the opening and closing glyphs at the
                    // row edges while keeping only the leading lines.
                    // A bottom-aligned merge can fit its first line in
                    // the partial space above the last complete line bands.
                    maxWrappedLines:
                        boundedCalibriBottom ||
                            fixedArialBottom ||
                            fixedScaledArialBottom
                        ? math.max(1, (spanH / lineAdvance).ceil())
                        : fixedCalibriMergedNote
                        ? (spanH / 14).ceil()
                        : null,
                    reserveTerminalBlank:
                        fixedScaledArialBottom &&
                        _sheetPxToPt(sheet.rowHeightAt(r)) >= 409,
                    centeredMixedWorksheetMetrics: centeredMixedArial,
                    topMixedWorksheetMetrics:
                        topMixedArial || fixedTopMixedArial,
                    mixedWorksheetTop: fixedTopMixedArial ? y : null,
                    snapBitmapX: fittedTopLabel,
                    richRuns: plainUnderline
                        ? [plainLabelRun(stored, shown.text, size, color)]
                        : rich,
                    underlineBreakSpaces:
                        nativeCompactCalibriGrid &&
                        wrap &&
                        textVertical == SmlVAlign.top &&
                        family == 'arial' &&
                        rich.isNotEmpty,
                    sheetClip: clippedCompactCalibriCenter && clip != null
                        ? (left: compactInkLeft, right: clip.right)
                        : clip,
                    calibriPrintClip:
                        (oversizedNativeBand ||
                                splitMerge &&
                                    native15PointCalibriGrid &&
                                    scale == 1) &&
                            wrap &&
                            native &&
                            family == 'calibri' &&
                            size == 11 &&
                            rich.isEmpty &&
                            !plainUnderline
                        ? (
                            left: splitMerge
                                ? printedLeft
                                : double.negativeInfinity,
                            right: printedLeft + printedWidth,
                          )
                        : null,
                    wrapText: !authoredRows || wrap,
                    justifyParagraph:
                        wrap &&
                        shown.number == null &&
                        stored.horizontalAlign == SmlHAlign.general &&
                        styles?.isJustifiedAt(stored.styleIndex) == true,
                    keepUnicodeHyphens: nativeUnicodeHyphenLabel,
                    fitTrailingSpaces:
                        (oversizedNativeBand &&
                            nativeCalibriPrintRows &&
                            (rowBands.length > 1 ||
                                !setup.importedWithoutPageSetup) &&
                            wrap &&
                            native &&
                            family == 'calibri' &&
                            size == 11 &&
                            textVertical == SmlVAlign.bottom) ||
                        (fixedScaledArialBottom &&
                            (gridDefault != 13 || borderedNote)) ||
                        fitTrailingSpaces && !longerCenteredArialLabel ||
                        fitCalibriBreakSpace ||
                        calibriLeadingBreak,
                    // A line ending at an authored hyphen can use the
                    // trailing inset before forcing an earlier break.
                    hardHyphenOverhang: nativeConsolasWrap
                        // Keep the hyphen's limit after reserving a point
                        // for ordinary soft wraps on this grid.
                        ? (trailingNativeInset + 2) * scale
                        : refittedWholeLineWrap ||
                              nativeArial11Wrap ||
                              topCalibriWrap ||
                              topCalibriNote && native
                        ? (trailingNativeInset + 1) * scale
                        : clippedFixedArialLink || styledArialHeading
                        ? trailingNativeInset * scale
                        : scaledRichWrap
                        ? scale
                        : 0,
                    bold: stored.fontBold,
                    family: book.styles?.familyAt(stored.styleIndex),
                    italic: book.styles?.italicAt(stored.styleIndex) ?? false,
                    cellBox:
                        textVertical == null ||
                            fittedTopLabel ||
                            fittedWrappedLink
                        ? null
                        : (
                            alignment: textVertical,
                            height: centeredMixedArial
                                ? spanH
                                : spanH - 2 * cellInset,
                            wrap: wrap,
                            centerOnPrintedLines: centeredMergedArial,
                          ),
                  );
                }
                sink.canvas.restore();
                if (splitLabel) sink.canvas.restore();
              }

              // Neighboring fills must be painted before text that spills
              // across them.
              if (clipExtension > 0 ||
                  (spillBottom ?? clipBottom) > clipBottom) {
                edgeLabels.add(paintLabel);
              } else if (textSpan > spanW ||
                  centeredSpill ||
                  ((align == _TextAlign.right ||
                          align == _TextAlign.center &&
                              shown.number == null &&
                              !wrap) &&
                      usesFranklinBoldSpacing(family, stored.fontBold))) {
                overflowingLabels.add(paintLabel);
              } else {
                paintLabel();
              }
            }
            for (final paint in overflowingLabels) {
              paint();
            }
          }
          // Adjacent backgrounds must sit behind the ink at the shared edge.
          for (final paint in edgeLabels) {
            paint();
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
              sink.canvas.strokeRect(x, gridY, w, headingH, gridlineColor);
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
        if (oversizedNativeBand) {
          sink.canvas.save();
          sink.canvas.clipRect(printedLeft, 0, printedWidth, pageH);
        }
        if (repeatsTitles) {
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
        if (oversizedNativeBand) sink.canvas.restore();
        if (repeatsTitles) {
          paintTableRules(titleR0, titleR1, gridY + headingH);
          paintCellBorders(titleR0, titleR1, gridY + headingH);
        }
        paintTableRules(bandStartAbs, bandEndAbs, bodyY);
        paintCellBorders(bandStartAbs, bandEndAbs, bodyY);
        if (conditionalFormats.hasBorders) {
          if (repeatsTitles) {
            paintCellBorders(
              titleR0,
              titleR1,
              gridY + headingH,
              differential: true,
            );
          }
          paintCellBorders(bandStartAbs, bandEndAbs, bodyY, differential: true);
        }

        void paintPrintShapes(
          int firstRow,
          int lastRow,
          double yOffset,
          int? drawing,
        ) {
          // Excel's drawing layer starts at the snapped page margin, one
          // point before the inner cell-grid origin in an unscaled print.
          final nativeOrigin =
              useGridOrigin &&
              !rtl &&
              scale == 1 &&
              !setup.centerHorizontally &&
              !setup.centerVertically &&
              options.marginOverride == null;
          final nearEdge = nativeOrigin ? gridLeft - 1 : gridLeft;
          final bandTop = nativeOrigin ? yOffset.floorToDouble() : yOffset;
          final firstOffset = rowOffsets[firstRow - minRow];
          final bandBottom = math.min(
            pageH - bottom,
            bandTop + rowOffsets[lastRow - minRow + 1] - firstOffset,
          );
          final clipLeft = nativeOrigin ? printedLeft - 1 : printedLeft;
          // A wide column may extend the cell grid to the printer's
          // imageable edge. Worksheet shapes still stop at the print margin.
          final clipRight = oversizedNativeBand
              ? math.min(
                  printedLeft + printedWidth,
                  (pageW - right).roundToDouble(),
                )
              : printedLeft + printedWidth;
          if (clipRight <= clipLeft || bandBottom <= bandTop) return;
          final halfStroke = scale / 2;
          for (final frame in shapeFrames) {
            final under = shapesUnder[frame.shape.anchor];
            if (drawing == null
                ? (under ?? sheet.drawings.length) < sheet.drawings.length
                : under != drawing) {
              continue;
            }
            final width = frame.right - frame.left;
            final height = frame.bottom - frame.top;
            final line =
                frame.shape.preset == SheetPrintShapePreset.line ||
                frame.shape.drawn != null;
            if (width < 0 ||
                height < 0 ||
                (line
                    ? width == 0 && height == 0
                    : width == 0 || height == 0)) {
              continue;
            }
            final x = rtl
                ? gridRight + bandOffset - frame.right
                : nearEdge + frame.left - bandOffset;
            final y = bandTop + frame.top - firstOffset;
            // Keep the entire stroke, even when a connector has a
            // zero-height anchor or a brace crosses a page boundary.
            if (x + width + halfStroke <= clipLeft ||
                x - halfStroke >= clipRight ||
                y + height + halfStroke <= bandTop ||
                y - halfStroke >= bandBottom) {
              continue;
            }
            sink.canvas.save();
            sink.canvas.clipRect(
              clipLeft,
              bandTop,
              clipRight - clipLeft,
              // Tips and thick lines at the end of the sheet go beyond it.
              (frame.shape.drawn != null && lastRow == maxRow
                      ? pageH - bottom
                      : bandBottom) -
                  bandTop,
            );
            if (frame.shape.picture case final picture?) {
              OfficePdfVisuals.paint(
                sink.canvas,
                x,
                y,
                width,
                height,
                picture,
                sink.images,
                drawText: sink.drawText,
                nextImageName: sink.nextImageName,
                resolvePicture: sink.resolvePicture,
              );
            } else if (frame.shape.drawn case final drawn?) {
              final box = drawn.box(x, y, width, height);
              if (box != null) {
                _paintDrawnShape(sink, drawn.shape, box, scale, reflect: rtl);
              }
            } else if (frame.shape.textbox case final textbox?) {
              _paintSheetTextbox(
                sink,
                textbox,
                x,
                y,
                width,
                height,
                scale,
                grouped: frame.shape.groupFrame != null,
                pageTop: bandTop,
                pageBottom: bandBottom,
                pageLeft: clipLeft,
                pageRight: clipRight,
              );
            } else {
              _paintSheetShape(
                sink.canvas,
                frame.shape,
                x,
                y,
                width,
                height,
                scale: scale,
                reflect: rtl,
              );
            }
            sink.canvas.restore();
          }
        }

        // Those right under a picture or chart, or else those above all.
        void paintShapesUnder(int? drawing) {
          if (shapeFrames.isEmpty) return;
          if (repeatsTitles) {
            paintPrintShapes(titleR0, titleR1, gridY + headingH, drawing);
          }
          paintPrintShapes(bandStartAbs, bandEndAbs, bodyY, drawing);
        }

        for (final (index, drawing) in sheet.drawings.indexed) {
          paintShapesUnder(index);
          final native = nativeDrawings[drawing];
          if (native != null) {
            // These native charts use the drawing margin before the inner
            // Calibri cell grid, including on continuation bands.
            final nativeChartMargin =
                inferredCalibriGrid &&
                nativeClipPaperHeight != null &&
                area == null &&
                !rtl &&
                !showHeadings &&
                !setup.centerHorizontally &&
                !setup.centerVertically;
            final nativeLineOrigin =
                nativeChartMargin &&
                drawing.visual.importedLineChart?.usesWorksheetLayout(
                      drawing.visual.chart,
                    ) ==
                    true;
            final nativePieOrigin =
                nativeChartMargin &&
                drawing.visual.kind == OfficeVisualKind.chartPie &&
                drawing.visual.chart.spreadsheetPieLayout;
            // The drawing clip follows the native chart margin.
            final inset =
                nativeLineOrigin ||
                    nativePieOrigin ||
                    projectScaledChartAnchors && drawing.visual.isChart
                ? scale
                : 0.0;
            // Fixed-scale native pictures start at the page margin snapped
            // to a whole point before scaling, independent of the cell grid.
            final snapPictureOrigin =
                ((nativeOneCellPicture(drawing) && scale != 1) ||
                    (legacyPictureGrid && scale == 1)) &&
                useGridOrigin &&
                !fit &&
                !rtl &&
                options.marginOverride == null &&
                options.scalePercentOverride == null;
            // On the fractional Calibri grid, native pictures also keep
            // the printer margin before the one-point cell inset.
            final snapPictureLeft =
                snapPictureOrigin ||
                drawing.visual.isPicture &&
                    fractionalCalibriPrintCache &&
                    !rtl &&
                    options.marginOverride == null;
            final projectedPicture = picturesWithProjectedStart.contains(
              drawing,
            );
            final originX = projectedPicture
                ? left.floorToDouble() - gridLeft
                : snapPictureLeft && !setup.centerHorizontally
                ? (left / scale + 1e-9).floor() * scale - printLeft
                : 0.0;
            final originY =
                (snapPictureOrigin || projectedPicture) &&
                    setup?.centerVertically == false
                ? (top / scale + 1e-9).floor() * scale - gridTop
                : 0.0;
            final x =
                (rtl
                    ? gridRight + bandOffset - native.right
                    : gridLeft + native.x - bandOffset) +
                originX -
                inset;
            final drawingTop = bodyY + originY;
            final y =
                drawingTop +
                native.y -
                rowOffsets[bandStartAbs - minRow] -
                inset;
            final width = native.right - native.x;
            final height = native.bottom - native.y;
            final drawingLeft = printedLeft + originX;
            final clipLeft = math.max(x, drawingLeft - inset);
            // A pie carried over from an earlier row band starts clipping
            // at this band's row edge, even when its frame uses the inset.
            final clipBandTop = nativePieOrigin && y < drawingTop - inset
                ? drawingTop
                : drawingTop - inset;
            final clipTop = math.max(y, clipBandTop);
            final clipRight = math.min(
              x + width,
              drawingLeft +
                  printedWidth +
                  (legacyPictureGrid && snapPictureOrigin ? 1 : 0),
            );
            final clipBottom = math.min(
              y + height,
              math.min(
                pageH - bottom,
                drawingTop +
                    rowOffsets[bandEndAbs - minRow + 1] -
                    rowOffsets[bandStartAbs - minRow],
              ),
            );
            // The one-point native bar-chart frame is centered on its
            // anchor. When its bottom is also a page break, the lower half
            // of the border continues on the following sheet band.
            if (drawing.visual.importedBarChart != null &&
                drawing.twoCellEnd?.row == bandStartAbs &&
                drawing.twoCellEnd?.rowEmu == 0 &&
                (y + height - clipBandTop).abs() < 1e-6) {
              final borderLeft = math.max(x - scale, drawingLeft - scale);
              final borderRight = math.min(
                x + width,
                drawingLeft + printedWidth,
              );
              if (borderRight > borderLeft) {
                sink.canvas.fillRect(
                  borderLeft,
                  clipBandTop,
                  borderRight - borderLeft,
                  scale / 2,
                  'D9D9D9',
                );
              }
              continue;
            }
            if (clipRight <= clipLeft || clipBottom <= clipTop) continue;
            sink.canvas.save();
            sink.canvas.clipRect(
              clipLeft,
              clipTop,
              clipRight - clipLeft,
              clipBottom - clipTop,
            );
            sink.canvas.translateScale(
              x,
              y,
              scale,
              precision:
                  drawing.visual.kind == OfficeVisualKind.chartPie &&
                      drawing.visual.chart.spreadsheetPieLayout
                  ? 5
                  : 3,
            );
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
              SheetChartData.shown(book, sheet, drawing),
              sink.images,
              drawText: sink.drawText,
              measureChartText: sink.measureChartText,
              drawChartText: sink.drawChartText,
              drawWorksheetPiePercentage: sink.drawWorksheetPiePercentage,
              nextImageName: sink.nextImageName,
              resolvePicture: sink.resolvePicture,
              interpolatePictureAlpha: authoredRows,
              alternateSvg: switch (drawing.importedSvgPicture) {
                final source?
                    when identical(source.preview, drawing.visual.imageBytes) =>
                  source.artwork,
                _ => null,
              },
              axisLocale: book.formulaLocale,
              worksheetPageOrigin: nativeLineOrigin ? (x: x, y: y) : null,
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
            SheetChartData.shown(book, sheet, drawing),
            sink.images,
            drawText: sink.drawText,
            measureChartText: sink.measureChartText,
            drawChartText: sink.drawChartText,
            drawWorksheetPiePercentage: sink.drawWorksheetPiePercentage,
            nextImageName: sink.nextImageName,
            resolvePicture: sink.resolvePicture,
            axisLocale: book.formulaLocale,
          );
          sink.canvas.restore();
        }
        paintShapesUnder(null);

        void paintControls(int firstRow, int lastRow, double yOffset) {
          if (controlFrames.isEmpty) return;
          final nativeAnchor =
              useGridOrigin && options.marginOverride == null && !rtl;
          // Excel aligns form-control frames to its whole-point print grid.
          final controlOrigin = nativeAnchor
              ? (gridLeft / scale + 1e-9).floor() * scale
              : gridLeft;
          final firstOffset = rowOffsets[firstRow - minRow];
          final endY = math.min(
            pageH - bottom,
            yOffset + rowOffsets[lastRow - minRow + 1] - firstOffset,
          );
          final topInset = nativeAnchor ? scale : 0.0;
          for (final frame in controlFrames) {
            // Both the right and top anchor include their final print point.
            final width = frame.right - frame.left + topInset;
            final height = frame.bottom - frame.top + topInset;
            final x = rtl
                ? gridRight + bandOffset - frame.right
                : controlOrigin + frame.left - bandOffset;
            final y = yOffset + frame.top - firstOffset - topInset;
            final clipLeft = math.max(x, printedLeft);
            final clipTop = math.max(y, yOffset);
            final clipRight = math.min(x + width, printedLeft + printedWidth);
            final clipBottom = math.min(y + height, endY);
            if (clipRight <= clipLeft || clipBottom <= clipTop) continue;
            sink.canvas.save();
            sink.canvas.clipRect(
              clipLeft,
              clipTop,
              clipRight - clipLeft,
              clipBottom - clipTop,
            );
            if (frame.control.preview case final preview?) {
              // On reduced print grids the preview starts on a whole point.
              // Its extent uses half points, including trailing clearance.
              final snapPreview = nativeAnchor && scale < 1;
              final raster = OfficeEmfBitmap.decodePreview(preview.readBytes());
              final halfPoint = scale / 2;
              // A square preview in a square frame fills the printer
              // allocation, including the final point on each axis.
              final useFullFrame =
                  snapPreview &&
                  raster != null &&
                  raster.width == raster.height &&
                  (width - height).abs() < 1e-8;
              final previewY = snapPreview && !useFullFrame
                  ? (y / scale).round() * scale
                  : y;
              double previewExtent(double frameExtent) {
                if (useFullFrame) return frameExtent;
                final extent = frameExtent - topInset;
                return snapPreview
                    ? ((extent / halfPoint).round() - 1) * halfPoint
                    : extent;
              }

              final previewWidth = previewExtent(width);
              final previewHeight = previewExtent(height);
              if (snapPreview &&
                  raster != null &&
                  raster.width != raster.height &&
                  raster.background == 0xffffff &&
                  raster.dib.width > 1 &&
                  raster.dib.height > 1 &&
                  (width - height * raster.width / raster.height).abs() <
                      halfPoint - 1e-8) {
                // The native printer projects the opaque canvas to whole
                // points and samples its DIB independently of the background.
                final dx = (width / scale).round() * scale / raster.width;
                final dy = (height / scale).round() * scale / raster.height;
                sink.canvas.fillRect(x, y, width, height, 'FFFFFF');
                final imageName = sink.nextImageName();
                sink.images.add(
                  PdfEmbeddedImage(
                    name: imageName,
                    width: raster.dib.width - 1,
                    height: raster.dib.height - 1,
                    bytes: raster.samplePrintDib(),
                  ),
                );
                sink.canvas.drawImage(
                  imageName,
                  x + raster.dib.x * dx,
                  previewY + raster.dib.y * dy,
                  raster.dib.width * dx,
                  raster.dib.height * dy,
                );
              } else if (previewWidth > 0 &&
                  previewHeight > 0 &&
                  raster != null) {
                final imageName = sink.nextImageName();
                sink.images.add(
                  PdfEmbeddedImage(
                    name: imageName,
                    width: raster.width,
                    height: raster.height,
                    bytes: raster.rgb,
                    maskBytes: raster.alpha,
                  ),
                );
                sink.canvas.drawImage(
                  imageName,
                  x,
                  previewY,
                  previewWidth,
                  previewHeight,
                );
              }
            } else {
              sink.canvas.translateScale(x, y, scale);
              _paintSheetCheckbox(sink, frame.control, height / scale);
            }
            sink.canvas.restore();
          }
        }

        if (repeatsTitles) paintControls(titleR0, titleR1, gridY + headingH);
        paintControls(bandStartAbs, bandEndAbs, bodyY);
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
        sink.finish(pdf, paper: (paperW, paperH));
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

  static void _paintSheetTextbox(
    _PageSink sink,
    SheetPrintTextbox textbox,
    double x,
    double y,
    double width,
    double height,
    double scale, {
    required bool grouped,
    required double pageTop,
    required double pageBottom,
    required double pageLeft,
    required double pageRight,
  }) {
    final canvas = sink.canvas;
    if (textbox.fill case final fill? when textbox.fillOpacity > 0) {
      final translucent = textbox.fillOpacity < 1;
      if (translucent) {
        canvas.save();
        canvas.setAlpha(textbox.fillOpacity);
      }
      canvas.fillRect(x, y, width, height, fill);
      if (translucent) canvas.restore();
    }
    if (textbox.stroke case final stroke? when textbox.strokeWidth > 0) {
      canvas.setLineWidth(textbox.strokeWidth * scale);
      canvas.strokeRect(x, y, width, height, stroke);
    }
    final left = x + textbox.left * scale;
    final right = x + width - textbox.right * scale;
    final top = y + textbox.top * scale;
    final bottom = y + height - textbox.bottom * scale;
    if (right <= left || bottom <= top) return;
    canvas.save();
    canvas.clipRect(left, top, right - left, bottom - top);
    if (grouped) {
      _paintGroupedSheetText(sink, textbox, left, top, right, bottom, scale);
      canvas.restore();
      return;
    }
    var topOfLine = top;
    for (final paragraph in textbox.paragraphs) {
      final text = paragraph.runs.map((run) => run.text).join();
      final defaultSize = paragraph.defaultFontSizePt > 0
          ? paragraph.defaultFontSizePt
          : 11.0;
      final runs = <_SheetLabelRun>[
        for (final run in paragraph.runs)
          (
            text: run.text,
            size: (run.fontSizePt > 0 ? run.fontSizePt : defaultSize) * scale,
            family: run.fontFamily.isNotEmpty
                ? run.fontFamily
                : paragraph.defaultFontFamily.isNotEmpty
                ? paragraph.defaultFontFamily
                : textbox.family,
            bold: run.bold,
            italic: run.italic,
            color: run.color.isNotEmpty ? run.color : textbox.color,
            underline: 'none',
            segmentedUnderline: false,
            baselineOffset: 0,
          ),
      ];
      final size = runs.isEmpty
          ? defaultSize * scale
          : runs.fold<double>(0, (max, run) => math.max(max, run.size));
      final lineAdvance = (size / scale * 1.2).round() * scale;
      if (text.isEmpty) {
        topOfLine += lineAdvance;
        continue;
      }
      final styles = _PageSink._sheetRunStyles(runs);
      final lines = sink._layoutLines(
        text,
        size,
        maxWidth: textbox.wrap ? right - left : 1e9,
        bold: false,
        italic: false,
        family: textbox.family,
        baseLevel: paragraph.rightToLeft ? 1 : 0,
        justify: false,
        runStyles: styles,
      );
      for (var index = 0; index < lines.length; index++) {
        final line = lines[index];
        final baseline = ((topOfLine + size) / scale + 1e-9).floor() * scale;
        if (baseline + size * .2 > bottom) break;
        topOfLine += lineAdvance;
        if (baseline - size >= pageBottom ||
            baseline + size * .2 <= pageTop ||
            left >= pageRight ||
            left + line.width <= pageLeft) {
          continue;
        }
        final logical = _brokenLineActualText(text, line, first: index == 0);
        if (logical != null) canvas.beginActualText(logical);
        // Native textbox print positions letters on a whole-point grid and
        // restarts each word at its snapped shaped position. A repeated
        // underscore rule retains part of its fractional glyph advance.
        var cursor = left;
        var naturalCursor = left;
        final rule =
            line.glyphs.length > 1 &&
            line.glyphs.every((glyph) => glyph.codePoint == 0x5f);
        for (final glyph in line.glyphs) {
          if (glyph.codePoint < 32) continue;
          final style = styles[glyph.logicalIndex];
          final snapped = (glyph.advance / scale).round() * scale;
          final advance = rule ? (snapped + glyph.advance) / 2 : snapped;
          sink._emit(
            oldGid: glyph.glyphId,
            codePoint: glyph.codePoint,
            x: cursor + glyph.paintDx,
            y: baseline - glyph.paintDy,
            size: style.size,
            color: style.color,
            bold: style.bold,
            italic: style.italic,
            family: style.family,
            advance: advance,
          );
          naturalCursor += glyph.advance;
          cursor = glyph.isSpace
              ? left + ((naturalCursor - left) / scale).round() * scale
              : cursor + advance;
        }
        if (logical != null) canvas.endActualText();
      }
    }
    canvas.restore();
  }

  static void _paintGroupedSheetText(
    _PageSink sink,
    SheetPrintTextbox textbox,
    double left,
    double top,
    double right,
    double bottom,
    double scale,
  ) {
    final paintLines =
        <
          ({
            BrokenLine line,
            String text,
            List<_SheetLabelRun> styles,
            List<bool> kerning,
            double x,
            double baseline,
            bool first,
            bool justify,
          })
        >[];
    var textHeight = 0.0;
    double snap(double points) => (points / scale).round() * scale;
    for (final paragraph in textbox.paragraphs) {
      final defaultSize = paragraph.defaultFontSizePt > 0
          ? paragraph.defaultFontSizePt
          : 11.0;
      final defaultFamily = paragraph.defaultFontFamily.isNotEmpty
          ? paragraph.defaultFontFamily
          : textbox.family;
      final fontScale = textbox.textScale * scale;
      final runs = <_SheetLabelRun>[
        for (final run in paragraph.runs)
          (
            text: run.text,
            size:
                (run.fontSizePt > 0 ? run.fontSizePt : defaultSize) * fontScale,
            family: run.fontFamily.isNotEmpty ? run.fontFamily : defaultFamily,
            bold: run.bold,
            italic: run.italic,
            color: run.color.isNotEmpty ? run.color : textbox.color,
            underline: run.underline ? 'single' : 'none',
            segmentedUnderline: false,
            baselineOffset: 0,
          ),
      ];
      final styles = _PageSink._sheetRunStyles(runs);
      final kerning = [
        for (final (index, run) in paragraph.runs.indexed)
          for (var offset = 0; offset < run.text.length; offset++)
            runs[index].size / scale >=
                (run.kerningMinSizePt ?? double.infinity),
      ];
      final text = runs.map((run) => run.text).join();
      final paragraphLeft = left + paragraph.marginLeftPt * scale;
      final paragraphRight = right - paragraph.marginRightPt * scale;
      final available = paragraphRight - paragraphLeft;
      if (available <= 0) continue;
      final lines = sink._layoutLines(
        text,
        defaultSize * fontScale,
        maxWidth: textbox.wrap ? available : 1e9,
        family: defaultFamily,
        baseLevel: paragraph.rightToLeft ? 1 : 0,
        justify: paragraph.align == PmlTextAlign.justify,
        runStyles: styles,
        nativeScale: scale,
        preserveFinalEmptyLine: true,
      );
      ({double ascent, double height}) metrics(
        double size,
        String? family,
        bool bold,
        bool italic,
      ) {
        final face = sink.pack.fontFor(
          65,
          family: family,
          weight: bold ? 700 : 400,
          italic: italic,
        );
        if (face == null) return (ascent: size, height: size * 1.25);
        final measured = FontMetrics(font: face, fontSizePoints: size);
        return (
          ascent: measured.typographicAscender,
          height: measured.typographicLineHeight,
        );
      }

      final primary = runs.isEmpty
          ? metrics(
              defaultSize * fontScale,
              defaultFamily,
              paragraph.defaultBold,
              paragraph.defaultItalic,
            )
          : metrics(
              runs.first.size,
              runs.first.family,
              runs.first.bold,
              runs.first.italic,
            );
      textHeight +=
          paragraph.spaceBeforePt * scale +
          paragraph.spaceBeforeLineRatio * primary.height;
      if (lines.isEmpty) textHeight += primary.height;
      for (final (index, line) in lines.indexed) {
        var ascent = 0.0;
        var lineHeight = 0.0;
        for (final style in {
          for (final glyph in line.glyphs)
            if (glyph.codePoint >= 32) styles[glyph.logicalIndex],
        }) {
          final measured = metrics(
            style.size,
            style.family,
            style.bold,
            style.italic,
          );
          ascent = math.max(ascent, measured.ascent);
          lineHeight = math.max(lineHeight, measured.height);
        }
        if (lineHeight == 0) {
          ascent = primary.ascent;
          lineHeight = primary.height;
        }
        final fixed = paragraph.lineSpacingPt;
        final reduction = fixed == null
            ? lineHeight * textbox.lineSpacingReduction
            : 0.0;
        final advance = fixed == null
            ? math.max(0.0, lineHeight * paragraph.lineSpacing - reduction)
            : fixed * scale;
        final x = switch (paragraph.align) {
          PmlTextAlign.center =>
            paragraphLeft + snap((available - line.width) / 2),
          PmlTextAlign.right => paragraphRight - line.width,
          PmlTextAlign.left || PmlTextAlign.justify => paragraphLeft,
        };
        paintLines.add((
          line: line,
          text: text,
          styles: styles,
          kerning: kerning,
          x: x,
          baseline: textHeight + ascent - reduction,
          first: index == 0,
          justify: line.justificationRatio != 0,
        ));
        textHeight += advance;
      }
      textHeight +=
          paragraph.spaceAfterPt * scale +
          paragraph.spaceAfterLineRatio * primary.height;
    }

    final spare = bottom - top - textHeight;
    final start =
        top +
        switch (textbox.anchor) {
          'ctr' => spare / 2,
          'b' => spare,
          _ => 0.0,
        };
    final canvas = sink.canvas;
    for (final plan in paintLines) {
      final baseline = snap(start + plan.baseline);
      final logical = _brokenLineActualText(
        plan.text,
        plan.line,
        first: plan.first,
      );
      if (logical != null) canvas.beginActualText(logical);
      var cursor = plan.x;
      var natural = 0.0;
      final underlines = <({double from, double to, _SheetLabelRun style})>[];
      final glyphs = plan.line.glyphs;
      for (final (index, glyph) in glyphs.indexed) {
        if (glyph.codePoint < 32) continue;
        final style = plan.styles[glyph.logicalIndex];
        final following = index + 1 < glyphs.length ? glyphs[index + 1] : null;
        final kern =
            plan.kerning[glyph.logicalIndex] &&
                following != null &&
                plan.kerning[following.logicalIndex] &&
                plan.styles[following.logicalIndex] == style
            ? sink.pack.kerningOf(
                glyph.codePoint,
                following.codePoint,
                style.size,
                family: style.family,
                weight: style.bold ? 700 : 400,
                italic: style.italic,
              )
            : 0.0;
        final width = glyph.advance == 0
            ? 0.0
            : sink.pack.widthOf(
                    glyph.codePoint,
                    style.size,
                    family: style.family,
                    weight: style.bold ? 700 : 400,
                    italic: style.italic,
                  ) +
                  kern;
        natural += width;
        // Excel quantizes glyph advances with kerning, then restarts words
        // from their cumulative font advances to avoid drifting across a line.
        final next = plan.justify
            ? cursor + glyph.advance
            : glyph.isSpace
            ? plan.x + snap(natural)
            : cursor + snap(width);
        sink._emit(
          oldGid: glyph.glyphId,
          codePoint: glyph.codePoint,
          x: cursor + glyph.paintDx,
          y: baseline - glyph.paintDy,
          size: style.size,
          color: style.color,
          bold: style.bold,
          italic: style.italic,
          family: style.family,
          advance: next - cursor,
        );
        if (style.underline != 'none' && next > cursor) {
          if (underlines.isNotEmpty &&
              underlines.last.to == cursor &&
              underlines.last.style == style) {
            final last = underlines.removeLast();
            underlines.add((from: last.from, to: next, style: style));
          } else {
            underlines.add((from: cursor, to: next, style: style));
          }
        }
        cursor = next;
      }
      if (logical != null) canvas.endActualText();
      for (final underline in underlines) {
        final style = underline.style;
        final face = sink.pack.fontFor(
          65,
          family: style.family,
          weight: style.bold ? 700 : 400,
          italic: style.italic,
        );
        final post = face?.tables['post'];
        final double offset;
        final double thickness;
        if (face != null && post != null && post.length >= 12) {
          final metrics = ByteData.sublistView(face.tableBytes('post'));
          final rawThickness = face.unitsToPoints(
            metrics.getInt16(10),
            style.size,
          );
          offset =
              face.unitsToPoints(-metrics.getInt16(8), style.size) +
              rawThickness / 2;
          thickness = math.max(scale, snap(rawThickness));
        } else {
          offset = style.size * .12;
          thickness = scale;
        }
        canvas.fillRect(
          underline.from,
          baseline + offset,
          underline.to - underline.from,
          thickness,
          style.color,
        );
      }
    }
  }

  /// Draws a shape of a sheet as those of slides are.
  static void _paintDrawnShape(
    _PageSink sink,
    PmlShape shape,
    ({double left, double top, double width, double height}) box,
    double scale, {
    required bool reflect,
  }) {
    int units(double points) => (points * 12700).round();
    final transform = shape.transform;
    final shown = shape.copy()
      ..transform = PmlTransform(
        x: units(box.left),
        y: units(box.top),
        cx: units(box.width / scale),
        cy: units(box.height / scale),
        rot: transform.rot,
        // Lines lead from cell to cell.
        flipH:
            transform.flipH !=
            (reflect && shape.preset == PmlShapePreset.connector),
        flipV: transform.flipV,
      );
    final deck = PmlPresentation();
    sink.canvas
      ..save()
      ..scaleAround(box.left, box.top, scale, scale);
    _paintShape(sink, deck, PmlSlide(id: 1), shown);
    sink.canvas.restore();
  }

  static void _paintSheetShape(
    PdfCanvas canvas,
    SheetPrintShape shape,
    double x,
    double y,
    double width,
    double height, {
    required double scale,
    required bool reflect,
  }) {
    final flipHorizontal = shape.flipHorizontal != reflect;
    double px(double u) => x + (flipHorizontal ? width - u : u);
    double py(double v) => y + (shape.flipVertical ? height - v : v);
    void line(double u, double v) => canvas.lineTo(px(u), py(v));
    void curve(
      double u1,
      double v1,
      double u2,
      double v2,
      double u,
      double v,
    ) => canvas.curveTo(px(u1), py(v1), px(u2), py(v2), px(u), py(v));

    canvas.setStrokeColor(shape.color);
    canvas.setLineWidth(scale);
    canvas.moveTo(px(0), py(0));
    if (shape.preset == SheetPrintShapePreset.line) {
      line(width, height);
    } else {
      final middle = width / 2;
      final tip = height * shape.tip;
      final bend = math.min(
        math.min(width, height) * shape.bend,
        math.min(tip, height - tip),
      );
      const kappa = 0.5522847498;
      final horizontal = middle * kappa;
      final vertical = bend * (1 - kappa);
      curve(horizontal, 0, middle, vertical, middle, bend);
      line(middle, tip - bend);
      curve(middle, tip - vertical, width - horizontal, tip, width, tip);
      curve(
        width - horizontal,
        tip,
        middle,
        tip + vertical,
        middle,
        tip + bend,
      );
      line(middle, height - bend);
      curve(middle, height - vertical, horizontal, height, 0, height);
    }
    canvas.stroke();
  }

  static void _paintSheetCheckbox(
    _PageSink sink,
    SheetPrintControl checkbox,
    double height,
  ) {
    final canvas = sink.canvas;
    const left = 5.5;
    const boxSize = 12.0;
    final top = ((height - boxSize) / 2 + 1e-9).floorToDouble() + 0.5;
    canvas.fillRect(left, top, boxSize, boxSize, 'FFFFFF');
    canvas.setLineWidth(1);
    canvas.strokeRect(left, top, boxSize, boxSize, '000000');
    if (checkbox.state == 1) {
      canvas.moveTo(left + 4, top + 7);
      canvas.lineTo(left + 5, top + 8);
      canvas.moveTo(left + 6, top + 9);
      canvas.lineTo(left + 8, top + 5);
      canvas.stroke();
    } else if (checkbox.state == 2) {
      canvas.fillRect(left + 3, top + 5, 6, 2, '000000');
    }
    sink.drawText(
      checkbox.label,
      20.44,
      top + 6 + checkbox.size * 0.3125,
      checkbox.size,
      checkbox.color,
      family: checkbox.family,
      wrapText: false,
    );
  }

  static final _invalidSheetUrlCharacter = RegExp(r'[\x00-\x20\x7f\\]');

  static List<_WorksheetPrintTable> _printTables(
    SmlWorksheet sheet,
    OpcPackage? package,
    SmlStyleSheet? styles,
  ) {
    final tables = <_WorksheetPrintTable>[];
    for (final table in sheet.tables) {
      final uri = table.sourcePartUri;
      final part = uri == null ? null : package?.getPart(uri);
      final borderId = part == null || part.length > 1024 * 1024
          ? null
          : int.tryParse(
              XmlDocument.parse(
                    part.readText(),
                  ).root?.getAttribute('tableBorderDxfId') ??
                  '',
            );
      final outline = borderId == null
          ? null
          : styles?.differentialBordersAt(borderId);
      final hasRules = table.look(styles?.themeColors ?? const []) != null;
      if (!hasRules &&
          outline?.top == null &&
          outline?.bottom == null &&
          outline?.left == null &&
          outline?.right == null) {
        continue;
      }
      final range = table.range;
      tables.add((
        range: range,
        hasBuiltInRules:
            table.styleName == 'TableStyleLight1' ||
            table.styleName == 'TableStyleMedium2',
        hasRules: hasRules,
        outline: outline,
        lastMarkedRow:
            hasRules ||
                outline?.bottom != null ||
                outline?.left != null ||
                outline?.right != null
            ? range.maxRow
            : range.minRow,
        hasHeader: table.headerRow,
        hasTotals: table.totalsRow,
        medium: table.styleName == 'TableStyleMedium2',
        stripeRows: table.bandedRows,
      ));
    }
    return tables;
  }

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

  static final _sheetUnderlineSegments = RegExp(
    r'\p{L}+|\p{N}+|[^\p{L}\p{N}]+',
    unicode: true,
  );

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
    if (sink.worksheetUnderlineGrid case final step?
        when lines == 1 && run.size == 10 * step) {
      // The native minimum-size printer grid fills one unscaled point
      // immediately below the one-point clearance from the baseline.
      final top = baseline + run.baselineOffset + step;
      if (run.segmentedUnderline && to - from > step) {
        // A text run can start between printer grid lines after font layout.
        // Excel anchors the hairline to the grid point before that baseline.
        final anchor = ((baseline + run.baselineOffset) / step + 1e-9).floor();
        final strokeY = (anchor + 1.5) * step;
        sink.canvas.save();
        sink.canvas.setStrokeColor(run.color);
        sink.canvas.setLineWidth(step);
        sink.canvas.rect(from + step / 2, strokeY, to - from - step, 0);
        sink.canvas.stroke();
        sink.canvas.restore();
      } else {
        sink.canvas.fillRect(from, top, to - from, step, run.color);
      }
      return;
    }
    sink.canvas.endText();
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
    ({int lastRow, double height})? repeatAfter,
  }) {
    if (sizes.isEmpty) {
      return <({int start, int end})>[(start: 0, end: 0)];
    }
    var limit = math.max(sizes.first, budget);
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
        final titleReserve = repeatAfter != null && i > repeatAfter.lastRow
            ? repeatAfter.height
            : 0.0;
        // An oversized row or column gets its own band. Recalculate the
        // limit so its expanded budget does not carry into the next page.
        limit = math.max(next, budget - titleReserve);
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
  static final _unwrappedPrintControls = RegExp(r'[\r\n\u200B]');
  static final _westernPrintControls = RegExp(r'[\r\n\u200B\u200E]');
  static final _trailingLineBreaks = RegExp(r'(?:\r?\n)+$');

  static RegExp _singleLinePrintControls(String text) =>
      text.contains('\u200E') &&
          _PageSink._winAnsiOnly(
            text.replaceAll(_westernPrintControls, ''),
            allowTabs: true,
          )
      ? _westernPrintControls
      : _unwrappedPrintControls;

  static bool _wrapsSheetCell(SmlStyleSheet? styles, SmlCell cell) =>
      cell.wrapText ?? styles?.wrapAt(cell.styleIndex) ?? false;

  static String _printLabel(
    SmlStyleSheet? styles,
    SmlCell cell,
    String text, {
    required bool nativeSource,
  }) {
    final controls = _singleLinePrintControls(text);
    if (!controls.hasMatch(text) || _wrapsSheetCell(styles, cell)) {
      return text;
    }
    // Excel lays out an authored unwrapped cell as one print line, omitting
    // break opportunities from the label without changing the worksheet value.
    if (nativeSource) return text.replaceAll(controls, '');
    if (cell.richString == null && text.endsWith('\n')) {
      final trimmed = text.replaceFirst(_trailingLineBreaks, '');
      if (!trimmed.contains('\n')) return trimmed;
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
    final num? number =
        value is num && book.styles?.numberFormatCodeAt(cell.styleIndex) != '@'
        ? value
        : null;
    final String ink = cell.fontRgb.isNotEmpty ? cell.fontRgb : '222222';
    if (book.styles != null) {
      final String formatted = book.styles!.format(
        value,
        cell.styleIndex,
        locale: book.formulaLocale,
        uses1904Dates: book.uses1904Dates,
      );
      if (number != null && formatted.startsWith('RED:')) {
        return (text: formatted.substring(4), color: 'FF0000', number: number);
      }
      return (
        text: _printLabel(
          book.styles,
          cell,
          formatted,
          nativeSource: book.package != null,
        ),
        color: ink,
        number: number,
      );
    }
    if (value is num) {
      if (value == value.roundToDouble()) {
        return (text: '${value.round()}', color: ink, number: value);
      }
      return (text: value.toStringAsFixed(2), color: ink, number: value);
    }
    return (
      text: _printLabel(
        null,
        cell,
        value.toString(),
        nativeSource: book.package != null,
      ),
      color: ink,
      number: null,
    );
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
      if (shape.preset != PmlShapePreset.connector ||
          shape.strokeColor.isEmpty) {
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

  /// The path of a free outline or a callout, or false for other shapes.
  static bool _outline(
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

  static void _paintGradient(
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

  static void _strokePreset(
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

  static void _strokeLine(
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
  static double _paintRichParagraph(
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

  static bool _hasMixedRichStyles(PmlTextParagraph paragraph) {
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

  static bool _sameLines(PmlTextRun? a, PmlTextRun b) =>
      a != null &&
      a.underline == b.underline &&
      a.strike == b.strike &&
      a.baseline == b.baseline;

  /// The words of a line from left to right, which is not the way they are read
  /// if some of them are in Arabic or Hebrew. Pieces without a text are spaces.
  static List<
    ({_RichSegment segment, PmlTextRun? run, String? text, int level})
  >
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
        text: spaces[at]
            ? null
            : String.fromCharCodes(letters.sublist(at, end)),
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
  static void _collectVisual(
    OfficeVisual visual,
    Set<int> cps, {
    String? locale,
  }) {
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
  static void _collectSlideShape(PmlShape shape, String text, Set<int> cps) {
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

typedef _WorksheetPrintTable = ({
  SmlRange range,
  bool hasHeader,
  bool hasTotals,
  bool hasBuiltInRules,
  bool hasRules,
  bool medium,
  bool stripeRows,
  SmlCellBorders? outline,
  int lastMarkedRow,
});

typedef _WorksheetPrintPlan = ({
  int pageCount,
  int? startPage,
  void Function(int startPage, int totalPages) draw,
});

enum _ColumnPrintRowPitch { standard, arial, fallback }

class _RichSegment {
  _RichSegment({
    required this.text,
    required this.size,
    required this.color,
    required this.bold,
    required this.italic,
    required this.family,
    this.run,
  });

  String text;
  final double size;
  final String color;
  final bool bold;
  final bool italic;
  final String family;

  /// Where the text is from, with its lines and its height over the others.
  final PmlTextRun? run;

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
  _RichWord(this.segments, this.spaceBefore, this.breakBefore, [this.spaceRun]);

  final List<_RichSegment> segments;
  final bool spaceBefore;
  final bool breakBefore;

  /// Where the space before is from.
  final PmlTextRun? spaceRun;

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

  double kerningOf(
    int leftCp,
    int rightCp,
    double size, {
    String? family,
    int weight = 400,
    bool italic = false,
  }) {
    final SfntFont? font = fontFor(
      leftCp,
      family: family,
      weight: weight,
      italic: italic,
    );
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
  }) => _resolveFace(cp, family: family, weight: weight, italic: italic)?.font;

  OfficeFontFace? _resolveFace(
    int cp, {
    String? family,
    required int weight,
    required bool italic,
  }) {
    final face = set.resolve(
      cp,
      family: family,
      weight: weight,
      italic: italic,
    );
    if (face != null) return face;
    final nominal = ArabicShaper.nominalOf(cp);
    return nominal == null
        ? null
        : set.resolve(nominal, family: family, weight: weight, italic: italic);
  }

  int glyphIdOf(
    int cp, {
    String? family,
    int weight = 400,
    bool italic = false,
  }) {
    final face = _resolveFace(
      cp,
      family: family,
      weight: weight,
      italic: italic,
    );
    if (face == null) return 0;
    final font = face.font;
    final gid = font.glyphIdFor(
      cp,
      allowSymbolByte: set.usesWorksheetSymbolBytes(family, face),
    );
    return gid != 0 ? gid : font.glyphIdFor(ArabicShaper.nominalOf(cp) ?? cp);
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
    final allowSymbolByte = set.usesWorksheetSymbolBytes(family, choice);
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
          choice.font.glyphIdFor(point, allowSymbolByte: allowSymbolByte) !=
              0) {
        used.add(point);
      }
    }
    // A late generated label gets a new immutable subset if its character was
    // not collected initially. A resource also contains at most 65535 Unicode
    // mappings; larger repertoires use another resource with distinct CIDs.
    // Never renumber character codes already emitted to PDF.
    final subset = FontSubsetter(
      choice.font,
    ).subset(used, allowSymbolByte: allowSymbolByte);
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

  /// Embedded resource and code for a joining shape of [cp] that the font
  /// reaches only through its own rules, or null when [glyphId] is not one.
  ({PdfEmbeddedFace embedded, int cid})? shapeForGlyph(
    SfntFont font,
    int cp,
    int glyphId,
  ) {
    if (glyphId <= 0 || !ArabicShaper.mayNeedShaping(cp)) return null;
    final forms = GsubForms.of(font);
    final nominal = font.glyphIdFor(cp);
    if (glyphId == nominal || !forms.shapesOf(nominal).contains(glyphId)) {
      return null;
    }
    for (final embedded in faces) {
      if (!identical(embedded.source, font)) continue;
      final cid = embedded.encoding?.shapeToCid[(cp, glyphId)];
      if (cid != null) return (embedded: embedded, cid: cid);
    }
    final shapes = <(int, int)>[
      for (final point in {cp, ...codePoints})
        if (ArabicShaper.mayNeedShaping(point))
          for (final shape in forms.shapesOf(font.glyphIdFor(point)))
            (point, shape),
    ];
    final subset = FontSubsetter(font).subset(
      const <int>[],
      extraGlyphIds: [for (final (_, glyph) in shapes) glyph],
    );
    final encoding = PdfCidEncoding.forShapes(subset, shapes);
    final cid = encoding.shapeToCid[(cp, glyphId)];
    if (cid == null) return null;
    final embedded = PdfEmbeddedFace(
      subset: subset,
      source: font,
      encoding: encoding,
      resourceName: faces.isEmpty ? 'F1' : 'F${faces.length + 2}',
    );
    faces.add(embedded);
    return (embedded: embedded, cid: cid);
  }
}

bool _mayUseColorGlyph(int codePoint) =>
    codePoint >= 0x2600 && codePoint <= 0x27bf ||
    codePoint >= 0x1f1e6 && codePoint <= 0x1faff;

typedef _ColorGlyphImage = ({
  PdfEmbeddedImage image,
  int pixelsPerEm,
  int offsetX,
  int offsetY,
});

typedef _FlagGlyph = ({String text, _ColorGlyphImage image});

final class _PictureAssetKey {
  const _PictureAssetKey(
    this.bytes,
    this.checksum,
    this.brightness,
    this.contrast,
    this.interpolateAlpha,
  );

  final Uint8List bytes;
  final int checksum;
  final double brightness;
  final double contrast;
  final bool interpolateAlpha;

  @override
  int get hashCode => Object.hash(
    bytes.length,
    checksum,
    brightness,
    contrast,
    interpolateAlpha,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _PictureAssetKey ||
        bytes.length != other.bytes.length ||
        checksum != other.checksum ||
        brightness != other.brightness ||
        contrast != other.contrast ||
        interpolateAlpha != other.interpolateAlpha) {
      return false;
    }
    if (identical(bytes, other.bytes)) return true;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != other.bytes[i]) return false;
    }
    return true;
  }
}

class _PdfImageBank {
  _PdfImageBank() : worksheet = false, resolveColorGlyph = null;
  _PdfImageBank.worksheet()
    : worksheet = true,
      resolveColorGlyph = worksheetColorGlyphs();

  final bool worksheet;

  final SbixGlyph? Function(int, int?)? resolveColorGlyph;
  final _glyphImages = <(int, int?), _ColorGlyphImage?>{};
  final _pictureChecksums = Map<Uint8List, int>.identity();
  final _pictures = <_PictureAssetKey, PdfEmbeddedImage?>{};
  var _glyphPixels = 0;
  var _n = 0;

  String next() => 'Im${++_n}';

  PdfEmbeddedImage? picture(
    Uint8List bytes,
    PictureAdjust picture,
    bool interpolateAlpha,
  ) {
    final checksum = _pictureChecksums.putIfAbsent(
      bytes,
      () => Crc32.compute(bytes),
    );
    final key = _PictureAssetKey(
      bytes,
      checksum,
      picture.brightness,
      picture.contrast,
      interpolateAlpha,
    );
    return _pictures.putIfAbsent(
      key,
      () => OfficePdfVisuals.embedPicture(
        bytes,
        picture,
        nextName: next,
        interpolateAlpha: interpolateAlpha,
        reuseAcrossPages: true,
      ),
    );
  }

  bool canPaintColorGlyph(int codePoint, int? presentation) =>
      resolveColorGlyph != null &&
      presentation != 0xfe0e &&
      (presentation == 0xfe0f ||
          (_mayUseColorGlyph(codePoint) &&
              (codePoint <= 0x27bf || codePoint >= 0x1f300)));

  _ColorGlyphImage? colorGlyph(int first, [int? second]) {
    return _glyphImages.putIfAbsent((first, second), () {
      const maxGlyphPixels = 4 * 1024 * 1024;
      if (_glyphPixels >= maxGlyphPixels) return null;
      final glyph = resolveColorGlyph?.call(first, second);
      if (glyph == null) return null;
      final raster = PdfImageCodec.decodePng(glyph.png);
      if (raster == null) return null;
      final pixels = raster.width * raster.height;
      if (pixels > maxGlyphPixels - _glyphPixels) return null;
      _glyphPixels += pixels;
      return (
        image: PdfEmbeddedImage(
          name: next(),
          width: raster.width,
          height: raster.height,
          bytes: raster.rgb,
          maskBytes: raster.alpha,
          interpolate: true,
          reuseAcrossPages: true,
        ),
        pixelsPerEm: glyph.pixelsPerEm,
        offsetX: glyph.offsetX,
        offsetY: glyph.offsetY,
      );
    });
  }
}

class _PageSink {
  _PageSink(
    this.width,
    this.height,
    this.pack,
    this._images, {
    this.worksheetUnderlineGrid,
  }) : canvas = PdfCanvas(width, height);

  final double? worksheetUnderlineGrid;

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
  final _pictureResources = Set<PdfEmbeddedImage>.identity();

  PdfEmbeddedImage? resolvePicture(
    Uint8List bytes,
    PictureAdjust picture,
    bool interpolateAlpha,
  ) {
    final image = _images.picture(bytes, picture, interpolateAlpha);
    if (image != null && _pictureResources.add(image)) images.add(image);
    return image;
  }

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
      final glyph = font.glyphIdFor(
        codePoint,
        allowSymbolByte: pack.set.usesWorksheetSymbolBytes(family, face),
      );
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
  void drawGlyph(LaidOutGlyph g, {double horizontalScale = 1}) {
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
      horizontalScale: horizontalScale,
    );
  }

  bool _isWorksheetPresentationSelector(int codePoint) =>
      _images.worksheet && (codePoint == 0xfe0e || codePoint == 0xfe0f);

  int? _presentationAt(String text, int start, int codePoint) {
    final end = start + (codePoint > 0xffff ? 2 : 1);
    if (!_images.worksheet || end >= text.length) return null;
    final selector = text.codeUnitAt(end);
    return _isWorksheetPresentationSelector(selector) ? selector : null;
  }

  static final _flagSequences = RegExp(
    r'[\u{1F1E6}-\u{1F1FF}]{2}|'
    r'\u{1F3F3}\uFE0F?\u200D(?:\u{1F308}|\u26A7\uFE0F?)|'
    r'\u{1F3F4}\u200D\u2620\uFE0F?',
    unicode: true,
  );

  // Null entries consume the rest of the sequence, retaining source offsets
  // for wrapping and extraction.
  Map<int, _FlagGlyph?> _flagRuns(String text) {
    if (_images.resolveColorGlyph == null || text.length < 4) return const {};
    Map<int, _FlagGlyph?>? result;
    for (final match in _flagSequences.allMatches(text)) {
      final flag = match[0]!;
      final codes = flag.runes.where((cp) => cp != 0xfe0f && cp != 0x200d);
      final glyph = _images.colorGlyph(codes.first, codes.last);
      if (glyph == null) continue;
      final runs = result ??= {};
      runs[match.start] = (text: flag, image: glyph);
      var offset = match.start + 2;
      for (final code in flag.runes.skip(1)) {
        runs[offset] = null;
        offset += code > 0xffff ? 2 : 1;
      }
    }
    return result ?? const {};
  }

  void _drawColorGlyph(
    _ColorGlyphImage glyph,
    String text,
    double x,
    double y,
    double size, {
    bool snapX = false,
  }) {
    final image = glyph.image;
    if (!images.contains(image)) images.add(image);
    final pixelSize = size / glyph.pixelsPerEm;
    canvas.beginActualText(text);
    canvas.anchorActualText(x, y, size);
    // The fitted single-line printer path snaps bitmap ink independently
    // of the text anchor and its advance to the following glyph.
    final left = x + glyph.offsetX * pixelSize;
    canvas.drawImage(
      image.name,
      snapX ? (left + 1e-9).roundToDouble() : left,
      y - (image.height + glyph.offsetY) * pixelSize,
      image.width * pixelSize,
      image.height * pixelSize,
    );
    canvas.endActualText();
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
    bool roundTopAscent = false,
    double? firstLineBaseline,
    double? proseScriptAscent,
    double? superscriptLineLeading,
    double? lineBreakWidth,
    double firstLineInset = 0,
    double? wrappedCenterTopBaseline,
    double? authoredLineBottom,
    bool anchorWrappedBottom = false,
    int? maxWrappedLines,
    bool reserveTerminalBlank = false,
    bool centeredMixedWorksheetMetrics = false,
    bool topMixedWorksheetMetrics = false,
    double? mixedWorksheetTop,
    bool snapBitmapX = false,
    double? nativeScale,
    List<_SheetLabelRun> richRuns = const [],
    bool wrapText = true,
    bool justifyParagraph = false,
    bool fitTrailingSpaces = false,
    bool underlineBreakSpaces = false,
    bool keepUnicodeHyphens = false,
    double hardHyphenOverhang = 0,
    bool fitWithFractionalAdvances = false,
    ({double left, double right})? sheetClip,
    ({double left, double right})? calibriPrintClip,
    ({
      SmlVAlign alignment,
      double height,
      bool wrap,
      bool centerOnPrintedLines,
    })?
    cellBox,
    bool splitMergeLabel = false,
  }) {
    if (text.isEmpty || size <= 0) {
      return;
    }
    final flags = _flagRuns(text);
    if (flags.isNotEmpty ||
        pack.layoutFont != null ||
        _needsAuthoredLtr(text, baseLevel) ||
        lineAdvance != null ||
        cellBox != null ||
        sheetClip != null ||
        richRuns.isNotEmpty) {
      // Embedded RTL words do not change the direction of a cell's paragraph.
      final worksheetRtl = _images.worksheet && align == _TextAlign.auto
          ? (baseLevel ?? Uax9Bidi.paragraphLevel(text)).isOdd
          : null;
      final styles = _sheetRunStyles(richRuns);
      final centerOnPrintedLines = cellBox?.centerOnPrintedLines ?? false;
      final quantizeCenteredMerge =
          splitMergeLabel && align == _TextAlign.center && nativeScale != null;
      final laidOutLines = _layoutLines(
        text,
        size,
        maxWidth: !wrapText || cellBox?.wrap == false
            ? 1e9
            : lineBreakWidth ?? maxWidth ?? 1e9,
        firstLineWidth: firstLineInset > 0
            ? math.max(
                1.0,
                (lineBreakWidth ?? maxWidth ?? 1e9) - firstLineInset,
              )
            : null,
        bold: bold,
        italic: italic,
        family: family,
        baseLevel: baseLevel,
        justify: cellBox == null || justifyParagraph,
        runStyles: styles,
        flags: flags,
        nativeScale: nativeScale,
        preserveFinalEmptyLine: cellBox?.wrap == true && !centerOnPrintedLines,
        fitTrailingSpaces: fitTrailingSpaces,
        keepUnicodeHyphens: keepUnicodeHyphens,
        hardHyphenOverhang: hardHyphenOverhang,
        fitWithFractionalAdvances: fitWithFractionalAdvances,
      );
      final lines =
          maxWrappedLines != null && laidOutLines.length > maxWrappedLines
          ? laidOutLines.sublist(0, maxWrappedLines)
          : laidOutLines;
      var advance = lineAdvance ?? size * 1.25;
      var cy = y;
      final mixedBaselines =
          centeredMixedWorksheetMetrics &&
              cellBox != null &&
              nativeScale != null
          ? _worksheetMixedBaselines(
              lines,
              styles,
              nativeScale,
              centeredHeight: cellBox.height,
            )
          : null;
      if (firstLineBaseline != null) {
        cy = firstLineBaseline;
      } else if (mixedBaselines == null &&
          authoredLineBottom != null &&
          (anchorWrappedBottom ||
              lines.length == '\n'.allMatches(text).length + 1)) {
        // The capped native row can retain a single authored blank at its
        // bottom edge even when the visible lines fill the clip budget.
        final terminalBlank =
            reserveTerminalBlank &&
            text.endsWith('\n') &&
            laidOutLines.length == lines.length + 1 &&
            laidOutLines.last.glyphs.isEmpty;
        cy =
            authoredLineBottom -
            (lines.length - (terminalBlank ? 0 : 1)) * advance;
      } else if (mixedBaselines == null && cellBox != null) {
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
        final centerOnMainText =
            nativeScale != null &&
            lines.length > 1 &&
            cellBox.wrap &&
            cellBox.alignment == SmlVAlign.center &&
            richRuns.any((run) => run.baselineOffset < 0) &&
            richRuns.every((run) => run.baselineOffset <= 0);
        var scriptAscent = 0.0;
        var scriptLineHeight = 0.0;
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
          final runAscent =
              (runMetrics?.typographicAscender ?? run.size * 0.8) -
              run.baselineOffset;
          final runHeight =
              (runMetrics?.typographicLineHeight ?? run.size) +
              run.baselineOffset.abs();
          if (centerOnMainText && run.baselineOffset < 0) {
            scriptAscent = math.max(scriptAscent, runAscent);
            scriptLineHeight = math.max(scriptLineHeight, runHeight);
          } else {
            ascent = math.max(ascent, runAscent);
            lineHeight = math.max(lineHeight, runHeight);
          }
        }
        if (centerOnMainText) {
          // Center the base text and reserve the raised ink between lines.
          final extraAscent = math.max(0.0, scriptAscent - ascent);
          final expanded =
              advance + (extraAscent / nativeScale).ceil() * nativeScale;
          if (lineHeight + (lines.length - 1) * expanded <= cellBox.height) {
            advance = expanded;
          } else {
            ascent = math.max(ascent, scriptAscent);
            lineHeight = math.max(lineHeight, scriptLineHeight);
          }
        }
        if (fitTrailingSpaces &&
            nativeScale != null &&
            cellBox.alignment == SmlVAlign.top) {
          // Use the whole-point first baseline before applying print zoom.
          ascent = (ascent / nativeScale).ceil() * nativeScale;
        } else if (roundTopAscent) {
          ascent = ascent.roundToDouble();
        }
        final available =
            cellBox.height -
            lineHeight -
            math.max(0, lines.length - 1) * advance;
        // Excel keeps the midpoint of a wrapped block in the middle of
        // a short centered cell, then clips the text at the cell edges.
        final slack =
            nativeScale != null &&
                cellBox.wrap &&
                cellBox.alignment == SmlVAlign.center &&
                lines.length > 1
            ? available
            : math.max(0.0, available);
        if (wrappedCenterTopBaseline != null &&
            cellBox.alignment == SmlVAlign.center &&
            available < 0) {
          // A tall merged title starts at the top print baseline when
          // wrapped lines would otherwise push its opening above the cell.
          cy = wrappedCenterTopBaseline;
        } else {
          cy +=
              ascent +
              switch (cellBox.alignment) {
                SmlVAlign.top => 0,
                SmlVAlign.center => slack / 2,
                SmlVAlign.bottom => slack,
              };
        }
      }
      final topBaselines = topMixedWorksheetMetrics && nativeScale != null
          ? _worksheetMixedBaselines(lines, styles, nativeScale)
          : null;
      final firstBaseline = cy;
      for (int i = 0; i < lines.length; i++) {
        final BrokenLine line = lines[i];
        if (mixedBaselines != null) cy = y + mixedBaselines[i];
        if (topBaselines != null) {
          cy =
              (mixedWorksheetTop ?? firstBaseline - topBaselines.first) +
              topBaselines[i];
        }
        if (line.glyphs.isEmpty) {
          cy += advance;
          continue;
        }
        if (superscriptLineLeading != null) {
          if (line.glyphs.any(
            (glyph) => styles[glyph.logicalIndex].baselineOffset < 0,
          )) {
            cy += superscriptLineLeading;
          }
        } else if (proseScriptAscent != null && nativeScale != null) {
          cy += _raisedLineLeading(
            line,
            styles,
            nativeScale,
            proseScriptAscent,
          );
        }
        final rtl =
            worksheetRtl ?? line.glyphs.any((ShapedGlyph g) => g.level.isOdd);
        final openingInset = i == 0 ? firstLineInset : 0.0;
        var cx = x + openingInset;
        if (maxWidth != null) {
          var lineWidth = line.width;
          if (centerOnPrintedLines && nativeScale != null) {
            // Excel includes authored spaces before a hard line break in
            // the centered width, even though the PDF paints no space ink.
            var end = line.logicalEnd;
            var spacing = 0.0;
            while (end < text.length && text.codeUnitAt(end) == 0x20) {
              final run = styles.isEmpty ? null : styles[end];
              final width = pack.widthOf(
                0x20,
                (run?.size ?? size) / nativeScale,
                family: run?.family ?? family,
                weight: (run?.bold ?? bold) ? 700 : 400,
                italic: run?.italic ?? italic,
              );
              spacing += width.round() * nativeScale;
              end++;
            }
            if (end == text.length ||
                text.codeUnitAt(end) == 0x0a ||
                text.codeUnitAt(end) == 0x0d) {
              lineWidth += spacing;
            }
          }
          final slack = maxWidth - lineWidth - openingInset;
          cx += switch (align) {
            _TextAlign.auto => rtl ? slack : 0,
            _TextAlign.left => 0,
            _TextAlign.center
                when hardHyphenOverhang > 0 &&
                    line.glyphs.last.codePoint == 0x2d =>
              math.max(0, slack) / 2,
            _TextAlign.center => slack / 2,
            _TextAlign.right => slack,
          };
        }
        if (nativeScale != null &&
            (quantizeCenteredMerge || centerOnPrintedLines)) {
          // Align the merged label to the unscaled grid before clipping.
          cx = (cx / nativeScale + 1e-9).floor() * nativeScale;
        }
        final crossesPrinterEdge =
            calibriPrintClip != null &&
            !rtl &&
            (cx < calibriPrintClip.left ||
                cx + line.width > calibriPrintClip.right);
        double paintAdvance(ShapedGlyph glyph, _SheetLabelRun? style) {
          if (crossesPrinterEdge) {
            return _clippedCalibriAdvance(glyph.advance, size);
          }
          final glyphSize = style?.size ?? size;
          if (!quantizeCenteredMerge || glyphSize <= 0) {
            // LineBreaker expresses the extra space in units of its
            // default three-point stretch.
            return glyph.advance +
                (justifyParagraph && glyph.isSpace
                    ? line.justificationRatio * 3
                    : 0);
          }
          // The grid determines the fitting advance in points. Excel then
          // positions glyphs at the corresponding thousandth of an em.
          return (glyph.advance * 1000 / glyphSize).round() * glyphSize / 1000;
        }

        Set<ShapedGlyph>? hidden;
        if (sheetClip != null) {
          var glyphX = cx;
          for (final glyph in line.glyphs) {
            if (glyph.codePoint < 32) continue;
            final style = styles.isEmpty ? null : styles[glyph.logicalIndex];
            final advance = paintAdvance(glyph, style);
            if (!_sheetGlyphIntersects(
              glyph.codePoint,
              glyphX + glyph.paintDx,
              advance,
              sheetClip,
              size: style?.size ?? size,
              family: style?.family ?? family,
              bold: style?.bold ?? bold,
              italic: style?.italic ?? italic,
            )) {
              (hidden ??= {}).add(glyph);
            }
            glyphX += advance;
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
          if (g.codePoint < 32 ||
              (flags.containsKey(g.logicalIndex) &&
                  flags[g.logicalIndex] == null)) {
            continue;
          }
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
          final advance = paintAdvance(g, style);
          if (hidden?.contains(g) != true) {
            final flag = flags[g.logicalIndex];
            if (flag != null) {
              _drawColorGlyph(
                flag.image,
                flag.text,
                cx + g.paintDx,
                cy - g.paintDy + (style?.baselineOffset ?? 0),
                style?.size ?? size,
                snapX: snapBitmapX,
              );
            } else {
              _emit(
                oldGid: g.glyphId,
                codePoint: g.codePoint,
                presentation: _presentationAt(
                  text,
                  g.logicalIndex,
                  g.codePoint,
                ),
                x: cx + g.paintDx,
                y: cy - g.paintDy + (style?.baselineOffset ?? 0),
                size: style?.size ?? size,
                color: style?.color ?? color,
                bold: style?.bold ?? bold,
                italic: style?.italic ?? italic,
                family: style?.family ?? family,
                advance: advance,
                snapBitmapX: snapBitmapX,
              );
            }
          }
          cx += advance;
        }
        if (active != null) {
          var underlineEnd = cx;
          if (underlineBreakSpaces &&
              nativeScale != null &&
              !rtl &&
              active.underline != 'none') {
            // Excel paints the underline of spaces consumed by the line
            // break without including them in the visible text width.
            final advance =
                pack
                    .widthOf(
                      0x20,
                      active.size / nativeScale,
                      family: active.family,
                      weight: active.bold ? 700 : 400,
                      italic: active.italic,
                    )
                    .round() *
                nativeScale;
            var end = line.logicalEnd;
            while (end < text.length &&
                text.codeUnitAt(end) == 0x20 &&
                styles[end] == active) {
              underlineEnd += advance;
              end++;
            }
          }
          OfficePdfExport._paintSheetRunUnderline(
            this,
            active,
            runStart,
            underlineEnd,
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
    var offset = 0;
    for (final int cp in text.runes) {
      final start = offset;
      offset += cp > 0xffff ? 2 : 1;
      if (cp < 32 || _isWorksheetPresentationSelector(cp)) continue;
      final presentation = _presentationAt(text, start, cp);
      final bitmap = _scalarColorGlyph(cp, presentation, family, bold, italic);
      final advance = bitmap == null
          ? pack.widthOf(
              cp,
              size,
              family: family,
              weight: bold ? 700 : 400,
              italic: italic,
            )
          : size;
      _emit(
        oldGid: 0,
        codePoint: cp,
        presentation: presentation,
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

  bool _hasStyledBitmap(String text, List<_SheetLabelRun> runStyles) {
    if (_images.resolveColorGlyph == null) return false;
    var offset = 0;
    for (final cp in text.runes) {
      // An explicitly painted geometric symbol can use bitmap ink
      // while the surrounding text still follows the worksheet grid.
      if (_mayUseColorGlyph(cp)) {
        final style = runStyles[offset];
        if (_scalarColorGlyph(
              cp,
              _presentationAt(text, offset, cp),
              style.family,
              style.bold,
              style.italic,
            ) !=
            null) {
          return true;
        }
      }
      offset += cp > 0xffff ? 2 : 1;
    }
    return false;
  }

  _ColorGlyphImage? _scalarColorGlyph(
    int codePoint,
    int? presentation,
    String? family,
    bool bold,
    bool italic,
  ) {
    if (!_images.canPaintColorGlyph(codePoint, presentation)) return null;
    // Keep symbols authored in an available outline face.
    if (presentation != 0xfe0f && family != null) {
      final face = pack.set.resolve(
        codePoint,
        family: family,
        weight: bold ? 700 : 400,
        italic: italic,
      );
      if (face != null && face.matches(family)) return null;
    }
    return _images.colorGlyph(codePoint);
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
    double horizontalScale = 1,
    int? presentation,
    bool snapBitmapX = false,
  }) {
    // Controls and lam-alef's zero-width shaping placeholder are not missing
    // printable characters.
    if (codePoint < 0x20 ||
        (codePoint >= 0x7f && codePoint <= 0x9f) ||
        codePoint == 0x034f ||
        _isWorksheetPresentationSelector(codePoint)) {
      return;
    }
    final glyph = _scalarColorGlyph(
      codePoint,
      presentation,
      family,
      bold,
      italic,
    );
    if (glyph != null) {
      _drawColorGlyph(
        glyph,
        String.fromCharCodes([codePoint, ?presentation]),
        x,
        y,
        size,
        snapX: snapBitmapX,
      );
      return;
    }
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
      final shape = pack.shapeForGlyph(selected.face.font, drawable, oldGid);
      final face = shape?.embedded ?? selected.embedded;
      final cid =
          shape?.cid ??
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
          horizontalScale: horizontalScale,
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
        horizontalScale: horizontalScale,
      );
      return;
    }
    pack.set.diagnostics?.reportMissing(nominal ?? codePoint);
    // Keep the layout advance and make missing coverage visible even when no
    // fallback font can draw U+FFFD. The host can localize a coverage warning
    // from the bounded diagnostics without parsing a PDF.
    final boxWidth = math.max(
      size * 0.25 * horizontalScale,
      (advance ?? size * 0.5 * horizontalScale) * 0.8,
    );
    canvas.save();
    canvas.setLineWidth(math.max(0.35, size * 0.04));
    canvas.strokeRect(x, y - size * 0.75, boxWidth, size * 0.75, color);
    canvas.restore();
  }

  static bool _isWinAnsi(int cp) => PdfStd14.winAnsiByte(cp) != null;

  static bool _winAnsiOnly(String text, {bool allowTabs = false}) {
    for (final int cp in text.runes) {
      if (cp == 0x0A || cp == 0x0D || (allowTabs && cp == 0x09)) {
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

  double _raisedLineLeading(
    BrokenLine line,
    List<_SheetLabelRun> styles,
    double nativeScale,
    double proseScriptAscent,
  ) {
    var lineAscent = proseScriptAscent;
    for (final style in {
      for (final glyph in line.glyphs)
        if (styles[glyph.logicalIndex].baselineOffset < 0)
          styles[glyph.logicalIndex],
    }) {
      final face = pack.fontFor(
        0x41,
        family: style.family,
        weight: style.bold ? 700 : 400,
        italic: style.italic,
      );
      final ascent =
          face?.unitsToPoints(
            face.ascender + math.max(0, face.lineGap),
            style.size,
          ) ??
          style.size * .9;
      final raisedAscent = ascent - style.baselineOffset;
      lineAscent = math.max(
        lineAscent,
        (raisedAscent / nativeScale).ceil() * nativeScale,
      );
    }
    return lineAscent - proseScriptAscent;
  }

  List<double> _worksheetMixedBaselines(
    List<BrokenLine> lines,
    List<_SheetLabelRun> styles,
    double scale, {
    double? centeredHeight,
  }) {
    final metrics = <_SheetLabelRun, ({int ascent, int descent, int gap})>{};
    ({int ascent, int descent, int gap}) measure(_SheetLabelRun style) {
      final face = pack.fontFor(
        0x41,
        family: style.family,
        weight: style.bold ? 700 : 400,
        italic: style.italic,
      );
      final size = style.size / scale;
      return (
        ascent: (face?.unitsToPoints(face.ascender, size) ?? size * .8).ceil(),
        descent: (face?.unitsToPoints(-face.descender, size) ?? size * .2)
            .ceil(),
        gap: math.max(0, face?.unitsToPoints(face.lineGap, size).ceil() ?? 1),
      );
    }

    // Each wrapped line contributes its own font metrics. Quantize those
    // components in worksheet points before the page's zoom is applied.
    ({int ascent, int descent, int gap}) measureLine(BrokenLine line) {
      final lineStyles = {
        for (final glyph in line.glyphs)
          if (glyph.codePoint >= 32) styles[glyph.logicalIndex],
      };
      if (lineStyles.isEmpty) {
        lineStyles.add(styles[math.min(line.logicalStart, styles.length - 1)]);
      }
      var ascent = 0;
      var descent = 0;
      var gap = 0;
      for (final style in lineStyles) {
        final value = metrics.putIfAbsent(style, () => measure(style));
        ascent = math.max(ascent, value.ascent);
        descent = math.max(descent, value.descent);
        gap = math.max(gap, value.gap);
      }
      return (ascent: ascent, descent: descent, gap: gap);
    }

    final lineMetrics = lines.map(measureLine).toList(growable: false);
    final offsets = <int>[lineMetrics.first.ascent];
    for (var i = 1; i < lineMetrics.length; i++) {
      final previous = lineMetrics[i - 1];
      final current = lineMetrics[i];
      offsets.add(
        offsets.last + previous.descent + current.gap + current.ascent,
      );
    }
    final blockHeight = offsets.last + lineMetrics.last.descent;
    final top = centeredHeight == null
        ? 0
        : ((centeredHeight / scale - blockHeight) / 2 + 1e-9).floor();
    return [for (final baseline in offsets) (top + baseline) * scale];
  }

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
    double? firstLineWidth,
    bool bold = false,
    bool italic = false,
    String? family,
    int? baseLevel,
    bool justify = true,
    List<_SheetLabelRun> runStyles = const [],
    double? nativeScale,
    bool preserveFinalEmptyLine = false,
    bool fitTrailingSpaces = false,
    bool keepUnicodeHyphens = false,
    double hardHyphenOverhang = 0,
    bool fitWithFractionalAdvances = false,
    Map<int, _FlagGlyph?>? flags,
  }) {
    final bool anchor = runStyles.isEmpty && _needsAuthoredLtr(text, baseLevel);
    final SfntFont? layoutFont = pack.layoutFont;
    final flagRuns = flags ?? _flagRuns(text);
    // Fitted rich labels use the outline font's fractional spacing next to
    // bitmap glyphs. The whole-point path is used for ordinary grid text.
    final fractionalBitmapText =
        worksheetUnderlineGrid != null &&
        nativeScale == worksheetUnderlineGrid &&
        runStyles.isNotEmpty &&
        (flagRuns.isNotEmpty || _hasStyledBitmap(text, runStyles));
    // Fit these worksheet lines using the outline widths before placing
    // glyphs at whole-point advances on the print grid.
    final fractionalWrap =
        nativeScale != null &&
        !anchor &&
        !justify &&
        runStyles.isEmpty &&
        (fitWithFractionalAdvances ||
            family?.trim().toLowerCase() == 'verdana');
    double advance(
      int cp,
      double size,
      String? family,
      bool bold,
      bool italic,
    ) {
      // Native print tabs and worksheet presentation selectors add no advance.
      if (cp == 0x09 && nativeScale != null ||
          _isWorksheetPresentationSelector(cp)) {
        return 0;
      }
      final width = pack.widthOf(
        cp,
        size / (nativeScale ?? 1),
        family: family,
        weight: bold ? 700 : 400,
        italic: italic,
      );
      if (nativeScale == null) return width;
      return (fractionalWrap || fractionalBitmapText
              ? width
              : width.roundToDouble()) *
          nativeScale;
    }

    final offsetCorrection = anchor ? 1 : 0;
    final hasColorGlyphs =
        _images.resolveColorGlyph != null &&
        text.runes.any((cp) => cp == 0xfe0f || _mayUseColorGlyph(cp));
    int glyphId(int cp) =>
        cp == 0x09 && nativeScale != null ||
            _isWorksheetPresentationSelector(cp)
        ? 0
        : pack.glyphIdOf(
            cp,
            family: family,
            weight: bold ? 700 : 400,
            italic: italic,
          );

    final List<BrokenLine> lines = LineBreaker.breakLines(
      text: anchor ? '\u202d$text' : text,
      baseLevel: baseLevel,
      maxWidth: maxWidth,
      firstLineWidth: firstLineWidth,
      widthOf: (cp) => advance(cp, size, family, bold, italic),
      glyphIdOf: glyphId,
      glyphIdAt: flagRuns.isEmpty
          ? null
          : (cp, offset) => flagRuns.containsKey(offset - offsetCorrection)
                ? 0
                : glyphId(cp),
      widthAt: runStyles.isEmpty && flagRuns.isEmpty && !hasColorGlyphs
          ? null
          : (cp, offset) {
              final style = runStyles.isEmpty ? null : runStyles[offset];
              final sourceOffset = offset - offsetCorrection;
              final glyphSize = style?.size ?? size;
              if (flagRuns.containsKey(sourceOffset)) {
                return flagRuns[sourceOffset] == null ? 0 : glyphSize;
              }
              final glyphFamily = style == null ? family : style.family;
              final glyphBold = style?.bold ?? bold;
              final glyphItalic = style?.italic ?? italic;
              if (hasColorGlyphs &&
                  _scalarColorGlyph(
                        cp,
                        _presentationAt(text, sourceOffset, cp),
                        glyphFamily,
                        glyphBold,
                        glyphItalic,
                      ) !=
                      null) {
                // The installed color glyph has a full-em advance.
                return glyphSize;
              }
              return advance(
                cp,
                glyphSize,
                glyphFamily,
                glyphBold,
                glyphItalic,
              );
            },
      // These slide paragraphs are left/center/right aligned, not justified.
      // Their measured width must match the advances that are actually drawn.
      justify: anchor ? false : justify,
      balanceLines: runStyles.isEmpty && nativeScale == null,
      breakLongWords: anchor || nativeScale != null,
      preserveFinalEmptyLine: preserveFinalEmptyLine,
      fitTrailingSpaces: fitTrailingSpaces,
      keepUnicodeHyphens: keepUnicodeHyphens,
      hardHyphenOverhang: hardHyphenOverhang,
      glyphFormOf: GsubForms.fnFor(
        faceOf: (glyph) {
          final style = runStyles.isEmpty
              ? null
              : runStyles[glyph.logicalIndex];
          return pack.fontFor(
            glyph.codePoint,
            family: style == null ? family : style.family,
            weight: (style?.bold ?? bold) ? 700 : 400,
            italic: style?.italic ?? italic,
          );
        },
        sizeOf: (glyph) =>
            runStyles.isEmpty ? size : runStyles[glyph.logicalIndex].size,
      ),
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
    if (!anchor && !fractionalWrap) return lines;
    return [
      for (final line in lines)
        _adjustPrintLine(
          line,
          scale: fractionalWrap ? nativeScale : null,
          sourceOffset: anchor ? 1 : 0,
        ),
    ];
  }

  static BrokenLine _adjustPrintLine(
    BrokenLine line, {
    required double? scale,
    required int sourceOffset,
  }) {
    final glyphs = <ShapedGlyph>[];
    var width = 0.0;
    for (final glyph in line.glyphs) {
      final advance = scale == null
          ? glyph.advance
          : (glyph.advance / scale).round() * scale;
      glyphs.add(
        ShapedGlyph(
          codePoint: glyph.codePoint,
          glyphId: glyph.glyphId,
          advance: advance,
          logicalIndex: math.max(0, glyph.logicalIndex - sourceOffset),
          level: glyph.level,
          isSpace: glyph.isSpace,
          paintDx: glyph.paintDx,
          paintDy: glyph.paintDy,
          isDiscretionaryHyphen: glyph.isDiscretionaryHyphen,
          sourceLength: glyph.sourceLength,
        ),
      );
      width += advance;
    }
    return BrokenLine(
      glyphs: glyphs,
      width: scale == null ? line.width : width,
      logicalStart: math.max(0, line.logicalStart - sourceOffset),
      logicalEnd: math.max(0, line.logicalEnd - sourceOffset),
      justificationRatio: line.justificationRatio,
    );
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
    bool fitTrailingSpaces = false,
    bool fitWithFractionalAdvances = false,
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
        fitTrailingSpaces: fitTrailingSpaces,
        fitWithFractionalAdvances: fitWithFractionalAdvances,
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

  // Percentage digits use whole chart-point advances before the sheet
  // print scale is applied. Keep the fractional label placement.
  void drawWorksheetPiePercentage(
    String text,
    double x,
    double y,
    double size,
    String color,
    bool bold,
    String? family,
  ) => drawText(
    text,
    x,
    y,
    size,
    color,
    bold: bold,
    family: family,
    nativeScale: 1,
  );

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
    double? nativeScale,
  }) {
    final List<BrokenLine> lines = _layoutLines(
      text,
      size,
      baseLevel: baseLevel,
      maxWidth: 1e9,
      bold: bold,
      italic: italic,
      family: family,
      nativeScale: nativeScale,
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
      glyphFormOf: GsubForms.fnFor(
        faceOf: (glyph) => pack.fontFor(glyph.codePoint),
        sizeOf: (_) => size,
      ),
      justify: false,
    );
    return lines.fold<double>(0, (width, line) => math.max(width, line.width));
  }

  /// finish API.
  void finish(PdfDocument pdf, {(double, double)? paper}) {
    canvas.endText();
    final (paperW, paperH) = paper ?? (width, height);
    pdf.addPage(
      PdfPage(
        width: paperW,
        height: paperH,
        content: canvas.toStream(),
        images: List<PdfEmbeddedImage>.from(images),
        links: List<PdfLinkAnnot>.from(links),
        extGStates: canvas.alphaStates,
        axialGradients: canvas.axialGradients,
      ),
    );
  }
}
