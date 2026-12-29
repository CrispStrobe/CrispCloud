import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../office/office_document_properties.dart';
import '../../opc/content_types.dart';
import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../visual/sheet_chart_data.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../../xml/xml_writer.dart';
import '../formula/dep_graph.dart';
import '../formula/formula_array_marks.dart';
import '../formula/formula_ast.dart';
import '../formula/formula_eval.dart';
import '../formula/formula_functions.dart';
import '../formula/formula_refs.dart';
import '../formula/formula_tables.dart';
import '../model/sml_analysis.dart';
import '../model/sml_conditional_format.dart';
import '../model/sml_external_book.dart';
import '../model/sml_sparkline.dart';
import '../model/sml_tables.dart';
import '../model/sml_workbook.dart';
import '../shared_strings.dart';
import '../styles/sml_styles.dart';
import 'sheet_drawing_io.dart';

part 'sheet_dynamic_arrays.dart';
part 'sheet_package_fidelity.dart';
part 'sheet_pivots.dart';
part 'sheet_rich_array_errors.dart';
part 'sheet_strict_import.dart';
part 'sheet_tables.dart';

// Native files store automatic heights as high as 409.6 points. A
// points/pixels round trip can move that value by a few floating-point units.
const _maxImportedRowHeightPoints = 409.6 + 1e-9;

const _printScalingAttributes = ['scale', 'fitToWidth', 'fitToHeight'];
const _printerPreferences = [
  'usePrinterDefaults',
  'copies',
  'cellComments',
  'errors',
];

bool _hasOtherPartReference(
  OpcPackage package,
  String targetUri, {
  String? ignoredSourceUri,
  String? ignoredRelationshipId,
}) {
  bool references(RelationshipCollection relationships) {
    return relationships.items.any((relationship) {
      if (relationships.sourcePartUri == ignoredSourceUri &&
          relationship.id == ignoredRelationshipId) {
        return false;
      }
      return relationship.targetMode == RelationshipTargetMode.internal &&
          relationships.resolve(relationship) == targetUri;
    });
  }

  return references(package.packageRelationships) ||
      package.parts.any(
        (part) => references(package.relationshipsFor(part.uri)),
      );
}

PackagePart? _sheetCommentsPart(
  SmlWorksheet sheet,
  OpcPackage package,
  String sheetUri,
) {
  final relationships = package.relationshipsFor(sheetUri);
  final links = relationships.byType(RelationshipTypes.comments).toList();
  if (links.length > 1) {
    throw const FormatException('Multiple worksheet comments relationships.');
  }
  PackagePart? part;
  if (links.isEmpty) {
    // Older Quds packages omitted the relationship. Keep that bounded fallback
    // only for a genuine comments part not owned by another relationship.
    part = package.getPart('/xl/comments${sheet.sheetId}.xml');
    if (part == null ||
        part.contentType != OfficeContentTypes.sheetComments ||
        _hasOtherPartReference(package, part.uri)) {
      return null;
    }
  } else {
    final link = links.single;
    final target = Uri.tryParse(link.target);
    if (link.targetMode != RelationshipTargetMode.internal ||
        target == null ||
        target.path.isEmpty ||
        target.hasScheme ||
        target.hasAuthority ||
        target.hasQuery ||
        target.hasFragment) {
      throw const FormatException(
        'Invalid internal worksheet comments target.',
      );
    }
    part = package.getPart(relationships.resolve(link));
    if (part == null || part.contentType != OfficeContentTypes.sheetComments) {
      throw const FormatException(
        'Missing or invalid worksheet comments part.',
      );
    }
  }
  final reader = XmlPullReader(part.readText());
  while (reader.next()) {
    if (reader.eventType != XmlEventType.startElement) continue;
    if (reader.localName == 'comments' &&
        (reader.namespaceUri.isEmpty ||
            reader.namespaceUri == OfficeNamespaces.x)) {
      return part;
    }
    break;
  }
  throw const FormatException('Invalid worksheet comments root element.');
}

/// Class SheetDeserializer.
class SheetDeserializer {
  /// Font lookup stays with the caller; null leaves the documented 7px fallback.
  SheetDeserializer({this.columnMetricsResolver});

  final SmlColumnMetricsResolver? columnMetricsResolver;

  /// read API.
  SmlWorkbook read(OpcPackage package) {
    package.assertUnsignedForEditing();
    final workbook = package.getPart('/xl/workbook.xml');
    var workbookXml = workbook?.readText();
    if (workbook != null &&
        workbookXml != null &&
        _convertStrictSpreadsheet(package, workbook, workbookXml)) {
      workbookXml = workbook.readText();
    }
    final SharedStringTable sst =
        package.getPart('/xl/sharedStrings.xml') == null
        ? SharedStringTable()
        : SharedStringTable.parse(
            package.getPart('/xl/sharedStrings.xml')!.readText(),
          );
    SmlStyleSheet? styles;
    if (package.getPart('/xl/styles.xml') != null) {
      List<String>? theme;
      Map<String, String>? themeFonts;
      final PackagePart? themePart = package.getPart('/xl/theme/theme1.xml');
      if (themePart != null) {
        theme = SmlStyleSheet.parseTheme(themePart.readText());
        themeFonts = SmlStyleSheet.parseThemeFontFamilies(themePart.readText());
      }
      styles = SmlStyleSheet.parse(
        package.getPart('/xl/styles.xml')!.readText(),
        themeColors: theme,
        themeFontFamilies: themeFonts,
      );
    }
    final SmlWorkbook book = SmlWorkbook(
      sheets: <SmlWorksheet>[],
      sharedStrings: sst.values,
      package: package,
      styles: styles,
      properties: OfficeDocumentProperties.fromPackage(package),
    );
    if (workbookXml == null) {
      return book;
    }
    final RelationshipCollection rels = package.relationshipsFor(
      '/xl/workbook.xml',
    );
    final metadata = _readFormulaPart(_sheetMetadataPart(package, rels));
    final dynamicMetadata = _dynamicMetadataIndexes(metadata).toSet();
    final richArrayErrors = _ArrayErrorMetadata(
      package,
      rels,
    ).errorsByValueIndex(metadata);
    final XmlPullReader reader = XmlPullReader(workbookXml);
    var foundWorkbookView = false;
    while (reader.next()) {
      if (!foundWorkbookView &&
          reader.eventType == XmlEventType.startElement &&
          reader.depth == 3 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'workbookView') {
        foundWorkbookView = true;
        book.importedActiveSheetIndex = int.tryParse(
          reader.getAttribute('activeTab') ?? '',
        );
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'workbookPr' &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.depth == 2) {
        final setting = reader.getAttribute('date1904');
        book.uses1904Dates = setting == '1' || setting == 'true';
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'workbookProtection' &&
          reader.namespaceUri == OfficeNamespaces.x) {
        final lock = reader.getAttribute('lockStructure');
        book.locksStructure = lock == '1' || lock == 'true';
      }
      if (reader.eventType != XmlEventType.startElement ||
          reader.localName != 'sheet') {
        continue;
      }
      final String name = reader.getAttribute('name') ?? 'Sheet';
      final int id = int.parse(reader.getAttribute('sheetId') ?? '1');
      final String? rid = reader.getAttribute(
        'id',
        namespaceUri: OfficeNamespaces.r,
      );
      final SmlWorksheet sheet = SmlWorksheet(name: name, sheetId: id)
        ..hidden = switch (reader.getAttribute('state')) {
          'hidden' || 'veryHidden' => true,
          _ => false,
        };
      if (rid != null) {
        final PackageRelationship? rel = rels.byId(rid);
        if (rel != null) {
          final String uri = rels.resolve(rel);
          sheet.sourcePartUri = uri;
          final PackagePart? part = package.getPart(uri);
          if (part != null) {
            _readSheet(
              part.readText(),
              sheet,
              sst,
              package,
              uri,
              styles,
              uses1904Dates: book.uses1904Dates,
              dynamicMetadata: dynamicMetadata,
              richArrayErrors: richArrayErrors,
            );
            sheet.nativeStyles = styles;
          }
        }
      }
      book.sheets.add(sheet);
    }
    if (book.sheets.isEmpty) {
      book.sheets.add(SmlWorksheet(name: 'Sheet1', sheetId: 1));
    }
    final resolver = columnMetricsResolver;
    if (resolver != null) book.resolveColumnMetrics(resolver);
    final workbookRoot = XmlDocument.parse(workbookXml).root;
    _readDefinedNames(workbookRoot, book);
    _readExternalCellValues(workbookRoot, package, rels, book);
    book.sourceDefinedNameState = book.definedNameState();
    SheetDrawingIo.projectUncached(book);
    SheetChartData.refreshWorkbook(book);
    for (final sheet in book.sheets) {
      for (final drawing in sheet.drawings) {
        if (drawing.sourceChartPartUri != null) {
          drawing.sourceChartState = SheetDrawingIo.chartState(drawing, sheet);
        }
      }
    }
    return book;
  }

  /// readBytes API.
  SmlWorkbook readBytes(Uint8List bytes, {String? password}) =>
      read(OpcPackage.openBytes(bytes, password: password));

  static void _readDefinedNames(XmlElement? root, SmlWorkbook book) {
    final names = root?.firstChild('definedNames');
    if (names == null) return;
    // Relative references depend on the definition's active-cell origin.
    // Project only absolute in-workbook A1 references; retain every other
    // definition as authored so an unsupported local still shadows a global.
    final absoluteReference = RegExp(
      r"^('(?:[^']|'')+'|[\p{L}_][\p{L}\p{N}_.]*)!(\$[A-Za-z]+\$[1-9]\d*(?::\$[A-Za-z]+\$[1-9]\d*)?)$",
      unicode: true,
    );
    for (final element in names.childrenNamed('definedName')) {
      final name = element.getAttribute('name');
      if (name == null) continue;
      final raw = element.text;
      final scope = element.getAttribute('localSheetId');
      if (name == '_xlnm.Print_Titles') {
        _applyPrintTitles(book, raw.trim(), scope);
        continue;
      }
      if (name == '_xlnm.Print_Area') {
        _applyPrintArea(book, raw.trim(), scope);
        continue;
      }
      // The sheet has the filter itself.
      if (name == '_xlnm._FilterDatabase') continue;
      final localSheetId = scope == null ? null : (int.tryParse(scope) ?? -1);
      final attributes = <String, String>{
        for (final attribute in element.attributes)
          if (attribute.qualifiedName != 'name' &&
              attribute.qualifiedName != 'localSheetId')
            attribute.qualifiedName: attribute.value,
      };
      final match = absoluteReference.firstMatch(raw.trim());
      if (match != null) {
        var sheetName = match[1]!;
        if (sheetName.startsWith("'")) {
          sheetName = sheetName
              .substring(1, sheetName.length - 1)
              .replaceAll("''", "'");
        }
        final range = SmlRange.parse(match[2]!);
        if (!sheetName.contains(RegExp(r'[\[\]:]')) &&
            range.maxCol < 16384 &&
            range.maxRow < 1048576) {
          book.namedRanges.add(
            SmlNamedRange(
              name: name,
              sheetName: sheetName,
              range: range,
              localSheetId: localSheetId,
              attributes: attributes,
            ),
          );
          continue;
        }
      }
      book.formulaNames.add(
        SmlFormulaName(
          name: name,
          formula: raw,
          localSheetId: localSheetId,
          attributes: attributes,
        ),
      );
    }
  }

  static void _applyPrintTitles(
    SmlWorkbook book,
    String raw,
    String? localSheetId,
  ) {
    SmlWorksheet? sheet;
    final int? idx = int.tryParse(localSheetId ?? '');
    if (idx != null && idx >= 0 && idx < book.sheets.length) {
      sheet = book.sheets[idx];
    }
    for (final String part in raw.split(',')) {
      final String token = part.trim();
      final int bang = token.lastIndexOf('!');
      if (bang <= 0) {
        continue;
      }
      var sheetName = token.substring(0, bang);
      if (sheetName.startsWith("'") && sheetName.endsWith("'")) {
        sheetName = sheetName.substring(1, sheetName.length - 1);
      }
      sheet ??= () {
        for (final SmlWorksheet s in book.sheets) {
          if (s.name == sheetName) {
            return s;
          }
        }
        return null;
      }();
      if (sheet == null) {
        continue;
      }
      final String ref = token.substring(bang + 1).replaceAll('\$', '');
      final Match? rows = RegExp(r'^(\d+):(\d+)$').firstMatch(ref);
      if (rows != null) {
        final int r0 = int.parse(rows.group(1)!) - 1;
        final int r1 = int.parse(rows.group(2)!) - 1;
        sheet.printTitleRows = SmlRange(SmlCellRef(0, r0), SmlCellRef(0, r1));
        continue;
      }
      final Match? cols = RegExp(r'^([A-Za-z]+):([A-Za-z]+)$').firstMatch(ref);
      if (cols != null) {
        final int c0 = SmlCellRef.parse('${cols.group(1)}1').col;
        final int c1 = SmlCellRef.parse('${cols.group(2)}1').col;
        sheet.printTitleCols = SmlRange(SmlCellRef(c0, 0), SmlCellRef(c1, 0));
      }
    }
  }

  static void _applyPrintArea(
    SmlWorkbook book,
    String raw,
    String? localSheetId,
  ) {
    if (raw.isEmpty) return;
    SmlWorksheet? sheet;
    final idx = int.tryParse(localSheetId ?? '');
    if (idx != null && idx >= 0 && idx < book.sheets.length) {
      sheet = book.sheets[idx];
    }
    final bang = raw.lastIndexOf('!');
    if (bang <= 0) return;
    var sheetName = raw.substring(0, bang).trim();
    if (sheetName.startsWith("'") && sheetName.endsWith("'")) {
      sheetName = sheetName
          .substring(1, sheetName.length - 1)
          .replaceAll("''", "'");
    }
    sheet ??= book.sheetByName(sheetName);
    if (sheet == null) return;
    final ref = raw.substring(bang + 1).replaceAll('\$', '').trim();
    try {
      final rows = RegExp(r'^([0-9]+):([0-9]+)$').firstMatch(ref);
      final cols = RegExp(r'^([A-Za-z]+):([A-Za-z]+)$').firstMatch(ref);
      final SmlRange area;
      if (rows != null) {
        area = SmlRange(
          SmlCellRef(0, int.parse(rows[1]!) - 1),
          SmlCellRef(
            SmlWorksheet.excelColumnCount - 1,
            int.parse(rows[2]!) - 1,
          ),
        );
      } else if (cols != null) {
        area = SmlRange(
          SmlCellRef.parse('${cols[1]}1'),
          SmlCellRef.parse('${cols[2]}${SmlWorksheet.excelRowCount}'),
        );
      } else {
        area = SmlRange.parse(ref);
      }
      if (area.minCol >= 0 &&
          area.maxCol < SmlWorksheet.excelColumnCount &&
          area.minRow >= 0 &&
          area.maxRow < SmlWorksheet.excelRowCount) {
        sheet.printArea = area;
      }
    } on FormatException {
      // Leave an unparseable print area untouched.
    }
  }

  static int? _readViewZoom(String? text, {bool allowAutomatic = false}) {
    final zoom = text == null ? null : int.tryParse(text, radix: 10);
    if (allowAutomatic && zoom == 0) return 0;
    return zoom != null && zoom >= 10 && zoom <= 400 ? zoom : null;
  }

  static int? _readPrintDpi(String? text) {
    final dpi = text == null ? null : int.tryParse(text, radix: 10);
    return dpi != null && dpi >= 0 && dpi <= 0xffffffff ? dpi : null;
  }

  static String _elementText(XmlPullReader reader) {
    if (reader.isEmptyElement) {
      return '';
    }
    final int depth = reader.depth;
    final StringBuffer buffer = StringBuffer();
    while (reader.next() && reader.depth >= depth) {
      if (reader.eventType == XmlEventType.characters ||
          reader.eventType == XmlEventType.cdata) {
        buffer.write(reader.text);
      }
    }
    return buffer.toString();
  }

