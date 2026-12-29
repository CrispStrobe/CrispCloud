part of 'sheet_serial.dart';

const _tableRelationship = '${OfficeNamespaces.r}/table';
const _tableContentType =
    'application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml';

/// The table that a part of a file has, or null if it cannot be read.
SmlTable? _readTable(PackagePart part) {
  final root = XmlDocument.parse(part.readText()).root;
  if (root == null || root.localName != 'table') return null;
  final name = root.getAttribute('displayName') ?? root.getAttribute('name');
  final ref = root.getAttribute('ref');
  if (name == null || name.isEmpty || ref == null) return null;
  final SmlRange range;
  try {
    range = SmlRange.parse(ref);
  } on FormatException {
    return null;
  }
  final columns = [
    for (final column
        in root.firstChild('tableColumns')?.childrenNamed('tableColumn') ??
            const <XmlElement>[])
      decodeSpreadsheetString(column.getAttribute('name') ?? ''),
  ];
  if (range.minRow < 0 ||
      range.maxRow >= SmlWorksheet.excelRowCount ||
      range.maxCol >= SmlWorksheet.excelColumnCount ||
      range.maxCol - range.minCol + 1 != columns.length) {
    return null;
  }
  final style = root.firstChild('tableStyleInfo');
  bool flag(String name) =>
      SheetDeserializer._readBoolean(style?.getAttribute(name));
  return SmlTable(
    name: name,
    range: range,
    headerRow: root.getAttribute('headerRowCount') != '0',
    totalsRow:
        (int.tryParse(root.getAttribute('totalsRowCount') ?? '') ?? 0) > 0,
    styleName: style?.getAttribute('name'),
    bandedRows: flag('showRowStripes'),
    bandedColumns: flag('showColumnStripes'),
    emphasizesFirstColumn: flag('showFirstColumn'),
    emphasizesLastColumn: flag('showLastColumn'),
    columnNames: columns,
    sourcePartUri: part.uri,
  );
}

/// Gives each table of [sheet] its part. Returns the relationships of all
/// tables of the sheet, or null if they are those that it had.
List<String>? _syncTableParts(
  SmlWorksheet sheet,
  OpcPackage package,
  String sheetUri,
) {
  final relationships = package.relationshipsFor(sheetUri);
  final before = [
    for (final relation in relationships.byType(_tableRelationship))
      if (relation.targetMode == RelationshipTargetMode.internal) relation,
  ];
  if (before.isEmpty && sheet.tables.isEmpty) return null;
  final kept = {for (final table in sheet.tables) ?table.sourcePartUri};
  final ids = <String>[];
  final used = <String>{};
  var changed = false;
  for (final relation in before) {
    final uri = relationships.resolve(relation);
    if (sheet.importedTableParts.contains(uri) && !kept.contains(uri)) {
      // It stays in the package, as the table may come back.
      package.detachedParts.add(uri);
      relationships.removeById(relation.id);
      changed = true;
    } else {
      ids.add(relation.id);
      used.add(uri);
    }
  }
  final written = <SmlTable>[];
  for (final table in sheet.tables) {
    final uri = table.sourcePartUri;
    final isNew = uri == null || package.getPart(uri) == null;
    if (isNew) {
      // Others refuse whole files over tables that they cannot have.
      final others = SmlWorksheet(name: sheet.name, sheetId: sheet.sheetId)
        ..tables.addAll(written)
        ..merges.addAll(sheet.merges);
      if (SmlTables.problem(
            others,
            table.range,
            header: table.headerRow,
            totals: table.totalsRow,
          ) !=
          null) {
        continue;
      }
      var number = 1;
      while (package.getPart('/xl/tables/table$number.xml') != null) {
        number++;
      }
      table.sourcePartUri = '/xl/tables/table$number.xml';
      package.createPart(
        table.sourcePartUri!,
        _tableContentType,
        utf8.encode(''),
      );
    }
    written.add(table);
    sheet.importedTableParts.add(table.sourcePartUri!);
    if (used.add(table.sourcePartUri!)) {
      ids.add(
        relationships
            .add(
              type: _tableRelationship,
              target: OpcUris.relativize(sheetUri, table.sourcePartUri!),
            )
            .id,
      );
      changed = true;
    }
  }
  return changed ? ids : null;
}

