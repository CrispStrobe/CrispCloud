import 'dart:ui';

import 'office_units.dart';
export 'office_units.dart';

import 'package:flutter/foundation.dart' show TargetPlatform;

/// How the host wants the surface to behave when embedded.
enum OfficeInteractionMode {
  /// Scroll/zoom only. No caret, handles, IME, or mutations.
  viewing,

  /// Selection and copy. No IME or document mutations.
  selecting,

  /// Full Office-like editing.
  editing,
}

/// Visual tokens for every custom RenderBox surface.
class OfficeTheme {
  /// OfficeTheme API.
  const OfficeTheme({
    required this.canvasBackground,
    required this.pageBackground,
    required this.pageBorder,
    required this.caret,
    required this.selectionFill,
    required this.selectionStroke,
    required this.gridLine,
    required this.frozenFill,
    required this.headerFill,
    required this.headerText,
    required this.chromeFill,
    required this.chromeText,
    required this.handleStroke,
    required this.handleFill,
    required this.snapGuide,
    required this.slideBackground,
    required this.focusRing,
    this.fontFamily,
    this.textSelectionFill,
    this.documentText = const Color(0xFF222222),
    this.adaptDocumentColors = false,
  });

  /// canvasBackground API.
  final Color canvasBackground;

  /// pageBackground API.
  final Color pageBackground;

  /// pageBorder API.
  final Color pageBorder;

  /// caret API.
  final Color caret;

  /// selectionFill API.
  final Color selectionFill;

  /// selectionStroke API.
  final Color selectionStroke;

  /// gridLine API.
  final Color gridLine;

  /// frozenFill API.
  final Color frozenFill;

  /// headerFill API.
  final Color headerFill;

  /// headerText API.
  final Color headerText;

  /// chromeFill API.
  final Color chromeFill;

  /// chromeText API.
  final Color chromeText;

  /// handleStroke API.
  final Color handleStroke;

  /// handleFill API.
  final Color handleFill;

  /// snapGuide API.
  final Color snapGuide;

  /// slideBackground API.
  final Color slideBackground;

  /// focusRing API.
  final Color focusRing;

  /// fontFamily API.
  final String? fontFamily;

  /// Readable document ink used by [resolveDocumentColor] on dark paper.
  /// This affects painting only, never authored styles or exported colours.
  final Color documentText;

  /// Adapt low-contrast document ink to dark display surfaces. Hosts can turn
  /// this off when exact on-screen colour reproduction is required.
  final bool adaptDocumentColors;

  /// Preserve authored ink on light backgrounds and when it already has enough
  /// contrast. On dark paper, lighten low-contrast ink without inverting images
  /// or changing the document. Callers must pass the actual background for
  /// shaded cells, frames, paragraphs and highlighted runs.
  Color resolveDocumentColor(Color color, {Color? background}) {
    if (!adaptDocumentColors) return color;
    final Color surface = background ?? pageBackground;
    if (surface.computeLuminance() >= 0.3) return color;

    double contrast(Color ink) {
      final double foreground = Color.alphaBlend(
        ink,
        surface,
      ).computeLuminance();
      final double backdrop = surface.computeLuminance();
      return foreground > backdrop
          ? (foreground + 0.05) / (backdrop + 0.05)
          : (backdrop + 0.05) / (foreground + 0.05);
    }

    final double current = contrast(color);
    if (current >= 4.5) return color;
    final Color target = documentText.withValues(alpha: color.a);
    if (contrast(target) <= current) return color;
    final double largest = color.r > color.g
        ? (color.r > color.b ? color.r : color.b)
        : (color.g > color.b ? color.g : color.b);
    final double smallest = color.r < color.g
        ? (color.r < color.b ? color.r : color.b)
        : (color.g < color.b ? color.g : color.b);
    if (largest - smallest < 0.08 || contrast(target) < 4.5) return target;

    // Retain the hue of links and authored colour accents, changing only as
    // much as necessary for readable contrast against this display backing.
    var lower = 0.0;
    var upper = 1.0;
    for (var step = 0; step < 12; step++) {
      final double middle = (lower + upper) / 2;
      if (contrast(Color.lerp(color, target, middle)!) < 4.5) {
        lower = middle;
      } else {
        upper = middle;
      }
    }
    return Color.lerp(color, target, upper)!;
  }

  /// Translucent fill for selected document text (Word canvas: text runs,
  /// whole table cells and pictures inside a text selection).
  ///
  /// Null uses [wordTextSelectionFill] for the running platform, so the
  /// selection looks like Word's there. [selectionFill] stays the accent
  /// used for grid, slide and object selections.
  final Color? textSelectionFill;

  /// [textSelectionFill], or Word's own selection colour on [platform].
  Color textSelectionFillFor(TargetPlatform platform) =>
      textSelectionFill ??
      wordTextSelectionFill(
        platform,
        dark: pageBackground.computeLuminance() < 0.4,
      );

