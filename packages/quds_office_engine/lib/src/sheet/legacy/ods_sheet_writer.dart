import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../odf/odf_text.dart';
import '../../opc/zip/zip_writer.dart';
import '../../visual/office_media.dart';
import '../../xml/xml_writer.dart';
import '../formula/formula_array_marks.dart';
import '../formula/formula_ast.dart' show FormulaErrorValue;
import '../formula/formula_tables.dart';
import '../model/sml_analysis.dart';
import '../model/sml_table_formats.dart';
import '../model/sml_workbook.dart';
import '../serial/sheet_shapes.dart';
import 'ods_cell_style.dart';
import 'ods_charts.dart';
import 'ods_formula.dart';
import 'ods_number_format.dart';
import 'ods_pivots.dart';
import 'ods_shape_writer.dart';

/// Bounded ODS writer for the shared spreadsheet model.
///
/// This is an export path, not an in-place ODF editor. It writes supported
/// values, formulas, styles, merges, geometry, comments, hyperlinks and
/// worksheet state; unmodeled extension content is not invented.
abstract final class OdsSheetWriter {
  static const String _mime = 'application/vnd.oasis.opendocument.spreadsheet';

  /// Serializes [book] as a new ODS package.
  static Uint8List writeBytes(SmlWorkbook book) {
    final layout = _OdsLayout(book);
    final content = _contentXml(book, layout);
    final styles = _stylesXml(book, layout);
    final manifest = _manifestXml(
      layout.media.keys.toList(),
      layout.objects.keys.toList(),
    );
    final meta = _metaXml();

    final zip = ZipWriter();
    zip.addFile('mimetype', utf8.encode(_mime), store: true);
    zip.addFile('META-INF/manifest.xml', utf8.encode(manifest));
    zip.addFile('content.xml', utf8.encode(content));
    zip.addFile('styles.xml', utf8.encode(styles));
    zip.addFile('meta.xml', utf8.encode(meta));
    zip.addFile('settings.xml', utf8.encode(_settingsXml(book)));
    for (final entry in layout.media.entries) {
      zip.addFile(entry.key, entry.value);
    }
    for (final entry in layout.objects.entries) {
      zip.addFile('${entry.key}/content.xml', utf8.encode(entry.value));
    }
    return zip.close();
  }

  static String _manifestXml(List<String> media, List<String> objects) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement(
      'manifest',
      prefix: 'manifest',
      namespaceUri: 'urn:oasis:names:tc:opendocument:xmlns:manifest:1.0',
    );
    w.writeAttribute('manifest:version', '1.3');
    void entry(String path, String type) {
      w.writeEmptyElement(
        'file-entry',
        prefix: 'manifest',
        attributes: {'manifest:full-path': path, 'manifest:media-type': type},
      );
    }