  void _readSheet(
    String xml,
    SmlWorksheet sheet,
    SharedStringTable sst,
    OpcPackage package,
    String sheetUri,
    SmlStyleSheet? styles, {
    required bool uses1904Dates,
    required Set<int> dynamicMetadata,
    required Map<int, _RichArrayError> richArrayErrors,
  }) {
    String shown(SmlCell cell) =>
        styles?.format(
          cell.value,
          cell.styleIndex,
          uses1904Dates: uses1904Dates,
        ) ??
        cell.asString;
    final XmlPullReader reader = XmlPullReader(
      xml,
      preserveTextCarriageReturns: true,
    );
    SmlCell? current;
    String? valueType;
    int? cellMetadataIndex;
    _RichArrayError? richArrayError;
    final spillAnchors = <SmlCell>[];
    // `t="shared"` masters by `si`: formula text and the cell it is written for.
    final Map<String, ({String formula, SmlCellRef anchor})> shared =
        <String, ({String formula, SmlCellRef anchor})>{};
    SmlPageSetup? pageSetup;
    var foundPageSetup = false;
    ({int start, double width})? trailingColumnDefault;
    SmlPageSetup ensurePageSetup() => pageSetup ??= SmlPageSetup();
    var conditionalRanges = const <SmlRange>[];
    SmlConditionalRule? conditionalRule;
    var conditionalColorIndex = 0;
    var readingView = false;
    var foundView = false;
    var filterMode = false;
    String? drawingRelationshipId;
    SmlCellRef? viewCell(String? address) {
      if (address == null || address.length > 16) return null;
      try {
        final cell = SmlCellRef.parse(address);
        return cell.col >= 0 &&
                cell.col < SmlWorksheet.excelColumnCount &&
                cell.row >= 0 &&
                cell.row < SmlWorksheet.excelRowCount
            ? cell
            : null;
      } on FormatException {
        return null;
      }
    }

    while (reader.next()) {
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 2 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'drawing') {
        drawingRelationshipId = reader.getAttribute(
          'id',
          namespaceUri: OfficeNamespaces.r,
        );
      }
      if (readingView && reader.depth < 3) {
        readingView = false;
      }
      if (!foundView &&
          reader.eventType == XmlEventType.startElement &&
          reader.depth == 3 &&
          reader.localName == 'sheetView') {
        foundView = readingView = true;
        sheet.hasImportedWorksheetView = true;
        final String? rtl = reader.getAttribute('rightToLeft');
        sheet.rightToLeft = rtl == '1' || rtl?.toLowerCase() == 'true';
        sheet.viewZoomPercent = _readViewZoom(reader.getAttribute('zoomScale'));
        sheet.viewNormalZoomPercent = _readViewZoom(
          reader.getAttribute('zoomScaleNormal'),
          allowAutomatic: true,
        );
        sheet.viewPageLayoutZoomPercent = _readViewZoom(
          reader.getAttribute('zoomScalePageLayoutView'),
          allowAutomatic: true,
        );
        sheet.viewPageBreakPreviewZoomPercent = _readViewZoom(
          reader.getAttribute('zoomScaleSheetLayoutView'),
          allowAutomatic: true,
        );
        sheet.viewTopLeft = viewCell(reader.getAttribute('topLeftCell'));
        sheet.viewTabSelected = switch (reader.getAttribute('tabSelected')) {
          '1' || 'true' => true,
          '0' || 'false' => false,
          _ => null,
        };
        sheet.viewShowGridlines = switch (reader.getAttribute(
          'showGridLines',
        )) {
          '1' || 'true' => true,
          '0' || 'false' => false,
          _ => null,
        };
        sheet.viewDefaultGridColor = switch (reader.getAttribute(
          'defaultGridColor',
        )) {
          '1' || 'true' => true,
          '0' || 'false' => false,
          _ => null,
        };
      }
      if (readingView &&
          reader.eventType == XmlEventType.startElement &&
          reader.depth == 4 &&
          reader.localName == 'selection') {
        sheet.importedPaneSelections.putIfAbsent(
          reader.getAttribute('pane') ?? 'topLeft',
          () => (
            activeCell: viewCell(reader.getAttribute('activeCell'))?.a1,
            rangeReferences: reader.getAttribute('sqref'),
            activeRangeIndex: reader.getAttribute('activeCellId'),
          ),
        );
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 2 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'sheetPr') {
        filterMode = _readBoolean(reader.getAttribute('filterMode'));
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 2 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'autoFilter') {
        sheet.autoFilter = _readNativeAutoFilter(reader, sheet, shown);
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'sheetProtection') {
        final attributes = {
          for (final name in _protectionAttributes)
            name: ?reader.getAttribute(name),
        };
        if (_readBoolean(attributes['sheet'], defaultValue: true)) {
          sheet.protection = SmlSheetProtection(nativeAttributes: attributes);
        }
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 2 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'headerFooter') {
        final scale = reader.getAttribute('scaleWithDoc');
        if (scale == '0' || scale == 'false') {
          (sheet.headerFooter ??= SmlHeaderFooter()).scaleWithDocument = false;
        }
        final align = reader.getAttribute('alignWithMargins');
        if (align == '0' || align == 'false') {
          (sheet.headerFooter ??= SmlHeaderFooter()).alignWithMargins = false;
        }
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 3 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'oddHeader') {
        sheet.headerFooter ??= SmlHeaderFooter();
        final String text = _elementText(reader);
        sheet.headerFooter!.readSections(text, header: true);
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 3 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'oddFooter') {
        sheet.headerFooter ??= SmlHeaderFooter();
        final String text = _elementText(reader);
        sheet.headerFooter!.readSections(text, header: false);
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'tabColor') {
        final rgb = SmlStyleSheet.resolveColor(
          rgb: reader.getAttribute('rgb'),
          theme: reader.getAttribute('theme'),
          indexed: reader.getAttribute('indexed'),
          tint: reader.getAttribute('tint'),
          themeColors: styles?.themeColors ?? const [],
          indexedColors: styles?.indexedColors ?? const [],
        );
        sheet
          ..tabColorRgb = rgb.isEmpty ? null : rgb.toUpperCase()
          ..importedTabColorRgb = sheet.tabColorRgb;
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 4 &&
          reader.namespaceUri == OfficeNamespaces.x14 &&
          reader.localName == 'dataValidations') {
        for (final native in XmlDocument.readElement(
          reader,
        ).childrenNamed('dataValidation', namespaceUri: OfficeNamespaces.x14)) {
          String? text(String name) => native
              .firstChild(name, namespaceUri: OfficeNamespaces.x14)
              ?.firstChild('f', namespaceUri: OfficeNamespaces.xm)
              ?.text;
          sheet.importedExtendedValidations.addAll(
            _validations(
              native.getAttribute,
              native
                  .firstChild('sqref', namespaceUri: OfficeNamespaces.xm)
                  ?.text,
              text('formula1') ?? '',
              text('formula2') ?? '',
            ),
          );
        }
        continue;
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'dataValidation') {
        final native = XmlDocument.readElement(reader);
        sheet.validations.addAll(
          _validations(
            native.getAttribute,
            native.getAttribute('sqref'),
            native.firstChild('formula1')?.text ?? '',
            native.firstChild('formula2')?.text ?? '',
          ),
        );
        continue;
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'formula' &&
          conditionalRule != null) {
        final text = _readText(reader);
        if (!conditionalRule.isTextTest && conditionalRule.formula.isEmpty) {
          conditionalRule.formula = text;
        } else if (conditionalRule.formula2.isEmpty) {
          conditionalRule.formula2 = text;
        }
      }
      if (reader.eventType == XmlEventType.endElement &&
          reader.localName == 'cfRule') {
        conditionalRule = null;
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 4 &&
          reader.namespaceUri == OfficeNamespaces.x14 &&
          reader.localName == 'sparklineGroups') {
        for (final (group, native) in _nativeSparklines(
          XmlDocument.readElement(reader),
        )) {
          final line = _readSparkline(group, native, sheet.name, styles);
          if (line != null) sheet.sparklines.add(line);
        }
        continue;
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 4 &&
          reader.namespaceUri == OfficeNamespaces.x14 &&
          reader.localName == 'conditionalFormattings') {
        sheet.importedExtendedConditionalFormats.addAll(
          _readExtendedConditionalFormats(
            XmlDocument.readElement(reader),
            styles,
          ),
        );
        continue;
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'conditionalFormatting') {
        conditionalRanges = _conditionalRanges(reader.getAttribute('sqref'));
      }
      if (reader.eventType == XmlEventType.endElement &&
          reader.localName == 'conditionalFormatting') {
        conditionalRanges = const [];
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'cfRule' &&
          conditionalRanges.isNotEmpty) {
        final type = reader.getAttribute('type') ?? '';
        final operator = reader.getAttribute('operator') ?? '';
        SmlConditionalKind? kind;
        final text = reader.getAttribute('text') ?? '';
        switch (type) {
          case 'cellIs':
            kind = switch (operator) {
              'greaterThan' => SmlConditionalKind.greaterThan,
              'greaterThanOrEqual' => SmlConditionalKind.greaterOrEqual,
              'lessThan' => SmlConditionalKind.lessThan,
              'lessThanOrEqual' => SmlConditionalKind.lessOrEqual,
              'equal' => SmlConditionalKind.equal,
              'notEqual' => SmlConditionalKind.notEqual,
              'between' => SmlConditionalKind.between,
              'notBetween' => SmlConditionalKind.notBetween,
              _ => null,
            };
          case 'containsText':
            kind = SmlConditionalKind.contains;
          case 'containsBlanks':
            kind = SmlConditionalKind.containsBlanks;
          case 'notContainsBlanks':
            kind = SmlConditionalKind.notContainsBlanks;
          case 'expression':
            kind = SmlConditionalKind.expression;
          case 'colorScale':
            kind = SmlConditionalKind.colorScale;
          case 'dataBar':
            kind = SmlConditionalKind.dataBar;
          case 'iconSet':
            kind = SmlConditionalKind.iconSet;
          case 'timePeriod':
            kind = SmlConditionalKind.timePeriod;
          case 'beginsWith':
            kind = SmlConditionalKind.beginsWith;
          case 'endsWith':
            kind = SmlConditionalKind.endsWith;
          case 'duplicateValues':
            kind = SmlConditionalKind.duplicate;
          case 'top10':
            final bottom = _readBoolean(reader.getAttribute('bottom'));
            final percent = _readBoolean(reader.getAttribute('percent'));
            kind = bottom
                ? (percent
                      ? SmlConditionalKind.bottomPercent
                      : SmlConditionalKind.bottom)
                : (percent
                      ? SmlConditionalKind.topPercent
                      : SmlConditionalKind.top);
          case 'aboveAverage':
            kind =
                _readBoolean(
                  reader.getAttribute('aboveAverage'),
                  defaultValue: true,
                )
                ? SmlConditionalKind.aboveAverage
                : SmlConditionalKind.belowAverage;
        }
        if (kind == null) continue;
        final dxfId = int.tryParse(reader.getAttribute('dxfId') ?? '');
        final dxfFill =
            dxfId != null &&
                styles != null &&
                dxfId >= 0 &&
                dxfId < styles.dxfFills.length
            ? styles.dxfFills[dxfId]
            : '';
        final dxfFont =
            dxfId != null &&
                styles != null &&
                dxfId >= 0 &&
                dxfId < styles.dxfFonts.length
            ? styles.dxfFonts[dxfId]
            : '';
        conditionalRule = SmlConditionalRule(
          range: conditionalRanges.first,
          additionalRanges: conditionalRanges.sublist(1),
          kind: kind,
          formula: type == 'timePeriod'
              ? (reader.getAttribute('timePeriod') ?? '')
              : text,
          importedTextCriterion:
              const {'containsText', 'beginsWith', 'endsWith'}.contains(type)
              ? text
              : null,
          rank: int.tryParse(reader.getAttribute('rank') ?? '') ?? 10,
          priority: int.tryParse(reader.getAttribute('priority') ?? ''),
          stopIfTrue: _readBoolean(reader.getAttribute('stopIfTrue')),
          fillRgb: dxfFill,
          fontRgb: dxfFont,
          dxfId: dxfId,
        );
        conditionalColorIndex = 0;
        sheet.conditionalFormats.add(conditionalRule);
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'iconSet' &&
          conditionalRule?.kind == SmlConditionalKind.iconSet) {
        conditionalRule!.iconSetType =
            reader.getAttribute('iconSet') ?? '3TrafficLights1';
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'cfvo' &&
          (conditionalRule?.kind == SmlConditionalKind.colorScale ||
              conditionalRule?.kind == SmlConditionalKind.dataBar ||
              conditionalRule?.kind == SmlConditionalKind.iconSet)) {
        final type = reader.getAttribute('type') ?? 'number';
        final value = double.tryParse(reader.getAttribute('val') ?? '') ?? 0;
        conditionalRule!.colorScaleStops.add(
          SmlColorScaleStop(type: type, value: value, colorRgb: 'FFFFFF'),
        );
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'color' &&
          (conditionalRule?.kind == SmlConditionalKind.colorScale ||
              conditionalRule?.kind == SmlConditionalKind.dataBar) &&
          conditionalRule!.colorScaleStops.isNotEmpty) {
        final rgb = reader.getAttribute('rgb') ?? '';
        final color = rgb.length == 8 ? rgb.substring(2) : rgb;
        final stops = conditionalRule.colorScaleStops;
        // Native color scales list every threshold before their ordered colors.
        // Keep the ordinal even when an unmodeled theme color is preserved.
        final index = conditionalRule.kind == SmlConditionalKind.colorScale
            ? conditionalColorIndex++
            : stops.length - 1;
        if (index < stops.length &&
            RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(color)) {
          final stop = stops[index];
          stops[index] = SmlColorScaleStop(
            type: stop.type,
            value: stop.value,
            colorRgb: color.toUpperCase(),
          );
          if (conditionalRule.kind == SmlConditionalKind.dataBar) {
            conditionalRule.dataBarColor = color.toUpperCase();
          }
        }
      }
      if (readingView &&
          reader.eventType == XmlEventType.startElement &&
          reader.depth == 4 &&
          reader.localName == 'pane') {
        sheet.importedViewActivePane =
            reader.getAttribute('activePane') ?? 'topLeft';
        final state = reader.getAttribute('state');
        final topLeft = viewCell(reader.getAttribute('topLeftCell'));
        final columns = _paneSplit(reader.getAttribute('xSplit'));
        final rows = _paneSplit(reader.getAttribute('ySplit'));
        // frozenSplit can carry positional splits. Retain the imported
        // anchor fallback for these and for older files that omit the state.
        final anchorDefinesSplit =
            topLeft != null && (state == null || state == 'frozenSplit');
        sheet.freezeCols = (anchorDefinesSplit ? topLeft.col : columns).clamp(
          0,
          SmlWorksheet.excelColumnCount - 1,
        );
        sheet.freezeRows = (anchorDefinesSplit ? topLeft.row : rows).clamp(
          0,
          SmlWorksheet.excelRowCount - 1,
        );
        if (state == 'frozen' || anchorDefinesSplit) {
          sheet.importedFrozenPaneTopLeft = topLeft;
        }
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 2 &&
          (reader.localName == 'rowBreaks' ||
              reader.localName == 'colBreaks') &&
          reader.namespaceUri == OfficeNamespaces.x) {
        _readManualPageBreaks(reader, sheet);
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 2 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'printOptions') {
        final setup = ensurePageSetup();
        setup.printHeadings = _readBoolean(reader.getAttribute('headings'));
        setup.printGridlines = _readBoolean(reader.getAttribute('gridLines'));
        setup.centerHorizontally = _readBoolean(
          reader.getAttribute('horizontalCentered'),
        );
        setup.centerVertically = _readBoolean(
          reader.getAttribute('verticalCentered'),
        );
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 3 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'pageSetUpPr') {
        final fit = reader.getAttribute('fitToPage');
        if (fit != null) {
          ensurePageSetup().fitToPage = fit == '1' || fit == 'true';
        }
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 2 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'pageMargins') {
        final setup = ensurePageSetup();
        setup.marginLeftIn =
            double.tryParse(reader.getAttribute('left') ?? '') ??
            setup.marginLeftIn;
        setup.marginRightIn =
            double.tryParse(reader.getAttribute('right') ?? '') ??
            setup.marginRightIn;
        setup.marginTopIn =
            double.tryParse(reader.getAttribute('top') ?? '') ??
            setup.marginTopIn;
        setup.marginBottomIn =
            double.tryParse(reader.getAttribute('bottom') ?? '') ??
            setup.marginBottomIn;
        setup.headerMarginIn =
            double.tryParse(reader.getAttribute('header') ?? '') ??
            setup.headerMarginIn;
        setup.footerMarginIn =
            double.tryParse(reader.getAttribute('footer') ?? '') ??
            setup.footerMarginIn;
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 2 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'pageSetup') {
        final setup = ensurePageSetup();
        foundPageSetup = true;
        setup.importedPrintScalingAttributes = {
          for (final name in _printScalingAttributes)
            if (reader.getAttribute(name) != null) name,
        };
        setup.importedPrinterPreferences = {
          for (final name in _printerPreferences)
            name: ?reader.getAttribute(name),
        };
        setup.importedPrinterSettingsRelationshipId = reader.getAttribute(
          'id',
          namespaceUri: OfficeNamespaces.r,
        );
        setup.orientation = reader.getAttribute('orientation') == 'landscape'
            ? SmlPageOrientation.landscape
            : SmlPageOrientation.portrait;
        final paperSize = reader.getAttribute('paperSize');
        final printerDefaults = reader.getAttribute('usePrinterDefaults');
        final implicitPaperSize =
            paperSize == null &&
            setup.importedPrinterSettingsRelationshipId == null &&
            reader.getAttribute('paperWidth') == null &&
            reader.getAttribute('paperHeight') == null &&
            (printerDefaults == 'false' || printerDefaults == '0');
        // An unconfigured printer-specific setup uses the workbook's
        // default paper. Other omitted sizes have the OOXML Letter default.
        final paperCode = paperSize == null
            ? (implicitPaperSize ? setup.paperSize : 1)
            : int.tryParse(paperSize);
        if (paperCode != null) {
          // Excel also uses Letter for an explicit zero when the XLSX does
          // not supply a custom size or native printer settings. Retain the
          // authored code so saving does not replace it with explicit Letter.
          final unresolvedCustomSize =
              paperCode == 0 &&
              setup.importedPrinterSettingsRelationshipId == null &&
              reader.getAttribute('paperWidth') == null &&
              reader.getAttribute('paperHeight') == null;
          setup.setExcelPaperSize(unresolvedCustomSize ? 1 : paperCode);
          setup.paperSize = paperCode;
          setup.importedWithoutPaperSize = implicitPaperSize;
        }
        setup.printAcrossThenDown =
            reader.getAttribute('pageOrder') == 'overThenDown';
        setup.scale =
            int.tryParse(reader.getAttribute('scale') ?? '') ?? setup.scale;
        setup.fitToWidth =
            int.tryParse(reader.getAttribute('fitToWidth') ?? '') ??
            setup.fitToWidth;
        setup.fitToHeight =
            int.tryParse(reader.getAttribute('fitToHeight') ?? '') ??
            setup.fitToHeight;
        setup.importedHorizontalDpi = _readPrintDpi(
          reader.getAttribute('horizontalDpi'),
        );
        setup.importedVerticalDpi = _readPrintDpi(
          reader.getAttribute('verticalDpi'),
        );
        setup.blackAndWhite = _readBoolean(
          reader.getAttribute('blackAndWhite'),
        );
        setup.draft = _readBoolean(reader.getAttribute('draft'));
        setup.useFirstPageNumber = _readBoolean(
          reader.getAttribute('useFirstPageNumber'),
        );
        setup.firstPageNumber = int.tryParse(
          reader.getAttribute('firstPageNumber') ?? '',
        );
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'sheetFormatPr') {
        final height = double.tryParse(
          reader.getAttribute('defaultRowHeight') ?? '',
        );
        if (height != null &&
            height.isFinite &&
            height > 0 &&
            height <= _maxImportedRowHeightPoints) {
          sheet.importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
            height,
          );
          final custom = reader.getAttribute('customHeight');
          sheet.importedDefaultRowHeightIsCustom =
              custom == '1' || custom == 'true';
        }
        final width = double.tryParse(
          reader.getAttribute('defaultColWidth') ?? '',
        );
        final base = int.tryParse(reader.getAttribute('baseColWidth') ?? '');
        sheet.importDefaultColumnWidth(
          excelWidth: width != null && width.isFinite && width >= 0
              ? width
              : null,
          baseCharacters: base != null && base >= 0 ? base : null,
        );
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'col') {
        final int min = int.tryParse(reader.getAttribute('min') ?? '1') ?? 1;
        final int max =
            int.tryParse(reader.getAttribute('max') ?? '$min') ?? min;
        final double? width = double.tryParse(
          reader.getAttribute('width') ?? '',
        );
        final properties = <String, String>{};
        for (final name in <String>[
          'hidden',
          'outlineLevel',
          'collapsed',
          'style',
          'bestFit',
          'phonetic',
          'customWidth',
        ]) {
          final value = reader.getAttribute(name);
          if (value != null) properties[name] = value;
        }
        final int from = (min - 1).clamp(0, SmlWorksheet.excelColumnCount - 1);
        final int to = (max - 1).clamp(0, SmlWorksheet.excelColumnCount - 1);
        final automaticWidth =
            width != null &&
            width.isFinite &&
            width > 0 &&
            !_readBoolean(properties['customWidth']) &&
            !_readBoolean(properties['bestFit']) &&
            !_readBoolean(properties['hidden']);
        final trailing = trailingColumnDefault;
        double? fallbackWidth;
        if (automaticWidth &&
            trailing != null &&
            from < trailing.start &&
            width == trailing.width) {
          // A terminal default does not resize earlier columns that Excel
          // has not seen yet. A matching automatic width later in the file
          // is redundant. Keep those columns at their original default.
          final normal = styles?.normalFont;
          fallbackWidth = sheet.nativeDefaultColumnWidth;
          if (fallbackWidth == null &&
              normal?.family.trim().toLowerCase() == 'aptos narrow') {
            final digit = math.max(1, (normal!.sizePoints * .507).round());
            final base = sheet.nativeBaseColumnWidth ?? 8;
            fallbackWidth = SmlWorksheet.columnWidthToExcel(
              (base * digit + 5).toDouble(),
              maximumDigitWidth: digit,
            );
          }
        }
        for (int c = from; c <= to; c++) {
          final inherited = fallbackWidth != null && c < trailing!.start;
          final materializeWidth =
              inherited && !sheet.columnWidths.containsKey(c);
          if (materializeWidth) {
            sheet.importColumnWidth(c, fallbackWidth);
          } else if (width != null && !inherited) {
            sheet.importColumnWidth(c, width);
          }
          if (properties.isNotEmpty || materializeWidth) {
            final customWidth = materializeWidth
                ? '1'
                : inherited
                ? (sheet.columnProperties[c]?['customWidth'])
                : null;
            sheet.columnProperties[c] = {
              ...properties,
              'customWidth': ?customWidth,
            };
          }
        }
        if (automaticWidth && max == SmlWorksheet.excelColumnCount) {
          trailingColumnDefault = (start: from, width: width);
        }
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'row') {
        final int r = (int.tryParse(reader.getAttribute('r') ?? '1') ?? 1) - 1;
        if (r >= 0 && r < SmlWorksheet.excelRowCount) {
          final authoredHeight = reader.getAttribute('ht');
          final ht = double.tryParse(authoredHeight ?? '');
          if (ht != null &&
              ht.isFinite &&
              ht >= 0 &&
              ht <= _maxImportedRowHeightPoints) {
            sheet.importRowHeight(
              r,
              SmlWorksheet.rowHeightFromExcel(ht),
              automatic: !_readBoolean(reader.getAttribute('customHeight')),
              authoredAttribute: authoredHeight,
            );
          }
          if (_readBoolean(reader.getAttribute('hidden'))) {
            sheet.hiddenRows.add(r);
          }
          final outline = int.tryParse(
            reader.getAttribute('outlineLevel') ?? '',
          );
          if (outline != null && outline > 0) {
            sheet.rowOutlineLevels[r] = outline;
          }
          final style = int.tryParse(reader.getAttribute('s') ?? '');
          final customFormat = _readBoolean(
            reader.getAttribute('customFormat'),
          );
          final thickTop = _readBoolean(reader.getAttribute('thickTop'));
          final thickBottom = _readBoolean(reader.getAttribute('thickBot'));
          final baselineDescent = double.tryParse(
            reader.getAttribute(
                  'dyDescent',
                  namespaceUri: OfficeNamespaces.x14ac,
                ) ??
                '',
          );
          if (baselineDescent != null &&
              baselineDescent.isFinite &&
              baselineDescent >= 0) {
            sheet.row(r).nativeBaselineDescentPx = baselineDescent;
          }
          if ((style != null && style >= 0) ||
              customFormat ||
              thickTop ||
              thickBottom) {
            sheet.row(r).nativeLayout = (
              styleIndex: style != null && style >= 0 ? style : null,
              customFormat: customFormat,
              thickTop: thickTop,
              thickBottom: thickBottom,
            );
          }
        }
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'c') {
        final String ref = reader.getAttribute('r') ?? 'A1';
        final String? t = reader.getAttribute('t');
        valueType = t;
        final String? nativeStyle = reader.getAttribute('s');
        final int s = int.parse(nativeStyle ?? '0');
        current = sheet.cellA1(ref);
        cellMetadataIndex = int.tryParse(reader.getAttribute('cm') ?? '');
        richArrayError = t == 'e'
            ? richArrayErrors[int.tryParse(reader.getAttribute('vm') ?? '')]
            : null;
        current.applyNativeStyle(styles, s, explicit: nativeStyle != null);
        current.type = switch (t) {
          's' => SmlCellType.string,
          'b' => SmlCellType.boolean,
          'e' => SmlCellType.error,
          'str' || 'inlineStr' => SmlCellType.string,
          _ => SmlCellType.number,
        };
      } else if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'f' &&
          current != null) {
        // formula text follows
      } else if (reader.eventType == XmlEventType.characters &&
          current != null) {
        // assigned below via element-end tracking
      } else if (reader.eventType == XmlEventType.endElement &&
          reader.localName == 'c') {
        current = null;
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'is' &&
          current != null) {
        final item = SmlRichString.read(reader);
        current
          ..value = item.text
          ..sourceRichString = item.rich;
      }
      if (reader.eventType == XmlEventType.startElement &&
          (reader.localName == 'v' || reader.localName == 'f') &&
          current != null) {
        final String name = reader.localName;
        final String? formulaKind = name == 'f'
            ? reader.getAttribute('t')
            : null;
        final String? sharedIndex = name == 'f'
            ? reader.getAttribute('si')
            : null;
        final sharedRange = formulaKind == 'shared'
            ? reader.getAttribute('ref')
            : null;
        final arrayRange = formulaKind == 'array'
            ? reader.getAttribute('ref')
            : null;
        final arrayCalculation = arrayRange == null
            ? null
            : reader.getAttribute('aca');
        final calculation = arrayRange == null
            ? null
            : reader.getAttribute('ca');
        final String text = _readText(reader);
        if (name == 'f') {
          String? formula = text;
          if (formulaKind == 'shared' && sharedIndex != null) {
            final ({String formula, SmlCellRef anchor})? master =
                shared[sharedIndex];
            final groupIndex = int.tryParse(sharedIndex);
            if (text.isNotEmpty) {
              shared[sharedIndex] = (formula: text, anchor: current.ref);
              if (groupIndex != null &&
                  groupIndex >= 0 &&
                  groupIndex <= 0xffffffff) {
                final range = _nativeFormulaRange(sharedRange, current.ref);
                if (master == null &&
                    range != null &&
                    !sheet.importedSharedFormulas.containsKey(groupIndex)) {
                  sheet.importedSharedFormulas[groupIndex] =
                      SmlSharedFormulaGroup(range);
                } else {
                  sheet.importedSharedFormulas.remove(groupIndex);
                }
              }
            } else if (master != null) {
              formula = FormulaRefShift.shift(
                master.formula,
                rows: current.ref.row - master.anchor.row,
                columns: current.ref.col - master.anchor.col,
              );
            } else {
              formula = null;
            }
            final group = sheet.importedSharedFormulas[groupIndex];
            if (group != null &&
                formula != null &&
                group.range.containsRef(current.ref)) {
              group.members[(current.ref.col, current.ref.row)] = formula;
            }
          }
          if (formula != null && formula.isNotEmpty) {
            current.formula = formula;
            if (formulaKind != 'array' &&
                !dynamicMetadata.contains(cellMetadataIndex) &&
                mayTakeOneValue(formula)) {
              current.arrayMode = (formula: formula, scalar: true);
            }
            if (dynamicMetadata.contains(cellMetadataIndex) ||
                _nativeFormulaRange(arrayRange, current.ref) != null &&
                    _givesArray(formula)) {
              final range =
                  _nativeFormulaRange(arrayRange, current.ref) ??
                  _nativeFormulaRange(
                    arrayRange,
                    current.ref,
                    singleCell: true,
                  );
              if (range != null) {
                current.spillRange = range;
                spillAnchors.add(current);
              }
            }
            if (arrayRange != null &&
                _nativeFormulaRange(
                      arrayRange,
                      current.ref,
                      singleCell: true,
                    ) !=
                    null) {
              final index = cellMetadataIndex;
              current.importedSingleCellArray = (
                formula: formula,
                address: current.ref.a1,
                range: arrayRange,
                metadataIndex: index != null && index > 0 && index <= 0xffffffff
                    ? index
                    : null,
                alwaysCalculateArray: arrayCalculation == null
                    ? null
                    : _readBoolean(arrayCalculation),
                calculate: calculation == null
                    ? null
                    : _readBoolean(calculation),
              );
            }
            current.type = valueType == 'e'
                ? SmlCellType.error
                : valueType == 'str' || valueType == 's'
                ? SmlCellType.string
                : SmlCellType.formula;
          }
        } else if (valueType == 's' && int.tryParse(text) != null) {
          final index = int.parse(text);
          current
            ..value = sst[index]
            ..sourceRichString = sst.richAt(index);
        } else if (valueType == 'b') {
          current.value = text == '1' || text.toLowerCase() == 'true';
        } else if (valueType == 'd') {
          final serial = _isoDateSerial(text, uses1904Dates);
          current.value = serial ?? text;
          if (serial == null) current.type = SmlCellType.string;
        } else if (valueType == 'str' ||
            valueType == 'inlineStr' ||
            valueType == 'e') {
          current.value = valueType == 'str'
              ? decodeSpreadsheetString(text)
              : richArrayError?.code ?? text;
          if (richArrayError case (
            code: '#SPILL!',
            :final columns,
            :final rows,
          ) when dynamicMetadata.contains(cellMetadataIndex)) {
            current.blockedSpillSize = (columns: columns, rows: rows);
          }
        } else {
          current.value = double.tryParse(text) ?? text;
        }
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.localName == 'mergeCell') {
        final String? ref = reader.getAttribute('ref');
        if (ref != null && ref.isNotEmpty) {
          final merge = SmlMerge.parse(ref);
          // Keep the first authored merge when ranges overlap. Excel rejects
          // an overlapping merged region even when its anchor has no value.
          if (!sheet.merges.any(merge.overlaps)) {
            sheet.merges.add(merge);
          }
        }
      }
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 3 &&
          reader.namespaceUri == OfficeNamespaces.x &&
          reader.localName == 'hyperlink') {
        final ref = _worksheetHyperlinkRef(reader.getAttribute('ref'));
        if (ref == null) continue;
        final target = _worksheetHyperlinkTarget(
          package.relationshipsFor(sheetUri),
          id: reader.getAttribute('id', namespaceUri: OfficeNamespaces.r),
          location: reader.getAttribute('location'),
        );
        if (target != null) sheet.cell(ref).hyperlink = target;
      }
    }
    for (final anchor in spillAnchors) {
      final range = anchor.spillRange!;
      if (range.isSingleCell) continue;
      for (final row in sheet.rows.values) {
        if (row.index < range.minRow || row.index > range.maxRow) continue;
        for (final child in row.cells.values) {
          if (child.formula == null &&
              range.containsRef(child.ref) &&
              child.spillAnchor == null) {
            child.spillAnchor = anchor.ref;
          }
        }
      }
    }
    final primaryPane = sheet.importedViewActivePane ?? 'topLeft';
    sheet.importedViewSelection =
        sheet.importedPaneSelections[primaryPane] ??
        sheet.importedPaneSelections['topLeft'];
    sheet.viewSelection = viewCell(sheet.importedViewSelection?.activeCell);
    if (pageSetup case final setup?) {
      setup.importedWithoutPageSetup = !foundPageSetup;
      sheet.pageSetup = setup;
    }
    SheetDrawingIo.readSheet(
      sheet,
      package,
      sheetUri,
      relationshipId: drawingRelationshipId,
      themeTextFamily: styles?.themeFontFamilies['minor'],
      themeColors: styles?.themeColors ?? const [],
    );
    if (filterMode) sheet.rememberImportedFilterMode();
    _readSheetExtras(sheet, package, sheetUri, shown);
    sheet.sourceValidationState = sheet.validationState();
    sheet.sourceConditionalFormatState = sheet.conditionalFormatState();
  }

  /// The rules of a `dataValidation`, one for each of its ranges.
  static List<SmlDataValidation> _validations(
    String? Function(String name) attribute,
    String? sqref,
    String formula1,
    String formula2,
  ) {
    final ranges = _conditionalRanges(sqref);
    if (ranges.isEmpty) return const [];
    final kind = switch (attribute('type')) {
      'list' => SmlValidationKind.list,
      'whole' => SmlValidationKind.whole,
      'decimal' => SmlValidationKind.decimal,
      'date' => SmlValidationKind.date,
      'textLength' => SmlValidationKind.textLength,
      'time' => SmlValidationKind.time,
      'custom' => SmlValidationKind.custom,
      _ => SmlValidationKind.any,
    };
    final rule = SmlDataValidation(
      range: ranges.first,
      kind: kind,
      formula1: formula1,
      formula2: formula2,
      operator: switch (attribute('operator')) {
        'notBetween' => SmlValidationOperator.notBetween,
        'equal' => SmlValidationOperator.equal,
        'notEqual' => SmlValidationOperator.notEqual,
        'greaterThan' => SmlValidationOperator.greaterThan,
        'lessThan' => SmlValidationOperator.lessThan,
        'greaterThanOrEqual' => SmlValidationOperator.greaterThanOrEqual,
        'lessThanOrEqual' => SmlValidationOperator.lessThanOrEqual,
        _ => SmlValidationOperator.between,
      },
      allowBlank: _readBoolean(attribute('allowBlank'), defaultValue: true),
      promptTitle: attribute('promptTitle') ?? '',
      prompt: attribute('prompt') ?? '',
      errorTitle: attribute('errorTitle') ?? '',
      error: attribute('error') ?? '',
      errorStyle: attribute('errorStyle') ?? 'stop',
      showInputMessage: _readOptionalBoolean(attribute('showInputMessage')),
      showErrorMessage: _readOptionalBoolean(attribute('showErrorMessage')),
    );
    // Items are quoted here, so anything else is a reference or formula.
    if (kind == SmlValidationKind.list &&
        formula1.trim().isNotEmpty &&
        !formula1.trimLeft().startsWith('"') &&
        !rule.hasListFormula) {
      rule.formula1 = '=$formula1';
    }
    if (ranges.length == 1) return [rule];
    // Formulas are written for the first cell of all ranges together.
    final row = ranges.map((range) => range.minRow).reduce(math.min);
    final column = ranges.map((range) => range.minCol).reduce(math.min);
    String moved(String formula, SmlRange range) => formula.isEmpty
        ? formula
        : FormulaRefShift.shift(
            formula,
            rows: range.minRow - row,
            columns: range.minCol - column,
          );
    return [
      for (final range in ranges)
        rule.copyWith(
          range: range,
          formula1: moved(rule.formula1, range),
          formula2: moved(formula2, range),
        ),
    ];
  }

  static Iterable<SmlConditionalRule> _readExtendedConditionalFormats(
    XmlElement extension,
    SmlStyleSheet? styles,
  ) sync* {
    XmlElement? mainChild(XmlElement? parent, String name) =>
        parent?.firstChild(name, namespaceUri: OfficeNamespaces.x);
    String color(XmlElement? element) => SmlStyleSheet.resolveColor(
      rgb: element?.getAttribute('rgb'),
      theme: element?.getAttribute('theme'),
      indexed: element?.getAttribute('indexed'),
      tint: element?.getAttribute('tint'),
      themeColors: styles?.themeColors ?? const [],
      indexedColors: styles?.indexedColors ?? const [],
    );
    for (final group in extension.childrenNamed(
      'conditionalFormatting',
      namespaceUri: OfficeNamespaces.x14,
    )) {
      final ranges = _conditionalRanges(
        group.firstChild('sqref', namespaceUri: OfficeNamespaces.xm)?.text,
      );
      if (ranges.isEmpty) continue;
      for (final rule in group.childrenNamed(
        'cfRule',
        namespaceUri: OfficeNamespaces.x14,
      )) {
        final kind = switch (rule.getAttribute('type')) {
          'containsBlanks' => SmlConditionalKind.containsBlanks,
          'notContainsBlanks' => SmlConditionalKind.notContainsBlanks,
          'expression' ||
          'containsText' ||
          'notContainsText' ||
          'beginsWith' ||
          'endsWith' => SmlConditionalKind.expression,
          _ => null,
        };
        final priority = int.tryParse(rule.getAttribute('priority') ?? '');
        final formula = rule
            .firstChild('f', namespaceUri: OfficeNamespaces.xm)
            ?.text;
        if (kind == null ||
            priority == null ||
            priority <= 0 ||
            formula == null ||
            formula.trim().isEmpty) {
          continue;
        }
        // Standalone formula rules use an inline differential style.
        // Leave the entire extension in its source part for XLSX saves.
        final dxf = rule.firstChild('dxf', namespaceUri: OfficeNamespaces.x14);
        final fill = mainChild(mainChild(dxf, 'fill'), 'patternFill');
        final foreground = color(mainChild(fill, 'fgColor'));
        yield SmlConditionalRule(
          range: ranges.first,
          additionalRanges: ranges.sublist(1),
          kind: kind,
          formula: formula,
          useCombinedFormulaAnchor: true,
          fillRgb: foreground.isNotEmpty
              ? foreground
              : color(mainChild(fill, 'bgColor')),
          fontRgb: color(mainChild(mainChild(dxf, 'font'), 'color')),
          priority: priority,
          stopIfTrue: _readBoolean(rule.getAttribute('stopIfTrue')),
        );
      }
    }
  }

  static int _paneSplit(String? raw) {
    final value = double.tryParse(raw ?? '');
    return value != null && value.isFinite && value == value.truncateToDouble()
        ? value.toInt()
        : 0;
  }

  static final _sqrefWhitespace = RegExp(r'\s+');
  static const _sqrefCell = r'\$?[A-Za-z]{1,3}\$?\d{1,7}';
  static final _sqrefAddress = RegExp('^$_sqrefCell(?::$_sqrefCell)?\$');

  static List<SmlRange> _conditionalRanges(String? sqref) {
    if (sqref == null || sqref.isEmpty) return const [];
    final ranges = <SmlRange>[];
    for (final address in sqref.split(_sqrefWhitespace)) {
      if (!_sqrefAddress.hasMatch(address)) continue;
      final range = SmlRange.parse(address);
      if (range.minRow >= 0 &&
          range.maxRow < SmlWorksheet.excelRowCount &&
          range.maxCol < SmlWorksheet.excelColumnCount) {
        ranges.add(range);
      }
    }
    return ranges;
  }

  /// Whether an array formula of the older kind, which fills a fixed range,
  /// can fill it as a dynamic array does.
  static bool _givesArray(String formula) {
    try {
      return FormulaFunctions.mayUseArrays(parseFormula(formula));
    } on Object {
      return false;
    }
  }

  static SmlRange? _nativeFormulaRange(
    String? address,
    SmlCellRef master, {
    bool singleCell = false,
  }) {
    if (address == null || address.length > 32) return null;
    try {
      final range = SmlRange.parse(address);
      return range.start.col == master.col &&
              range.start.row == master.row &&
              range.minCol == master.col &&
              range.minRow == master.row &&
              range.maxCol < SmlWorksheet.excelColumnCount &&
              range.maxRow < SmlWorksheet.excelRowCount &&
              range.isSingleCell == singleCell
          ? range
          : null;
    } on FormatException {
      return null;
    }
  }

  static void _readManualPageBreaks(XmlPullReader reader, SmlWorksheet sheet) {
    if (reader.isEmptyElement) return;
    final rows = reader.localName == 'rowBreaks';
    while (reader.next() && reader.depth >= 2) {
      if (reader.eventType == XmlEventType.startElement &&
          reader.depth == 3 &&
          reader.localName == 'brk' &&
          reader.namespaceUri == OfficeNamespaces.x &&
          _readBoolean(reader.getAttribute('man'))) {
        final index = int.tryParse(reader.getAttribute('id') ?? '');
        if (index != null) sheet.importManualPageBreak(index, rows: rows);
      }
    }
  }

  static ({List<SmlComment> notes, bool isNative}) _readComments(
    PackagePart part,
  ) {
    final reader = XmlPullReader(part.readText());
    final authors = <String>[];
    final notes = <SmlComment>[];
    var isNative = true;
    var hasAuthors = false;
    var hasList = false;
    String? ref;
    var author = '';
    while (reader.next()) {
      if (reader.eventType != XmlEventType.startElement) continue;
      final nativeNamespace = reader.namespaceUri == OfficeNamespaces.x;
      switch (reader.localName) {
        case 'comments':
          isNative = isNative && nativeNamespace && reader.depth == 1;
        case 'authors':
          hasAuthors = nativeNamespace && reader.depth == 2;
        case 'commentList':
          hasList = hasAuthors && nativeNamespace && reader.depth == 2;
        case 'author':
          isNative =
              isNative && nativeNamespace && hasAuthors && reader.depth == 3;
          authors.add(_readText(reader));
        case 'comment':
          isNative = isNative && ref == null;
          ref = reader.getAttribute('ref');
          // Older generators wrote the author directly on the comment.
          final index = int.tryParse(reader.getAttribute('authorId') ?? '');
          final name = reader.getAttribute('author');
          final indexedAuthor =
              index != null && index >= 0 && index < authors.length;
          author = indexedAuthor ? authors[index] : (name ?? '');
          isNative =
              isNative &&
              nativeNamespace &&
              hasList &&
              reader.depth == 3 &&
              ref != null &&
              indexedAuthor &&
              name == null;
        case 'text' when ref != null:
          isNative = isNative && nativeNamespace && reader.depth == 4;
          notes.add(
            SmlComment(
              ref: SmlCellRef.parse(ref),
              text: _readText(reader),
              author: author,
            ),
          );
          ref = null;
      }
    }
    return (
      notes: notes,
      isNative: isNative && hasAuthors && hasList && ref == null,
    );
  }

  static SmlAutoFilter? _readNativeAutoFilter(
    XmlPullReader reader,
    SmlWorksheet sheet,
    String Function(SmlCell cell) shown,
  ) {
    final ref = reader.getAttribute('ref');
    if (ref == null || ref.isEmpty) return null;
    final range = SmlRange.parse(ref);
    final filter = SmlAutoFilter.imported(range);
    if (reader.isEmptyElement) return filter;
    final depth = reader.depth;
    final columns = <int, Set<String>>{};
    int? column;
    Set<String>? allowed;
    var opaque = false;
    while (reader.next() && reader.depth >= depth) {
      if (reader.eventType != XmlEventType.startElement ||
          reader.namespaceUri != OfficeNamespaces.x) {
        continue;
      }
      switch ((reader.depth - depth, reader.localName)) {
        case (1, 'filterColumn'):
          column = int.tryParse(reader.getAttribute('colId') ?? '');
          allowed = null;
        case (2, 'filters') when column != null:
          allowed = columns.putIfAbsent(column, () => <String>{});
          if (_readBoolean(reader.getAttribute('blank'))) allowed.add('');
        case (3, 'filter') when allowed != null:
          final value = reader.getAttribute('val');
          if (value == null) {
            columns.remove(column);
            allowed = null;
            opaque = true;
          } else {
            allowed.add(value.toLowerCase());
          }
        case (
          2,
          'customFilters' ||
              'dynamicFilter' ||
              'top10' ||
              'colorFilter' ||
              'iconFilter',
        ):
          opaque = true;
        case (3, 'dateGroupItem') when column != null:
          // A date group and discrete values are alternatives within one column.
          columns.remove(column);
          allowed = null;
          opaque = true;
      }
    }
    columns.removeWhere(
      (relative, _) => relative < 0 || relative > range.maxCol - range.minCol,
    );
    final filteredRows = <int>{};
    for (final row in sheet.hiddenRows) {
      if (row <= range.minRow || row > range.maxRow) continue;
      for (final entry in columns.entries) {
        final ref = SmlCellRef(range.minCol + entry.key, row);
        if (!SmlAutoFilter.allows(entry.value, sheet.cellOrNull(ref), shown)) {
          filteredRows.add(row);
          break;
        }
      }
    }
    filter.recordImportedVisibility(
      filteredRows,
      opaque: opaque,
      allowed: columns,
      shown: shown,
    );
    return filter;
  }

  static void _readSheetExtras(
    SmlWorksheet sheet,
    OpcPackage package,
    String sheetUri,
    String Function(SmlCell cell) shown,
  ) {
    final comments = _sheetCommentsPart(sheet, package, sheetUri);
    if (comments != null) sheet.comments.addAll(_readComments(comments).notes);
    final relationships = package.relationshipsFor(sheetUri);
    for (final relation in relationships.byType(
      '${OfficeNamespaces.r}/table',
    )) {
      if (relation.targetMode != RelationshipTargetMode.internal) continue;
      final part = package.getPart(relationships.resolve(relation));
      if (part == null) continue;
      if (_readTable(part) case final table?) {
        sheet.tables.add(table);
        sheet.importedTableParts.add(part.uri);
      }
      final reader = XmlPullReader(part.readText());
      while (reader.next()) {
        if (reader.eventType == XmlEventType.startElement &&
            reader.depth == 2 &&
            reader.namespaceUri == OfficeNamespaces.x &&
            reader.localName == 'autoFilter') {
          final filter = _readNativeAutoFilter(reader, sheet, shown);
          if (filter != null) sheet.importedTableFilters.add(filter);
          break;
        }
      }
    }
    _readPrivateExtras(sheet, package);
    for (final table in sheet.tables) {
      final filter = SmlTables.filterOf(sheet, table);
      if (filter == null) continue;
      table.hadFilter = true;
      if (sheet.autoFilter != null) continue;
      sheet
        ..importedTableFilters.remove(filter)
        ..autoFilter = filter;
    }
    _readPivots(sheet, package, sheetUri);
  }

  // XML Schema booleans permit both numeric and word spellings. Each optional
  // SpreadsheetML attribute keeps its specified default when absent.
  static bool _readBoolean(String? value, {bool defaultValue = false}) =>
      switch (value?.trim()) {
        '1' || 'true' => true,
        '0' || 'false' => false,
        _ => defaultValue,
      };

  static bool? _readOptionalBoolean(String? value) =>
      value == null ? null : _readBoolean(value);

  static String _readText(XmlPullReader reader) {
    if (reader.isEmptyElement) {
      return '';
    }
    final StringBuffer buffer = StringBuffer();
    final int depth = reader.depth;
    while (reader.next() && reader.depth >= depth) {
      if (reader.eventType == XmlEventType.characters) {
        buffer.write(reader.text);
      }
    }
    return buffer.toString();
  }
}