/// Puts the names, places and headers of the tables into their parts, and new
/// names of columns into the formulas of the file.
void _writeTableParts(SmlWorkbook book, OpcPackage package) {
  final renames = <String, Map<String, String>>{};
  Set<int>? ids;
  for (final sheet in book.sheets) {
    for (final table in sheet.tables) {
      final uri = table.sourcePartUri;
      final part = uri == null ? null : package.getPart(uri);
      if (part == null) continue;
      final text = part.readText();
      final isNew = text.isEmpty;
      if (isNew) {
        ids ??= {
          for (final entry in package.parts)
            if (entry.contentType == _tableContentType)
              ?int.tryParse(
                RegExp(
                      r'<(?:\w+:)?table\b[^>]*?\sid="(\d+)"',
                    ).firstMatch(package.getPart(entry.uri)!.readText())?[1] ??
                    '',
              ),
        };
      }
      final document = isNew
          ? XmlDocument(root: _newTable(ids!))
          : XmlDocument.parse(text);
      final root = document.root!;
      final names = _syncTable(root, sheet, table, book.shownText);
      if (names.isNotEmpty) {
        (renames[table.name.toLowerCase()] ??= {}).addAll(names);
      }
      final next = document.toXmlString();
      if (isNew || next != XmlDocument.parse(text).toXmlString()) {
        part.writeText(next);
      }
    }
  }
  if (renames.isNotEmpty) _renameTableColumns(package, renames);
}

XmlElement _newTable(Set<int> ids) {
  var id = 1;
  while (!ids.add(id)) {
    id++;
  }
  final root = XmlElement(localName: 'table', namespaceUri: OfficeNamespaces.x)
    ..setAttribute('xmlns', OfficeNamespaces.x)
    ..setAttribute('id', '$id')
    ..setAttribute('name', '')
    ..setAttribute('displayName', '')
    ..setAttribute('ref', '')
    ..setAttribute('totalsRowShown', '0');
  for (final name in ['autoFilter', 'tableColumns', 'tableStyleInfo']) {
    root.addChild(_formulaElement(root, name));
  }
  return root;
}

/// The columns by which [filter] hides rows, with the texts that it shows.
Iterable<({int column, bool blank, List<String> texts})> _filterColumns(
  SmlWorksheet sheet,
  SmlAutoFilter filter,
  String Function(SmlCell cell) shown,
) => [
  for (final MapEntry(key: column, value: hidden)
      in filter.hiddenValues.entries)
    if (hidden.isNotEmpty)
      (
        column: column,
        blank: !hidden.contains(''),
        texts: filter.visibleTexts(sheet, column, shown),
      ),
];