    entry('/', _mime);
    entry('content.xml', 'text/xml');
    entry('styles.xml', 'text/xml');
    entry('meta.xml', 'text/xml');
    entry('settings.xml', 'text/xml');
    for (final path in media) {
      entry(path, _mediaType(path));
    }
    for (final path in objects) {
      entry('$path/', OdsCharts.mime);
      entry('$path/content.xml', 'text/xml');
    }
    w.writeEndElement();
    return w.toXml();
  }

  static String _metaXml() {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('document-meta', prefix: 'office');
    w.writeNamespace(
      'office',
      'urn:oasis:names:tc:opendocument:xmlns:office:1.0',
    );
    w.writeNamespace('meta', 'urn:oasis:names:tc:opendocument:xmlns:meta:1.0');
    w.writeNamespace('dc', 'http://purl.org/dc/elements/1.1/');
    w.writeAttribute('office:version', '1.3');
    w.writeStartElement('meta', prefix: 'office');
    w.writeStartElement('generator', prefix: 'meta');
    w.writeText('CrispOffice');
    w.writeEndElement();
    w.writeEndElement();
    w.writeEndElement();
    return w.toXml();
  }

  /// Frozen rows and columns and the grid, which belong to the view.
  static String _settingsXml(SmlWorkbook book) {
    String item(String name, String type, Object value) =>
        '<config:config-item config:name="$name" config:type="$type">$value'
        '</config:config-item>';
    final tables = StringBuffer();
    for (final sheet in book.sheets) {
      final cols = sheet.freezeCols;
      final rows = sheet.freezeRows;
      final zoom = sheet.viewZoomPercent;
      tables.write(
        '<config:config-item-map-entry config:name="${_escapeAttr(sheet.name)}">',
      );
      if (cols > 0 || rows > 0) {
        final topLeft = sheet.frozenPaneTopLeft;
        tables
          ..write(item('HorizontalSplitMode', 'short', cols > 0 ? 2 : 0))
          ..write(item('VerticalSplitMode', 'short', rows > 0 ? 2 : 0))
          ..write(item('HorizontalSplitPosition', 'int', cols))
          ..write(item('VerticalSplitPosition', 'int', rows))
          ..write(
            item(
              'ActiveSplitRange',
              'short',
              cols == 0
                  ? 2
                  : rows == 0
                  ? 1
                  : 3,
            ),
          )
          ..write(item('PositionLeft', 'int', 0))
          ..write(item('PositionRight', 'int', topLeft?.col ?? cols))
          ..write(item('PositionTop', 'int', 0))
          ..write(item('PositionBottom', 'int', topLeft?.row ?? rows));
      }
      if (zoom != null && zoom > 0) {
        tables
          ..write(item('ZoomType', 'short', 0))
          ..write(item('ZoomValue', 'int', zoom));
      }
      tables
        ..write(item('ShowGrid', 'boolean', sheet.viewShowGridlines ?? true))
        ..write('</config:config-item-map-entry>');
    }
    final active = book.sheets.where((sheet) => sheet.viewTabSelected ?? false);
    return '<?xml version="1.0" encoding="UTF-8"?>'
        '<office:document-settings '
        'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
        'xmlns:config="urn:oasis:names:tc:opendocument:xmlns:config:1.0" '
        'xmlns:ooo="http://openoffice.org/2004/office" office:version="1.3">'
        '<office:settings><config:config-item-set config:name="ooo:view-settings">'
        '<config:config-item-map-indexed config:name="Views">'
        '<config:config-item-map-entry>'
        '${item('ViewId', 'string', 'view1')}'
        '<config:config-item-map-named config:name="Tables">$tables'
        '</config:config-item-map-named>'
        '${active.isEmpty ? '' : item('ActiveTable', 'string', _escapeAttr(active.first.name))}'
        '</config:config-item-map-entry></config:config-item-map-indexed>'
        '</config:config-item-set></office:settings>'
        '</office:document-settings>';
  }

  static String _stylesXml(SmlWorkbook book, _OdsLayout layout) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('document-styles', prefix: 'office');
    w.writeNamespace(
      'office',
      'urn:oasis:names:tc:opendocument:xmlns:office:1.0',
    );
    w.writeNamespace(
      'style',
      'urn:oasis:names:tc:opendocument:xmlns:style:1.0',
    );
    w.writeNamespace('text', 'urn:oasis:names:tc:opendocument:xmlns:text:1.0');
    w.writeNamespace(
      'table',
      'urn:oasis:names:tc:opendocument:xmlns:table:1.0',
    );
    w.writeNamespace(
      'fo',
      'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0',
    );
    w.writeNamespace(
      'number',
      'urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0',
    );
    w.writeNamespace(
      'draw',
      'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0',
    );
    w.writeNamespace(
      'svg',
      'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0',
    );
    w.writeNamespace(
      'loext',
      'urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0',
    );
    w.writeAttribute('office:version', '1.3');
    w.writeStartElement('styles', prefix: 'office');
    layout.shapes.definitions.forEach(w.writeRaw);
    w.writeStartElement('default-style', prefix: 'style');
    w.writeAttribute('style:family', 'table-cell');
    w.writeStartElement('text-properties', prefix: 'style');
    final normal = book.styles?.normalFont;
    for (final (property, suffix) in const [
      ('fo:', ''),
      ('style:', '-asian'),
      ('style:', '-complex'),
    ]) {
      w.writeAttribute(
        '${property}font-family$suffix',
        normal?.family ?? 'Calibri',
      );
      w.writeAttribute(
        '${property}font-size$suffix',
        '${normal?.sizePoints ?? 11}pt',
      );
    }
    w.writeEndElement();
    w.writeEndElement();
    w.writeEmptyElement(
      'style',
      prefix: 'style',
      attributes: {'style:name': 'Default', 'style:family': 'table-cell'},
    );
    layout.writeConditionalStyles(w);
    if (layout.images.isNotEmpty) {
      // Without this, frames get the outline of new shapes.
      w.writeRaw(
        '<style:style style:name="grObject" style:family="graphic">'
        '<style:graphic-properties draw:stroke="none" draw:fill="none"/>'
        '</style:style>',
      );
    }
    w.writeEndElement();
    w.writeStartElement('automatic-styles', prefix: 'office');
    layout.writePageLayouts(w);
    w.writeEndElement();

    w.writeStartElement('master-styles', prefix: 'office');
    layout.writeMasterPages(w);
    w.writeEndElement();
    w.writeEndElement();
    return w.toXml();
  }

  static String _contentXml(SmlWorkbook book, _OdsLayout layout) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('document-content', prefix: 'office');
    const namespaces = {
      'office': 'urn:oasis:names:tc:opendocument:xmlns:office:1.0',
      'table': 'urn:oasis:names:tc:opendocument:xmlns:table:1.0',
      'text': 'urn:oasis:names:tc:opendocument:xmlns:text:1.0',
      'style': 'urn:oasis:names:tc:opendocument:xmlns:style:1.0',
      'fo': 'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0',
      'number': 'urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0',
      'draw': 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0',
      'svg': 'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0',
      'xlink': 'http://www.w3.org/1999/xlink',
      'of': 'urn:oasis:names:tc:opendocument:xmlns:of:1.2',
      'dc': 'http://purl.org/dc/elements/1.1/',
      'loext':
          'urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0',
      'calcext':
          'urn:org:documentfoundation:names:experimental:calc:xmlns:calcext:1.0',
      'tableooo': OdsPivots.tableExtension,
    };
    for (final entry in namespaces.entries) {
      w.writeNamespace(entry.key, entry.value);
    }
    w.writeAttribute('office:version', '1.3');
    w.writeStartElement('automatic-styles', prefix: 'office');
    layout.writeNumberStyles(w);
    layout.writeColumnStyles(w);
    layout.writeRowStyles(w);
    layout.writeCellStyles(w);
    layout.shapes.styles.forEach(w.writeRaw);
    w.writeEndElement();
    w.writeStartElement('body', prefix: 'office');
    w.writeStartElement('spreadsheet', prefix: 'office');
    if (book.locksStructure) {
      w.writeAttribute('table:structure-protected', 'true');
    }
    if (book.uses1904Dates) {
      w.writeRaw(
        '<table:calculation-settings>'
        '<table:null-date table:date-value="1904-01-01"/>'
        '</table:calculation-settings>',
      );
    }
    final allValidations = [
      for (final definitions in layout.validationXml) ...definitions,
    ];
    if (allValidations.isNotEmpty) {
      w.writeStartElement('content-validations', prefix: 'table');
      for (final definition in allValidations) {
        w.writeRaw(definition);
      }
      w.writeEndElement();
    }
    for (var index = 0; index < book.sheets.length; index++) {
      _writeSheet(w, book, book.sheets[index], index, layout);
    }
    _writeOtherCells(w, book);
    final globals = <String>[];
    for (final name in book.namedRanges) {
      if (name.localSheetId == null) {
        globals.add(
          '<table:named-range table:name="${_escapeAttr(name.name)}" '
          'table:cell-range-address="${_rangeAddress(name.sheetName, name.range)}" '
          'table:base-cell-address="${_baseAddress(name.sheetName)}"/>',
        );
      }
    }
    for (final name in book.formulaNames) {
      if (name.localSheetId == null && !name.name.startsWith('_xlnm.')) {
        globals.add(
          '<table:named-expression table:name="${_escapeAttr(name.name)}" '
          'table:expression="${_escapeAttr(_dropOf(_toOpenFormula(name.formula, book)))}"/>',
        );
      }
    }
    if (globals.isNotEmpty) {
      w.writeStartElement('named-expressions', prefix: 'table');
      for (final name in globals) {
        w.writeRaw(name);
      }
      w.writeEndElement();
    }
    final filters = [
      for (final sheet in book.sheets)
        for (final filter in sheet.filters) (sheet, filter),
    ];
    if (filters.isNotEmpty) {
      w.writeStartElement('database-ranges', prefix: 'table');
      final tabs = <SmlWorksheet>{};
      for (final (index, (sheet, filter)) in filters.indexed) {
        // Each sheet can have one filter without a name.
        final name = tabs.add(sheet) ? '__Anonymous_Sheet_DB__' : 'Filter_';
        _writeFilter(w, book, sheet, filter, '$name$index');
      }
      w.writeEndElement();
    }
    OdsPivots.write(w, book);
    w.writeEndElement();
    w.writeEndElement();
    w.writeEndElement();
    return w.toXml();
  }

  static void _writeFilter(
    XmlWriter w,
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlAutoFilter filter,
    String name,
  ) {
    final range = filter.range;
    w.writeStartElement('database-range', prefix: 'table');
    w.writeAttribute('table:name', name);
    w.writeAttribute(
      'table:target-range-address',
      '${_plainSheet(sheet.name)}.${range.start.a1}:'
          '${_plainSheet(sheet.name)}.${range.end.a1}',
    );
    w.writeAttribute('table:display-filter-buttons', 'true');
    final conditions = <String>[];
    for (var field = 0; field <= range.maxCol - range.minCol; field++) {
      if (!filter.filters(field)) continue;
      // LibreOffice takes the values as shown and '' for blank cells, and drops
      // a filter that has choices within those of a column.
      final values = [
        for (final text in filter.visibleTexts(sheet, field, book.shownText))
          _escapeAttr(text),
        if (!filter.hiddenIn(sheet, field).contains('')) '',
      ];
      conditions.add(
        '<table:filter-condition table:field-number="$field" '
        'table:operator="=" table:value="${values.firstOrNull ?? ''}">'
        '${[for (final value in values) '<table:filter-set-item table:value="$value"/>'].join()}'
        '</table:filter-condition>',
      );
    }
    if (conditions.isNotEmpty) {
      w.writeRaw(
        '<table:filter><table:filter-and>${conditions.join()}'
        '</table:filter-and></table:filter>',
      );
    }
    w.writeEndElement();
  }

  /// What a protected sheet allows. The password is written if its hash is one
  /// that ODS files can have.
  static void _writeProtection(XmlWriter w, SmlSheetProtection protection) {
    w.writeAttribute('table:protected', 'true');
    final native = protection.nativeAttributes;
    final key = protection.password.isNotEmpty
        ? base64.encode(
            sha1.convert([
              for (final unit in protection.password.codeUnits) ...[
                unit & 0xFF,
                unit >> 8,
              ],
            ]).bytes,
          )
        : native['algorithmName'] == 'SHA-1' &&
              (native['saltValue'] ?? '').isEmpty &&
              (int.tryParse(native['spinCount'] ?? '') ?? 0) == 0
        ? native['hashValue']
        : null;
    if (key != null) {
      w.writeAttribute('table:protection-key', key);
      w.writeAttribute(
        'table:protection-key-digest-algorithm',
        'http://www.w3.org/2000/09/xmldsig#sha1',
      );
    }
    w.writeEmptyElement(
      'table-protection',
      prefix: 'loext',
      attributes: {
        for (final (name, own) in OdsCellStyle.selections)
          'loext:$name':
              '${!const {'1', 'true'}.contains(native[own]) && (own != 'selectLockedCells' || protection.allowSelectLocked)}',
        for (final (name, own) in OdsCellStyle.permissions)
          'loext:$name': '${protection.allows(own)}',
      },
    );
  }

  static void _writeColumns(
    XmlWriter w,
    SmlWorksheet sheet,
    _OdsLayout layout,
    int last,
  ) {
    final titles = sheet.printTitleCols;
    var open = 0;
    var heading = false;
    void place(int level, {required bool header}) {
      if (level == open && header == heading) return;
      if (heading) w.writeEndElement();
      for (; open > level; open--) {
        w.writeEndElement();
      }
      for (; open < level; open++) {
        w.writeStartElement('table-column-group', prefix: 'table');
      }
      if (header) w.writeStartElement('table-header-columns', prefix: 'table');
      heading = header;
    }

    (String, bool, int, bool) look(int col) => (
      layout.columnStyle(sheet.columnWidth(col)),
      sheet.isColumnHidden(col),
      int.tryParse(sheet.columnProperties[col]?['outlineLevel'] ?? '') ?? 0,
      titles != null && col >= titles.minCol && col <= titles.maxCol,
    );
    for (var col = 0; col <= last;) {
      final current = look(col);
      var end = col + 1;
      while (end <= last && look(end) == current) {
        end++;
      }
      final (style, hidden, level, header) = current;
      place(level, header: header);
      w.writeEmptyElement(
        'table-column',
        prefix: 'table',
        attributes: {
          'table:style-name': style,
          if (hidden) 'table:visibility': 'collapse',
          if (end - col > 1) 'table:number-columns-repeated': '${end - col}',
          'table:default-cell-style-name': 'Default',
        },
      );
      col = end;
    }
    place(0, header: false);
    if (last < SmlWorksheet.excelColumnCount - 1) {
      w.writeEmptyElement(
        'table-column',
        prefix: 'table',
        attributes: {
          'table:style-name': layout.columnStyle(
            sheet.effectiveDefaultColumnWidthPx,
          ),
          'table:number-columns-repeated':
              '${SmlWorksheet.excelColumnCount - 1 - last}',
          'table:default-cell-style-name': 'Default',
        },
      );
    }
  }

  /// The values that [book] keeps of the cells of other files, each sheet in a
  /// table whose name is that of its file.
  static void _writeOtherCells(XmlWriter w, SmlWorkbook book) {
    final values = <(int, String), Map<int, Map<int, Object>>>{};
    for (final MapEntry(key: (number, sheet, address), :value)
        in book.externalCellValues.entries) {
      final ref = SmlCellRef.parse(address);
      ((values[(number, sheet)] ??= {})[ref.row] ??= {})[ref.col] = value;
    }
    for (final (index, other) in book.externalBooks.indexed) {
      if (other.target.isEmpty) continue;
      final target = other.address == other.target
          ? other.target
          // The file with this table is a folder for its own addresses.
          : other.target.startsWith('/')
          ? other.target
          : '../${other.target}';
      for (final sheet in other.sheets) {
        final rows = values[(index + 1, sheet.toLowerCase())] ?? const {};
        w
          ..writeStartElement('table', prefix: 'table')
          ..writeAttribute(
            'table:name',
            "'${other.address.replaceAll("'", "''")}'#$sheet",
          )
          ..writeAttribute('table:print', 'false')
          ..writeStartElement('table-source', prefix: 'table')
          ..writeAttribute('xlink:type', 'simple')
          ..writeAttribute('xlink:href', target)
          ..writeAttribute('table:table-name', sheet)
          ..writeAttribute('table:mode', 'copy-results-only')
          ..writeEndElement();
        final width = rows.values.expand((row) => row.keys).fold(0, math.max);
        void empty(String name, String count, int repeat) {
          if (repeat <= 0) return;
          w
            ..writeStartElement(name, prefix: 'table')
            ..writeAttribute('table:$count', '$repeat');
          if (name == 'table-row') empty('table-cell', _repeatCols, width + 1);
          w.writeEndElement();
        }

        empty('table-column', _repeatCols, width + 1);
        var nextRow = 0;
        for (final row in rows.keys.toList()..sort()) {
          empty('table-row', 'number-rows-repeated', row - nextRow);
          nextRow = row + 1;
          w.writeStartElement('table-row', prefix: 'table');
          var nextCol = 0;
          for (final col in rows[row]!.keys.toList()..sort()) {
            empty('table-cell', _repeatCols, col - nextCol);
            nextCol = col + 1;
            final value = rows[row]![col]!;
            w.writeStartElement('table-cell', prefix: 'table');
            final text =
                value is double &&
                    value == value.roundToDouble() &&
                    value.abs() < 1e15
                ? '${value.toInt()}'
                : '$value';
            switch (value) {
              case num():
                w
                  ..writeAttribute('office:value-type', 'float')
                  ..writeAttribute('office:value', text);
              case bool():
                w
                  ..writeAttribute('office:value-type', 'boolean')
                  ..writeAttribute('office:boolean-value', text);
              case _:
                w.writeAttribute('office:value-type', 'string');
                if (value is FormulaErrorValue) {
                  w.writeAttribute('calcext:value-type', 'error');
                }
            }
            w
              ..writeStartElement('p', prefix: 'text')
              ..writeText(text)
              ..writeEndElement()
              ..writeEndElement();
          }
          empty('table-cell', _repeatCols, width + 1 - nextCol);
          w.writeEndElement();
        }
        w.writeEndElement();
      }
    }
  }

  static const _repeatCols = 'number-columns-repeated';

  static void _writeSheet(
    XmlWriter w,
    SmlWorkbook book,
    SmlWorksheet sheet,
    int index,
    _OdsLayout layout,
  ) {
    w.writeStartElement('table', prefix: 'table');
    w.writeAttribute('table:name', sheet.name);
    w.writeAttribute('table:style-name', layout.tableStyle[index]);
    if (sheet.printArea case final area?) {
      w.writeAttribute(
        'table:print-ranges',
        '${_plainSheet(sheet.name)}.${area.start.a1}:'
            '${_plainSheet(sheet.name)}.${area.end.a1}',
      );
    }
    if (sheet.protection case final protection? when protection.enabled) {
      _writeProtection(w, protection);
    }
    final extent = sheet.usedExtent();
    var maxCol = extent.col;
    var maxRow = extent.row;
    void includeColumn(int col) {
      if (col > maxCol) maxCol = col;
    }

    void includeRow(int row) {
      if (row > maxRow) maxRow = row;
    }

    for (final row in sheet.rows.values) {
      includeRow(row.index);
      for (final col in row.cells.keys) {
        includeColumn(col);
      }
    }
    for (final comment in sheet.comments) {
      includeRow(comment.ref.row);
      includeColumn(comment.ref.col);
    }
    for (final row in sheet.rowHeights.keys) {
      includeRow(row);
    }
    for (final row in sheet.hiddenRows) {
      includeRow(row);
    }
    for (final row in sheet.rowOutlineLevels.keys) {
      includeRow(row);
    }
    final placed = layout.anchored(sheet);
    for (final (col, row) in placed) {
      includeRow(row);
      includeColumn(col);
    }
    if (sheet.printTitleRows case final titles?) includeRow(titles.maxRow);
    var lastColumn = maxCol;
    for (final col in [
      ...sheet.columnWidths.keys,
      ...sheet.columnProperties.keys,
      ?sheet.printTitleCols?.maxCol,
    ]) {
      if (col > lastColumn) lastColumn = col;
    }
    final floating = layout.shapes.on(sheet);
    if (floating.isNotEmpty) {
      w.writeStartElement('shapes', prefix: 'table');
      floating.forEach(w.writeRaw);
      w.writeEndElement();
    }
    _writeColumns(w, sheet, layout, lastColumn);
    void writeBlanks(int row, int from) {
      for (final (:count, :name) in layout.validationRuns(sheet, row, from)) {
        w.writeEmptyElement(
          'table-cell',
          prefix: 'table',
          attributes: {
            'table:content-validation-name': ?name,
            if (count > 1) 'table:number-columns-repeated': '$count',
          },
        );
      }
    }

    final filters = sheet.filters;
    final titles = sheet.printTitleRows;
    final plainRow = layout.rowStyle(
      sheet.effectiveDefaultRowHeightPx,
      automatic: true,
    );
    ({String style, String? visibility, int level, bool header}) look(int row) {
      final height = sheet.rowHeights[row];
      return (
        style: height == null
            ? plainRow
            : layout.rowStyle(
                height,
                automatic: sheet.hasImportedAutomaticRowHeight(row),
              ),
        visibility:
            filters.any(
              (filter) => filter.isRowExcludedFromSubtotal(sheet, row) ?? false,
            )
            ? 'filter'
            : sheet.hiddenRows.contains(row)
            ? 'collapse'
            : null,
        level: sheet.rowOutlineLevels[row] ?? 0,
        header: titles != null && row >= titles.minRow && row <= titles.maxRow,
      );
    }

    var openGroups = 0;
    var heading = false;
    void place(int row, int level, {required bool header}) {
      if (level == openGroups && header == heading) return;
      if (heading) w.writeEndElement();
      for (; openGroups > level; openGroups--) {
        w.writeEndElement();
      }
      while (openGroups < level) {
        w.writeStartElement('table-row-group', prefix: 'table');
        openGroups++;
        var end = row;
        var closed = true;
        while (closed && (sheet.rowOutlineLevels[end] ?? 0) >= openGroups) {
          closed = sheet.hiddenRows.contains(end++);
        }
        if (closed) w.writeAttribute('table:display', 'false');
      }
      if (header) w.writeStartElement('table-header-rows', prefix: 'table');
      heading = header;
    }

    // Rows without cells are written once for all that look the same.
    final filled = <int>{
      for (final row in sheet.rows.values)
        if (row.cells.isNotEmpty) row.index,
      for (final (_, row) in placed) row,
      for (final merge in sheet.merges)
        for (var row = merge.r0; row <= merge.r1; row++) row,
      for (final table in sheet.tables)
        for (
          var row = table.range.minRow;
          row <= table.range.maxRow && row <= maxRow;
          row++
        )
          row,
      for (final rule in sheet.validations)
        for (
          var row = rule.range.minRow;
          row <= rule.range.maxRow && row <= maxRow;
          row++
        )
          row,
    };
    for (var row = 0; row <= maxRow;) {
      final current = look(row);
      place(row, current.level, header: current.header);
      var end = row + 1;
      if (!filled.contains(row)) {
        while (end <= maxRow && !filled.contains(end) && look(end) == current) {
          end++;
        }
      }
      w.writeStartElement('table-row', prefix: 'table');
      w.writeAttribute('table:style-name', current.style);
      if (current.visibility case final hidden?) {
        w.writeAttribute('table:visibility', hidden);
      }
      if (end - row > 1) {
        w.writeAttribute('table:number-rows-repeated', '${end - row}');
      }
      if (filled.contains(row)) {
        final merges = [
          for (final merge in sheet.merges)
            if (merge.r0 <= row && merge.r1 >= row) merge,
        ];
        final cells = sheet.rows[row]?.cells ?? const <int, SmlCell>{};
        for (var col = 0; col <= maxCol; col++) {
          final merge = merges
              .where((merge) => merge.contains(col, row))
              .firstOrNull;
          if (merge != null && (merge.c0 != col || merge.r0 != row)) {
            if (cells[col] == null && !placed.contains((col, row))) {
              w.writeEmptyElement('covered-table-cell', prefix: 'table');
            } else {
              // What is under a merged cell is still there.
              _writeCell(w, book, sheet, col, row, null, layout, covered: true);
            }
            continue;
          }
          bool blank(int col) =>
              cells[col] == null &&
              layout.cellStyle(sheet, col, row) == null &&
              !merges.any((merge) => merge.contains(col, row)) &&
              !placed.contains((col, row));
          if (blank(col)) {
            final rule = layout.validationName(sheet, col, row);
            var next = col + 1;
            while (next <= maxCol &&
                blank(next) &&
                layout.validationName(sheet, next, row) == rule) {
              next++;
            }
            w.writeEmptyElement(
              'table-cell',
              prefix: 'table',
              attributes: {
                'table:content-validation-name': ?rule,
                if (next - col > 1)
                  'table:number-columns-repeated': '${next - col}',
              },
            );
            col = next - 1;
            continue;
          }
          _writeCell(w, book, sheet, col, row, merge, layout);
        }
        writeBlanks(row, maxCol + 1);
      } else {
        w.writeEmptyElement(
          'table-cell',
          prefix: 'table',
          attributes: {
            if (maxCol > 0) 'table:number-columns-repeated': '${maxCol + 1}',
          },
        );
      }
      w.writeEndElement();
      row = end;
    }
    place(maxRow, 0, header: false);
    // Below, only rules are left. Rows that have the same ones are written once.
    final bounds = {
      maxRow + 1,
      for (final rule in sheet.validations) ...[
        rule.range.minRow,
        rule.range.maxRow + 1,
      ],
      SmlWorksheet.excelRowCount,
    }.where((row) => row > maxRow).toList()..sort();
    for (var i = 0; i + 1 < bounds.length; i++) {
      final count = bounds[i + 1] - bounds[i];
      w.writeStartElement('table-row', prefix: 'table');
      w.writeAttribute('table:style-name', plainRow);
      if (count > 1) w.writeAttribute('table:number-rows-repeated', '$count');
      if (layout.validationRuns(sheet, bounds[i], 0).isEmpty) {
        w.writeEmptyElement('table-cell', prefix: 'table');
      } else {
        writeBlanks(bounds[i], 0);
      }
      w.writeEndElement();
    }
    final conditional = StringBuffer();
    for (final rule in sheet.conditionalFormats) {
      if (rule.kind == SmlConditionalKind.iconSet) {
        final stops = rule.colorScaleStops;
        if (stops.isEmpty) continue;
        final entries = StringBuffer();
        for (final stop in stops) {
          entries.write(
            '<calcext:formatting-entry '
            'calcext:value="${stop.value}" '
            'calcext:type="${_stopType(stop.type)}"/>',
          );
        }
        conditional.write(
          '<calcext:conditional-format calcext:target-range-address="'
          '${_targets(sheet, rule)}">'
          '<calcext:icon-set calcext:icon-set-type="'
          '${_escapeAttr(rule.iconSetType)}">$entries</calcext:icon-set>'
          '</calcext:conditional-format>',
        );
        continue;
      }
      if (rule.kind == SmlConditionalKind.dataBar) {
        final stops = rule.colorScaleStops;
        if (stops.length < 2) continue;
        final entries = StringBuffer();
        for (final stop in stops) {
          entries.write(
            '<calcext:formatting-entry '
            'calcext:value="${stop.value}" '
            'calcext:type="${_stopType(stop.type)}"/>',
          );
        }
        conditional.write(
          '<calcext:conditional-format calcext:target-range-address="'
          '${_targets(sheet, rule)}">'
          '<calcext:data-bar calcext:positive-color="#'
          '${rule.dataBarColor.toLowerCase()}" calcext:negative-color="#'
          '${rule.dataBarColor.toLowerCase()}" calcext:axis-position="none">'
          '$entries</calcext:data-bar></calcext:conditional-format>',
        );
        continue;
      }
      if (rule.kind == SmlConditionalKind.colorScale) {
        final stops = rule.colorScaleStops;
        if (stops.length < 2) continue;
        final entries = StringBuffer();
        for (final stop in stops) {
          entries.write(
            '<calcext:color-scale-entry '
            'calcext:value="${stop.value}" '
            'calcext:type="${_stopType(stop.type)}" '
            'calcext:color="#${stop.colorRgb.toLowerCase()}"/>',
          );
        }
        conditional.write(
          '<calcext:conditional-format calcext:target-range-address="'
          '${_targets(sheet, rule)}">'
          '<calcext:color-scale>$entries</calcext:color-scale>'
          '</calcext:conditional-format>',
        );
        continue;
      }
      final style = layout.conditionalStyle(rule);
      final period = rule.kind == SmlConditionalKind.timePeriod
          ? _datePeriods[rule.formula]
          : null;
      conditional.write(
        '<calcext:conditional-format calcext:target-range-address="'
        '${_targets(sheet, rule)}">'
        '${period == null ? '<calcext:condition calcext:apply-style-name="$style" '
                  'calcext:base-cell-address="${_plainSheet(sheet.name)}.'
                  '${rule.formulaAnchor.a1}" calcext:value="${_condition(rule)}"/>' : '<calcext:date-is calcext:style="$style" calcext:date="$period"/>'}'
        '</calcext:conditional-format>',
      );
    }
    if (conditional.isNotEmpty) {
      w.writeRaw(
        '<calcext:conditional-formats>${conditional.toString()}'
        '</calcext:conditional-formats>',
      );
    }
    final localNames = <String>[];
    for (final name in book.namedRanges) {
      if (name.localSheetId == index) {
        localNames.add(
          '<table:named-range table:name="${_escapeAttr(name.name)}" '
          'table:cell-range-address="${_rangeAddress(name.sheetName, name.range)}" '
          'table:base-cell-address="${_baseAddress(name.sheetName)}"/>',
        );
      }
    }
    for (final name in book.formulaNames) {
      if (name.localSheetId == index && !name.name.startsWith('_xlnm.')) {
        localNames.add(
          '<table:named-expression table:name="${_escapeAttr(name.name)}" '
          'table:expression="${_escapeAttr(_dropOf(_toOpenFormula(name.formula, book)))}"/>',
        );
      }
    }
    if (localNames.isNotEmpty) {
      w.writeStartElement('named-expressions', prefix: 'table');
      for (final name in localNames) {
        w.writeRaw(name);
      }
      w.writeEndElement();
    }
    w.writeEndElement();
  }

  static void _writeCell(
    XmlWriter w,
    SmlWorkbook book,
    SmlWorksheet sheet,
    int col,
    int row,
    SmlMerge? merge,
    _OdsLayout layout, {
    bool covered = false,
  }) {
    final cell = sheet.cellOrNull(SmlCellRef(col, row));
    w.writeStartElement(
      covered ? 'covered-table-cell' : 'table-cell',
      prefix: 'table',
    );
    final style = layout.cellStyle(sheet, col, row);
    if (style != null) {
      w.writeAttribute('table:style-name', style);
    }
    final validation = layout.validationName(sheet, col, row);
    if (validation != null) {
      w.writeAttribute('table:content-validation-name', validation);
    }
    if (merge != null) {
      final columns = merge.c1 - merge.c0 + 1;
      final rows = merge.r1 - merge.r0 + 1;
      if (columns > 1) {
        w.writeAttribute('table:number-columns-spanned', '$columns');
      }
      if (rows > 1) {
        w.writeAttribute('table:number-rows-spanned', '$rows');
      }
    }
    final value = cell?.value;
    final formula = cell?.formula;
    if (formula != null && formula.isNotEmpty) {
      if (dynamicArrayRange(cell!) case final range?) {
        w.writeAttribute(
          'table:number-matrix-columns-spanned',
          '${range.maxCol - range.minCol + 1}',
        );
        w.writeAttribute(
          'table:number-matrix-rows-spanned',
          '${range.maxRow - range.minRow + 1}',
        );
      }
      w.writeAttribute(
        'table:formula',
        _toOpenFormula(formula, book, sheet, cell.ref),
      );
    }
    if (value is bool) {
      w.writeAttribute('office:value-type', 'boolean');
      w.writeAttribute('office:boolean-value', '$value');
    } else if (value is num) {
      w.writeAttribute('office:value-type', 'float');
      w.writeAttribute('office:value', '$value');
      if (formula != null) {
        w.writeAttribute('calcext:value-type', 'float');
      }
    } else if (value is String) {
      w.writeAttribute('office:value-type', 'string');
      if (formula != null && _errors.contains(value)) {
        w.writeAttribute('calcext:value-type', 'error');
      }
    }
    for (final comment in sheet.comments) {
      if (comment.ref.col != col || comment.ref.row != row) continue;
      w.writeStartElement('annotation', prefix: 'office');
      w.writeStartElement('creator', prefix: 'dc');
      w.writeText(comment.author);
      w.writeEndElement();
      for (final line in comment.text.split('\n')) {
        w.writeStartElement('p', prefix: 'text');
        writeOdfText(w, line);
        w.writeEndElement();
      }
      w.writeEndElement();
    }
    final shown = switch (value) {
      num() =>
        book.styles?.format(
              value,
              cell!.styleIndex,
              uses1904Dates: book.uses1904Dates,
            ) ??
            '$value',
      bool() => '$value'.toUpperCase(),
      _ => value?.toString() ?? '',
    };
    if (cell?.hyperlink case final link? when link.isNotEmpty) {
      w.writeStartElement('p', prefix: 'text');
      w.writeStartElement('a', prefix: 'text');
      w.writeAttribute('xlink:href', _linkTarget(link));
      w.writeAttribute('xlink:type', 'simple');
      writeOdfText(w, shown);
      w.writeEndElement();
      w.writeEndElement();
    } else if (shown.isNotEmpty || formula != null) {
      w.writeStartElement('p', prefix: 'text');
      writeOdfText(w, shown);
      w.writeEndElement();
    }
    for (final image in layout.imagesAt(sheet, col, row)) {
      String inches(double points) => '${(points / 72).toStringAsFixed(4)}in';
      w.writeStartElement('frame', prefix: 'draw');
      w.writeAttribute('draw:z-index', '${image.order}');
      w.writeAttribute('draw:name', image.name);
      w.writeAttribute('draw:style-name', 'grObject');
      w.writeAttribute('svg:width', inches(image.width));
      w.writeAttribute('svg:height', inches(image.height));
      w.writeAttribute('svg:x', inches(image.x));
      w.writeAttribute('svg:y', inches(image.y));
      w.writeEmptyElement(
        image.ranges == null ? 'image' : 'object',
        prefix: 'draw',
        attributes: {
          if (image.ranges case final ranges? when ranges.isNotEmpty)
            'draw:notify-on-update-of-ranges': ranges,
          'xlink:href': image.path,
          'xlink:type': 'simple',
          'xlink:show': 'embed',
          'xlink:actuate': 'onLoad',
        },
      );
      w.writeEndElement();
    }
    layout.shapes.inCell(sheet, col, row).forEach(w.writeRaw);
    w.writeEndElement();
  }

  static const _errors = {
    '#N/A', '#DIV/0!', '#VALUE!', '#REF!', '#NAME?', '#NUM!', '#NULL!', //
    '#SPILL!', '#CALC!',
  };

  /// Links within the workbook, such as `Sheet2!A1`, begin with a `#`.
  static String _linkTarget(String link) {
    final place = link.startsWith('#') ? link.substring(1) : link;
    final mark = place.lastIndexOf('!');
    return mark > 0 &&
            RegExp(
              r'^\$?[A-Za-z]{1,3}\$?[0-9]+(:\$?[A-Za-z]{1,3}\$?[0-9]+)?$',
            ).hasMatch(place.substring(mark + 1)) &&
            !place.contains('://')
        ? '#${place.substring(0, mark)}.${place.substring(mark + 1)}'
        : link;
  }

  static void _writeHeaderText(XmlWriter w, String text) {
    final buffer = StringBuffer();
    void flush() {
      if (buffer.isEmpty) return;
      w.writeText(buffer.toString());
      buffer.clear();
    }

    for (var i = 0; i < text.length; i++) {
      if (text[i] != '&' || i + 1 >= text.length) {
        buffer.write(text[i]);
        continue;
      }
      final code = text[i + 1].toUpperCase();
      final element = switch (code) {
        'P' => 'page-number',
        'N' => 'page-count',
        'D' => 'date',
        'T' => 'time',
        'A' => 'sheet-name',
        'F' => 'title',
        _ => null,
      };
      if (element == null) {
        if (code == '&') {
          buffer.write('&');
          i++;
        } else {
          buffer
            ..write('&')
            ..write(text[i + 1]);
          i++;
        }
        continue;
      }
      flush();
      w.writeEmptyElement(element, prefix: 'text');
      i++;
    }
    flush();
  }

  static String _targets(SmlWorksheet sheet, SmlConditionalRule rule) {
    final name = _plainSheet(sheet.name);
    return [
      for (final range in rule.ranges)
        '$name.${range.start.a1}:$name.${range.end.a1}',
    ].join(' ');
  }

  static String _stopType(String type) => switch (type) {
    'min' => 'minimum',
    'max' => 'maximum',
    'num' => 'number',
    _ => _escapeAttr(type),
  };

  static const _datePeriods = {
    'today': 'today',
    'yesterday': 'yesterday',
    'tomorrow': 'tomorrow',
    'last7Days': 'last-7-days',
    'thisWeek': 'this-week',
    'lastWeek': 'last-week',
    'nextWeek': 'next-week',
    'thisMonth': 'this-month',
    'lastMonth': 'last-month',
    'nextMonth': 'next-month',
  };

  static String _condition(SmlConditionalRule rule) {
    String formula(String text) => _dropOf(_toOpenFormula(text));
    String quote(String value) => '"${value.replaceAll('"', '""')}"';
    return switch (rule.kind) {
      SmlConditionalKind.expression ||
      SmlConditionalKind.containsBlanks ||
      SmlConditionalKind.notContainsBlanks => _escapeAttr(
        'formula-is(${formula(rule.isBlankTest ? rule.blankTestFormula : rule.formula)})',
      ),
      SmlConditionalKind.greaterThan => _escapeAttr(
        '>${formula(rule.formula)}',
      ),
      SmlConditionalKind.greaterOrEqual => _escapeAttr(
        '>=${formula(rule.formula)}',
      ),
      SmlConditionalKind.lessThan => _escapeAttr('<${formula(rule.formula)}'),
      SmlConditionalKind.lessOrEqual => _escapeAttr(
        '<=${formula(rule.formula)}',
      ),
      SmlConditionalKind.equal => _escapeAttr('=${formula(rule.formula)}'),
      SmlConditionalKind.notEqual => _escapeAttr('!=${formula(rule.formula)}'),
      SmlConditionalKind.between => _escapeAttr(
        'between(${formula(rule.formula)},${formula(rule.formula2)})',
      ),
      SmlConditionalKind.notBetween => _escapeAttr(
        'not-between(${formula(rule.formula)},${formula(rule.formula2)})',
      ),
      SmlConditionalKind.contains => _escapeAttr(
        'contains-text(${quote(rule.formula)})',
      ),
      SmlConditionalKind.beginsWith => _escapeAttr(
        'begins-with(${quote(rule.formula)})',
      ),
      SmlConditionalKind.endsWith => _escapeAttr(
        'ends-with(${quote(rule.formula)})',
      ),
      SmlConditionalKind.duplicate => 'duplicate',
      SmlConditionalKind.top => 'top-elements(${rule.rank})',
      SmlConditionalKind.bottom => 'bottom-elements(${rule.rank})',
      SmlConditionalKind.topPercent => 'top-percent(${rule.rank})',
      SmlConditionalKind.bottomPercent => 'bottom-percent(${rule.rank})',
      SmlConditionalKind.aboveAverage => 'above-average',
      SmlConditionalKind.belowAverage => 'below-average',
      SmlConditionalKind.timePeriod => _escapeAttr(
        'formula-is([.${rule.formulaAnchor.a1}]=TODAY())',
      ),
      SmlConditionalKind.colorScale => '',
      SmlConditionalKind.dataBar => '',
      SmlConditionalKind.iconSet => '',
    };
  }

  static String _imageExt(List<int> bytes) =>
      OfficeMedia.of(Uint8List.fromList(bytes))?.extension ?? 'bin';

  static String _mediaType(String path) =>
      OfficeMedia.named(path)?.mime ?? 'application/octet-stream';

  static String _plainSheet(String name) =>
      RegExp(r'[^A-Za-z0-9_]').hasMatch(name) ? _escapeSheet(name) : name;

  static String _escapeSheet(String name) => "'${name.replaceAll("'", "''")}'";

  static String _escapeAttr(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String _rangeAddress(String sheet, SmlRange range) =>
      '\$${OdsSheetWriter._escapeSheet(sheet)}${_absoluteCells(range)}';

  /// Without the signs, a name or a list would move along with the cell that
  /// uses it.
  static String _absoluteCells(SmlRange range) {
    String cell(SmlCellRef ref) => ref.a1.replaceFirstMapped(
      RegExp(r'([A-Z]+)([0-9]+)'),
      (match) => '.\$${match[1]}\$${match[2]}',
    );
    return '${cell(range.start)}:${cell(range.end)}';
  }

  static String _baseAddress(String sheet) =>
      '\$${OdsSheetWriter._escapeSheet(sheet)}.\$A\$1';

  static String _dropOf(String formula) =>
      formula.startsWith('of:=') ? formula.substring(4) : formula;

  /// Files of this kind have no tables, so that references to them become those
  /// of their cells.
  static String _toOpenFormula(
    String formula, [
    SmlWorkbook? book,
    SmlWorksheet? sheet,
    SmlCellRef origin = const SmlCellRef(0, 0),
  ]) => OdsFormula.write(
    book == null
        ? formula
        : FormulaTables.expand(formula, book, sheet ?? book.firstSheet, origin),
    book?.externalBooks ?? const [],
  );
}