/// Class SheetSerializer.
class SheetSerializer {
  /// writeBytes API.
  Uint8List writeBytes(
    SmlWorkbook book, {
    bool recalculate = true,
    String? password,
    Map<int, String> externalWorkbookFiles = const {},
  }) {
    return write(
      book,
      recalculate: recalculate,
      externalWorkbookFiles: externalWorkbookFiles,
    ).save(password: password);
  }

  /// Writes the workbook. [externalWorkbookFiles] explicitly replaces native
  /// external link targets with XLSX filenames next to the saved workbook.
  /// The one-based indices are the indices used in formulas. Link caches and
  /// formulas are retained. Saving never opens or refreshes the linked files.
  OpcPackage write(
    SmlWorkbook book, {
    bool recalculate = true,
    Map<int, String> externalWorkbookFiles = const {},
  }) {
    book.package?.assertUnsignedForEditing();
    final sourcePackage = book.package;
    if (externalWorkbookFiles.isNotEmpty) {
      _retargetExternalWorkbooks(sourcePackage, externalWorkbookFiles);
    }
    final sourceComments = <SmlWorksheet, PackagePart?>{};
    if (sourcePackage != null) {
      // Capture only existing source-sheet ownership before any parts change.
      // Newly allocated sheets must never adopt an unrelated legacy-named part.
      for (final sheet in book.sheets) {
        final sourceUri = sheet.sourcePartUri;
        if (sourceUri != null && sourcePackage.getPart(sourceUri) != null) {
          sourceComments[sheet] = _sheetCommentsPart(
            sheet,
            sourcePackage,
            sourceUri,
          );
        }
      }
    }
    book.applyResolvedColumnMetrics();
    if (recalculate) {
      FormulaDepGraph(book).recalculate();
    }
    // Explicit native cache types are authoritative. A caller bypassing
    // recalculation must type an error-looking cache instead of asking the
    // writer to guess whether it is literal text or an actual error.
    for (final sheet in book.sheets) {
      for (final cell in sheet.allCells) {
        if (cell.formula != null &&
            cell.type == SmlCellType.formula &&
            FormulaEvaluator.hasErrorSpelling(cell.value)) {
          throw UnsupportedError(
            'Ambiguous formula cache type at ${sheet.name}!${cell.ref.a1}; recalculate or supply an explicit text/error type',
          );
        }
      }
    }
    for (final sheet in book.sheets) {
      for (final table in sheet.tables) {
        SmlTables.headerTexts(
          sheet,
          table,
          book.shownText,
        ).forEach((col, text) => SmlTables.setHeader(sheet, table, col, text));
        if (table.columnNames.isEmpty) table.rememberColumns(sheet);
      }
    }
    SheetChartData.refreshWorkbook(book);
    final bool fresh = book.takeNewPackage();
    final OpcPackage package =
        book.package ?? OpcPackage.create(OpcPackageKind.sheet);
    final SharedStringTable sst = SharedStringTable();
    for (final SmlWorksheet sheet in book.sheets) {
      for (final SmlCell cell in sheet.allCells) {
        if (cell.type == SmlCellType.string || cell.value is String) {
          sst.intern(cell.asString, rich: cell.richString);
        }
      }
    }
    if (package.getPart('/xl/sharedStrings.xml') == null) {
      package.createPart(
        '/xl/sharedStrings.xml',
        OfficeContentTypes.sheetSharedStrings,
        utf8.encode(sst.toXml()),
      );
    } else {
      package.getPart('/xl/sharedStrings.xml')!.writeText(sst.toXml());
    }
    _syncStyles(book, package);
    book.properties.writeToPackage(package);

    final RelationshipCollection rels = package.relationshipsFor(
      '/xl/workbook.xml',
    );
    final hasSpills = book.sheets.any(
      (sheet) => sheet.allCells.any((cell) => dynamicArrayRange(cell) != null),
    );
    final dynamicMetadataIndex = hasSpills
        ? _ensureDynamicMetadata(package, rels)
        : null;
    final richErrorIndexes = _ArrayErrorMetadata(
      package,
      rels,
    ).write(package, rels, book.sheets.expand((sheet) => sheet.allCells));
    final List<String> sheetIds = [];
    final Set<String> used = {};
    final taken = {for (final sheet in book.sheets) ?sheet.sourcePartUri};
    for (int i = 0; i < book.sheets.length; i++) {
      String? uri =
          book.sheets[i].sourcePartUri ??
          (fresh && taken.isEmpty ? '/xl/worksheets/sheet${i + 1}.xml' : null);
      if (uri == null || used.contains(uri)) {
        var n = 1;
        while (taken.contains('/xl/worksheets/sheet$n.xml') ||
            package.getPart('/xl/worksheets/sheet$n.xml') != null) {
          n++;
        }
        uri = '/xl/worksheets/sheet$n.xml';
      }
      used.add(uri);
      book.sheets[i].sourcePartUri = uri;
      PackageRelationship? relationship = rels
          .byType(RelationshipTypes.worksheet)
          .where((r) => rels.resolve(r) == uri)
          .firstOrNull;
      relationship ??= rels.add(
        type: RelationshipTypes.worksheet,
        target: OpcUris.relativize('/xl/workbook.xml', uri),
      );
      sheetIds.add(relationship.id);
      if (package.getPart(uri) == null) {
        package.createPart(
          uri,
          OfficeContentTypes.sheetWorksheet,
          utf8.encode(''),
        );
      }
      SheetDrawingIo.syncSheet(
        book.sheets[i],
        package,
        uri,
        i + 1,
        workbook: book,
      );
      package
          .getPart(uri)!
          .writeText(
            _sheetXml(
              book.sheets[i],
              sst,
              package,
              uri,
              dynamicMetadataIndex,
              richErrorIndexes,
              book.shownText,
              book,
            ),
          );
      // The native rule XML now represents this state, not the state originally
      // imported. Reverting a later color/formula edit must regenerate it
      // instead of preserving a previous save's stale rule or dxfId.
      book.sheets[i].sourceConditionalFormatState = book.sheets[i]
          .conditionalFormatState();
      _writeSheetExtras(
        book.sheets[i],
        package,
        commentsPart: sourceComments[book.sheets[i]],
      );
      _writePivots(book, book.sheets[i], package, uri);
    }
    if (package
            .relationshipsFor('/xl/workbook.xml')
            .firstByType(RelationshipTypes.sharedStrings) ==
        null) {
      package
          .relationshipsFor('/xl/workbook.xml')
          .add(
            type: RelationshipTypes.sharedStrings,
            target: 'sharedStrings.xml',
          );
    }
    for (final rel in rels.byType(RelationshipTypes.worksheet).toList()) {
      if (sheetIds.contains(rel.id)) continue;
      package.detachedParts.add(rels.resolve(rel));
      rels.removeById(rel.id);
    }
    package.detachedParts.removeAll(used);
    _writePivotCaches(book, package);
    package
        .getPart('/xl/workbook.xml')!
        .writeText(
          _workbookXml(
            book,
            package,
            sheetIds,
            _writeExternalBooks(book, package, rels),
          ),
        );
    _writeTableParts(book, package);
    _dropPrivateExtras(package);
    book.package = package;
    book.sharedStrings = sst.values;
    return package;
  }