  /// Word's text-selection colour as a translucent fill (text is never
  /// inverted; it stays readable through the tint).
  ///
  /// * macOS / iOS: the system highlight Word for Mac uses — light blue,
  ///   `#B3D7FF` over a white page.
  /// * Windows and everything else: Word 365's neutral grey, `#C8C8C8`
  ///   over a white page.
  static Color wordTextSelectionFill(
    TargetPlatform platform, {
    bool dark = false,
  }) {
    final bool apple =
        platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;
    if (dark) {
      return apple ? const Color(0x995B8FD6) : const Color(0x40FFFFFF);
    }
    return apple ? const Color(0x4D0379FF) : const Color(0x37000000);
  }

  /// light API.
  static const OfficeTheme light = OfficeTheme(
    canvasBackground: Color(0xFF5B5B5B),
    pageBackground: Color(0xFFFFFFFF),
    pageBorder: Color(0xFFB0B0B0),
    caret: Color(0xC8000000),
    selectionFill: Color(0x332E75B6),
    selectionStroke: Color(0xFF2E75B6),
    gridLine: Color(0xFFD0D0D0),
    frozenFill: Color(0xFFE8E8E8),
    headerFill: Color(0xFFF3F3F3),
    headerText: Color(0xFF444444),
    chromeFill: Color(0xFFF7F7F7),
    chromeText: Color(0xFF222222),
    handleStroke: Color(0xFF2E75B6),
    handleFill: Color(0xFFFFFFFF),
    snapGuide: Color(0xFFFF4FA0),
    slideBackground: Color(0xFFFFFFFF),
    focusRing: Color(0xFF2E75B6),
  );

  /// dark API.
  static const OfficeTheme dark = OfficeTheme(
    canvasBackground: Color(0xFF1E1E1E),
    pageBackground: Color(0xFF2B2B2B),
    pageBorder: Color(0xFF555555),
    caret: Color(0xC8F2F2F2),
    selectionFill: Color(0x664478C4),
    selectionStroke: Color(0xFF5B9BD5),
    gridLine: Color(0xFF3F3F3F),
    frozenFill: Color(0xFF333333),
    headerFill: Color(0xFF2A2A2A),
    headerText: Color(0xFFDDDDDD),
    chromeFill: Color(0xFF252525),
    chromeText: Color(0xFFEEEEEE),
    handleStroke: Color(0xFF5B9BD5),
    handleFill: Color(0xFF2B2B2B),
    snapGuide: Color(0xFFFF7AC3),
    slideBackground: Color(0xFF2B2B2B),
    focusRing: Color(0xFF5B9BD5),
    documentText: Color(0xFFF2F2F2),
    adaptDocumentColors: true,
  );

  /// highContrast API.
  static const OfficeTheme highContrast = OfficeTheme(
    canvasBackground: Color(0xFF000000),
    pageBackground: Color(0xFF000000),
    pageBorder: Color(0xFFFFFFFF),
    caret: Color(0xFFFFFF00),
    selectionFill: Color(0x99FFFF00),
    selectionStroke: Color(0xFFFFFF00),
    gridLine: Color(0xFFFFFFFF),
    frozenFill: Color(0xFF1A1A1A),
    headerFill: Color(0xFF000000),
    headerText: Color(0xFFFFFFFF),
    chromeFill: Color(0xFF000000),
    chromeText: Color(0xFFFFFFFF),
    handleStroke: Color(0xFFFFFF00),
    handleFill: Color(0xFF000000),
    snapGuide: Color(0xFF00FFFF),
    slideBackground: Color(0xFF000000),
    focusRing: Color(0xFFFFFF00),
    textSelectionFill: Color(0x99FFFF00),
    documentText: Color(0xFFFFFFFF),
    adaptDocumentColors: true,
  );

  /// copyWith API.
  OfficeTheme copyWith({
    Color? canvasBackground,
    Color? pageBackground,
    Color? pageBorder,
    Color? caret,
    Color? selectionFill,
    Color? selectionStroke,
    Color? gridLine,
    Color? frozenFill,
    Color? headerFill,
    Color? headerText,
    Color? chromeFill,
    Color? chromeText,
    Color? handleStroke,
    Color? handleFill,
    Color? snapGuide,
    Color? slideBackground,
    Color? focusRing,
    String? fontFamily,
    Color? textSelectionFill,
    Color? documentText,
    bool? adaptDocumentColors,
  }) {
    return OfficeTheme(
      canvasBackground: canvasBackground ?? this.canvasBackground,
      pageBackground: pageBackground ?? this.pageBackground,
      pageBorder: pageBorder ?? this.pageBorder,
      caret: caret ?? this.caret,
      selectionFill: selectionFill ?? this.selectionFill,
      selectionStroke: selectionStroke ?? this.selectionStroke,
      gridLine: gridLine ?? this.gridLine,
      frozenFill: frozenFill ?? this.frozenFill,
      headerFill: headerFill ?? this.headerFill,
      headerText: headerText ?? this.headerText,
      chromeFill: chromeFill ?? this.chromeFill,
      chromeText: chromeText ?? this.chromeText,
      handleStroke: handleStroke ?? this.handleStroke,
      handleFill: handleFill ?? this.handleFill,
      snapGuide: snapGuide ?? this.snapGuide,
      slideBackground: slideBackground ?? this.slideBackground,
      focusRing: focusRing ?? this.focusRing,
      fontFamily: fontFamily ?? this.fontFamily,
      textSelectionFill: textSelectionFill ?? this.textSelectionFill,
      documentText: documentText ?? this.documentText,
      adaptDocumentColors: adaptDocumentColors ?? this.adaptDocumentColors,
    );
  }
}