class _OdsLayout {
  _OdsLayout(this.book) {
    final cellStyleIds = <String, String>{};
    final numberStyleIds = <String, String>{};
    for (var sheetIndex = 0; sheetIndex < book.sheets.length; sheetIndex++) {
      final sheet = book.sheets[sheetIndex];
      // The styles come before the sheets that use them.
      columnStyle(sheet.effectiveDefaultColumnWidthPx);
      sheet.columnWidths.keys.map(sheet.columnWidth).forEach(columnStyle);
      rowStyle(sheet.effectiveDefaultRowHeightPx, automatic: true);
      for (final MapEntry(key: row, value: height)
          in sheet.rowHeights.entries) {
        rowStyle(height, automatic: sheet.hasImportedAutomaticRowHeight(row));
      }
      final validationXml = <String>[];
      for (final rule in sheet.validations) {
        final name = 'val${++_validationCount}';
        validationDefinitions.add(name);
        validationXml.add(
          _validationXml(
            rule,
            name,
            '${OdsSheetWriter._plainSheet(sheet.name)}.${rule.range.start.a1}',
          ),
        );
        validationNames.putIfAbsent(sheet, () => []).add((rule.range, name));
      }
      this.validationXml.add(validationXml);
      tableStyle.add('ta$sheetIndex');
      tableBuffers.add(
        '<style:style style:name="ta$sheetIndex" style:family="table" '
        'style:master-page-name="mp$sheetIndex">'
        '<style:table-properties table:display="${sheet.hidden ? 'false' : 'true'}"'
        ' style:writing-mode="${sheet.rightToLeft ? 'rl-tb' : 'lr-tb'}"'
        '${sheet.tabColorRgb == null ? '' : ' table:tab-color="#${sheet.tabColorRgb!.toLowerCase()}"'}/>'
        '</style:style>',
      );
      final drawn = SheetShapes.of(book, sheet);
      shapes.add(sheet, drawn);
      for (final (index, drawing) in sheet.drawings.indexed) {
        final visual = drawing.visual;
        final chart = visual.isChart
            ? OdsCharts.write(book, sheet, drawing)
            : null;
        final bytes = visual.imageBytes;
        final String path;
        if (chart != null) {
          path = 'Object ${objects.length + 1}';
          objects[path] = chart.xml;
        } else if (bytes != null && bytes.isNotEmpty) {
          path = _picture(bytes);
        } else {
          continue;
        }
        _anchors.putIfAbsent(sheet, () => {}).add((drawing.col, drawing.row));
        images
            .putIfAbsent(
              '${sheet.name}:${drawing.col}:${drawing.row}',
              () => [],
            )
            .add(
              _WriterImage(
                path: chart == null ? path : './$path',
                ranges: chart?.ranges,
                order: OdsShapeWriter.orderOfDrawing(drawn, index),
                name: visual.title.isNotEmpty
                    ? visual.title
                    : chart == null
                    ? 'Picture'
                    : 'Chart',
                width: visual.width,
                height: visual.height,
                x: drawing.offsetX * .75,
                y: drawing.offsetY * .75,
              ),
            );
      }
      final tables = SmlTableFormats(sheet, book.styles);
      for (final cell in [
        ...sheet.allCells,
        if (!tables.isEmpty)
          for (final table in sheet.tables)
            for (final ref in SmlRange(
              table.range.start,
              SmlCellRef(
                table.range.maxCol,
                math.min(table.range.maxRow, sheet.usedExtent().row),
              ),
            ).cells)
              if (sheet.cellOrNull(ref) == null) SmlCell(ref: ref),
      ]) {
        final (col, row) = (cell.ref.col, cell.ref.row);
        final table = tables.contains(col, row) ? tables : null;
        if (cell.type == SmlCellType.string &&
            cell.value == null &&
            cell.formula == null &&
            cell.styleIndex == 0 &&
            table == null) {
          continue;
        }
        final code = book.styles?.numberFormatCodeAt(cell.styleIndex);
        final dataStyle =
            code == null || code.trim().isEmpty || code == 'General'
            ? null
            : numberStyleIds.putIfAbsent(code, () {
                final name = 'N${numberStyleIds.length + 1}';
                numberStyleBuffers.add(OdsNumberFormat.write(code, name));
                return name;
              });
        final look = OdsCellStyle.write(cell, book.styles, table);
        final key = '$dataStyle|$look';
        cellStyleIds.putIfAbsent(key, () {
          final name = 'ce${cellStyleIds.length + 1}';
          cellStyleBuffers.add(
            '<style:style style:name="$name" style:family="table-cell" '
            'style:parent-style-name="Default"'
            '${dataStyle == null ? '' : ' style:data-style-name="$dataStyle"'}>'
            '$look</style:style>',
          );
          return name;
        });
        cellStyles[cellKey(sheetIndex, col, row)] = cellStyleIds[key]!;
      }
    }
  }

