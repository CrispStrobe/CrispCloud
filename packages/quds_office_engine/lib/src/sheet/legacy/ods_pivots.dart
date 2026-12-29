import '../../xml/xml_node.dart';
import '../../xml/xml_writer.dart';
import '../model/sml_analysis.dart';
import '../model/sml_workbook.dart';

/// Pivot tables in ODS files.
abstract final class OdsPivots {
  static const _table = 'urn:oasis:names:tc:opendocument:xmlns:table:1.0';
  static const tableExtension = 'http://openoffice.org/2009/table';

  static const _functions = {
    SmlPivotFunction.sum: 'sum',
    SmlPivotFunction.count: 'count',
    SmlPivotFunction.average: 'average',
    SmlPivotFunction.max: 'max',
    SmlPivotFunction.min: 'min',
    SmlPivotFunction.product: 'product',
    SmlPivotFunction.countNums: 'countnums',
  };

  static void write(XmlWriter w, SmlWorkbook book) {
    final all = [
      for (final sheet in book.sheets)
        for (final pivot in sheet.pivots)
          if (pivot.range case final cells? when pivot.canRefresh)
            if (pivot.sourceIn(book, sheet) case final source?)
              (sheet, pivot, cells, source),
    ];
    if (all.isEmpty) return;
    w.writeStartElement('data-pilot-tables', prefix: 'table');
    final names = <String>{};
    for (final (sheet, pivot, cells, (tab, source)) in all) {
      // Names are for the whole file here.
      var name = pivot.name;
      for (var i = 2; !names.add(name.toLowerCase()); i++) {
        name = '${pivot.name}_$i';
      }
      w.writeStartElement('data-pilot-table', prefix: 'table');
      w.writeAttribute('table:name', name);
      w.writeAttribute('table:target-range-address', _address(sheet, cells));
      w.writeAttribute('table:show-filter-button', 'false');
      final totals = switch ((pivot.columnTotals, pivot.rowTotals)) {
        (true, true) => 'both',
        (true, false) => 'column',
        (false, true) => 'row',
        _ => 'none',
      };
      w.writeAttribute('table:grand-total', totals);
      if (pivot.totalLabel case final label? when totals != 'none') {
        w.writeEmptyElement(
          'data-pilot-grand-total',
          prefix: 'table',
          attributes: {
            'table:display': 'true',
            'table:orientation': totals,
            'tableooo:display-name': label,
          },
        );
      }
      w.writeEmptyElement(
        'source-cell-range',
        prefix: 'table',
        attributes: {'table:cell-range-address': _address(tab, source)},
      );
      String field(int index) =>
          tab
              .cellOrNull(SmlCellRef(source.minCol + index, source.minRow))
              ?.asString ??
          '';
      void axis(int index, String orientation) {
        w.writeStartElement('data-pilot-field', prefix: 'table');
        w.writeAttribute('table:source-field-name', field(index));
        w.writeAttribute('table:orientation', orientation);
        w.writeAttribute('table:function', 'auto');
        w.writeEmptyElement(
          'data-pilot-level',
          prefix: 'table',
          attributes: const {'table:show-empty': 'false'},
        );
        w.writeEndElement();
      }

      axis(pivot.rowField, 'row');
      if (pivot.columnField case final column?) axis(column, 'column');
      final title = sheet
          .cellOrNull(
            SmlCellRef(
              cells.minCol + (pivot.columnField == null ? 1 : 0),
              cells.minRow,
            ),
          )
          ?.asString;
      w.writeEmptyElement(
        'data-pilot-field',
        prefix: 'table',
        attributes: {
          'table:source-field-name': field(pivot.dataField),
          if (title != null && title.isNotEmpty) 'tableooo:display-name': title,
          'table:orientation': 'data',
          'table:function': _functions[pivot.function]!,
        },
      );
      w.writeEndElement();
    }
    w.writeEndElement();
  }