/// Target form-factor. [automatic] is resolved from layout constraints.
enum OfficeFormFactor { phone, tablet, desktop, automatic }

/// Control spacing for host chrome (ribbons stay in the host).
enum OfficeDensity { compact, comfortable, spacious }

/// Host-facing chrome and interaction flags for an embedded surface.
class OfficeSurfaceConfig {
  /// OfficeSurfaceConfig API.
  const OfficeSurfaceConfig({
    this.mode = OfficeInteractionMode.editing,
    this.theme = OfficeTheme.light,
    this.showRulers = true,
    this.showFormattingMarks = false,
    this.lengthUnit = OfficeLengthUnit.inches,
    this.showFormulaBar = true,
    this.showGridHeaders = true,
    this.showGridlines = true,
    this.showSlideHandles = true,
    this.enableUndo = true,
    this.autofocus = false,
    this.textDirection = TextDirection.ltr,
    this.strings = OfficeStrings.english,
    this.formFactor = OfficeFormFactor.automatic,
    this.density = OfficeDensity.comfortable,
    this.adaptiveChrome = true,
    this.showFindChrome = false,
    this.interactiveRulers = true,
    this.showNavigationPane = false,
    this.showNotesPane = false,
  });

  /// mode API.
  final OfficeInteractionMode mode;

  /// theme API.
  final OfficeTheme theme;

  /// showRulers API.
  final bool showRulers;

  /// Paint nonprinting Word marks on the editing surface.
  final bool showFormattingMarks;

  final OfficeLengthUnit lengthUnit;

  /// showFormulaBar API.
  final bool showFormulaBar;

  /// showGridHeaders API.
  final bool showGridHeaders;

  /// showGridlines API.
  final bool showGridlines;

  /// showSlideHandles API.
  final bool showSlideHandles;

  /// enableUndo API.
  final bool enableUndo;

  /// autofocus API.
  final bool autofocus;

  /// textDirection API.
  final TextDirection textDirection;

  /// strings API.
  final OfficeStrings strings;

  /// formFactor API.
  final OfficeFormFactor formFactor;

  /// density API.
  final OfficeDensity density;

  /// When true, phone widths hide rulers / side panes unless the host forces them.
  final bool adaptiveChrome;

  /// showFindChrome API.
  final bool showFindChrome;

  /// interactiveRulers API.
  final bool interactiveRulers;

  /// showNavigationPane API.
  final bool showNavigationPane;

  /// showNotesPane API.
  final bool showNotesPane;

  /// resolveFormFactor API.
  OfficeFormFactor resolveFormFactor(Size size) {
    if (formFactor != OfficeFormFactor.automatic) {
      return formFactor;
    }
    if (size.shortestSide < 600) {
      return OfficeFormFactor.phone;
    }
    if (size.shortestSide < 840) {
      return OfficeFormFactor.tablet;
    }
    return OfficeFormFactor.desktop;
  }

  /// touchPreferred API.
  bool touchPreferred(Size size) {
    final OfficeFormFactor factor = resolveFormFactor(size);
    return factor == OfficeFormFactor.phone ||
        factor == OfficeFormFactor.tablet;
  }

  /// chromeScale API.
  double get chromeScale => switch (density) {
    OfficeDensity.compact => 0.85,
    OfficeDensity.comfortable => 1,
    OfficeDensity.spacious => 1.2,
  };

  /// effectiveShowRulers API.
  bool effectiveShowRulers(Size size) {
    if (!showRulers) {
      return false;
    }
    if (!adaptiveChrome) {
      return true;
    }
    return resolveFormFactor(size) != OfficeFormFactor.phone;
  }

  /// effectiveShowNavigationPane API.
  bool effectiveShowNavigationPane(Size size) {
    if (!showNavigationPane) {
      return false;
    }
    if (!adaptiveChrome) {
      return true;
    }
    return resolveFormFactor(size) == OfficeFormFactor.desktop;
  }

  /// allowsMutation API.
  bool get allowsMutation => mode == OfficeInteractionMode.editing;

  /// allowsSelection API.
  bool get allowsSelection =>
      mode == OfficeInteractionMode.editing ||
      mode == OfficeInteractionMode.selecting;

  /// showsCaret API.
  bool get showsCaret => mode == OfficeInteractionMode.editing;