  final SmlWorkbook book;
  late final shapes = OdsShapeWriter(
    font: book.styles?.normalFont?.family ?? 'Calibri',
    addMedia: _picture,
  );
  final Map<String, String> _columnStyles = {};
  final Map<String, String> _rowStyles = {};
  final Map<SmlWorksheet, Set<(int, int)>> _anchors = {};
  final List<String> tableStyle = [];
  final List<String> tableBuffers = [];
  final List<String> columnStyleBuffers = [];
  final List<String> rowStyleBuffers = [];
  final List<String> cellStyleBuffers = [];
  final List<String> conditionalStyleBuffers = [];
  final List<String> numberStyleBuffers = [];
  final Map<String, String> conditionalStyles = {};
  final List<String> validationDefinitions = [];
  final List<List<String>> validationXml = [];
  final Map<SmlWorksheet, List<(SmlRange, String)>> validationNames = {};
  (SmlWorksheet, int)? _rulesOf;
  List<(SmlRange, String)> _rowRules = const [];
  final Map<String, List<int>> media = {};

  /// The documents of charts by their folder.
  final Map<String, String> objects = {};
  final Map<String, List<_WriterImage>> images = {};
  var _validationCount = 0;

  final Map<(int, int, int), String> cellStyles = {};

  String _picture(List<int> bytes) {
    final path =
        'Pictures/image${media.length + 1}'
        '.${OdsSheetWriter._imageExt(bytes)}';
    media[path] = bytes;
    return path;
  }

