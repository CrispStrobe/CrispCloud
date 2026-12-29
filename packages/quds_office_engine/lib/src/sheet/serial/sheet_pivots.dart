part of 'sheet_serial.dart';

const _pivotType = '${OfficeNamespaces.r}/pivotTable';
const _cacheType = '${OfficeNamespaces.r}/pivotCacheDefinition';
const _recordsType = '${OfficeNamespaces.r}/pivotCacheRecords';
const _pivotOrder = [
  'location',
  'pivotFields',
  'rowFields',
  'rowItems',
  'colFields',
  'colItems',
  'pageFields',
  'dataFields',
  'formats',
  'conditionalFormats',
  'chartFormats',
  'pivotHierarchies',
  'pivotTableStyleInfo',
  'filters',
  'rowHierarchiesUsage',
  'colHierarchiesUsage',
  'extLst',
];

XmlElement _pivotNode(
  String name, [
  Map<String, Object?> attributes = const {},
  List<XmlElement> children = const [],
]) {
  final node = XmlElement(localName: name, namespaceUri: OfficeNamespaces.x);
  for (final MapEntry(:key, :value) in attributes.entries) {
    if (value != null) node.setAttribute(key, '$value');
  }
  for (final child in children) {
    node.addChild(child);
  }
  return node;
}

/// Puts [child] where [order] has it, in place of one that is there.
void _putInOrder(XmlElement root, XmlElement child, List<String> order) {
  final index = root.children.indexWhere(
    (node) => node is XmlElement && node.localName == child.localName,
  );
  child.parent = root;
  if (index >= 0) {
    root.children[index] = child;
    return;
  }
  final place = order.indexOf(child.localName);
  final next = root.children.indexWhere(
    (node) => node is XmlElement && order.indexOf(node.localName) > place,
  );
  root.children.insert(next < 0 ? root.children.length : next, child);
}

/// The pivot table in the part [uri], or null if its source is no range or name
/// of this file. The part then stays as it is.
SmlPivotTable? _readPivot(OpcPackage package, String uri) {
  final part = package.getPart(uri);
  final root = part == null ? null : XmlDocument.parse(part.readText()).root;
  final relationships = package.relationshipsFor(uri);
  final link = relationships.firstByType(_cacheType);
  if (root == null || link == null) return null;
  final cacheUri = relationships.resolve(link);
  final cachePart = package.getPart(cacheUri);
  final cache = cachePart == null
      ? null
      : XmlDocument.parse(cachePart.readText()).root;
  final source = cache
      ?.firstChild('cacheSource')
      ?.firstChild('worksheetSource');
  if (source == null ||
      source.getAttribute('id', namespaceUri: OfficeNamespaces.r) != null) {
    return null;
  }
  SmlRange? cells(String? ref) {
    try {
      return ref == null ? null : SmlRange.parse(ref);
    } on FormatException {
      return null;
    }
  }

  final name = source.getAttribute('name');
  final ref = cells(source.getAttribute('ref'));
  if (name == null && ref == null) return null;
  List<XmlElement> all(String list, String item) =>
      root.firstChild(list)?.childrenNamed(item) ?? const [];
  int field(XmlElement? node, String attribute) =>
      int.tryParse(node?.getAttribute(attribute) ?? '') ?? 0;
  bool on(String attribute) =>
      root.getAttribute(attribute) != '0' &&
      root.getAttribute(attribute) != 'false';
  final location = root.firstChild('location');
  final rows = all('rowFields', 'field');
  final columns = all('colFields', 'field');
  final data = all('dataFields', 'dataField');
  final fields = all('pivotFields', 'pivotField');
  final cacheFields =
      cache!.firstChild('cacheFields')?.childrenNamed('cacheField') ??
      const <XmlElement>[];
  final row = field(rows.firstOrNull, 'x');
  final column = columns.isEmpty ? null : field(columns.first, 'x');
  final value = data.isEmpty ? 1 : field(data.first, 'fld');
  final subtotal = data.firstOrNull?.getAttribute('subtotal') ?? 'sum';
  final function = SmlPivotFunction.values
      .where((function) => function.name == subtotal)
      .firstOrNull;
  bool plain(int index) {
    if (index < 0 || index >= fields.length || index >= cacheFields.length) {
      return false;
    }
    final items = fields[index].firstChild('items')?.childrenNamed('item');
    return fields[index].getAttribute('sortType') != 'descending' &&
        cacheFields[index].firstChild('fieldGroup') == null &&
        !(items ?? const <XmlElement>[]).any(
          (item) => const {'1', 'true'}.contains(item.getAttribute('h')),
        );
  }

  final canRefresh =
      rows.length == 1 &&
      columns.length <= 1 &&
      data.length == 1 &&
      function != null &&
      plain(row) &&
      (column == null || plain(column)) &&
      value >= 0 &&
      value < cacheFields.length &&
      !cacheFields.any((field) => field.getAttribute('formula') != null) &&
      const {null, 'normal'}.contains(data.first.getAttribute('showDataAs')) &&
      root.firstChild('pageFields') == null &&
      root.firstChild('filters') == null &&
      root.firstChild('pivotHierarchies') == null &&
      field(location, 'firstDataCol') == 1 &&
      field(location, 'firstDataRow') == (column == null ? 1 : 2);
  return SmlPivotTable(
    source: ref ?? SmlRange.parse('A1:A1'),
    sourceName: name,
    sourceSheetName: source.getAttribute('sheet'),
    rowField: row,
    columnField: column,
    dataField: value,
    function: function ?? SmlPivotFunction.sum,
    name: root.getAttribute('name') ?? 'Pivot',
    dataName: data.firstOrNull?.getAttribute('name'),
    totalLabel: root.getAttribute('grandTotalCaption'),
    blankLabel: [
      for (final field in fields)
        ...?field.firstChild('items')?.childrenNamed('item'),
    ].map((item) => item.getAttribute('n')).nonNulls.firstOrNull,
    rowTotals: on('rowGrandTotals'),
    columnTotals: on('colGrandTotals'),
    range: cells(location?.getAttribute('ref')),
    styleName: root.firstChild('pivotTableStyleInfo')?.getAttribute('name'),
    canRefresh: canRefresh,
    sourcePartUri: uri,
    cachePartUri: cacheUri,
  );
}