  static void _writeSheetComments(
    SmlWorksheet sheet,
    OpcPackage package, {
    required PackagePart? commentsPart,
  }) {
    final sheetUri = sheet.sourcePartUri!;
    final relationships = package.relationshipsFor(sheetUri);
    final commentsLink = relationships.firstByType(RelationshipTypes.comments);
    if (commentsPart != null &&
        commentsLink != null &&
        relationships.resolve(commentsLink) == commentsPart.uri) {
      final (:notes, :isNative) = SheetDeserializer._readComments(commentsPart);
      // Reusing an unchanged part keeps native rich runs and identifiers.
      // An edit falls through to the writer, which splits shared ownership.
      if (isNative && _sameComments(notes, sheet.comments)) return;
    }
    final legacyPart = package.getPart('/xl/comments${sheet.sheetId}.xml');
    // A new sheet or removal of an authored link can expose an unrelated
    // legacy-named part as the fallback on the next import. Keep a distinct
    // authoritative empty part so the orphan survives without becoming a note.
    final keepEmptyAuthority =
        legacyPart != null &&
        legacyPart.uri != commentsPart?.uri &&
        legacyPart.contentType == OfficeContentTypes.sheetComments &&
        !_hasOtherPartReference(package, legacyPart.uri);
    if (sheet.comments.isNotEmpty || keepEmptyAuthority) {
      // A shared part must not be overwritten through only one worksheet's
      // model. Give this sheet its own part while retaining the other owner.
      String? retainedUri = commentsPart?.uri;
      if (retainedUri != null &&
          _hasOtherPartReference(
            package,
            retainedUri,
            ignoredSourceUri: sheetUri,
            ignoredRelationshipId: commentsLink?.id,
          )) {
        retainedUri = null;
      }
      var uri = retainedUri ?? '/xl/comments${sheet.sheetId}.xml';
      if (retainedUri == null) {
        var suffix = 1;
        while (package.getPart(uri) != null) {
          uri = '/xl/comments${sheet.sheetId}_${suffix++}.xml';
        }
      }
      final XmlWriter w = XmlWriter();
      w.writeStartDocument();
      w.writeStartElement('comments', namespaceUri: OfficeNamespaces.x);
      // CT_Comments requires <authors> before <commentList>, and each comment's
      // author is an index into that table (not a name attribute).
      // Retain first-seen order while keeping large imported comment sets
      // linear; repeated list searches would make distinct authors quadratic.
      final Map<String, int> authors = <String, int>{};
      for (final SmlComment comment in sheet.comments) {
        authors.putIfAbsent(comment.author, () => authors.length);
      }
      w.writeStartElement('authors');
      for (final String author in authors.keys) {
        w.writeStartElement('author');
        w.writeText(author);
        w.writeEndElement();
      }
      w.writeEndElement();
      w.writeStartElement('commentList');
      for (final SmlComment comment in sheet.comments) {
        w.writeStartElement('comment');
        w.writeAttribute('ref', comment.ref.a1);
        w.writeAttribute('authorId', '${authors[comment.author]}');
        w.writeStartElement('text');
        w.writeStartElement('t');
        w.writeAttribute('xml:space', 'preserve');
        w.writeText(comment.text);
        w.writeEndElement();
        w.writeEndElement();
        w.writeEndElement();
      }
      w.writeEndElement();
      w.writeEndElement();
      final PackagePart? existing = package.getPart(uri);
      if (existing == null) {
        package.createPart(
          uri,
          OfficeContentTypes.sheetComments,
          utf8.encode(w.toXml()),
        );
      } else {
        existing
          ..contentType = OfficeContentTypes.sheetComments
          ..writeText(w.toXml());
      }
      if (commentsLink == null || relationships.resolve(commentsLink) != uri) {
        if (commentsLink != null) relationships.removeById(commentsLink.id);
        relationships.add(
          id: commentsLink?.id,
          type: RelationshipTypes.comments,
          target: OpcUris.relativize(sheetUri, uri),
        );
      }
    } else if (commentsPart != null) {
      if (commentsLink != null) relationships.removeById(commentsLink.id);
      if (!_hasOtherPartReference(package, commentsPart.uri)) {
        package.deletePart(commentsPart.uri);
      }
    }
  }