  static String _address(SmlWorksheet sheet, SmlRange range) {
    final name = "'${sheet.name.replaceAll("'", "''")}'";
    return '$name.${range.start.a1}:$name.${range.end.a1}';
  }

  /// The pivot table that [element] describes, whose values are at [cells] of
  /// [sheet] and come from [source] of [tab].
  static SmlPivotTable? read(
    XmlElement element,
    SmlWorksheet sheet,
    SmlRange cells,
    SmlWorksheet tab,
    SmlRange source,
  ) {
    String? of(XmlElement node, String name) =>
        node.getAttribute(name, namespaceUri: _table);
    int index(String? name) {
      for (var col = source.minCol; col <= source.maxCol; col++) {
        final text = tab.cellOrNull(SmlCellRef(col, source.minRow))?.asString;
        if (text != null && text == name) return col - source.minCol;
      }
      return -1;
    }

    final fields = <String, List<XmlElement>>{};
    var known = true;
    for (final field in element.childrenNamed(
      'data-pilot-field',
      namespaceUri: _table,
    )) {
      // This one stands for the places of several values.
      if (of(field, 'is-data-layout-field') == 'true') continue;
      (fields[of(field, 'orientation') ?? 'hidden'] ??= []).add(field);
      known =
          known &&
          field.firstChild('data-pilot-groups', namespaceUri: _table) == null &&
          field.firstChild(
                'data-pilot-field-reference',
                namespaceUri: _table,
              ) ==
              null &&
          !_hides(field);
    }
    final rows = fields['row'] ?? const [];
    final columns = fields['column'] ?? const [];
    final data = fields['data'] ?? const [];
    if (rows.isEmpty || data.isEmpty) return null;
    final row = index(of(rows.first, 'source-field-name'));
    final column = columns.isEmpty
        ? null
        : index(of(columns.first, 'source-field-name'));
    final value = index(of(data.first, 'source-field-name'));
    if (row < 0 || value < 0 || (column ?? 0) < 0) return null;
    final function = _functions.entries
        .where((entry) => entry.value == of(data.first, 'function'))
        .firstOrNull
        ?.key;
    final totals = of(element, 'grand-total') ?? 'both';
    final corner = cells.minCol + (column == null ? 1 : 0);
    final title = sheet.cellOrNull(SmlCellRef(corner, cells.minRow))?.asString;
    return SmlPivotTable(
      name: of(element, 'name') ?? SmlPivotTable.defaultName,
      source: source,
      sourceSheetName: tab.name,
      rowField: row,
      columnField: column,
      dataField: value,
      function: function ?? SmlPivotFunction.sum,
      dataName:
          data.first.getAttribute(
            'display-name',
            namespaceUri: tableExtension,
          ) ??
          (title == null || title.isEmpty ? null : title),
      totalLabel: element
          // LibreOffice has this in its own namespace.
          .childrenNamed('data-pilot-grand-total')
          .map(
            (total) => total.getAttribute(
              'display-name',
              namespaceUri: tableExtension,
            ),
          )
          .nonNulls
          .firstOrNull,
      columnTotals: totals == 'both' || totals == 'column',
      rowTotals: totals == 'both' || totals == 'row',
      range: cells,
      canRefresh:
          known &&
          function != null &&
          rows.length == 1 &&
          columns.length <= 1 &&
          data.length == 1 &&
          !fields.containsKey('page') &&
          element
                  .firstChild('source-cell-range', namespaceUri: _table)
                  ?.firstChild('filter', namespaceUri: _table) ==
              null,
    )..readCaptions(sheet);
  }

  /// Whether [field] leaves out some of its values.
  static bool _hides(XmlElement field) =>
      field
          .firstChild('data-pilot-level', namespaceUri: _table)
          ?.firstChild('data-pilot-members', namespaceUri: _table)
          ?.childrenNamed('data-pilot-member', namespaceUri: _table)
          .any(
            (member) =>
                member.getAttribute('display', namespaceUri: _table) == 'false',
          ) ??
      false;
}