/// Changes [root] to what [table] is now. Returns the columns that have other
/// names than formulas may have, by their old names in lower case.
Map<String, String> _syncTable(
  XmlElement root,
  SmlWorksheet sheet,
  SmlTable table,
  String Function(SmlCell cell) shown,
) {
  void set(XmlElement element, String name, String value, [String? absent]) {
    final now = element.getAttribute(name);
    if (now == value || now == null && value == absent) return;
    value == absent && now != null
        ? element.removeAttribute(name)
        : element.setAttribute(name, value);
  }

  final range = table.range;
  String address(SmlRange range) => '${range.start.a1}:${range.end.a1}';
  final known =
      root.getAttribute('displayName') ?? root.getAttribute('name') ?? '';
  if (known != table.name) {
    root
      ..setAttribute('name', table.name)
      ..setAttribute('displayName', table.name);
  }
  final moved =
      root.getAttribute('ref') != address(range) ||
      ((int.tryParse(root.getAttribute('totalsRowCount') ?? '') ?? 0) > 0) !=
          table.totalsRow ||
      (root.getAttribute('headerRowCount') != '0') != table.headerRow;
  set(root, 'ref', address(range));
  set(root, 'headerRowCount', table.headerRow ? '1' : '0', '1');
  if (table.totalsRow) root.removeAttribute('totalsRowShown');
  set(root, 'totalsRowCount', table.totalsRow ? '1' : '0', '0');

  var filter = root.firstChild('autoFilter');
  final own = SmlTables.filterOf(sheet, table);
  final other = own == null ? sheet.autoFilter?.range : null;
  if (!table.headerRow ||
      own == null && table.hadFilter ||
      other != null &&
          other.minRow <= range.maxRow &&
          other.maxRow >= range.minRow &&
          other.minCol <= range.maxCol &&
          other.maxCol >= range.minCol) {
    // As in Excel, only what has a header can be filtered, and only once.
    if (filter != null) root.children.remove(filter);
  } else if (filter != null || own != null) {
    if (filter == null) {
      filter = _formulaElement(root, 'autoFilter');
      root.children.insert(0, filter..parent = root);
    }
    if (moved || filter.getAttribute('ref') == null) {
      filter.setAttribute('ref', address(table.filterRange));
    }
    if (own != null && !own.retainsNativeSettings) {
      filter.childrenNamed('filterColumn').forEach(filter.children.remove);
      for (final (index, (:column, :blank, :texts)) in _filterColumns(
        sheet,
        own,
        shown,
      ).indexed) {
        final filters = _formulaElement(root, 'filters', {
          if (blank) 'blank': '1',
        });
        for (final text in texts) {
          filters.addChild(_formulaElement(root, 'filter', {'val': text}));
        }
        filter.children.insert(
          index,
          _formulaElement(root, 'filterColumn', {'colId': '$column'})
            ..parent = filter
            ..addChild(filters),
        );
      }
    }
  }

  final columns = root.firstChild('tableColumns')!;
  var list = columns.childrenNamed('tableColumn');
  final count = range.maxCol - range.minCol + 1;
  if (list.length != count || columns.getAttribute('count') != '$count') {
    list.skip(count).forEach(columns.children.remove);
    var id = list.fold(
      0,
      (id, column) =>
          math.max(id, int.tryParse(column.getAttribute('id') ?? '') ?? 0),
    );
    for (var i = list.length; i < count; i++) {
      columns.addChild(
        _formulaElement(root, 'tableColumn', {'id': '${++id}', 'name': ''}),
      );
    }
    columns.setAttribute('count', '$count');
    list = columns.childrenNamed('tableColumn');
  }
  final renamed = <String, String>{};
  for (final (index, column) in list.indexed) {
    final old = decodeSpreadsheetString(column.getAttribute('name') ?? '');
    final name = table.headerName(sheet, range.minCol + index);
    if (name.isEmpty) continue;
    for (final before in {old, ?table.columnNames.elementAtOrNull(index)}) {
      if (before.isNotEmpty && before != name) {
        renamed[before.toLowerCase()] = name;
      }
    }
    if (old != name) {
      column.setAttribute('name', encodeSpreadsheetString(name));
    }
    if (table.totalsRow &&
        column.getAttribute('totalsRowFunction') == null &&
        column.getAttribute('totalsRowLabel') == null) {
      _describeTotal(
        column,
        sheet.cellOrNull(SmlCellRef(range.minCol + index, range.maxRow)),
        name,
      );
    }
  }
  // Two columns may have swapped their names, which formulas then keep.
  final current = {
    for (var col = range.minCol; col <= range.maxCol; col++)
      table.headerName(sheet, col).toLowerCase(),
  };
  renamed.removeWhere((before, _) => current.contains(before));

  final style = root.firstChild('tableStyleInfo');
  if (style != null) {
    if (table.styleName case final name?) {
      set(style, 'name', name);
    } else {
      style.removeAttribute('name');
    }
    set(style, 'showFirstColumn', table.emphasizesFirstColumn ? '1' : '0');
    set(style, 'showLastColumn', table.emphasizesLastColumn ? '1' : '0');
    set(style, 'showRowStripes', table.bandedRows ? '1' : '0');
    set(style, 'showColumnStripes', table.bandedColumns ? '1' : '0');
  }
  return renamed;
}

/// What the row of totals says and calculates in [column].
void _describeTotal(XmlElement column, SmlCell? cell, String name) {
  const functions = {
    '101': 'average',
    '102': 'countNums',
    '103': 'count',
    '104': 'max',
    '105': 'min',
    '107': 'stdDev',
    '109': 'sum',
    '110': 'var',
  };
  final formula = cell?.formula;
  if (formula != null) {
    final match = RegExp(
      r'^=?SUBTOTAL\((\d+)[,;].*\)$',
      caseSensitive: false,
    ).firstMatch(formula.trim());
    final function = functions[match?[1]];
    if (function != null && formula.contains('[')) {
      column.setAttribute('totalsRowFunction', function);
      return;
    }
    column
      ..setAttribute('totalsRowFunction', 'custom')
      ..addChild(
        _formulaElement(column, 'totalsRowFormula')
          ..text = formula.startsWith('=') ? formula.substring(1) : formula,
      );
  } else if (cell?.value case final String text when text.isNotEmpty) {
    column.setAttribute('totalsRowLabel', encodeSpreadsheetString(text));
  }
}