void _readPivots(SmlWorksheet sheet, OpcPackage package, String sheetUri) {
  final relationships = package.relationshipsFor(sheetUri);
  for (final link in relationships.byType(_pivotType)) {
    if (link.targetMode != RelationshipTargetMode.internal) continue;
    final pivot = _readPivot(package, relationships.resolve(link));
    if (pivot != null) sheet.pivots.add(pivot..readCaptions(sheet));
  }
}

void _writePivots(
  SmlWorkbook book,
  SmlWorksheet sheet,
  OpcPackage package,
  String sheetUri,
) {
  final relationships = package.relationshipsFor(sheetUri);
  final links = {
    for (final link in relationships.byType(_pivotType))
      if (link.targetMode == RelationshipTargetMode.internal)
        relationships.resolve(link): link,
  };
  if (sheet.pivots.isEmpty && links.isEmpty) return;
  final active = <String>{};
  for (final pivot in sheet.pivots) {
    final found = pivot.sourceIn(book, sheet);
    if (pivot.sourcePartUri == null ||
        package.getPart(pivot.sourcePartUri!) == null) {
      // One without a file cannot be made up without its source.
      if (found == null) continue;
      _writeNewPivot(book, sheet, package, pivot, found);
    } else if (pivot.isChanged && found != null) {
      _writeNewPivot(book, sheet, package, pivot, found);
    } else {
      _updatePivot(package, pivot, found);
    }
    final uri = pivot.sourcePartUri!;
    active.add(uri);
    package.detachedParts.removeAll({uri, pivot.cachePartUri});
    if (!links.containsKey(uri)) {
      relationships.add(
        type: _pivotType,
        target: OpcUris.relativize(sheetUri, uri),
      );
    }
  }
  for (final MapEntry(key: uri, value: link) in links.entries) {
    // Those that could not be read are still there.
    if (active.contains(uri) || _readPivot(package, uri) == null) continue;
    package.detachedParts.add(uri);
    relationships.removeById(link.id);
  }
}

/// Whether a pivot table that is still used, beside [except], has this cache.
bool _isCacheUsed(OpcPackage package, String cacheUri, {String? except}) =>
    package.parts.any(
      (part) =>
          part.contentType.contains('pivotTable+xml') &&
          part.uri != except &&
          !package.detachedParts.contains(part.uri) &&
          package
              .relationshipsFor(part.uri)
              .byType(_cacheType)
              .any(
                (link) =>
                    package.relationshipsFor(part.uri).resolve(link) ==
                    cacheUri,
              ),
    );

