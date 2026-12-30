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
part 'office_pdf_text_render.dart';
part 'office_pdf_slide_render.dart';
part 'office_pdf_sheet_render.dart';
part 'office_pdf_word_render.dart';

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
    final ({int page, double y})? dest = _pageOfParagraph(laid, para);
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
              _paintSheetRunUnderline(this, active, runStart, cx, cy);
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
          _paintSheetRunUnderline(this, active, runStart, underlineEnd, cy);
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