  /// copyWith API.
  OfficeSurfaceConfig copyWith({
    OfficeInteractionMode? mode,
    OfficeTheme? theme,
    bool? showRulers,
    bool? showFormattingMarks,
    OfficeLengthUnit? lengthUnit,
    bool? showFormulaBar,
    bool? showGridHeaders,
    bool? showGridlines,
    bool? showSlideHandles,
    bool? enableUndo,
    bool? autofocus,
    TextDirection? textDirection,
    OfficeStrings? strings,
    OfficeFormFactor? formFactor,
    OfficeDensity? density,
    bool? adaptiveChrome,
    bool? showFindChrome,
    bool? interactiveRulers,
    bool? showNavigationPane,
    bool? showNotesPane,
  }) {
    return OfficeSurfaceConfig(
      mode: mode ?? this.mode,
      theme: theme ?? this.theme,
      showRulers: showRulers ?? this.showRulers,
      showFormattingMarks: showFormattingMarks ?? this.showFormattingMarks,
      lengthUnit: lengthUnit ?? this.lengthUnit,
      showFormulaBar: showFormulaBar ?? this.showFormulaBar,
      showGridHeaders: showGridHeaders ?? this.showGridHeaders,
      showGridlines: showGridlines ?? this.showGridlines,
      showSlideHandles: showSlideHandles ?? this.showSlideHandles,
      enableUndo: enableUndo ?? this.enableUndo,
      autofocus: autofocus ?? this.autofocus,
      textDirection: textDirection ?? this.textDirection,
      strings: strings ?? this.strings,
      formFactor: formFactor ?? this.formFactor,
      density: density ?? this.density,
      adaptiveChrome: adaptiveChrome ?? this.adaptiveChrome,
      showFindChrome: showFindChrome ?? this.showFindChrome,
      interactiveRulers: interactiveRulers ?? this.interactiveRulers,
      showNavigationPane: showNavigationPane ?? this.showNavigationPane,
      showNotesPane: showNotesPane ?? this.showNotesPane,
    );
  }
}

/// Accessible labels for screen readers and chrome (English / Arabic).
class OfficeStrings {
  /// OfficeStrings API.
  const OfficeStrings({
    required this.wordEditor,
    required this.sheetEditor,
    required this.slideEditor,
    required this.formulaBar,
    required this.pageLabel,
    required this.cellLabel,
    required this.shapeLabel,
    required this.viewing,
    required this.editing,
    required this.undo,
    required this.redo,
    this.speakerNotes = 'Speaker notes',
    this.cut = 'Cut',
    this.copy = 'Copy',
    this.paste = 'Paste',
    this.pasteKeepSource = 'Keep source formatting',
    this.pasteMerge = 'Merge formatting',
    this.pasteTextOnly = 'Keep text only',
    this.pictureLabel = 'Picture',
    this.cropMode = 'Crop mode',
    this.pictureHint =
        'Drag handles to resize. Drag the picture to move. Press C to crop. Shift plus arrows resize.',
    this.followLinkHint = 'Press Ctrl and click to follow the link',
    this.selectAll = 'Select all',
    this.insertComment = 'New comment',
    this.replyComment = 'Reply',
    this.resolveComment = 'Resolve',
    this.reopenComment = 'Reopen',
    this.deleteComment = 'Delete comment',
    this.insertRowAbove = 'Insert row above',
    this.insertRowBelow = 'Insert row below',
    this.insertColumnLeft = 'Insert column left',
    this.insertColumnRight = 'Insert column right',
    this.deleteRow = 'Delete row',
    this.deleteColumn = 'Delete column',
    this.deleteTable = 'Delete table',
    this.tableLayout = 'Table Layout…',
    this.tableStyles = 'Table Styles…',
    this.splitTable = 'Split Table',
    this.sortTableRows = 'Sort Table Rows…',
    this.joinPreviousTable = 'Join with Previous Table',
    this.joinNextTable = 'Join with Next Table',
    this.convertTableToText = 'Convert Table to Text…',
    this.convertTextToTable = 'Convert Text to Table…',
    this.tableCellLayout = 'Cell Layout…',
    this.tableFormula = 'Table Formula…',
    this.recalculateTableFormulas = 'Recalculate Formulas',
    this.rulerTabStops = 'Tab Stops and Indents…',
    this.splitCellIntoColumns = 'Split cell into two columns',
    this.splitCell = 'Split Cell…',
    this.autoFitContents = 'AutoFit contents',
    this.autoFitWindow = 'AutoFit window',
    this.autoFitFixed = 'Fixed column width',
    this.mergeTableCells = 'Merge cells',
    this.unmergeTableCells = 'Split cells',
    this.insertSheetRow = 'Insert row',
    this.insertSheetColumn = 'Insert column',
    this.deleteSheetRow = 'Delete row',
    this.deleteSheetColumn = 'Delete column',
    this.fitColumns = 'Fit width to content',
    this.hideColumns = 'Hide columns',
    this.showColumns = 'Show hidden columns',
    this.hideRows = 'Hide rows',
    this.showRows = 'Show hidden rows',
    this.clearCells = 'Clear contents',
    this.mergeAndCenter = 'Merge & Center',
    this.unmergeCells = 'Unmerge Cells',
    this.deleteShape = 'Delete',
    this.followLink = 'Open link',
    this.hideSlide = 'Hide Slide',
    this.showSlide = 'Show Slide',
    this.copySlide = 'Copy Slide',
    this.pasteSlide = 'Paste Slide',
    this.duplicateSlide = 'Duplicate Slide',
    this.find = 'Find',
    this.replace = 'Replace',
    this.print = 'Print',
    this.properties = 'Properties',
    this.wordCount = 'Word count',
    this.pdfViewer = 'PDF viewer',
    this.pdfEditor = 'PDF editor',
    this.selectPage = 'Select all on page',
    this.zoomIn = 'Zoom in',
    this.zoomOut = 'Zoom out',
    this.actualSize = 'Actual size',
    this.fitWidth = 'Fit width',
    this.fitPage = 'Fit page',
    this.previousPage = 'Previous page',
    this.nextPage = 'Next page',
    this.goToDestination = 'Go to destination',
    this.highlight = 'Highlight',
    this.strikethrough = 'Strikethrough',
    this.underline = 'Underline',
    this.deleteAnnotation = 'Delete annotation',
    this.rotatePage = 'Rotate page',
    this.rotatePageLeft = 'Rotate 90° left',
    this.insertPage = 'Insert blank page',
    this.deletePage = 'Delete page',
    this.pdfMenuSelection = 'Selection',
    this.copyPdfReadingOrder = 'Copy in reading order',
    this.redactPdfSelection = 'Redact selected text…',
    this.pdfMenuView = 'View',
    this.pdfMenuPage = 'Page',
    this.previousPdfView = 'Previous view',
    this.nextPdfView = 'Next view',
    this.pdfMenuMarkup = 'Markup',
  });