  static bool _sameComments(List<SmlComment> saved, List<SmlComment> current) {
    if (saved.length != current.length) return false;
    for (var index = 0; index < saved.length; index++) {
      final before = saved[index];
      final after = current[index];
      if (before.ref.col != after.ref.col ||
          before.ref.row != after.ref.row ||
          before.text != after.text ||
          before.author != after.author) {
        return false;
      }
    }
    return true;
  }

  static void _writeSheetExtras(
    SmlWorksheet sheet,
    OpcPackage package, {
    required PackagePart? commentsPart,
  }) {
    _writeSheetComments(sheet, package, commentsPart: commentsPart);
  }

  static void _syncStyles(SmlWorkbook book, OpcPackage package) {
    var needsStyles = book.styles != null;
    for (final SmlWorksheet sheet in book.sheets) {
      if (sheet.conditionalFormats.isNotEmpty) {
        needsStyles = true;
        break;
      }
      for (final SmlCell cell in sheet.allCells) {
        if (cell.horizontalAlign != SmlHAlign.general ||
            cell.fillRgb.isNotEmpty ||
            cell.fontRgb.isNotEmpty ||
            cell.fontBold ||
            cell.fontItalic != null ||
            cell.fontSize != 11 ||
            cell.wrapText != null ||
            !cell.locked) {
          needsStyles = true;
          break;
        }
      }
      if (needsStyles) {
        break;
      }
    }
    if (!needsStyles) {
      return;
    }
    final SmlStyleSheet styles = book.styles ?? SmlStyleSheet();
    for (final SmlWorksheet sheet in book.sheets) {
      for (final SmlCell cell in sheet.allCells) {
        // Defaults can be an intentional edit away from an imported style.
        // xfFor returns the original index when the modeled properties match,
        // retaining explicit style presence and native inherited properties.
        cell.styleIndex = styles.xfFor(
          baseStyleIndex: cell.styleIndex,
          align: cell.horizontalAlign,
          fillRgb: cell.fillRgb,
          fillColorExplicit: cell.hasExplicitFillColorEdit,
          fontRgb: cell.fontRgb,
          fontColorExplicit: cell.hasExplicitFontColorEdit,
          bold: cell.fontBold,
          size: cell.fontSize,
          fontFamily: cell.fontFamily,
          wrapText: cell.wrapText,
          italic: cell.fontItalic,
        );
        if (cell.locked != styles.lockedAt(cell.styleIndex)) {
          cell.styleIndex = styles.xfWithDecorations(
            cell.styleIndex,
            locked: cell.locked,
          );
        }
      }
    }
    book.styles = styles;
    final existing = package.getPart('/xl/styles.xml');
    final xml = _syncConditionalStyles(
      book,
      styles,
      styles.toXml(),
      existing?.readText(),
    );
    if (existing == null) {
      package.createPart(
        '/xl/styles.xml',
        OfficeContentTypes.sheetStyles,
        utf8.encode(xml),
      );
    } else {
      existing.writeText(xml);
    }
    final RelationshipCollection rels = package.relationshipsFor(
      '/xl/workbook.xml',
    );
    if (rels.firstByType(RelationshipTypes.styles) == null) {
      rels.add(type: RelationshipTypes.styles, target: 'styles.xml');
    }
  }

  /// A list rule's formula1: a cell-range source stays a reference, while
  /// literal items (including ranges an importer already resolved) are
  /// written quoted and comma-separated.
  static String _listValidationFormula(SmlDataValidation rule) {
    final raw = rule.formula1.trim();
    if (rule.hasListFormula) {
      return raw.startsWith('=') ? raw.substring(1) : raw;
    }
    return '"${rule.listItems.join(',')}"';
  }

  // A native dxf can be shared by multiple rules and contain properties that
  // the compact model does not expose. Keep every original entry and allocate
  // a modified copy only when a modeled color changes. The current package is
  // authoritative for previously appended entries on repeated in-memory saves.
  static String _syncConditionalStyles(
    SmlWorkbook book,
    SmlStyleSheet styles,
    String xml,
    String? sourceXml,
  ) {
    final document = XmlDocument.parse(xml);
    final root = document.root!;
    final namespace = root.namespaceUri;
    final source = sourceXml == null ? null : XmlDocument.parse(sourceXml);
    final nativeDxfs = source?.root?.firstChild(
      'dxfs',
      namespaceUri: namespace,
    );
    var dxfs = root.firstChild('dxfs', namespaceUri: namespace);
    if (nativeDxfs != null) {
      final copy = nativeDxfs.copy();
      if (dxfs == null) {
        _insertOrderedStyleChild(root, copy, const [
          'numFmts',
          'fonts',
          'fills',
          'borders',
          'cellStyleXfs',
          'cellXfs',
          'cellStyles',
          'dxfs',
          'tableStyles',
          'colors',
          'extLst',
        ]);
      } else {
        final index = root.children.indexOf(dxfs);
        root.children[index] = copy..parent = root;
      }
      dxfs = copy;
    }
    final entries = <XmlElement>[
      ...?dxfs?.childrenNamed('dxf', namespaceUri: namespace),
    ];
    String color(XmlElement? node) => SmlStyleSheet.resolveColor(
      rgb: node?.getAttribute('rgb', namespaceUri: ''),
      theme: node?.getAttribute('theme', namespaceUri: ''),
      indexed: node?.getAttribute('indexed', namespaceUri: ''),
      tint: node?.getAttribute('tint', namespaceUri: ''),
      themeColors: styles.themeColors,
      indexedColors: styles.indexedColors,
    );
    String fill(XmlElement node) {
      final pattern = node
          .firstChild('fill', namespaceUri: namespace)
          ?.firstChild('patternFill', namespaceUri: namespace);
      final foreground = color(
        pattern?.firstChild('fgColor', namespaceUri: namespace),
      );
      return foreground.isNotEmpty
          ? foreground
          : color(pattern?.firstChild('bgColor', namespaceUri: namespace));
    }

    String font(XmlElement node) => color(
      node
          .firstChild('font', namespaceUri: namespace)
          ?.firstChild('color', namespaceUri: namespace),
    );
    final fills = [for (final entry in entries) fill(entry)];
    final fonts = [for (final entry in entries) font(entry)];
    String signature(XmlElement node) =>
        XmlDocument(root: node).toXmlString(declaration: false);
    final existingIds = <String, int>{};
    for (var index = 0; index < entries.length; index++) {
      existingIds.putIfAbsent(signature(entries[index]), () => index);
    }
    for (final sheet in book.sheets) {
      for (final rule in sheet.conditionalFormats) {
        final wantedFill = rule.fillRgb.toUpperCase();
        final wantedFont = rule.fontRgb.toUpperCase();
        final sourceId = rule.dxfId;
        final valid =
            sourceId != null && sourceId >= 0 && sourceId < entries.length;
        if (valid &&
            fills[sourceId] == wantedFill &&
            fonts[sourceId] == wantedFont) {
          continue;
        }
        if (!valid && wantedFill.isEmpty && wantedFont.isEmpty) {
          rule.dxfId = null;
          continue;
        }
        final candidate = valid
            ? entries[sourceId].copy()
            : _nativeStyleElement('dxf', dxfs ?? root);
        if (!valid || fills[sourceId] != wantedFill) {
          _editDxfFill(candidate, wantedFill);
        }
        if (!valid || fonts[sourceId] != wantedFont) {
          _editDxfFont(candidate, wantedFont);
        }
        final key = signature(candidate);
        var id = existingIds[key];
        if (id == null) {
          id = entries.length;
          if (dxfs == null) {
            dxfs = _nativeStyleElement('dxfs', root);
            _insertOrderedStyleChild(root, dxfs, const [
              'numFmts',
              'fonts',
              'fills',
              'borders',
              'cellStyleXfs',
              'cellXfs',
              'cellStyles',
              'dxfs',
              'tableStyles',
              'colors',
              'extLst',
            ]);
          }
          dxfs.addChild(candidate);
          entries.add(candidate);
          fills.add(wantedFill);
          fonts.add(wantedFont);
          existingIds[key] = id;
          _setPlainStyleAttribute(dxfs, 'count', '${entries.length}');
        }
        rule.dxfId = id;
      }
    }
    styles.dxfFills
      ..clear()
      ..addAll(fills);
    styles.dxfFonts
      ..clear()
      ..addAll(fonts);
    final result = document.toXmlString();
    // Metadata-only edits must not normalize an otherwise untouched native
    // stylesheet's lexical details, such as whitespace around its root.
    return sourceXml != null && result == source!.toXmlString()
        ? sourceXml
        : result;
  }