void _renameTableColumns(
  OpcPackage package,
  Map<String, Map<String, String>> renames,
) {
  const elements = {
    'f',
    'formula',
    'formula1',
    'formula2',
    'definedName',
    'calculatedColumnFormula',
    'totalsRowFormula',
  };
  for (final entry in package.parts.toList()) {
    if (!entry.contentType.endsWith('+xml') ||
        !_isStrictOfficeXml(entry.contentType)) {
      continue;
    }
    final part = package.getPart(entry.uri)!;
    final xml = part.readText();
    if (!xml.contains('[')) continue;
    final document = XmlDocument.parse(xml);
    var changed = false;
    void visit(XmlElement element) {
      if (elements.contains(element.localName) &&
          element.childElements.isEmpty) {
        final before = element.text;
        final after = FormulaTables.renameColumns(before, renames);
        if (after != before) {
          element.text = after;
          changed = true;
        }
      }
      element.childElements.toList().forEach(visit);
    }

    if (document.root case final root?) visit(root);
    if (changed) part.writeText(document.toXmlString());
  }
}

const _sparklineExtension = '{05C60535-1F16-4fd2-B633-F4F36F0B64E0}';

final _sparklineSource = RegExp(
  r"^(?:('(?:[^']|'')+'|[^'!\[\]:]+)!)?"
  r'(\$?[A-Za-z]{1,3}\$?\d+)(?::(\$?[A-Za-z]{1,3}\$?\d+))?$',
);

/// One `sparkline` of a group, or null if it has a name in place of cells.
SmlSparkline? _readSparkline(
  XmlElement group,
  XmlElement native,
  String sheetName,
  SmlStyleSheet? styles,
) {
  final source = _sparklineSource.firstMatch(
    native.firstChild('f')?.text.trim() ?? '',
  );
  final anchor = native.firstChild('sqref')?.text.trim() ?? '';
  if (source == null || !RegExp(r'^\$?[A-Za-z]{1,3}\$?\d+$').hasMatch(anchor)) {
    return null;
  }
  String? color(String name) {
    final element = group.firstChild(name);
    if (element == null) return null;
    final rgb = SmlStyleSheet.resolveColor(
      rgb: element.getAttribute('rgb'),
      theme: element.getAttribute('theme'),
      indexed: element.getAttribute('indexed'),
      tint: element.getAttribute('tint'),
      themeColors: styles?.themeColors ?? const [],
      indexedColors: styles?.indexedColors ?? const [],
    );
    return rgb.isEmpty ? null : rgb.toUpperCase();
  }

  bool flag(String name) =>
      SheetDeserializer._readBoolean(group.getAttribute(name));
  var owner = source[1];
  if (owner != null && owner.startsWith("'")) {
    owner = owner.substring(1, owner.length - 1).replaceAll("''", "'");
  }
  final start = source[2]!.replaceAll(r'$', '');
  return SmlSparkline(
    source: SmlRange.parse(
      '$start:${source[3]?.replaceAll(r'$', '') ?? start}',
    ),
    sourceSheetName: owner?.toLowerCase() == sheetName.toLowerCase()
        ? null
        : owner,
    anchor: SmlCellRef.parse(anchor.replaceAll(r'$', '')),
    kind: switch (group.getAttribute('type')) {
      'column' => SmlSparklineKind.column,
      'stacked' => SmlSparklineKind.winLoss,
      _ => SmlSparklineKind.line,
    },
    colorRgb: color('colorSeries') ?? SmlSparkline.defaultColor,
    negativeRgb: flag('negative') ? color('colorNegative') : null,
    markers: flag('markers'),
  );
}

Iterable<(XmlElement, XmlElement)> _nativeSparklines(XmlElement groups) sync* {
  for (final group in groups.childrenNamed('sparklineGroup')) {
    for (final native
        in group.firstChild('sparklines')?.childrenNamed('sparkline') ??
            const <XmlElement>[]) {
      yield (group, native);
    }
  }
}