  /// wordEditor API.
  final String wordEditor;

  /// sheetEditor API.
  final String sheetEditor;

  /// slideEditor API.
  final String slideEditor;

  /// formulaBar API.
  final String formulaBar;

  /// pageLabel API.
  final String pageLabel;

  /// cellLabel API.
  final String cellLabel;

  /// shapeLabel API.
  final String shapeLabel;

  /// viewing API.
  final String viewing;

  /// editing API.
  final String editing;

  /// undo API.
  final String undo;

  /// redo API.
  final String redo;

  /// speakerNotes API.
  final String speakerNotes;

  /// cut API.
  final String cut;

  /// copy API.
  final String copy;

  /// paste API.
  final String paste;

  /// pasteKeepSource API.
  final String pasteKeepSource;

  /// pasteMerge API.
  final String pasteMerge;

  /// pasteTextOnly API.
  final String pasteTextOnly;

  /// pictureLabel API.
  final String pictureLabel;

  /// cropMode API.
  final String cropMode;

  /// pictureHint API.
  final String pictureHint;

  /// followLinkHint API.
  final String followLinkHint;

  /// selectAll API.
  final String selectAll;

  /// insertComment API.
  final String insertComment;

  /// replyComment API.
  final String replyComment;

  /// resolveComment API.
  final String resolveComment;

  /// reopenComment API.
  final String reopenComment;

  /// deleteComment API.
  final String deleteComment;

  /// insertRowAbove API.
  final String insertRowAbove;

  /// insertRowBelow API.
  final String insertRowBelow;

  /// insertColumnLeft API.
  final String insertColumnLeft;

  /// insertColumnRight API.
  final String insertColumnRight;

  /// deleteRow API.
  final String deleteRow;

  /// deleteColumn API.
  final String deleteColumn;

  /// deleteTable API.
  final String deleteTable;
  final String tableLayout;
  final String tableStyles;
  final String splitTable;
  final String sortTableRows;
  final String joinPreviousTable;
  final String joinNextTable;
  final String convertTableToText;
  final String convertTextToTable;
  final String tableCellLayout;
  final String tableFormula;
  final String recalculateTableFormulas;
  final String rulerTabStops;
  final String splitCellIntoColumns;
  final String splitCell;

  /// autoFitContents API.
  final String autoFitContents;

  /// autoFitWindow API.
  final String autoFitWindow;

  /// autoFitFixed API.
  final String autoFitFixed;

  /// mergeTableCells API.
  final String mergeTableCells;

  /// unmergeTableCells API.
  final String unmergeTableCells;

  /// insertSheetRow API.
  final String insertSheetRow;

  /// Menu items for columns and rows of a sheet.
  final String fitColumns, hideColumns, showColumns, hideRows, showRows;

  /// insertSheetColumn API.
  final String insertSheetColumn;

  /// deleteSheetRow API.
  final String deleteSheetRow;

  /// deleteSheetColumn API.
  final String deleteSheetColumn;

  /// clearCells API.
  final String clearCells;

  /// mergeAndCenter API.
  final String mergeAndCenter;

  /// unmergeCells API.
  final String unmergeCells;

  /// deleteShape API.
  final String deleteShape;

  /// followLink API.
  final String followLink;

  /// hideSlide API.
  final String hideSlide;

  /// showSlide API.
  final String showSlide;

  /// copySlide API.
  final String copySlide;

  /// pasteSlide API.
  final String pasteSlide;

  /// duplicateSlide API.
  final String duplicateSlide;

  /// find API.
  final String find;

  /// replace API.
  final String replace;

  /// print API.
  final String print;

  /// properties API.
  final String properties;

  /// wordCount API.
  final String wordCount;

  /// pdfViewer API.
  final String pdfViewer;

  /// pdfEditor API.
  final String pdfEditor;

  /// selectPage API.
  final String selectPage;

  /// zoomIn API.
  final String zoomIn;

  /// zoomOut API.
  final String zoomOut;

  /// actualSize API.
  final String actualSize;

  /// fitWidth API.
  final String fitWidth;

  /// fitPage API.
  final String fitPage;

  /// previousPage API.
  final String previousPage;

  /// nextPage API.
  final String nextPage;

  /// goToDestination API.
  final String goToDestination;