/// Gives the caches of pivot tables their places in the workbook, and takes
/// away those of pivot tables that are gone.
void _writePivotCaches(SmlWorkbook book, OpcPackage package) {
  const workbookUri = '/xl/workbook.xml';
  final relationships = package.relationshipsFor(workbookUri);
  final wanted = {
    for (final sheet in book.sheets)
      for (final pivot in sheet.pivots)
        if (pivot.cachePartUri case final uri?
            when package.getPart(uri) != null)
          uri,
  };
  final gone = {
    for (final uri in package.detachedParts)
      for (final link in package.relationshipsFor(uri).byType(_cacheType))
        package.relationshipsFor(uri).resolve(link),
  }..removeWhere((uri) => wanted.contains(uri) || _isCacheUsed(package, uri));
  if (wanted.isEmpty && gone.isEmpty) return;
  final part = package.getPart(workbookUri)!;
  final document = XmlDocument.parse(part.readText());
  final root = document.root!;
  final caches = root.firstChild('pivotCaches') ?? _pivotNode('pivotCaches');
  String? idOf(XmlElement cache) =>
      cache.getAttribute('id', namespaceUri: OfficeNamespaces.r);
  final links = {
    for (final link in relationships.byType(_cacheType))
      relationships.resolve(link): link,
  };
  for (final uri in gone) {
    final link = links.remove(uri);
    if (link == null) continue;
    package.detachedParts.add(uri);
    relationships.removeById(link.id);
    caches.children.removeWhere(
      (node) => node is XmlElement && idOf(node) == link.id,
    );
  }
  final numbers = <String, int>{};
  int next() {
    final used = {
      for (final cache in caches.childrenNamed('pivotCache'))
        int.tryParse(cache.getAttribute('cacheId') ?? '') ?? 0,
    };
    var id = 1;
    while (used.contains(id)) {
      id++;
    }
    return id;
  }

  for (final uri in wanted) {
    final link =
        links[uri] ??
        relationships.add(
          type: _cacheType,
          target: OpcUris.relativize(workbookUri, uri),
        );
    var cache = caches
        .childrenNamed('pivotCache')
        .where((cache) => idOf(cache) == link.id)
        .firstOrNull;
    if (cache == null) {
      cache = _pivotNode('pivotCache', {'cacheId': next()})
        ..setAttribute(
          'id',
          link.id,
          prefix: 'r',
          namespaceUri: OfficeNamespaces.r,
        );
      caches.addChild(cache);
    }
    numbers[uri] = int.tryParse(cache.getAttribute('cacheId') ?? '') ?? 1;
  }
  root.setAttribute('r', OfficeNamespaces.r, prefix: 'xmlns');
  if (caches.childElements.isEmpty) {
    root.children.remove(caches);
  } else {
    _putInOrder(root, caches, _workbookOrder);
  }
  part.writeText(document.toXmlString());
  for (final sheet in book.sheets) {
    for (final pivot in sheet.pivots) {
      final id = numbers[pivot.cachePartUri];
      final own = pivot.sourcePartUri == null
          ? null
          : package.getPart(pivot.sourcePartUri!);
      if (id == null || own == null) continue;
      final table = XmlDocument.parse(own.readText());
      if (table.root!.getAttribute('cacheId') == '$id') continue;
      table.root!.setAttribute('cacheId', '$id');
      own.writeText(table.toXmlString());
    }
  }
}

/// Changes what may have moved in a pivot table that is otherwise as it was.
void _updatePivot(
  OpcPackage package,
  SmlPivotTable pivot,
  (SmlWorksheet, SmlRange)? found,
) {
  final part = package.getPart(pivot.sourcePartUri!)!;
  final table = XmlDocument.parse(part.readText());
  // The cache belongs to the pivot table through its package relationship
  // and cacheId, not an r:id attribute on pivotTableDefinition. Some
  // producers emit both; retain the relationship and normalize that XML.
  table.root!.removeAttribute('id', namespaceUri: OfficeNamespaces.r);
  table.root!.setAttribute('name', pivot.name);
  if (pivot.range case final cells?) {
    table.root!
        .firstChild('location')
        ?.setAttribute('ref', '${cells.start.a1}:${cells.end.a1}');
  }
  part.writeText(table.toXmlString());
  final cachePart = package.getPart(pivot.cachePartUri!)!;
  final cache = XmlDocument.parse(cachePart.readText());
  // Its source may be in another file, or a sheet that was deleted.
  if (found == null) {
    // A name may be a formula that finds its cells.
    if (pivot.sourceName != null) return;
    cache.root!.removeAttribute('refreshOnLoad');
  } else {
    _putPivotSource(cache.root!, pivot, found);
    cache.root!.setAttribute('refreshOnLoad', '1');
  }
  cachePart.writeText(cache.toXmlString());
}