  static XmlElement _nativeStyleElement(String name, XmlElement parent) =>
      XmlElement(
        localName: name,
        prefix: parent.prefix,
        namespaceUri: parent.namespaceUri,
      );

  static void _setPlainStyleAttribute(
    XmlElement node,
    String name,
    String value,
  ) {
    for (final attribute in node.attributes) {
      if (attribute.localName == name &&
          attribute.prefix.isEmpty &&
          attribute.namespaceUri.isEmpty) {
        attribute.value = value;
        return;
      }
    }
    node.attributes.add(XmlAttribute(localName: name, value: value));
  }

  static void _insertOrderedStyleChild(
    XmlElement parent,
    XmlElement child,
    List<String> order,
  ) {
    final position = order.indexOf(child.localName);
    final next = parent.children.indexWhere(
      (node) =>
          node is XmlElement &&
          node.namespaceUri == parent.namespaceUri &&
          order.indexOf(node.localName) > position,
    );
    child.parent = parent;
    parent.children.insert(next < 0 ? parent.children.length : next, child);
  }

  static void _setDxfColor(XmlElement color, String rgb) {
    color.attributes.removeWhere(
      (attribute) =>
          attribute.prefix.isEmpty &&
          attribute.namespaceUri.isEmpty &&
          const {
            'rgb',
            'theme',
            'indexed',
            'tint',
            'auto',
          }.contains(attribute.localName),
    );
    color.attributes.add(XmlAttribute(localName: 'rgb', value: 'FF$rgb'));
  }

  static void _editDxfFill(XmlElement dxf, String rgb) {
    final namespace = dxf.namespaceUri;
    var fill = dxf.firstChild('fill', namespaceUri: namespace);
    if (rgb.isEmpty) {
      // An absent fill contributes no override. Leaving a solid pattern with
      // missing colors would allow consumers to invent a black/default fill.
      if (fill != null) dxf.children.remove(fill);
      return;
    }
    if (fill == null) {
      fill = _nativeStyleElement('fill', dxf);
      _insertOrderedStyleChild(dxf, fill, const [
        'font',
        'numFmt',
        'fill',
        'alignment',
        'border',
        'protection',
        'extLst',
      ]);
    }
    fill.children.removeWhere(
      (node) =>
          node is XmlElement &&
          node.namespaceUri == namespace &&
          node.localName == 'gradientFill',
    );
    var pattern = fill.firstChild('patternFill', namespaceUri: namespace);
    if (pattern == null) {
      pattern = _nativeStyleElement('patternFill', fill);
      fill.addChild(pattern);
    }
    // Keep an imported color slot, including any native pattern. A new
    // differential fill uses Excel's background-color-only representation.
    var color =
        pattern.firstChild('fgColor', namespaceUri: namespace) ??
        pattern.firstChild('bgColor', namespaceUri: namespace);
    if (color == null) {
      color = _nativeStyleElement('bgColor', pattern);
      pattern.addChild(color);
    }
    _setDxfColor(color, rgb);
  }

  static void _editDxfFont(XmlElement dxf, String rgb) {
    final namespace = dxf.namespaceUri;
    var font = dxf.firstChild('font', namespaceUri: namespace);
    if (rgb.isEmpty) {
      font?.children.removeWhere(
        (node) =>
            node is XmlElement &&
            node.namespaceUri == namespace &&
            node.localName == 'color',
      );
      return;
    }
    if (font == null) {
      font = _nativeStyleElement('font', dxf);
      _insertOrderedStyleChild(dxf, font, const [
        'font',
        'numFmt',
        'fill',
        'alignment',
        'border',
        'protection',
        'extLst',
      ]);
    }
    var color = font.firstChild('color', namespaceUri: namespace);
    if (color == null) {
      color = _nativeStyleElement('color', font);
      font.addChild(color);
    }
    _setDxfColor(color, rgb);
  }