  /// The columns and rows of cells with pictures, shapes or comments.
  Set<(int, int)> anchored(SmlWorksheet sheet) => {
    ...?_anchors[sheet],
    ...shapes.cells(sheet),
    for (final comment in sheet.comments) (comment.ref.col, comment.ref.row),
  };

  String columnStyle(double pixels) {
    final width = (pixels / 96).toStringAsFixed(4);
    return _columnStyles.putIfAbsent(width, () {
      final name = 'co${_columnStyles.length + 1}';
      columnStyleBuffers.add(
        '<style:style style:name="$name" style:family="table-column">'
        '<style:table-column-properties style:column-width="${width}in"/>'
        '</style:style>',
      );
      return name;
    });
  }

  String rowStyle(double pixels, {required bool automatic}) {
    final properties =
        'style:row-height="${(pixels / 96).toStringAsFixed(4)}in" '
        'style:use-optimal-row-height="$automatic"';
    return _rowStyles.putIfAbsent(properties, () {
      final name = 'ro${_rowStyles.length + 1}';
      rowStyleBuffers.add(
        '<style:style style:name="$name" style:family="table-row">'
        '<style:table-row-properties $properties/></style:style>',
      );
      return name;
    });
  }

  static (int, int, int) cellKey(int sheet, int col, int row) =>
      (sheet, col, row);