void _putPivotSource(
  XmlElement cache,
  SmlPivotTable pivot,
  (SmlWorksheet, SmlRange) found,
) {
  final (tab, cells) = found;
  final source = cache.firstChild('cacheSource')?.firstChild('worksheetSource');
  if (source == null) return;
  for (final name in ['ref', 'sheet', 'name']) {
    source.removeAttribute(name);
  }
  if (pivot.sourceName case final name?) {
    source.setAttribute('name', name);
  } else {
    source
      ..setAttribute('ref', '${cells.start.a1}:${cells.end.a1}')
      ..setAttribute('sheet', tab.name);
    pivot.sourceSheetName = tab.name;
  }
}

void _writeNewPivot(
  SmlWorkbook book,
  SmlWorksheet sheet,
  OpcPackage package,
  SmlPivotTable pivot,
  (SmlWorksheet, SmlRange) found,
) {
  final (tab, source) = found;
  final result = pivot.calculate(tab, source);
  final styles = book.styles;
  String freeUri(String base) {
    var number = 1;
    while (package.getPart('$base$number.xml') != null) {
      number++;
    }
    return '$base$number.xml';
  }

  var uri = pivot.sourcePartUri;
  if (uri == null || package.getPart(uri) == null) {
    uri = freeUri('/xl/pivotTables/pivotTable');
    package.createPart(
      uri,
      'application/vnd.openxmlformats-officedocument.spreadsheetml.pivotTable+xml',
      utf8.encode(''),
    );
  }
  var cacheUri = pivot.cachePartUri;
  if (cacheUri == null ||
      package.getPart(cacheUri) == null ||
      _isCacheUsed(package, cacheUri, except: uri)) {
    cacheUri = freeUri('/xl/pivotCache/pivotCacheDefinition');
    package.createPart(
      cacheUri,
      'application/vnd.openxmlformats-officedocument.spreadsheetml.pivotCacheDefinition+xml',
      utf8.encode(''),
    );
  }
  final links = package.relationshipsFor(uri);
  for (final link in links.byType(_cacheType).toList()) {
    links.removeById(link.id);
  }
  links.add(type: _cacheType, target: OpcUris.relativize(uri, cacheUri));
  // The records would have to be those of the new items. Without them, other
  // programs read the source again.
  final cacheLinks = package.relationshipsFor(cacheUri);
  for (final link in cacheLinks.byType(_recordsType).toList()) {
    package.detachedParts.add(cacheLinks.resolve(link));
    cacheLinks.removeById(link.id);
  }

  final taken = <String>{};
  var nameless = false;
  final names = [
    for (var col = source.minCol; col <= source.maxCol; col++)
      () {
        final text =
            tab.cellOrNull(SmlCellRef(col, source.minRow))?.asString ?? '';
        nameless = nameless || text.isEmpty;
        final base = text.isEmpty ? 'Column ${col - source.minCol + 1}' : text;
        var name = base;
        for (var i = 2; !taken.add(name.toLowerCase()); i++) {
          name = '$base$i';
        }
        return name;
      }(),
  ];
  final cache = _pivotNode(
    'pivotCacheDefinition',
    {
      'xmlns': OfficeNamespaces.x,
      'saveData': 0,
      // Others complain about a source with an empty heading.
      'refreshOnLoad': nameless ? null : 1,
      'createdVersion': 6,
      'refreshedVersion': 6,
      'minRefreshableVersion': 3,
      'recordCount': source.maxRow - source.minRow,
    },
    [
      _pivotNode(
        'cacheSource',
        {'type': 'worksheet'},
        [_pivotNode('worksheetSource')],
      ),
      _pivotNode(
        'cacheFields',
        {'count': names.length},
        [
          for (final (index, name) in names.indexed)
            _pivotNode(
              'cacheField',
              {'name': encodeSpreadsheetString(name), 'numFmtId': 0},
              [
                if (index == pivot.rowField)
                  _sharedItems(result.rows, book)
                else if (index == pivot.columnField)
                  _sharedItems(result.columns, book)
                else
                  _pivotNode(
                    'sharedItems',
                    _sharedKinds([
                      for (
                        var row = source.minRow + 1;
                        row <= source.maxRow;
                        row++
                      )
                        (
                          value: tab
                              .cellOrNull(
                                SmlCellRef(source.minCol + index, row),
                              )
                              ?.value,
                          style: 0,
                        ),
                    ], null),
                  ),
              ],
            ),
        ],
      ),
    ],
  );
  _putPivotSource(cache, pivot, found);
  package.getPart(cacheUri)!.writeText(XmlDocument(root: cache).toXmlString());

  final part = package.getPart(uri)!;
  final before = part.readText();
  final root = before.isEmpty
      ? _pivotNode('pivotTableDefinition', {
          'xmlns': OfficeNamespaces.x,
          'cacheId': 0,
          'applyNumberFormats': 0,
          'applyBorderFormats': 0,
          'applyFontFormats': 0,
          'applyPatternFormats': 0,
          'applyAlignmentFormats': 0,
          'applyWidthHeightFormats': 1,
          'dataCaption': 'Values',
          'updatedVersion': 6,
          'minRefreshableVersion': 3,
          'createdVersion': 6,
          'useAutoFormatting': 1,
          'itemPrintTitles': 1,
          'indent': 0,
          'compact': 0,
          'compactData': 0,
          'multipleFieldFilters': 0,
        })
      : XmlDocument.parse(before).root!;
  root
    ..removeAttribute('id', namespaceUri: OfficeNamespaces.r)
    ..setAttribute('name', pivot.name);
  void flag(String name, bool value) =>
      value ? root.removeAttribute(name) : root.setAttribute(name, '0');
  flag('rowGrandTotals', pivot.rowTotals);
  flag('colGrandTotals', pivot.columnTotals);
  if (pivot.totalLabel case final label?) {
    root.setAttribute('grandTotalCaption', label);
  } else {
    root.removeAttribute('grandTotalCaption');
  }
  final compact = root.getAttribute('compact') != '0';
  final cells =
      pivot.range ??
      SmlRange(
        SmlCellRef(source.maxCol + 2, source.minRow),
        SmlCellRef(
          source.maxCol + 1 + result.cells.first.length,
          source.minRow + result.cells.length - 1,
        ),
      );
  XmlElement items(List<SmlPivotItem> all) => _pivotNode(
    'items',
    {'count': all.length + 1},
    [
      for (final (i, item) in all.indexed)
        _pivotNode('item', {
          'n': item.value == null ? pivot.blankLabel : null,
          'x': i,
        }),
      _pivotNode('item', {'t': 'default'}),
    ],
  );
  List<XmlElement> places(int count, bool total) => [
    for (var i = 0; i < count; i++)
      _pivotNode('i', {}, [
        _pivotNode('x', {if (i > 0) 'v': i}),
      ]),
    if (total) _pivotNode('i', {'t': 'grand'}, [_pivotNode('x')]),
  ];
  XmlElement listed(String name, List<XmlElement> children) =>
      _pivotNode(name, {'count': children.length}, children);
  // Others refuse a name that is one of the fields, too.
  var title =
      pivot.dataName ??
      '${result.cells.first[pivot.columnField == null ? 1 : 0]}';
  while (taken.contains(title.toLowerCase())) {
    title += ' ';
  }
  var format = 'General';
  if (styles != null &&
      pivot.function != SmlPivotFunction.count &&
      pivot.function != SmlPivotFunction.countNums) {
    for (var row = source.minRow + 1; row <= source.maxRow; row++) {
      final cell = tab.cellOrNull(
        SmlCellRef(source.minCol + pivot.dataField, row),
      );
      if (cell?.value is! num) continue;
      format = styles.numberFormatCodeAt(cell!.styleIndex);
      break;
    }
  }
  final column = pivot.columnField;
  // What a program knows about single items no longer fits them.
  root.children.removeWhere(
    (node) =>
        node is XmlElement &&
        const {
          'colFields',
          'formats',
          'conditionalFormats',
          'chartFormats',
        }.contains(node.localName),
  );
  for (final child in [
    _pivotNode('location', {
      'ref': '${cells.start.a1}:${cells.end.a1}',
      'firstHeaderRow': 1,
      'firstDataRow': pivot.headerRows,
      'firstDataCol': 1,
    }),
    listed('pivotFields', [
      for (var i = 0; i < names.length; i++)
        _pivotNode(
          'pivotField',
          {
            if (i == pivot.rowField)
              'axis': 'axisRow'
            else if (i == column)
              'axis': 'axisCol',
            if (i == pivot.dataField) 'dataField': 1,
            if (!compact) ...{'compact': 0, 'outline': 0},
            'showAll': 0,
          },
          [
            if (i == pivot.rowField)
              items(result.rows)
            else if (i == column)
              items(result.columns),
          ],
        ),
    ]),
    listed('rowFields', [
      _pivotNode('field', {'x': pivot.rowField}),
    ]),
    listed('rowItems', places(result.rows.length, pivot.columnTotals)),
    if (column != null) ...[
      listed('colFields', [
        _pivotNode('field', {'x': column}),
      ]),
      listed('colItems', places(result.columns.length, pivot.rowTotals)),
    ] else
      listed('colItems', [_pivotNode('i')]),
    listed('dataFields', [
      _pivotNode('dataField', {
        'name': title,
        'fld': pivot.dataField,
        if (pivot.function != SmlPivotFunction.sum)
          'subtotal': pivot.function.name,
        'baseField': 0,
        'baseItem': 0,
        if (format != 'General') 'numFmtId': styles!.numFmtId(format),
      }),
    ]),
    if (pivot.styleName case final style?)
      root.firstChild('pivotTableStyleInfo') ??
          _pivotNode('pivotTableStyleInfo', {
            'name': style,
            'showRowHeaders': 1,
            'showColHeaders': 1,
            'showRowStripes': 0,
            'showColStripes': 0,
            'showLastColumn': 1,
          }),
  ]) {
    _putInOrder(root, child, _pivotOrder);
  }
  part.writeText(XmlDocument(root: root).toXmlString());
  pivot
    ..sourcePartUri = uri
    ..cachePartUri = cacheUri
    ..isChanged = false;
}