  /// highlight API.
  final String highlight;

  /// strikethrough API.
  final String strikethrough;

  /// underline API.
  final String underline;

  /// deleteAnnotation API.
  final String deleteAnnotation;

  /// rotatePage API.
  final String rotatePage;

  /// Clockwise is [rotatePage]. This is the other quarter-turn.
  final String rotatePageLeft;

  /// insertPage API.
  final String insertPage;

  /// deletePage API.
  final String deletePage;

  /// pdfMenuSelection API.
  final String pdfMenuSelection;

  /// Copy the visual PDF selection in tag order.
  final String copyPdfReadingOrder;

  /// Opens a review of PDF regions seeded by the current text selection.
  final String redactPdfSelection;

  /// pdfMenuView API.
  final String pdfMenuView;

  /// pdfMenuPage API.
  final String pdfMenuPage;

  /// History command for the previous viewport position in a PDF.
  final String previousPdfView;

  /// History command for the next viewport position in a PDF.
  final String nextPdfView;

  /// pdfMenuMarkup API.
  final String pdfMenuMarkup;

  /// english API.
  static const OfficeStrings english = OfficeStrings(
    wordEditor: 'Word document',
    sheetEditor: 'Spreadsheet',
    slideEditor: 'Slide',
    formulaBar: 'Formula bar',
    pageLabel: 'Page',
    cellLabel: 'Cell',
    shapeLabel: 'Shape',
    viewing: 'Viewing',
    editing: 'Editing',
    undo: 'Undo',
    redo: 'Redo',
    speakerNotes: 'Speaker notes',
    cut: 'Cut',
    copy: 'Copy',
    paste: 'Paste',
    pasteKeepSource: 'Keep source formatting',
    pasteMerge: 'Merge formatting',
    pasteTextOnly: 'Keep text only',
    pictureLabel: 'Picture',
    cropMode: 'Crop mode',
    pictureHint:
        'Drag handles to resize. Drag the picture to move. Press C to crop. Shift plus arrows resize.',
    followLinkHint: 'Press Ctrl and click to follow the link',
    selectAll: 'Select all',
    insertComment: 'New comment',
    replyComment: 'Reply',
    resolveComment: 'Resolve',
    reopenComment: 'Reopen',
    deleteComment: 'Delete comment',
    insertRowAbove: 'Insert row above',
    insertRowBelow: 'Insert row below',
    insertColumnLeft: 'Insert column left',
    insertColumnRight: 'Insert column right',
    deleteRow: 'Delete row',
    deleteColumn: 'Delete column',
    deleteTable: 'Delete table',
    autoFitContents: 'AutoFit contents',
    autoFitWindow: 'AutoFit window',
    autoFitFixed: 'Fixed column width',
    mergeTableCells: 'Merge cells',
    unmergeTableCells: 'Split cells',
    insertSheetRow: 'Insert row',
    insertSheetColumn: 'Insert column',
    deleteSheetRow: 'Delete row',
    deleteSheetColumn: 'Delete column',
    fitColumns: 'Fit width to content',
    hideColumns: 'Hide columns',
    showColumns: 'Show hidden columns',
    hideRows: 'Hide rows',
    showRows: 'Show hidden rows',
    clearCells: 'Clear contents',
    mergeAndCenter: 'Merge & Center',
    unmergeCells: 'Unmerge Cells',
    deleteShape: 'Delete',
    followLink: 'Open link',
    hideSlide: 'Hide Slide',
    showSlide: 'Show Slide',
    copySlide: 'Copy Slide',
    pasteSlide: 'Paste Slide',
    duplicateSlide: 'Duplicate Slide',
    find: 'Find',
    replace: 'Replace',
    print: 'Print',
    properties: 'Properties',
    wordCount: 'Word count',
    pdfViewer: 'PDF viewer',
    pdfEditor: 'PDF editor',
    selectPage: 'Select all on page',
    zoomIn: 'Zoom in',
    zoomOut: 'Zoom out',
    actualSize: 'Actual size',
    fitWidth: 'Fit width',
    fitPage: 'Fit page',
    previousPage: 'Previous page',
    nextPage: 'Next page',
    goToDestination: 'Go to destination',
    highlight: 'Highlight',
    strikethrough: 'Strikethrough',
    underline: 'Underline',
    deleteAnnotation: 'Delete annotation',
    rotatePage: 'Rotate 90° right',
    rotatePageLeft: 'Rotate 90° left',
    insertPage: 'Insert blank page',
    deletePage: 'Delete page',
    pdfMenuSelection: 'Selection',
    pdfMenuView: 'View',
    pdfMenuPage: 'Page',
    pdfMenuMarkup: 'Markup',
  );