  String? cellStyle(SmlWorksheet sheet, int col, int row) =>
      cellStyles[cellKey(book.sheets.indexOf(sheet), col, row)];

  List<_WriterImage> imagesAt(SmlWorksheet sheet, int col, int row) =>
      images['${sheet.name}:$col:$row'] ?? const <_WriterImage>[];

  /// The rules in [row], the one that counts first.
  List<(SmlRange, String)> _rulesIn(SmlWorksheet sheet, int row) {
    if (_rulesOf != (sheet, row)) {
      _rulesOf = (sheet, row);
      _rowRules = [
        for (final (range, name)
            in (validationNames[sheet] ?? const <(SmlRange, String)>[])
                .reversed)
          if (range.minRow <= row && range.maxRow >= row) (range, name),
      ];
    }
    return _rowRules;
  }

  String? validationName(SmlWorksheet sheet, int col, int row) {
    for (final (range, name) in _rulesIn(sheet, row)) {
      if (range.minCol <= col && range.maxCol >= col) return name;
    }
    return null;
  }

  /// The rules of the cells in [row] from the column [from] on.
  Iterable<({int count, String? name})> validationRuns(
    SmlWorksheet sheet,
    int row,
    int from,
  ) sync* {
    final bounds = {
      from,
      for (final (range, _) in _rulesIn(sheet, row)) ...[
        range.minCol,
        range.maxCol + 1,
      ],
    }.where((col) => col >= from).toList()..sort();
    for (var i = 0; i + 1 < bounds.length; i++) {
      yield (
        count: bounds[i + 1] - bounds[i],
        name: validationName(sheet, bounds[i], row),
      );
    }
  }