/// The values that the rows or columns of a pivot table stand for.
XmlElement _sharedItems(List<SmlPivotItem> items, SmlWorkbook book) =>
    _pivotNode(
      'sharedItems',
      {..._sharedKinds(items, book), 'count': items.length},
      [
        for (final item in items)
          switch (item.value) {
            final num value when _isPivotDate(item, book) => _pivotNode('d', {
              'v': _pivotDate(value, book),
            }),
            final num value => _pivotNode('n', {'v': value}),
            final bool value => _pivotNode('b', {'v': value ? 1 : 0}),
            final String value when SmlPivotTable.isError(value) => _pivotNode(
              'e',
              {'v': value},
            ),
            null => _pivotNode('m'),
            final value => _pivotNode('s', {
              'v': encodeSpreadsheetString('$value'),
            }),
          },
      ],
    );

bool _isPivotDate(SmlPivotItem item, SmlWorkbook book) =>
    item.value is num &&
    book.styles != null &&
    isSpreadsheetDateFormat(book.styles!.numberFormatCodeAt(item.style));

String _pivotDate(num value, SmlWorkbook book) => excelSerialToDate(
  value + (book.uses1904Dates ? 1462 : 0).toDouble(),
).toIso8601String().substring(0, 19);

/// What kinds of values there are among [items], as other programs expect it.
/// Without a [book], dates are numbers.
Map<String, Object> _sharedKinds(List<SmlPivotItem> items, SmlWorkbook? book) {
  final numbers = <num>[];
  final dates = <num>[];
  var (blank, text) = (false, false);
  for (final item in items) {
    switch (item.value) {
      case null || '':
        blank = true;
      case final num value:
        (book != null && _isPivotDate(item, book) ? dates : numbers).add(value);
      default:
        text = true;
    }
  }
  if (numbers.isEmpty && dates.isEmpty) {
    return {if (blank && text) 'containsBlank': 1};
  }
  final kinds = [text, numbers.isNotEmpty, dates.isNotEmpty];
  num least(List<num> values) => values.reduce(math.min);
  num most(List<num> values) => values.reduce(math.max);
  return {
    if (!text && !blank) 'containsSemiMixedTypes': 0,
    if (dates.isNotEmpty && !text && numbers.isEmpty) 'containsNonDate': 0,
    if (dates.isNotEmpty) 'containsDate': 1,
    if (!text) 'containsString': 0,
    if (blank) 'containsBlank': 1,
    if (kinds.where((kind) => kind).length > 1) 'containsMixedTypes': 1,
    if (numbers.isNotEmpty) ...{
      'containsNumber': 1,
      if (numbers.every((value) => value == value.roundToDouble()))
        'containsInteger': 1,
      'minValue': least(numbers),
      'maxValue': most(numbers),
    },
    if (dates.isNotEmpty) ...{
      'minDate': _pivotDate(least(dates), book!),
      'maxDate': _pivotDate(most(dates) + 1, book),
    },
  };
}