  /// arabic API.
  static const OfficeStrings arabic = OfficeStrings(
    wordEditor: 'مستند وورد',
    sheetEditor: 'ورقة عمل',
    slideEditor: 'شريحة',
    formulaBar: 'شريط الصيغة',
    pageLabel: 'صفحة',
    cellLabel: 'خلية',
    shapeLabel: 'شكل',
    viewing: 'عرض',
    editing: 'تحرير',
    undo: 'تراجع',
    redo: 'إعادة',
    speakerNotes: 'ملاحظات المحاضر',
    cut: 'قص',
    copy: 'نسخ',
    paste: 'لصق',
    pasteKeepSource: 'الاحتفاظ بتنسيق المصدر',
    pasteMerge: 'دمج التنسيق',
    pasteTextOnly: 'الاحتفاظ بالنص فقط',
    pictureLabel: 'صورة',
    cropMode: 'وضع القص',
    pictureHint:
        'اسحب المقابض لتغيير الحجم. اسحب الصورة لنقلها. اضغط C للقص. Shift مع الأسهم لتغيير الحجم.',
    followLinkHint: 'اضغط Ctrl ثم انقر للانتقال',
    selectAll: 'تحديد الكل',
    insertComment: 'تعليق جديد',
    replyComment: 'رد',
    resolveComment: 'حلّ',
    reopenComment: 'إعادة فتح',
    deleteComment: 'حذف التعليق',
    insertRowAbove: 'إدراج صف أعلى',
    tableLayout: 'تخطيط الجدول…',
    tableStyles: 'أنماط الجدول…',
    splitTable: 'تقسيم الجدول',
    sortTableRows: 'فرز صفوف الجدول…',
    joinPreviousTable: 'دمج مع الجدول السابق',
    joinNextTable: 'دمج مع الجدول التالي',
    convertTableToText: 'تحويل الجدول إلى نص…',
    convertTextToTable: 'تحويل النص إلى جدول…',
    tableCellLayout: 'تخطيط الخلية…',
    tableFormula: 'صيغة الجدول…',
    recalculateTableFormulas: 'إعادة حساب الصيغ',
    rulerTabStops: 'علامات الجدولة والمسافات البادئة…',
    splitCellIntoColumns: 'تقسيم الخلية إلى عمودين',
    splitCell: 'تقسيم الخلية…',
    insertRowBelow: 'إدراج صف أسفل',
    insertColumnLeft: 'إدراج عمود يسار',
    insertColumnRight: 'إدراج عمود يمين',
    deleteRow: 'حذف الصف',
    deleteColumn: 'حذف العمود',
    deleteTable: 'حذف الجدول',
    autoFitContents: 'ملاءمة المحتوى',
    autoFitWindow: 'ملاءمة النافذة',
    autoFitFixed: 'عرض أعمدة ثابت',
    mergeTableCells: 'دمج الخلايا',
    unmergeTableCells: 'إلغاء الدمج',
    insertSheetRow: 'إدراج صف',
    insertSheetColumn: 'إدراج عمود',
    deleteSheetRow: 'حذف الصف',
    deleteSheetColumn: 'حذف العمود',
    fitColumns: 'ملاءمة العرض للمحتوى',
    hideColumns: 'إخفاء الأعمدة',
    showColumns: 'إظهار الأعمدة المخفية',
    hideRows: 'إخفاء الصفوف',
    showRows: 'إظهار الصفوف المخفية',
    clearCells: 'مسح المحتوى',
    mergeAndCenter: 'دمج وتوسيط',
    unmergeCells: 'إلغاء الدمج',
    deleteShape: 'حذف',
    followLink: 'فتح الرابط',
    hideSlide: 'إخفاء الشريحة',
    showSlide: 'إظهار الشريحة',
    copySlide: 'نسخ الشريحة',
    pasteSlide: 'لصق الشريحة',
    duplicateSlide: 'تكرار الشريحة',
    find: 'بحث',
    replace: 'استبدال',
    print: 'طباعة',
    properties: 'خصائص',
    wordCount: 'عدد الكلمات',
    pdfViewer: 'عارض PDF',
    pdfEditor: 'محرر PDF',
    selectPage: 'تحديد الصفحة',
    zoomIn: 'تكبير',
    zoomOut: 'تصغير',
    actualSize: 'الحجم الفعلي',
    fitWidth: 'ملاءمة العرض',
    fitPage: 'ملاءمة الصفحة',
    previousPage: 'الصفحة السابقة',
    nextPage: 'الصفحة التالية',
    goToDestination: 'الانتقال إلى الوجهة',
    highlight: 'تمييز',
    strikethrough: 'يتوسطه خط',
    underline: 'تسطير',
    deleteAnnotation: 'حذف التعليق',
    rotatePage: 'تدوير 90° يميناً',
    rotatePageLeft: 'تدوير 90° يساراً',
    insertPage: 'إدراج صفحة فارغة',
    deletePage: 'حذف الصفحة',
    pdfMenuSelection: 'تحديد',
    copyPdfReadingOrder: 'نسخ بترتيب القراءة',
    redactPdfSelection: 'تنقيح النص المحدد…',
    pdfMenuView: 'عرض',
    pdfMenuPage: 'صفحة',
    previousPdfView: 'العرض السابق',
    nextPdfView: 'العرض التالي',
    pdfMenuMarkup: 'تمييز',
  );