  static String _escapeAttr(String value) => OdsSheetWriter._escapeAttr(value);

  static String _validationXml(
    SmlDataValidation rule,
    String name,
    String baseCellAddress,
  ) {
    final condition = _validationCondition(rule);
    final buffer = StringBuffer(
      '<table:content-validation table:name="$name" '
      '${condition.isEmpty ? '' : 'table:condition="${_escapeAttr(condition)}" '}'
      'table:allow-empty-cell="${rule.allowBlank}" '
      'table:base-cell-address="$baseCellAddress">',
    );
    if (rule.promptTitle.isNotEmpty || rule.prompt.isNotEmpty) {
      buffer.write(
        '<table:help-message table:title="${_escapeAttr(rule.promptTitle)}" '
        'table:display="${rule.showInputMessage != false}"><text:p>${_escapeAttr(rule.prompt)}</text:p>'
        '</table:help-message>',
      );
    }
    // Without this element, every value would be accepted.
    if (rule.kind != SmlValidationKind.any &&
        (rule.showErrorMessage != false ||
            rule.errorTitle.isNotEmpty ||
            rule.error.isNotEmpty)) {
      buffer.write(
        '<table:error-message table:message-type="${rule.errorStyle}" '
        'table:title="${_escapeAttr(rule.errorTitle)}" '
        'table:display="${rule.showErrorMessage != false}">'
        '<text:p>${_escapeAttr(rule.error)}</text:p>'
        '</table:error-message>',
      );
    }
    buffer.write('</table:content-validation>');
    return buffer.toString();
  }

  static String _openFormula(String formula) =>
      OdsSheetWriter._dropOf(OdsSheetWriter._toOpenFormula(formula));