  String _workbookXml(
    SmlWorkbook book,
    OpcPackage package,
    List<String> sheetIds,
    List<String> externalIds,
  ) {
    // Excel keeps the range of a filter in a hidden name as well, and other
    // programs look for the filter there.
    const filterName = '_xlnm._FilterDatabase';
    final filters = <int, SmlRange>{
      for (final (index, sheet) in book.sheets.indexed)
        if (sheet.autoFilter case final filter?
            when SmlTables.filtered(sheet) == null)
          index: filter.range,
    };
    final preserveNames =
        book.sourceDefinedNameState != null &&
        book.sourceDefinedNameState == book.definedNameState();
    final XmlWriter w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('workbook');
    w.writeAttribute('xmlns', OfficeNamespaces.x);
    w.writeNamespace('r', OfficeNamespaces.r);
    if (book.uses1904Dates) {
      w.writeEmptyElement('workbookPr', attributes: {'date1904': '1'});
    }
    // Files that have these keep their own.
    if (book.locksStructure) {
      w.writeEmptyElement(
        'workbookProtection',
        attributes: {'lockStructure': '1'},
      );
    }
    if (book.importedActiveSheetIndex case final active?
        when active > 0 && active < book.sheets.length) {
      w
        ..writeStartElement('bookViews')
        ..writeEmptyElement(
          'workbookView',
          attributes: {'activeTab': '$active'},
        )
        ..writeEndElement();
    }
    w.writeStartElement('sheets');
    for (int i = 0; i < book.sheets.length; i++) {
      final SmlWorksheet s = book.sheets[i];
      w.writeStartElement('sheet');
      w.writeAttribute('name', s.name);
      w.writeAttribute('sheetId', '${s.sheetId}');
      w.writeAttribute('r:id', sheetIds[i]);
      if (s.hidden) w.writeAttribute('state', 'hidden');
      w.writeEndElement();
    }
    w.writeEndElement();
    if (externalIds.isNotEmpty) {
      w.writeStartElement('externalReferences');
      for (final id in externalIds) {
        w.writeEmptyElement('externalReference', attributes: {'r:id': id});
      }
      w.writeEndElement();
    }
    if (!preserveNames &&
        (book.definedNames.isNotEmpty ||
            filters.isNotEmpty ||
            book.sheets.any(
              (SmlWorksheet s) =>
                  s.printTitleRows != null ||
                  s.printTitleCols != null ||
                  s.printArea != null,
            ))) {
      w.writeStartElement('definedNames');
      for (final name in book.definedNames) {
        w.writeStartElement('definedName');
        w.writeAttribute('name', name.name);
        if (name.localSheetId != null) {
          w.writeAttribute('localSheetId', '${name.localSheetId}');
        }
        name.attributes.forEach(w.writeAttribute);
        w.writeText(
          name is SmlFormulaName &&
                  FormulaFunctions.isLambdaDefinition(name.formula)
              ? _storedFutureFormula(name.formula)
              : name.formula,
        );
        w.writeEndElement();
      }
      String absolute(SmlCellRef cell) => cell.a1.replaceFirstMapped(
        RegExp(r'^([A-Z]+)(\d+)$'),
        (match) => '\$${match[1]}\$${match[2]}',
      );
      for (int i = 0; i < book.sheets.length; i++) {
        final SmlWorksheet sheet = book.sheets[i];
        if (filters[i] case final range?) {
          w.writeStartElement('definedName');
          w.writeAttribute('name', filterName);
          w.writeAttribute('localSheetId', '$i');
          w.writeAttribute('hidden', '1');
          w.writeText(
            "'${sheet.name.replaceAll("'", "''")}'!"
            '${absolute(range.start)}:${absolute(range.end)}',
          );
          w.writeEndElement();
        }
        if (sheet.printArea != null) {
          final area = sheet.printArea!;
          final String ref;
          if (area.minCol == 0 &&
              area.maxCol == SmlWorksheet.excelColumnCount - 1) {
            ref = '\$${area.minRow + 1}:\$${area.maxRow + 1}';
          } else if (area.minRow == 0 &&
              area.maxRow == SmlWorksheet.excelRowCount - 1) {
            String col(int index) =>
                SmlCellRef(index, 0).a1.replaceFirst('1', '');
            ref = '\$${col(area.minCol)}:\$${col(area.maxCol)}';
          } else {
            ref = area.isSingleCell
                ? absolute(area.start)
                : '${absolute(area.start)}:${absolute(area.end)}';
          }
          w.writeStartElement('definedName');
          w.writeAttribute('name', '_xlnm.Print_Area');
          w.writeAttribute('localSheetId', '$i');
          w.writeText("'${sheet.name.replaceAll("'", "''")}'!$ref");
          w.writeEndElement();
        }
        final List<String> parts = <String>[];
        if (sheet.printTitleRows != null) {
          final SmlRange r = sheet.printTitleRows!;
          parts.add(
            "'${sheet.name.replaceAll("'", "''")}'!\$${r.minRow + 1}:\$${r.maxRow + 1}",
          );
        }
        if (sheet.printTitleCols != null) {
          final SmlRange c = sheet.printTitleCols!;
          final String a = SmlCellRef(
            c.minCol,
            0,
          ).a1.replaceAll(RegExp(r'\d+'), '');
          final String b = SmlCellRef(
            c.maxCol,
            0,
          ).a1.replaceAll(RegExp(r'\d+'), '');
          parts.add("'${sheet.name.replaceAll("'", "''")}'!\$$a:\$$b");
        }
        if (parts.isEmpty) {
          continue;
        }
        w.writeStartElement('definedName');
        w.writeAttribute('name', '_xlnm.Print_Titles');
        w.writeAttribute('localSheetId', '$i');
        w.writeText(parts.join(','));
        w.writeEndElement();
      }
      w.writeEndElement();
    }
    w.writeEndElement();
    return _preserveSheetParts(
      package.getPart('/xl/workbook.xml')?.readText(),
      w.toXml(),
      {'sheets', if (!preserveNames) 'definedNames'},
      _workbookOrder,
      update: (root) {
        for (final view
            in root.firstChild('bookViews')?.childrenNamed('workbookView') ??
                const <XmlElement>[]) {
          void clamp(String name, int? wanted) {
            final saved = int.tryParse(view.getAttribute(name) ?? '');
            final next = wanted ?? saved;
            if (next == null || next == saved && next < book.sheets.length) {
              return;
            }
            view.setAttribute(name, '${next.clamp(0, book.sheets.length - 1)}');
          }

          final first = identical(
            view,
            root.firstChild('bookViews')!.childrenNamed('workbookView').first,
          );
          clamp('activeTab', first ? book.importedActiveSheetIndex : null);
          clamp('firstSheet', null);
        }
      },
    );
  }

  String _sheetXml(
    SmlWorksheet sheet,
    SharedStringTable sst,
    OpcPackage package,
    String sheetUri,
    int? dynamicMetadataIndex,
    Map<SmlCell, int> richErrorIndexes,
    String Function(SmlCell cell) shown,
    SmlWorkbook book,
  ) {
    final sourceXml = package.getPart(sheetUri)?.readText();
    final tableIds = _syncTableParts(sheet, package, sheetUri);
    final drawingId = SheetDrawingIo.drawingRelationshipId(
      sheet,
      package,
      sheetUri,
    );
    final preserveOpaqueDrawing =
        sourceXml != null &&
        // Shapes of old files get their drawing before the sheet is written.
        sourceXml.contains(RegExp(r'<(?:[\w.-]+:)?drawing\s')) &&
        drawingId != null &&
        sheet.drawings.isEmpty;
    final filter = sheet.autoFilter;
    final preserveFilter =
        sourceXml != null && filter?.retainsNativeSettings == true;
    final tableFilter = SmlTables.filtered(sheet) != null;
    String? printerSettingsId;
    if (sheet.pageSetup?.importedPrinterSettingsRelationshipId case final id?) {
      final relationships = package.relationshipsFor(sheetUri);
      final link = relationships.byId(id);
      if (link != null &&
          link.type == RelationshipTypes.printerSettings &&
          link.targetMode == RelationshipTargetMode.internal &&
          package.getPart(relationships.resolve(link)) != null) {
        printerSettingsId = id;
      }
    }
    final preserveValidations =
        sheet.sourceValidationState != null &&
        sheet.sourceValidationState == sheet.validationState();
    final preserveConditional =
        sheet.sourceConditionalFormatState != null &&
        sheet.sourceConditionalFormatState == sheet.conditionalFormatState();
    final XmlWriter w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('worksheet');
    w.writeAttribute('xmlns', OfficeNamespaces.x);
    if (printerSettingsId != null ||
        sheet.drawings.isNotEmpty ||
        drawingId != null ||
        (tableIds?.isNotEmpty ?? false)) {
      w.writeNamespace('r', OfficeNamespaces.r);
    }
    final writeFitToPage = sheet.pageSetup?.fitToPage == true;
    final tabColor = sheet.tabColorRgb;
    final filterMode = sheet.retainsImportedFilterMode;
    if (tabColor != null || writeFitToPage || filterMode) {
      w.writeStartElement('sheetPr');
      if (filterMode) w.writeAttribute('filterMode', '1');
      if (tabColor != null) {
        w.writeEmptyElement('tabColor', attributes: {'rgb': 'FF$tabColor'});
      }
      if (writeFitToPage) {
        w.writeEmptyElement('pageSetUpPr', attributes: {'fitToPage': '1'});
      }
      w.writeEndElement();
    }
    _writeSheetViews(w, sheet);
    _writeSheetFormat(w, sheet, sourceXml);
    _writeCols(w, sheet);
    w.writeStartElement('sheetData');
    if (sheet.rows.values.any((row) => row.nativeBaselineDescentPx != null)) {
      w.writeNamespace('x14ac', OfficeNamespaces.x14ac);
      w.writeNamespace('mc', OfficeNamespaces.mc);
      w.writeAttribute('mc:Ignorable', 'x14ac');
    }
    final Set<int> rowKeys = <int>{
      ...sheet.rows.keys,
      ...sheet.rowHeights.keys,
      ...sheet.hiddenRows,
      ...sheet.rowOutlineLevels.keys,
    };
    final List<int> rowIdx = rowKeys.toList()..sort();
    final sharedFormulas = _sharedFormulasForSave(sheet);
    for (final int r in rowIdx) {
      final SmlRow row = sheet.rows[r] ?? SmlRow(r);
      w.writeStartElement('row');
      w.writeAttribute('r', '${r + 1}');
      if (row.nativeBaselineDescentPx case final descent?) {
        w.writeAttribute('x14ac:dyDescent', '$descent');
      }
      if (row.nativeLayout case final native?) {
        final style = native.styleIndex;
        if (style != null) w.writeAttribute('s', '$style');
        if (native.customFormat) w.writeAttribute('customFormat', '1');
        if (native.thickTop) w.writeAttribute('thickTop', '1');
        if (native.thickBottom) w.writeAttribute('thickBot', '1');
      }
      if (sheet.isRowHidden(r) || sheet.isRowFiltered(r)) {
        w.writeAttribute('hidden', '1');
      }
      final outline = sheet.rowOutlineLevels[r];
      if (outline != null && outline > 0) {
        w.writeAttribute('outlineLevel', '$outline');
      }
      final double? ht = sheet.rowHeights[r];
      if (ht != null) {
        w.writeAttribute(
          'ht',
          sheet.authoredRowHeightAttribute(r) ??
              '${SmlWorksheet.rowHeightToExcel(ht)}',
        );
        if (!sheet.hasImportedAutomaticRowHeight(r)) {
          w.writeAttribute('customHeight', '1');
        }
      }
      final List<int> cols = row.cells.keys.toList()..sort();
      for (final int c in cols) {
        final SmlCell cell = row.cells[c]!;
        w.writeStartElement('c');
        w.writeAttribute('r', cell.ref.a1);
        if (richErrorIndexes[cell] case final metadata?) {
          w.writeAttribute('vm', '$metadata');
        }
        if (cell.styleIndex != 0 || cell.hasExplicitStyleIndex) {
          w.writeAttribute('s', '${cell.styleIndex}');
        }
        if (cell.formula != null) {
          if (cell.value is bool) {
            w.writeAttribute('t', 'b');
          } else if (cell.value is String ||
              (cell.value == null &&
                  (cell.type == SmlCellType.error ||
                      cell.type == SmlCellType.string))) {
            w.writeAttribute('t', cell.type == SmlCellType.error ? 'e' : 'str');
          }
          final shared = sharedFormulas[(c, r)];
          final formula = cell.formula!;
          final sourceArray = cell.importedSingleCellArray;
          final array =
              shared == null &&
                  sourceArray?.formula == formula &&
                  sourceArray?.address == cell.ref.a1
              ? sourceArray
              : null;
          final dynamicRange = shared == null ? dynamicArrayRange(cell) : null;
          final metadata = dynamicRange == null
              ? array?.metadataIndex
              : dynamicMetadataIndex;
          if (metadata != null) w.writeAttribute('cm', '$metadata');
          if (shared != null && shared.range == null) {
            w.writeEmptyElement(
              'f',
              attributes: {'t': 'shared', 'si': '${shared.index}'},
            );
          } else {
            w.writeStartElement('f');
            if (shared != null) {
              w.writeAttribute('t', 'shared');
              w.writeAttribute('si', '${shared.index}');
              w.writeAttribute('ref', shared.range!);
            } else if (dynamicRange != null || array != null) {
              w.writeAttribute('t', 'array');
              w.writeAttribute(
                'ref',
                dynamicRange == null
                    ? array!.range
                    : dynamicRange.isSingleCell
                    ? dynamicRange.start.a1
                    : '${dynamicRange.start.a1}:${dynamicRange.end.a1}',
              );
              final hasBlockedSpill = cell.blockedSpillSize != null;
              if ((array?.alwaysCalculateArray ??
                      (hasBlockedSpill ? true : null))
                  case final flag?) {
                w.writeAttribute('aca', flag ? '1' : '0');
              }
              if ((array?.calculate ?? (hasBlockedSpill ? true : null))
                  case final flag?) {
                w.writeAttribute('ca', flag ? '1' : '0');
              }
            }
            w.writeText(
              _storedFutureFormula(
                FormulaTables.forFile(formula, book, sheet, cell.ref),
              ),
            );
            w.writeEndElement();
          }
          final value = cell.value;
          if (value != null) {
            w.writeStartElement('v');
            if (value is String && value.trim() != value) {
              w.writeAttribute('xml:space', 'preserve');
            }
            w.writeText(switch (value) {
              '#CALC!' ||
              '#SPILL!' when cell.type == SmlCellType.error => '#VALUE!',
              bool() => value ? '1' : '0',
              String() when cell.type != SmlCellType.error =>
                encodeSpreadsheetString(value),
              _ => cell.asString,
            });
            w.writeEndElement();
          }
        } else if (cell.type == SmlCellType.error) {
          w.writeAttribute('t', 'e');
          w.writeStartElement('v');
          final error = cell.asString;
          w.writeText(
            error == '#CALC!' || error == '#SPILL!' ? '#VALUE!' : error,
          );
          w.writeEndElement();
        } else if (cell.spillAnchor != null && cell.value is String) {
          w.writeAttribute('t', 'str');
          w.writeStartElement('v');
          if (cell.asString.trim() != cell.asString) {
            w.writeAttribute('xml:space', 'preserve');
          }
          w.writeText(encodeSpreadsheetString(cell.asString));
          w.writeEndElement();
        } else if (cell.type == SmlCellType.string || cell.value is String) {
          w.writeAttribute('t', 's');
          w.writeStartElement('v');
          w.writeText('${sst.intern(cell.asString, rich: cell.richString)}');
          w.writeEndElement();
        } else if (cell.type == SmlCellType.boolean || cell.value is bool) {
          w.writeAttribute('t', 'b');
          w.writeStartElement('v');
          w.writeText(cell.value == true ? '1' : '0');
          w.writeEndElement();
        } else if (cell.value != null) {
          w.writeStartElement('v');
          w.writeText(cell.asString);
          w.writeEndElement();
        }
        w.writeEndElement();
      }
      w.writeEndElement();
    }
    w.writeEndElement();
    if (filter != null && !preserveFilter && !tableFilter) {
      w
        ..writeStartElement('autoFilter')
        ..writeAttribute(
          'ref',
          '${filter.range.start.a1}:${filter.range.end.a1}',
        );
      for (final (:column, :blank, :texts) in _filterColumns(
        sheet,
        filter,
        shown,
      )) {
        w
          ..writeStartElement('filterColumn')
          ..writeAttribute('colId', '$column')
          ..writeStartElement('filters');
        if (blank) w.writeAttribute('blank', '1');
        for (final value in texts) {
          w.writeEmptyElement('filter', attributes: {'val': value});
        }
        w
          ..writeEndElement()
          ..writeEndElement();
      }
      w.writeEndElement();
    }
    if (sheet.protection != null && sheet.protection!.enabled) {
      w.writeEmptyElement(
        'sheetProtection',
        attributes: <String, String>{
          ...sheet.protection!.nativeAttributes,
          'sheet': '1',
        },
      );
    }
    if (!preserveValidations && sheet.validations.isNotEmpty) {
      w.writeStartElement('dataValidations');
      w.writeAttribute('count', '${sheet.validations.length}');
      for (final SmlDataValidation rule in sheet.validations) {
        w.writeStartElement('dataValidation');
        w.writeAttribute('type', switch (rule.kind) {
          SmlValidationKind.list => 'list',
          SmlValidationKind.whole => 'whole',
          SmlValidationKind.decimal => 'decimal',
          SmlValidationKind.date => 'date',
          SmlValidationKind.textLength => 'textLength',
          SmlValidationKind.custom => 'custom',
          SmlValidationKind.time => 'time',
          SmlValidationKind.any => 'none',
        });
        w.writeAttribute(
          'sqref',
          '${rule.range.start.a1}:${rule.range.end.a1}',
        );
        w.writeAttribute('allowBlank', rule.allowBlank ? '1' : '0');
        if (rule.showInputMessage case final show?) {
          w.writeAttribute('showInputMessage', show ? '1' : '0');
        }
        if (rule.showErrorMessage case final show?) {
          w.writeAttribute('showErrorMessage', show ? '1' : '0');
        }
        if (rule.promptTitle.isNotEmpty) {
          w.writeAttribute('promptTitle', rule.promptTitle);
        }
        if (rule.prompt.isNotEmpty) {
          w.writeAttribute('prompt', rule.prompt);
        }
        if (rule.errorTitle.isNotEmpty) {
          w.writeAttribute('errorTitle', rule.errorTitle);
        }
        if (rule.error.isNotEmpty) {
          w.writeAttribute('error', rule.error);
        }
        if (rule.errorStyle != 'stop') {
          w.writeAttribute('errorStyle', rule.errorStyle);
        }
        if (rule.kind != SmlValidationKind.list) {
          w.writeAttribute('operator', switch (rule.operator) {
            SmlValidationOperator.between => 'between',
            SmlValidationOperator.notBetween => 'notBetween',
            SmlValidationOperator.equal => 'equal',
            SmlValidationOperator.notEqual => 'notEqual',
            SmlValidationOperator.greaterThan => 'greaterThan',
            SmlValidationOperator.lessThan => 'lessThan',
            SmlValidationOperator.greaterThanOrEqual => 'greaterThanOrEqual',
            SmlValidationOperator.lessThanOrEqual => 'lessThanOrEqual',
          });
        }
        final formula1 = rule.kind == SmlValidationKind.list
            ? _listValidationFormula(rule)
            : rule.formula1;
        if (formula1.isNotEmpty) {
          w.writeStartElement('formula1');
          w.writeText(formula1);
          w.writeEndElement();
        }
        if (rule.formula2.isNotEmpty) {
          w.writeStartElement('formula2');
          w.writeText(rule.formula2);
          w.writeEndElement();
        }
        w.writeEndElement();
      }
      w.writeEndElement();
    }
    if (!preserveConditional && sheet.conditionalFormats.isNotEmpty) {
      // Extended priorities belong to the preserved XML. Reserve them before
      // assigning priorities to editable rules that will be written here.
      final priorities = SmlConditionalResolver.effectivePriorities(
        sheet.paintedConditionalFormats.toList(),
      ).skip(sheet.importedExtendedConditionalFormats.length).toList();
      for (var i = 0; i < sheet.conditionalFormats.length; i++) {
        final rule = sheet.conditionalFormats[i];
        w.writeStartElement('conditionalFormatting');
        w.writeAttribute(
          'sqref',
          rule.ranges
              .map((area) => '${area.start.a1}:${area.end.a1}')
              .join(' '),
        );
        w.writeStartElement('cfRule');
        w.writeAttribute('priority', '${priorities[i]}');
        w.writeAttribute('stopIfTrue', rule.stopIfTrue ? '1' : '0');
        switch (rule.kind) {
          case SmlConditionalKind.contains:
          case SmlConditionalKind.beginsWith:
          case SmlConditionalKind.endsWith:
            w.writeAttribute(
              'type',
              rule.kind == SmlConditionalKind.contains
                  ? 'containsText'
                  : rule.kind == SmlConditionalKind.beginsWith
                  ? 'beginsWith'
                  : 'endsWith',
            );
            w.writeAttribute(
              'operator',
              rule.kind == SmlConditionalKind.contains
                  ? 'containsText'
                  : rule.kind == SmlConditionalKind.beginsWith
                  ? 'beginsWith'
                  : 'endsWith',
            );
            w.writeAttribute('text', rule.formula);
          case SmlConditionalKind.containsBlanks:
          case SmlConditionalKind.notContainsBlanks:
            w.writeAttribute('type', rule.kind.name);
          case SmlConditionalKind.expression:
            w.writeAttribute('type', 'expression');
          case SmlConditionalKind.colorScale:
            w.writeAttribute('type', 'colorScale');
          case SmlConditionalKind.dataBar:
            w.writeAttribute('type', 'dataBar');
          case SmlConditionalKind.iconSet:
            w.writeAttribute('type', 'iconSet');
          case SmlConditionalKind.timePeriod:
            w.writeAttribute('type', 'timePeriod');
            w.writeAttribute('timePeriod', rule.formula);
          case SmlConditionalKind.duplicate:
            w.writeAttribute('type', 'duplicateValues');
          case SmlConditionalKind.top:
          case SmlConditionalKind.topPercent:
            w.writeAttribute('type', 'top10');
            w.writeAttribute('rank', '${rule.rank}');
            if (rule.kind == SmlConditionalKind.topPercent) {
              w.writeAttribute('percent', '1');
            }
          case SmlConditionalKind.bottom:
          case SmlConditionalKind.bottomPercent:
            w.writeAttribute('type', 'top10');
            w.writeAttribute('bottom', '1');
            w.writeAttribute('rank', '${rule.rank}');
            if (rule.kind == SmlConditionalKind.bottomPercent) {
              w.writeAttribute('percent', '1');
            }
          case SmlConditionalKind.aboveAverage:
            w.writeAttribute('type', 'aboveAverage');
          case SmlConditionalKind.belowAverage:
            w.writeAttribute('type', 'aboveAverage');
            w.writeAttribute('aboveAverage', '0');
          default:
            w.writeAttribute('type', 'cellIs');
            w.writeAttribute('operator', switch (rule.kind) {
              SmlConditionalKind.greaterThan => 'greaterThan',
              SmlConditionalKind.greaterOrEqual => 'greaterThanOrEqual',
              SmlConditionalKind.lessThan => 'lessThan',
              SmlConditionalKind.lessOrEqual => 'lessThanOrEqual',
              SmlConditionalKind.equal => 'equal',
              SmlConditionalKind.notEqual => 'notEqual',
              SmlConditionalKind.between => 'between',
              SmlConditionalKind.notBetween => 'notBetween',
              SmlConditionalKind.contains ||
              SmlConditionalKind.beginsWith ||
              SmlConditionalKind.endsWith ||
              SmlConditionalKind.containsBlanks ||
              SmlConditionalKind.notContainsBlanks ||
              SmlConditionalKind.expression ||
              SmlConditionalKind.duplicate ||
              SmlConditionalKind.top ||
              SmlConditionalKind.bottom ||
              SmlConditionalKind.topPercent ||
              SmlConditionalKind.bottomPercent ||
              SmlConditionalKind.aboveAverage ||
              SmlConditionalKind.belowAverage ||
              SmlConditionalKind.colorScale ||
              SmlConditionalKind.dataBar ||
              SmlConditionalKind.iconSet ||
              SmlConditionalKind.timePeriod => throw StateError(
                'handled above',
              ),
            });
        }
        if (rule.kind == SmlConditionalKind.colorScale ||
            rule.kind == SmlConditionalKind.dataBar ||
            rule.kind == SmlConditionalKind.iconSet) {
          w.writeStartElement(
            rule.kind == SmlConditionalKind.dataBar
                ? 'dataBar'
                : rule.kind == SmlConditionalKind.iconSet
                ? 'iconSet'
                : 'colorScale',
          );
          if (rule.kind == SmlConditionalKind.iconSet) {
            w.writeAttribute('iconSet', rule.iconSetType);
          }
          for (final stop in rule.colorScaleStops) {
            w.writeEmptyElement(
              'cfvo',
              attributes: {
                'type': switch (stop.type) {
                  'minimum' || 'min' => 'min',
                  'maximum' || 'max' => 'max',
                  'percent' => 'percent',
                  'percentile' => 'percentile',
                  _ => 'num',
                },
                'val': '${stop.value}',
              },
            );
          }
          // SpreadsheetML groups thresholds before colors. Icon sets have no
          // color children, data bars have one, and scales have one per stop.
          final colors = switch (rule.kind) {
            SmlConditionalKind.dataBar => [rule.dataBarColor],
            SmlConditionalKind.colorScale => [
              for (final stop in rule.colorScaleStops) stop.colorRgb,
            ],
            _ => <String>[],
          };
          for (final color in colors) {
            w.writeEmptyElement('color', attributes: {'rgb': 'FF$color'});
          }
          w.writeEndElement();
        } else if (rule.dxfId case final dxfId?) {
          w.writeAttribute('dxfId', '$dxfId');
        }
        if (rule.isTextTest) {
          final predicate = rule.textTestFormula;
          if (predicate.isNotEmpty) {
            w.writeStartElement('formula');
            w.writeText(predicate);
            w.writeEndElement();
          }
        } else if (rule.kind != SmlConditionalKind.duplicate &&
            rule.kind != SmlConditionalKind.top &&
            rule.kind != SmlConditionalKind.bottom &&
            rule.kind != SmlConditionalKind.topPercent &&
            rule.kind != SmlConditionalKind.bottomPercent &&
            rule.kind != SmlConditionalKind.aboveAverage &&
            rule.kind != SmlConditionalKind.belowAverage &&
            rule.kind != SmlConditionalKind.colorScale &&
            rule.kind != SmlConditionalKind.dataBar &&
            rule.kind != SmlConditionalKind.iconSet &&
            rule.kind != SmlConditionalKind.timePeriod) {
          final formula = rule.isBlankTest
              ? rule.blankTestFormula
              : rule.formula;
          if (formula.isNotEmpty) {
            w.writeStartElement('formula');
            w.writeText(formula);
            w.writeEndElement();
          }
          if (rule.formula2.isNotEmpty) {
            w.writeStartElement('formula');
            w.writeText(rule.formula2);
            w.writeEndElement();
          }
        }
        w.writeEndElement();
        w.writeEndElement();
      }
    }
    if (sheet.merges.isNotEmpty) {
      w.writeStartElement('mergeCells');
      w.writeAttribute('count', '${sheet.merges.length}');
      for (final SmlMerge merge in sheet.merges) {
        w.writeEmptyElement(
          'mergeCell',
          attributes: <String, String>{'ref': merge.a1},
        );
      }
      w.writeEndElement();
    }
    _writePageSetup(w, sheet, printerSettingsId);
    final SmlHeaderFooter? hf = sheet.headerFooter;
    if (hf != null &&
        (!hf.isEmpty || !hf.scaleWithDocument || !hf.alignWithMargins)) {
      w.writeStartElement('headerFooter');
      if (!hf.scaleWithDocument) w.writeAttribute('scaleWithDoc', '0');
      if (!hf.alignWithMargins) w.writeAttribute('alignWithMargins', '0');
      final String oddHeader = <String>[
        if (hf.headerLeft.isNotEmpty) '&L${hf.headerLeft}',
        if (hf.headerCenter.isNotEmpty) '&C${hf.headerCenter}',
        if (hf.headerRight.isNotEmpty) '&R${hf.headerRight}',
      ].join();
      final String oddFooter = <String>[
        if (hf.footerLeft.isNotEmpty) '&L${hf.footerLeft}',
        if (hf.footerCenter.isNotEmpty) '&C${hf.footerCenter}',
        if (hf.footerRight.isNotEmpty) '&R${hf.footerRight}',
      ].join();
      if (oddHeader.isNotEmpty) {
        _writeHeaderFooterText(w, 'oddHeader', oddHeader);
      }
      if (oddFooter.isNotEmpty) {
        _writeHeaderFooterText(w, 'oddFooter', oddFooter);
      }
      w.writeEndElement();
    }
    // Breaks that the XML of a sheet from a file already has are kept there.
    void breaks(String name, Iterable<int> places, int max) {
      if (places.isEmpty) return;
      w
        ..writeStartElement(name)
        ..writeAttribute('count', '${places.length}')
        ..writeAttribute('manualBreakCount', '${places.length}');
      for (final place in places.toList()..sort()) {
        w.writeEmptyElement(
          'brk',
          attributes: {'id': '$place', 'max': '$max', 'man': '1'},
        );
      }
      w.writeEndElement();
    }

    breaks(
      'rowBreaks',
      sheet.importedRowPageBreaks,
      SmlWorksheet.excelColumnCount - 1,
    );
    breaks(
      'colBreaks',
      sheet.importedColumnPageBreaks,
      SmlWorksheet.excelRowCount - 1,
    );
    if (drawingId != null && !preserveOpaqueDrawing) {
      w.writeEmptyElement(
        'drawing',
        attributes: <String, String>{'r:id': drawingId},
      );
    }
    if (tableIds != null && tableIds.isNotEmpty) {
      w
        ..writeStartElement('tableParts')
        ..writeAttribute('count', '${tableIds.length}');
      for (final id in tableIds) {
        w.writeEmptyElement('tablePart', attributes: {'r:id': id});
      }
      w.writeEndElement();
    }
    w.writeEndElement();
    final updateWorksheet =
        sourceXml != null ||
        sheet.sparklines.isNotEmpty ||
        sheet.allCells.any((cell) => cell.hyperlink?.isNotEmpty == true);
    return _preserveSheetParts(
      sourceXml,
      w.toXml(),
      {
        'sheetViews',
        'cols',
        'sheetData',
        'sheetProtection',
        if (!preserveFilter || tableFilter) 'autoFilter',
        if (!preserveConditional) 'conditionalFormatting',
        if (!preserveValidations) 'dataValidations',
        'mergeCells',
        if (sheet.pageSetup != null) 'printOptions',
        if (sheet.pageSetup != null) 'pageMargins',
        if (sheet.pageSetup != null) 'pageSetup',
        'headerFooter',
        if (!preserveOpaqueDrawing) 'drawing',
        if (tableIds != null) 'tableParts',
      },
      _worksheetOrder,
      update: updateWorksheet
          ? (root) {
              _updateSheetProperties(root, sheet);
              if (!filterMode) {
                final properties = root.firstChild(
                  'sheetPr',
                  namespaceUri: OfficeNamespaces.x,
                );
                if (properties != null &&
                    SheetDeserializer._readBoolean(
                      properties.getAttribute('filterMode'),
                    )) {
                  properties.removeAttribute('filterMode');
                }
              }
              if (sheet.replacesExtendedValidations) {
                _removeExtendedValidations(root);
              }
              _updateSparklines(root, sheet);
              _updateWorksheetHyperlinks(
                root,
                sheet,
                package.relationshipsFor(sheetUri),
              );
            }
          : null,
    );
  }

  /// Puts the color of the tab and whether to fit the pages into the
  /// properties of a sheet from a file, which have more than that.
  static void _updateSheetProperties(XmlElement root, SmlWorksheet sheet) {
    final properties = root.firstChild(
      'sheetPr',
      namespaceUri: OfficeNamespaces.x,
    );
    if (properties == null) return;
    XmlElement child(String name) => XmlElement(
      localName: name,
      prefix: root.prefix,
      namespaceUri: root.namespaceUri,
    )..parent = properties;
    if (sheet.tabColorRgb != sheet.importedTabColorRgb) {
      properties.children.removeWhere(
        (node) => node is XmlElement && node.localName == 'tabColor',
      );
      if (sheet.tabColorRgb case final color?) {
        properties.children.insert(
          0,
          child('tabColor')..setAttribute('rgb', 'FF$color'),
        );
      }
    }
    final setup = sheet.pageSetup;
    var fit = properties.firstChild('pageSetUpPr');
    if (setup == null ||
        setup.fitToPage ==
            SheetDeserializer._readBoolean(fit?.getAttribute('fitToPage'))) {
      return;
    }
    if (fit == null) properties.children.add(fit = child('pageSetUpPr'));
    setup.fitToPage
        ? fit.setAttribute('fitToPage', '1')
        : fit.removeAttribute('fitToPage');
  }

  static void _removeExtendedValidations(XmlElement root) {
    final list = root.firstChild('extLst');
    if (list == null) return;
    for (final extension in list.childElements.toList()) {
      final rules = extension.firstChild(
        'dataValidations',
        namespaceUri: OfficeNamespaces.x14,
      );
      if (rules == null) continue;
      extension.children.remove(rules);
      if (extension.childElements.isEmpty) list.children.remove(extension);
    }
    if (list.childElements.isEmpty) root.children.remove(list);
  }

  static void _writeHeaderFooterText(XmlWriter w, String name, String text) {
    w.writeStartElement(name);
    // Excel otherwise removes trailing blank lines, moving the footer up or
    // down relative to the bottom margin.
    if (text.trim() != text) w.writeAttribute('xml:space', 'preserve');
    w.writeText(text);
    w.writeEndElement();
  }

  static void _writePageSetup(
    XmlWriter w,
    SmlWorksheet sheet,
    String? printerSettingsId,
  ) {
    final setup = sheet.pageSetup;
    if (setup == null) return;
    if (setup.printGridlines ||
        setup.printHeadings ||
        setup.centerHorizontally ||
        setup.centerVertically) {
      w.writeEmptyElement(
        'printOptions',
        attributes: <String, String>{
          if (setup.printGridlines) 'gridLines': '1',
          if (setup.printHeadings) 'headings': '1',
          if (setup.centerHorizontally) 'horizontalCentered': '1',
          if (setup.centerVertically) 'verticalCentered': '1',
        },
      );
    }
    w.writeEmptyElement(
      'pageMargins',
      attributes: <String, String>{
        'left': '${setup.marginLeftIn}',
        'right': '${setup.marginRightIn}',
        'top': '${setup.marginTopIn}',
        'bottom': '${setup.marginBottomIn}',
        'header': '${setup.headerMarginIn}',
        'footer': '${setup.footerMarginIn}',
      },
    );
    final optionalSettings = <String, String>{
      for (final name in _printerPreferences)
        name: ?setup.importedPrinterPreferences[name],
      if (setup.printAcrossThenDown) 'pageOrder': 'overThenDown',
      if (setup.useFirstPageNumber && setup.firstPageNumber != null)
        'useFirstPageNumber': '1',
      if (setup.useFirstPageNumber && setup.firstPageNumber != null)
        'firstPageNumber': '${setup.firstPageNumber}',
      if (setup.blackAndWhite) 'blackAndWhite': '1',
      if (setup.draft) 'draft': '1',
      if (setup.importedHorizontalDpi case final dpi?) 'horizontalDpi': '$dpi',
      if (setup.importedVerticalDpi case final dpi?) 'verticalDpi': '$dpi',
      'r:id': ?printerSettingsId,
    };
    if (setup.importedWithoutPageSetup &&
        setup.paperSize == 9 &&
        setup.orientation == SmlPageOrientation.portrait &&
        setup.scale == 100 &&
        setup.fitToWidth == 1 &&
        setup.fitToHeight == 1 &&
        optionalSettings.isEmpty) {
      return;
    }
    final importedScale = setup.importedPrintScalingAttributes;
    bool writeScaling(String name, int value, int defaultValue) =>
        importedScale == null ||
        importedScale.contains(name) ||
        value != defaultValue;
    w.writeEmptyElement(
      'pageSetup',
      attributes: <String, String>{
        if (!setup.importedWithoutPaperSize || setup.paperSize != 9)
          'paperSize': '${setup.paperSize}',
        'orientation': setup.orientation == SmlPageOrientation.landscape
            ? 'landscape'
            : 'portrait',
        if (writeScaling('scale', setup.scale, 100)) 'scale': '${setup.scale}',
        if (writeScaling('fitToWidth', setup.fitToWidth, 1))
          'fitToWidth': '${setup.fitToWidth}',
        if (writeScaling('fitToHeight', setup.fitToHeight, 1))
          'fitToHeight': '${setup.fitToHeight}',
        ...optionalSettings,
      },
    );
  }

  static Map<(int, int), ({int index, String? range})> _sharedFormulasForSave(
    SmlWorksheet sheet,
  ) {
    final result = <(int, int), ({int index, String? range})>{};
    // Keep the source master only while its formula still agrees with the
    // original. An edited follower can override the shared range on its own.
    for (final group in sheet.importedSharedFormulas.entries) {
      final info = group.value;
      final range = info.range;
      final anchor = range.start;
      final anchorKey = (anchor.col, anchor.row);
      final master = info.members[anchorKey];
      if (master == null || sheet.cellOrNull(anchor)?.formula != master) {
        continue;
      }
      var hasFollower = false;
      for (final member in info.members.entries) {
        final (col, row) = member.key;
        if (member.key == anchorKey) continue;
        if (sheet.rows[row]?.cells[col]?.formula == member.value) {
          result[member.key] = (index: group.key, range: null);
          hasFollower = true;
        }
      }
      if (hasFollower) {
        result[anchorKey] = (
          index: group.key,
          range: '${range.start.a1}:${range.end.a1}',
        );
      }
    }
    return result;
  }

  static void _writeSheetFormat(
    XmlWriter w,
    SmlWorksheet sheet,
    String? sourceXml,
  ) {
    final width = sheet.nativeDefaultColumnWidth;
    final base = sheet.nativeBaseColumnWidth;
    if (width == null &&
        base == null &&
        sheet.importedDefaultRowHeightPx == null) {
      return;
    }
    // Existing native XML can contain additional sheet defaults that are not
    // modeled here. Leave that complete element to _preserveSheetParts.
    if (sourceXml != null &&
        sourceXml.trim().isNotEmpty &&
        XmlDocument.parse(sourceXml).root?.firstChild('sheetFormatPr') !=
            null) {
      return;
    }
    w.writeEmptyElement(
      'sheetFormatPr',
      attributes: <String, String>{
        'defaultRowHeight': '${sheet.effectiveDefaultRowHeightPx * 72 / 96}',
        if (sheet.importedDefaultRowHeightIsCustom) 'customHeight': '1',
        if (width != null) 'defaultColWidth': '$width',
        if (base != null) 'baseColWidth': '$base',
      },
    );
  }

  static void _writeSheetViews(XmlWriter w, SmlWorksheet sheet) {
    if (!sheet.hasImportedWorksheetView &&
        !sheet.rightToLeft &&
        sheet.freezeRows <= 0 &&
        sheet.freezeCols <= 0 &&
        sheet.viewZoomPercent == null &&
        sheet.viewNormalZoomPercent == null &&
        sheet.viewPageLayoutZoomPercent == null &&
        sheet.viewPageBreakPreviewZoomPercent == null &&
        sheet.viewTopLeft == null &&
        sheet.viewSelection == null &&
        sheet.importedViewSelection == null &&
        sheet.viewTabSelected == null &&
        sheet.viewShowGridlines == null &&
        sheet.viewDefaultGridColor == null) {
      return;
    }
    w.writeStartElement('sheetViews');
    w.writeStartElement('sheetView');
    w.writeAttribute('workbookViewId', '0');
    if (sheet.viewTabSelected case final selected?) {
      w.writeAttribute('tabSelected', selected ? '1' : '0');
    }
    if (sheet.viewShowGridlines case final show?) {
      w.writeAttribute('showGridLines', show ? '1' : '0');
    }
    if (sheet.viewDefaultGridColor case final useDefault?) {
      w.writeAttribute('defaultGridColor', useDefault ? '1' : '0');
    }
    if (sheet.viewZoomPercent case final zoom?) {
      w.writeAttribute('zoomScale', '$zoom');
    }
    if (sheet.viewNormalZoomPercent case final zoom?) {
      w.writeAttribute('zoomScaleNormal', '$zoom');
    }
    if (sheet.viewPageLayoutZoomPercent case final zoom?) {
      w.writeAttribute('zoomScalePageLayoutView', '$zoom');
    }
    if (sheet.viewPageBreakPreviewZoomPercent case final zoom?) {
      w.writeAttribute('zoomScaleSheetLayoutView', '$zoom');
    }
    if (sheet.viewTopLeft case final topLeft?) {
      w.writeAttribute('topLeftCell', topLeft.a1);
    }
    if (sheet.rightToLeft) {
      w.writeAttribute('rightToLeft', '1');
    }
    final frozenRows = sheet.freezeRows > 0;
    final frozenCols = sheet.freezeCols > 0;
    final selection = sheet.viewSelection;
    final active = selection?.a1;
    final imported = sheet.importedViewSelection;
    final sameSelection = imported?.activeCell == active;
    String? activePane;
    if (frozenRows || frozenCols) {
      final panes = {
        'topLeft',
        if (frozenCols) 'topRight',
        if (frozenRows) 'bottomLeft',
        if (frozenRows && frozenCols) 'bottomRight',
      };
      final originalPane = sheet.importedViewActivePane;
      final inLowerPane =
          frozenRows &&
          (selection?.row ?? sheet.freezeRows) >= sheet.freezeRows;
      final inRightPane =
          frozenCols &&
          (selection?.col ?? sheet.freezeCols) >= sheet.freezeCols;
      activePane = selection == null && panes.contains(originalPane)
          ? originalPane!
          : switch ((inLowerPane, inRightPane)) {
              (true, true) => 'bottomRight',
              (true, false) => 'bottomLeft',
              (false, true) => 'topRight',
              (false, false) => 'topLeft',
            };
      w.writeEmptyElement(
        'pane',
        attributes: {
          if (frozenCols) 'xSplit': '${sheet.freezeCols}',
          if (frozenRows) 'ySplit': '${sheet.freezeRows}',
          'topLeftCell':
              (sheet.frozenPaneTopLeft ??
                      SmlCellRef(sheet.freezeCols, sheet.freezeRows))
                  .a1,
          'activePane': activePane,
          'state': 'frozen',
        },
      );
      for (final pane in panes) {
        if (pane == activePane) continue;
        final previous = sheet.importedPaneSelections[pane];
        if (previous != null) _writeViewSelection(w, previous, pane: pane);
      }
    }
    if (imported != null && sameSelection) {
      _writeViewSelection(w, imported, pane: activePane);
    } else if (active != null) {
      _writeViewSelection(w, (
        activeCell: active,
        activeRangeIndex: null,
        rangeReferences: active,
      ), pane: activePane);
    }
    w.writeEndElement();
    w.writeEndElement();
  }

  static void _writeViewSelection(
    XmlWriter w,
    SmlViewSelection selection, {
    required String? pane,
  }) {
    w.writeEmptyElement(
      'selection',
      attributes: {
        'pane': ?pane,
        'activeCell': ?selection.activeCell,
        'activeCellId': ?selection.activeRangeIndex,
        'sqref': ?selection.rangeReferences,
      },
    );
  }

  static void _writeCols(XmlWriter w, SmlWorksheet sheet) {
    if (sheet.columnWidths.isEmpty && sheet.columnProperties.isEmpty) {
      return;
    }
    final List<int> keys = <int>{
      ...sheet.columnWidths.keys,
      ...sheet.columnProperties.keys,
    }.toList()..sort();
    double? widthAt(int col) => sheet.columnWidths.containsKey(col)
        ? sheet.exportColumnWidth(col)
        : null;
    bool sameProperties(Map<String, String> a, Map<String, String> b) =>
        a.length == b.length &&
        a.entries.every((entry) => b[entry.key] == entry.value);
    w.writeStartElement('cols');
    var i = 0;
    while (i < keys.length) {
      final int start = keys[i];
      final double? width = widthAt(start);
      final properties = sheet.exportColumnProperties(start);
      var end = start;
      while (i + 1 < keys.length &&
          keys[i + 1] == end + 1 &&
          widthAt(keys[i + 1]) == width &&
          sameProperties(
            properties,
            sheet.exportColumnProperties(keys[i + 1]),
          )) {
        i++;
        end = keys[i];
      }
      w.writeStartElement('col');
      w.writeAttribute('min', '${start + 1}');
      w.writeAttribute('max', '${end + 1}');
      if (width != null) w.writeAttribute('width', '$width');
      for (final entry in properties.entries) {
        if (!<String>{'min', 'max', 'width'}.contains(entry.key)) {
          w.writeAttribute(entry.key, entry.value);
        }
      }
      w.writeEndElement();
      i++;
    }
    w.writeEndElement();
  }
}