  /// German labels for a German host interface.
  static const OfficeStrings german = OfficeStrings(
    wordEditor: 'Word-Dokument',
    sheetEditor: 'Tabelle',
    slideEditor: 'Folie',
    formulaBar: 'Bearbeitungsleiste',
    pageLabel: 'Seite',
    cellLabel: 'Zelle',
    shapeLabel: 'Form',
    viewing: 'Anzeigen',
    editing: 'Bearbeiten',
    undo: 'Rückgängig',
    redo: 'Wiederholen',
    speakerNotes: 'Sprechernotizen',
    cut: 'Ausschneiden',
    copy: 'Kopieren',
    paste: 'Einfügen',
    pasteKeepSource: 'Ursprüngliche Formatierung beibehalten',
    pasteMerge: 'Formatierung zusammenführen',
    pasteTextOnly: 'Nur den Text übernehmen',
    pictureLabel: 'Bild',
    cropMode: 'Zuschneidemodus',
    pictureHint:
        'Ziehen Sie die Griffe, um die Größe zu ändern. Ziehen Sie das Bild, um es zu verschieben. Drücken Sie C zum Zuschneiden. Umschalt und Pfeiltasten ändern die Größe.',
    followLinkHint: 'Strg drücken und klicken, um dem Link zu folgen',
    selectAll: 'Alles auswählen',
    insertComment: 'Neuer Kommentar',
    replyComment: 'Antworten',
    resolveComment: 'Erledigen',
    reopenComment: 'Erneut öffnen',
    deleteComment: 'Kommentar löschen',
    insertRowAbove: 'Zeile oberhalb einfügen',
    tableLayout: 'Tabellenlayout…',
    tableStyles: 'Tabellenformatvorlagen…',
    splitTable: 'Tabelle teilen',
    sortTableRows: 'Tabellenzeilen sortieren…',
    joinPreviousTable: 'Mit vorheriger Tabelle verbinden',
    joinNextTable: 'Mit nächster Tabelle verbinden',
    convertTableToText: 'Tabelle in Text umwandeln…',
    convertTextToTable: 'Text in Tabelle umwandeln…',
    tableCellLayout: 'Zelllayout…',
    tableFormula: 'Tabellenformel…',
    recalculateTableFormulas: 'Formeln neu berechnen',
    rulerTabStops: 'Tabstopps und Einzüge…',
    splitCellIntoColumns: 'Zelle in zwei Spalten teilen',
    splitCell: 'Zelle teilen…',
    insertRowBelow: 'Zeile unterhalb einfügen',
    insertColumnLeft: 'Spalte links einfügen',
    insertColumnRight: 'Spalte rechts einfügen',
    deleteRow: 'Zeile löschen',
    deleteColumn: 'Spalte löschen',
    deleteTable: 'Tabelle löschen',
    autoFitContents: 'An Inhalt anpassen',
    autoFitWindow: 'An Fenster anpassen',
    autoFitFixed: 'Feste Spaltenbreite',
    mergeTableCells: 'Zellen verbinden',
    unmergeTableCells: 'Zellen teilen',
    insertSheetRow: 'Zeile einfügen',
    insertSheetColumn: 'Spalte einfügen',
    deleteSheetRow: 'Zeile löschen',
    deleteSheetColumn: 'Spalte löschen',
    fitColumns: 'Breite an Inhalt anpassen',
    hideColumns: 'Spalten ausblenden',
    showColumns: 'Ausgeblendete Spalten einblenden',
    hideRows: 'Zeilen ausblenden',
    showRows: 'Ausgeblendete Zeilen einblenden',
    clearCells: 'Inhalte löschen',
    mergeAndCenter: 'Verbinden und zentrieren',
    unmergeCells: 'Zellverbund aufheben',
    deleteShape: 'Löschen',
    followLink: 'Link öffnen',
    hideSlide: 'Folie ausblenden',
    showSlide: 'Folie einblenden',
    copySlide: 'Folie kopieren',
    pasteSlide: 'Folie einfügen',
    duplicateSlide: 'Folie duplizieren',
    find: 'Suchen',
    replace: 'Ersetzen',
    print: 'Drucken',
    properties: 'Eigenschaften',
    wordCount: 'Wörter zählen',
    pdfViewer: 'PDF-Anzeige',
    pdfEditor: 'PDF-Editor',
    selectPage: 'Alles auf der Seite auswählen',
    zoomIn: 'Vergrößern',
    zoomOut: 'Verkleinern',
    actualSize: 'Originalgröße',
    fitWidth: 'An Breite anpassen',
    fitPage: 'An Seite anpassen',
    previousPage: 'Vorherige Seite',
    nextPage: 'Nächste Seite',
    goToDestination: 'Zum Ziel springen',
    highlight: 'Hervorheben',
    strikethrough: 'Durchstreichen',
    underline: 'Unterstreichen',
    deleteAnnotation: 'Anmerkung löschen',
    rotatePage: 'Um 90° nach rechts drehen',
    rotatePageLeft: 'Um 90° nach links drehen',
    insertPage: 'Leere Seite einfügen',
    deletePage: 'Seite löschen',
    pdfMenuSelection: 'Auswahl',
    copyPdfReadingOrder: 'In Lesereihenfolge kopieren',
    redactPdfSelection: 'Ausgewählten Text schwärzen…',
    pdfMenuView: 'Ansicht',
    pdfMenuPage: 'Seite',
    previousPdfView: 'Vorherige Ansicht',
    nextPdfView: 'Nächste Ansicht',
    pdfMenuMarkup: 'Markierung',
  );
}