/// Puts the sparklines of [sheet] into the extensions of its XML. Those that
/// the file had keep all that they had there.
void _updateSparklines(XmlElement root, SmlWorksheet sheet) {
  Object key(SmlSparkline line) => (
    line.source.start.a1,
    line.source.end.a1,
    (line.sourceSheetName ?? sheet.name).toLowerCase(),
    line.anchor.a1,
    line.kind,
  );
  final left = <Object, List<SmlSparkline>>{};
  for (final line in sheet.sparklines) {
    (left[key(line)] ??= []).add(line);
  }
  var list = root.firstChild('extLst');
  for (final extension in list?.childElements.toList() ?? <XmlElement>[]) {
    final groups = extension.firstChild('sparklineGroups');
    if (groups == null) continue;
    for (final (group, native) in _nativeSparklines(groups).toList()) {
      final line = _readSparkline(group, native, sheet.name, null);
      if (line == null || (left[key(line)]?.isNotEmpty ?? false)) {
        if (line != null) left[key(line)]!.removeLast();
        continue;
      }
      native.parent!.children.remove(native);
      if (group.firstChild('sparklines')!.childElements.isEmpty) {
        groups.children.remove(group);
      }
    }
    if (groups.childElements.isEmpty) list!.children.remove(extension);
  }
  final added = [for (final lines in left.values) ...lines];
  if (added.isNotEmpty) {
    if (list == null) {
      root.addChild(list = _formulaElement(root, 'extLst'));
    }
    var groups = list.childElements
        .map((extension) => extension.firstChild('sparklineGroups'))
        .nonNulls
        .firstOrNull;
    XmlElement x14(String name) => XmlElement(
      localName: name,
      prefix: groups?.prefix ?? 'x14',
      namespaceUri: OfficeNamespaces.x14,
    );
    if (groups == null) {
      groups = x14('sparklineGroups')
        ..setAttribute('xmlns:xm', OfficeNamespaces.xm);
      list.addChild(
        _formulaElement(root, 'ext', {'uri': _sparklineExtension})
          ..setAttribute('xmlns:x14', OfficeNamespaces.x14)
          ..addChild(groups),
      );
    }
    final looks = <Object, XmlElement>{};
    for (final line in added) {
      final sparklines = looks.putIfAbsent(
        (line.kind, line.colorRgb, line.negativeRgb, line.markers),
        () {
          final group = x14('sparklineGroup');
          if (line.kind != SmlSparklineKind.line) {
            group.setAttribute(
              'type',
              line.kind == SmlSparklineKind.column ? 'column' : 'stacked',
            );
          }
          group.setAttribute('displayEmptyCellsAs', 'gap');
          if (line.markers) group.setAttribute('markers', '1');
          if (line.negativeRgb != null) group.setAttribute('negative', '1');
          void color(String name, String rgb) =>
              group.addChild(x14(name)..setAttribute('rgb', 'FF$rgb'));
          color('colorSeries', line.colorRgb);
          color('colorNegative', line.negativeRgb ?? 'D00000');
          color('colorAxis', '000000');
          for (final name in ['Markers', 'First', 'Last', 'High', 'Low']) {
            color('color$name', line.colorRgb);
          }
          final sparklines = x14('sparklines');
          group.addChild(sparklines);
          groups!.addChild(group);
          return sparklines;
        },
      );
      XmlElement value(String name, String text) => XmlElement(
        localName: name,
        prefix: 'xm',
        namespaceUri: OfficeNamespaces.xm,
      )..addText(text);
      final owner = (line.sourceSheetName ?? sheet.name).replaceAll("'", "''");
      final (start, end) = (line.source.start.a1, line.source.end.a1);
      sparklines.addChild(
        x14('sparkline')
          ..addChild(
            value('f', "'$owner'!$start${start == end ? '' : ':$end'}"),
          )
          ..addChild(value('sqref', line.anchor.a1)),
      );
    }
  }
  if (list != null && list.childElements.isEmpty) root.children.remove(list);
}

/// Earlier versions kept tables and sparklines in parts of their own, which
/// nothing refers to and no other program reads.
void _readPrivateExtras(SmlWorksheet sheet, OpcPackage package) {
  Iterable<XmlElement> items(String name) => XmlDocument.parse(
    package.getPart('/xl/${name}s${sheet.sheetId}.xml')?.readText() ??
        '<none/>',
  ).root!.childrenNamed(name);
  for (final item in items('table')) {
    final ref = item.getAttribute('ref');
    if (ref == null) continue;
    sheet.tables.add(
      SmlTable(
        name: item.getAttribute('name') ?? 'Table',
        range: SmlRange.parse(ref),
        headerRow: item.getAttribute('headerRow') != '0',
        bandedRows: item.getAttribute('bandedRows') != '0',
      ),
    );
  }
  for (final item in items('sparkline')) {
    final (ref, source) = (
      item.getAttribute('ref'),
      item.getAttribute('sqref'),
    );
    if (ref == null || source == null) continue;
    sheet.sparklines.add(
      SmlSparkline(
        anchor: SmlCellRef.parse(ref),
        source: SmlRange.parse(source),
        kind: item.getAttribute('type') == 'column'
            ? SmlSparklineKind.column
            : SmlSparklineKind.line,
      ),
    );
  }
}

void _dropPrivateExtras(OpcPackage package) {
  for (final part in package.parts.toList()) {
    if (part.contentType == OfficeContentTypes.sheetWorksheet &&
        RegExp(r'^/xl/(?:tables|sparklines)\d+\.xml$').hasMatch(part.uri)) {
      package.deletePart(part.uri);
    }
  }
}