  static String _validationCondition(SmlDataValidation rule) {
    String value(String raw) {
      final text = raw.trim();
      if (double.tryParse(text) != null) return text;
      // A date in letters would be a subtraction in a formula.
      final date = rule.kind == SmlValidationKind.date
          ? SmlDataValidation.dateSerial(text)
          : null;
      return date == null
          ? _openFormula(text)
          : '${date == date.roundToDouble() ? date.round() : date}';
    }

    if (rule.kind == SmlValidationKind.list) {
      if (rule.hasListFormula) {
        final source = _openFormula(rule.formula1);
        return 'of:cell-content-is-in-list($source)';
      }
      if (rule.listSourceRange case final range?) {
        final sheet = rule.listSourceSheet;
        final address = sheet == null || sheet.isEmpty
            ? OdsSheetWriter._absoluteCells(range)
            : OdsSheetWriter._rangeAddress(sheet, range);
        return 'of:cell-content-is-in-list([$address])';
      }
      final items = rule.listItems
          .map((item) => '"${item.replaceAll('"', '""')}"')
          .join(';');
      return 'of:cell-content-is-in-list($items)';
    }
    if (rule.kind == SmlValidationKind.custom) {
      final formula = rule.formula1.trim();
      return formula.isEmpty
          ? ''
          : 'of:is-true-formula(${_openFormula(formula)})';
    }
    if (rule.kind == SmlValidationKind.any) return '';
    final length = rule.kind == SmlValidationKind.textLength;
    final kind = switch (rule.kind) {
      SmlValidationKind.decimal => 'cell-content-is-decimal-number() and ',
      SmlValidationKind.date => 'cell-content-is-date() and ',
      SmlValidationKind.time => 'cell-content-is-time() and ',
      SmlValidationKind.textLength => '',
      _ => 'cell-content-is-whole-number() and ',
    };
    final subject = length ? 'cell-content-text-length' : 'cell-content';
    final first = value(rule.formula1);
    final comparison = switch (rule.operator) {
      SmlValidationOperator.between =>
        '-is-between($first,${value(rule.formula2)})',
      SmlValidationOperator.notBetween =>
        '-is-not-between($first,${value(rule.formula2)})',
      SmlValidationOperator.equal => '()=$first',
      SmlValidationOperator.notEqual => '()!=$first',
      SmlValidationOperator.greaterThan => '()>$first',
      SmlValidationOperator.lessThan => '()<$first',
      SmlValidationOperator.greaterThanOrEqual => '()>=$first',
      SmlValidationOperator.lessThanOrEqual => '()<=$first',
    };
    return 'of:$kind$subject$comparison';
  }

  String conditionalStyle(SmlConditionalRule rule) {
    final fill = rule.fillRgb;
    final font = rule.fontRgb;
    final key = '$fill|$font';
    return conditionalStyles.putIfAbsent(key, () {
      final name = 'cf${conditionalStyles.length + 1}';
      final buffer = StringBuffer(
        '<style:style style:name="$name" style:display-name="$name" style:family="table-cell" '
        'style:parent-style-name="Default">',
      );
      if (fill.isNotEmpty) {
        buffer.write(
          '<style:table-cell-properties fo:background-color="#${fill.toLowerCase()}"/>',
        );
      }
      if (font.isNotEmpty) {
        buffer.write(
          '<style:text-properties fo:color="#${font.toLowerCase()}"/>',
        );
      }
      buffer.write('</style:style>');
      conditionalStyleBuffers.add(buffer.toString());
      return name;
    });
  }

  void writeNumberStyles(XmlWriter w) {
    for (final buffer in numberStyleBuffers) {
      w.writeRaw(buffer);
    }
  }

  void writeColumnStyles(XmlWriter w) {
    for (final buffer in columnStyleBuffers) {
      w.writeRaw(buffer);
    }
  }

  void writeRowStyles(XmlWriter w) {
    for (final buffer in rowStyleBuffers) {
      w.writeRaw(buffer);
    }
  }

  void writeCellStyles(XmlWriter w) {
    for (final buffer in tableBuffers) {
      w.writeRaw(buffer);
    }
    for (final buffer in cellStyleBuffers) {
      w.writeRaw(buffer);
    }
  }

  void writePageLayouts(XmlWriter w) {
    for (var index = 0; index < book.sheets.length; index++) {
      final setup = book.sheets[index].pageSetup ?? SmlPageSetup();
      // The text in the margins has a place of its own within them.
      final texts = book.sheets[index].headerFooter;
      final header = _hasText(texts, header: true);
      final footer = _hasText(texts, header: false);
      String inches(double value) =>
          '${(value < 0 ? 0 : value).toStringAsFixed(4)}in';
      var width = setup.paperWidthIn;
      var height = setup.paperHeightIn;
      if (setup.orientation == SmlPageOrientation.landscape && width < height) {
        final swap = width;
        width = height;
        height = swap;
      } else if (setup.orientation == SmlPageOrientation.portrait &&
          width > height) {
        final swap = width;
        width = height;
        height = swap;
      }
      w.writeStartElement('page-layout', prefix: 'style');
      w.writeAttribute('style:name', 'pm$index');
      w.writeStartElement('page-layout-properties', prefix: 'style');
      w.writeAttribute('fo:page-width', '${width.toStringAsFixed(4)}in');
      w.writeAttribute('fo:page-height', '${height.toStringAsFixed(4)}in');
      w.writeAttribute(
        'style:print-orientation',
        setup.orientation == SmlPageOrientation.landscape
            ? 'landscape'
            : 'portrait',
      );
      w.writeAttribute(
        'fo:margin-left',
        '${setup.marginLeftIn.toStringAsFixed(4)}in',
      );
      w.writeAttribute(
        'fo:margin-right',
        '${setup.marginRightIn.toStringAsFixed(4)}in',
      );
      w.writeAttribute(
        'fo:margin-top',
        inches(header ? setup.headerMarginIn : setup.marginTopIn),
      );
      w.writeAttribute(
        'fo:margin-bottom',
        inches(footer ? setup.footerMarginIn : setup.marginBottomIn),
      );
      if (setup.fitToPage) {
        if (setup.fitToWidth > 0) {
          w.writeAttribute('style:scale-to-X', '${setup.fitToWidth}');
        }
        if (setup.fitToHeight > 0) {
          w.writeAttribute('style:scale-to-Y', '${setup.fitToHeight}');
        }
      } else if (setup.scale != 100) {
        w.writeAttribute('style:scale-to', '${setup.scale}%');
      }
      final centered = switch ((
        setup.centerHorizontally,
        setup.centerVertically,
      )) {
        (true, true) => 'both',
        (true, false) => 'horizontal',
        (false, true) => 'vertical',
        _ => null,
      };
      if (centered != null) {
        w.writeAttribute('style:table-centering', centered);
      }
      if (setup.printAcrossThenDown) {
        w.writeAttribute('style:print-page-order', 'ltr');
      }
      if (setup.useFirstPageNumber && setup.firstPageNumber != null) {
        w.writeAttribute('style:first-page-number', '${setup.firstPageNumber}');
      }
      w.writeAttribute(
        'style:print',
        [
          'charts drawings objects zero-values',
          if (setup.printGridlines) 'grid',
          if (setup.printHeadings) 'headers',
        ].join(' '),
      );
      w.writeEndElement();
      for (final (name, shown, height) in [
        ('header', header, setup.marginTopIn - setup.headerMarginIn),
        ('footer', footer, setup.marginBottomIn - setup.footerMarginIn),
      ]) {
        w.writeStartElement('$name-style', prefix: 'style');
        if (shown) {
          w.writeEmptyElement(
            'header-footer-properties',
            prefix: 'style',
            attributes: {
              'fo:min-height': inches(height),
              'fo:margin-left': '0in',
              'fo:margin-right': '0in',
              'fo:margin-${name == 'header' ? 'bottom' : 'top'}': '0in',
            },
          );
        }
        w.writeEndElement();
      }
      w.writeEndElement();
    }
  }

  void writeMasterPages(XmlWriter w) {
    for (var index = 0; index < book.sheets.length; index++) {
      w.writeStartElement('master-page', prefix: 'style');
      w.writeAttribute('style:name', 'mp$index');
      w.writeAttribute('style:page-layout-name', 'pm$index');
      _writeHeaderFooter(w, book.sheets[index].headerFooter, header: true);
      _writeHeaderFooter(w, book.sheets[index].headerFooter, header: false);
      w.writeEndElement();
    }
  }

  static bool _hasText(SmlHeaderFooter? texts, {required bool header}) =>
      texts != null &&
      (header
              ? [texts.headerLeft, texts.headerCenter, texts.headerRight]
              : [texts.footerLeft, texts.footerCenter, texts.footerRight])
          .any((text) => text.isNotEmpty);

  static void _writeHeaderFooter(
    XmlWriter w,
    SmlHeaderFooter? hf, {
    required bool header,
  }) {
    final tag = header ? 'header' : 'footer';
    if (hf == null || hf.isEmpty) {
      w.writeEmptyElement(
        tag,
        prefix: 'style',
        attributes: {'style:display': 'false'},
      );
      return;
    }
    final sections = <String, String>{
      'left': header ? hf.headerLeft : hf.footerLeft,
      'center': header ? hf.headerCenter : hf.footerCenter,
      'right': header ? hf.headerRight : hf.footerRight,
    }..removeWhere((_, value) => value.isEmpty);
    if (sections.isEmpty) {
      w.writeEmptyElement(
        tag,
        prefix: 'style',
        attributes: {'style:display': 'false'},
      );
      return;
    }
    w.writeStartElement(tag, prefix: 'style');
    for (final entry in sections.entries) {
      w.writeStartElement('region-${entry.key}', prefix: 'style');
      w.writeStartElement('p', prefix: 'text');
      OdsSheetWriter._writeHeaderText(w, entry.value);
      w.writeEndElement();
      w.writeEndElement();
    }
    w.writeEndElement();
  }

  void writeConditionalStyles(XmlWriter w) {
    for (final buffer in conditionalStyleBuffers) {
      w.writeRaw(buffer);
    }
  }
}

class _WriterImage {
  const _WriterImage({
    required this.path,
    required this.order,
    required this.name,
    required this.width,
    required this.height,
    required this.x,
    required this.y,
    this.ranges,
  });

  final String path;

  /// Its place among all pictures, charts and shapes of the sheet.
  final int order;

  /// The cells of a chart, or null for a picture.
  final String? ranges;
  final String name;
  final double width;
  final double height;

  /// The place in the cell, in points.
  final double x;
  final double y;
}
