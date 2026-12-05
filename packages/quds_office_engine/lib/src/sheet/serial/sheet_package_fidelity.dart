part of 'sheet_serial.dart';

// Keep text headers and their table column names consistent at export.
// Leave an existing column identity intact if a formula refers to it.
void _syncTableHeaders(SmlWorkbook book, OpcPackage package) {
  List<String>? structuredFormulas;
  for (final sheet in book.sheets) {
    final uri = sheet.sourcePartUri;
    if (uri == null) continue;
    final relationships = package.relationshipsFor(uri);
    for (final relationship in relationships.byType(
      '${OfficeNamespaces.r}/table',
    )) {
      if (relationship.targetMode != RelationshipTargetMode.internal) continue;
      final part = package.getPart(relationships.resolve(relationship));
      if (part == null) continue;
      final document = XmlDocument.parse(part.readText());
      final table = document.root;
      final ref = table?.getAttribute('ref');
      final columns = table
          ?.firstChild('tableColumns')
          ?.childrenNamed('tableColumn')
          .toList();
      if (ref == null ||
          columns == null ||
          table?.localName != 'table' ||
          table?.getAttribute('headerRowCount') == '0') {
        continue;
      }
      final SmlRange range;
      try {
        range = SmlRange.parse(ref);
      } on FormatException {
        continue;
      }
      if (range.minRow < 0 ||
          range.maxRow >= SmlWorksheet.excelRowCount ||
          range.maxCol >= SmlWorksheet.excelColumnCount ||
          range.maxCol - range.minCol + 1 != columns.length) {
        continue;
      }

      final currentNames = [
        for (final column in columns)
          decodeSpreadsheetString(column.getAttribute('name') ?? ''),
      ];
      final names = <String>[];
      for (var index = 0; index < columns.length; index++) {
        final cell = sheet.cellOrNull(
          SmlCellRef(range.minCol + index, range.minRow),
        );
        final value = cell?.value;
        names.add(
          cell?.formula == null && value is String && value.trim().isNotEmpty
              ? value
              : currentNames[index],
        );
      }
      if (names.map((name) => name.toLowerCase()).toSet().length !=
          names.length) {
        continue;
      }

      var modified = false;
      final activeNames = currentNames
          .map((name) => name.toLowerCase())
          .toList();
      for (final (index, column) in columns.indexed) {
        final existing = currentNames[index];
        final name = names[index];
        if (existing == name || existing.isEmpty) continue;
        final folded = activeNames[index];
        final updated = name.toLowerCase();
        if (updated != folded && activeNames.contains(updated)) continue;
        final escaped = folded.replaceAllMapped(
          RegExp(r"[\[\]#@']"),
          (match) => "'${match[0]}",
        );
        structuredFormulas ??= _tableHeaderFormulaTexts(package).toList();
        if (structuredFormulas.any(
          (formula) => formula.contains(folded) || formula.contains(escaped),
        )) {
          continue;
        }
        activeNames[index] = updated;
        column.setAttribute('name', encodeSpreadsheetString(name));
        modified = true;
      }
      if (modified) part.writeText(document.toXmlString());
    }
  }
}

Iterable<String> _tableHeaderFormulaTexts(OpcPackage package) sync* {
  const elements = {
    'f',
    'formula',
    'formula1',
    'formula2',
    'definedName',
    'calculatedColumnFormula',
    'totalsRowFormula',
  };
  for (final part in package.parts) {
    if (!part.contentType.endsWith('+xml') ||
        !_isStrictOfficeXml(part.contentType)) {
      continue;
    }
    final xml = package.getPart(part.uri)!.readText();
    if (!xml.contains('[')) continue;
    final reader = XmlPullReader(xml);
    while (reader.next()) {
      if (reader.eventType != XmlEventType.startElement ||
          !elements.contains(reader.localName)) {
        continue;
      }
      final text = SheetDeserializer._readText(reader);
      if (text.contains('[')) yield text.toLowerCase();
    }
  }
}

const _worksheetOrder = [
  'sheetPr',
  'dimension',
  'sheetViews',
  'sheetFormatPr',
  'cols',
  'sheetData',
  'sheetCalcPr',
  'sheetProtection',
  'protectedRanges',
  'scenarios',
  'autoFilter',
  'sortState',
  'dataConsolidate',
  'customSheetViews',
  'mergeCells',
  'phoneticPr',
  'conditionalFormatting',
  'dataValidations',
  'hyperlinks',
  'printOptions',
  'pageMargins',
  'pageSetup',
  'headerFooter',
  'rowBreaks',
  'colBreaks',
  'customProperties',
  'cellWatches',
  'ignoredErrors',
  'smartTags',
  'drawing',
  'legacyDrawing',
  'legacyDrawingHF',
  'picture',
  'oleObjects',
  'controls',
  'webPublishItems',
  'tableParts',
  'extLst',
];
const _workbookOrder = [
  'fileVersion',
  'fileSharing',
  'workbookPr',
  'workbookProtection',
  'bookViews',
  'sheets',
  'functionGroups',
  'externalReferences',
  'definedNames',
  'calcPr',
  'oleSize',
  'customWorkbookViews',
  'pivotCaches',
  'smartTagPr',
  'smartTagTypes',
  'webPublishing',
  'fileRecoveryPr',
  'webPublishObjects',
  'extLst',
];
const _pivotType = '${OfficeNamespaces.r}/pivotTable';
const _cacheType = '${OfficeNamespaces.r}/pivotCacheDefinition';

void _retargetExternalWorkbooks(OpcPackage? package, Map<int, String> files) {
  const workbookUri = '/xl/workbook.xml';
  const spreadsheet = OfficeNamespaces.x;
  const officeRelationships = OfficeNamespaces.r;
  const alternateNamespace =
      'http://schemas.microsoft.com/office/spreadsheetml/2021/extlinks2021';
  final part = package?.getPart(workbookUri);
  final references = part == null
      ? null
      : XmlDocument.parse(part.readText()).root
            ?.firstChild('externalReferences', namespaceUri: spreadsheet)
            ?.childrenNamed('externalReference', namespaceUri: spreadsheet);
  if (references == null) {
    throw StateError('The workbook has no external workbook references');
  }
  final workbookRelationships = package!.relationshipsFor(workbookUri);
  final validFilename = RegExp(
    r'^[a-z0-9][a-z0-9 ._-]*\.xlsx$',
    caseSensitive: false,
  );
  final updates = <void Function()>[];
  for (final MapEntry(key: index, value: filename) in files.entries) {
    if (index < 1 || index > references.length) {
      throw ArgumentError.value(index, 'external workbook index');
    }
    if (!validFilename.hasMatch(filename) || filename.trim() != filename) {
      throw ArgumentError.value(filename, 'linked XLSX filename');
    }
    final reference = references[index - 1];
    final id = reference.getAttribute('id', namespaceUri: officeRelationships);
    final link = id == null ? null : workbookRelationships.byId(id);
    final linkPart =
        link?.type == '$officeRelationships/externalLink' &&
            link?.targetMode == RelationshipTargetMode.internal
        ? package.getPart(workbookRelationships.resolve(link!))
        : null;
    final document = linkPart == null
        ? null
        : XmlDocument.parse(linkPart.readText());
    final externalBook = document?.root?.firstChild(
      'externalBook',
      namespaceUri: spreadsheet,
    );
    final targetId = externalBook?.getAttribute(
      'id',
      namespaceUri: officeRelationships,
    );
    final targets = linkPart == null
        ? null
        : package.relationshipsFor(linkPart.uri);
    final primary = targetId == null ? null : targets?.byId(targetId);
    if (primary?.type != '$officeRelationships/externalLinkPath' ||
        primary?.targetMode != RelationshipTargetMode.external) {
      throw StateError('External workbook $index has no file target');
    }
    final alternate = externalBook!.firstChild(
      'alternateUrls',
      namespaceUri: alternateNamespace,
    );
    updates.add(() {
      if (alternate != null) {
        for (final child in alternate.childElements) {
          final id = child.getAttribute(
            'id',
            namespaceUri: officeRelationships,
          );
          if (id != null &&
              id != targetId &&
              targets!.byId(id)?.type == primary!.type) {
            targets.removeById(id);
          }
        }
        externalBook.children.remove(alternate);
        linkPart!.writeText(document!.toXmlString());
      }
      targets!.removeById(primary!.id);
      targets.add(
        type: primary.type,
        target: Uri.encodeComponent(filename),
        id: primary.id,
        targetMode: RelationshipTargetMode.external,
      );
    });
  }
  for (final update in updates) {
    update();
  }
}

void _readExternalCellValues(
  XmlElement? workbook,
  OpcPackage package,
  RelationshipCollection relationships,
  SmlWorkbook book,
) {
  const x = OfficeNamespaces.x;
  final references = workbook
      ?.firstChild('externalReferences', namespaceUri: x)
      ?.childrenNamed('externalReference', namespaceUri: x);
  if (references == null) return;
  for (final (index, reference) in references.indexed) {
    final id = reference.getAttribute('id', namespaceUri: OfficeNamespaces.r);
    final link = id == null ? null : relationships.byId(id);
    if (link == null ||
        link.type != '${OfficeNamespaces.r}/externalLink' ||
        link.targetMode != RelationshipTargetMode.internal) {
      continue;
    }
    final part = package.getPart(relationships.resolve(link));
    if (part == null) continue;
    XmlElement? root;
    try {
      root = XmlDocument.parse(part.readText()).root;
    } on FormatException {
      continue;
    }
    if (root?.localName != 'externalLink' || root?.namespaceUri != x) continue;
    // Only read the package cache. The externalBook target is never resolved.
    final externalBook = root!.firstChild('externalBook', namespaceUri: x);
    final names = externalBook
        ?.firstChild('sheetNames', namespaceUri: x)
        ?.childrenNamed('sheetName', namespaceUri: x);
    final data = externalBook?.firstChild('sheetDataSet', namespaceUri: x);
    if (names == null || data == null) continue;
    for (final sheet in data.childrenNamed('sheetData', namespaceUri: x)) {
      final sheetIndex = int.tryParse(sheet.getAttribute('sheetId') ?? '');
      final refreshError = sheet.getAttribute('refreshError');
      if (sheetIndex == null ||
          sheetIndex < 0 ||
          sheetIndex >= names.length ||
          refreshError == '1' ||
          refreshError == 'true') {
        continue;
      }
      final name = names[sheetIndex].getAttribute('val')?.toLowerCase();
      if (name == null || name.isEmpty) continue;
      for (final row in sheet.childrenNamed('row', namespaceUri: x)) {
        for (final cell in row.childrenNamed('cell', namespaceUri: x)) {
          final address = cell.getAttribute('r')?.toUpperCase();
          final raw = cell.firstChild('v', namespaceUri: x)?.text;
          if (address == null || raw == null) continue;
          final value = switch (cell.getAttribute('t')) {
            null || 'n' => double.tryParse(raw),
            'str' => raw,
            'b' when raw == '1' || raw == '0' => raw == '1',
            'e' when raw.isNotEmpty => FormulaErrorValue(raw),
            _ => null,
          };
          if (value != null && (value is! double || value.isFinite)) {
            book.externalCellValues[(index + 1, name, address)] = value;
          }
        }
      }
    }
  }
}

String _preserveSheetParts(
  String? source,
  String generated,
  Set<String> modeled,
  List<String> order, {
  void Function(XmlElement)? update,
}) {
  if (source == null || source.trim().isEmpty) {
    if (update == null) return generated;
    final doc = XmlDocument.parse(generated);
    update(doc.root!);
    return doc.toXmlString();
  }
  final old = XmlDocument.parse(source);
  final current = XmlDocument.parse(generated);
  final root = old.root!;
  for (final a in current.root!.attributes) {
    root.setAttribute(
      a.localName,
      a.value,
      prefix: a.prefix,
      namespaceUri: a.namespaceUri,
    );
  }
  final replacements = <String, List<XmlElement>>{};
  for (final child in current.root!.childElements) {
    if (!modeled.contains(child.localName) &&
        root.firstChild(child.localName, namespaceUri: child.namespaceUri) !=
            null) {
      continue;
    }
    (replacements[child.localName] ??= []).add(child.copy()..parent = root);
  }
  // Native extensions can be legal only at particular positions. Keep every
  // retained element in its original order and replace modeled children in
  // place. Only newly introduced elements need a schema-order insertion.
  final sourceChildren = List<XmlNode>.of(root.children);
  root.children.clear();
  for (final child in sourceChildren) {
    if (child is XmlElement &&
        child.namespaceUri == OfficeNamespaces.x &&
        modeled.contains(child.localName)) {
      root.children.addAll(replacements.remove(child.localName) ?? const []);
    } else {
      root.children.add(child);
    }
  }
  for (final name in order) {
    final elements = replacements.remove(name);
    if (elements == null) continue;
    final rank = order.indexOf(name);
    final next = root.children.indexWhere((child) {
      return child is XmlElement &&
          child.namespaceUri == OfficeNamespaces.x &&
          order.indexOf(child.localName) > rank;
    });
    root.children.insertAll(next < 0 ? root.children.length : next, elements);
  }
  for (final elements in replacements.values) {
    root.children.addAll(elements);
  }
  update?.call(root);
  return old.toXmlString();
}

// Hyperlink ranges remain in native XML. The cell model projects single cells
// without expanding a range across an entire worksheet.
SmlCellRef? _worksheetHyperlinkRef(String? ref) {
  if (ref == null ||
      !RegExp(r'^\$?[A-Za-z]{1,3}\$?[1-9][0-9]{0,6}$').hasMatch(ref)) {
    return null;
  }
  final cell = SmlCellRef.parse(ref);
  return cell.col < SmlWorksheet.excelColumnCount &&
          cell.row < SmlWorksheet.excelRowCount
      ? cell
      : null;
}

String? _worksheetHyperlinkTarget(
  RelationshipCollection relationships, {
  String? id,
  String? location,
}) {
  if (id == null) {
    return location == null || location.isEmpty ? null : '#$location';
  }
  final link = relationships.byId(id);
  if (link == null ||
      link.type != RelationshipTypes.hyperlink ||
      link.targetMode != RelationshipTargetMode.external ||
      link.target.isEmpty) {
    return null;
  }
  if (location == null || location.isEmpty) return link.target;
  return "${link.target.split('#').first}#$location";
}

void _updateWorksheetHyperlinks(
  XmlElement worksheet,
  SmlWorksheet sheet,
  RelationshipCollection relationships,
) {
  const x = OfficeNamespaces.x;
  final pending = <String, String>{
    for (final cell in sheet.allCells)
      if (cell.hyperlink case final target? when target.isNotEmpty)
        cell.ref.a1: target,
  };
  var hyperlinks = worksheet.firstChild('hyperlinks', namespaceUri: x);
  if (hyperlinks == null) {
    if (pending.isEmpty) return;
    hyperlinks = XmlElement(localName: 'hyperlinks', namespaceUri: x)
      ..parent = worksheet;
    final rank = _worksheetOrder.indexOf('hyperlinks');
    final next = worksheet.children.indexWhere(
      (node) =>
          node is XmlElement &&
          node.namespaceUri == x &&
          _worksheetOrder.indexOf(node.localName) > rank,
    );
    worksheet.children.insert(
      next < 0 ? worksheet.children.length : next,
      hyperlinks,
    );
  }

  for (final node
      in hyperlinks.childrenNamed('hyperlink', namespaceUri: x).toList()) {
    final ref = _worksheetHyperlinkRef(node.getAttribute('ref'));
    if (ref == null) continue;
    final id = node.getAttribute('id', namespaceUri: OfficeNamespaces.r);
    final previous = _worksheetHyperlinkTarget(
      relationships,
      id: id,
      location: node.getAttribute('location'),
    );
    final target = pending.remove(ref.a1);
    if (previous == null && target == null) continue;
    if (target == null) {
      hyperlinks.children.remove(node);
    } else if (target != previous) {
      _setWorksheetHyperlink(
        node,
        relationships,
        target,
        wasExternal: id != null,
      );
    }
  }

  for (final entry in pending.entries) {
    final node = XmlElement(localName: 'hyperlink', namespaceUri: x)
      ..setAttribute('ref', entry.key);
    _setWorksheetHyperlink(node, relationships, entry.value);
    hyperlinks.addChild(node);
  }

  if (hyperlinks.childElements.isEmpty) worksheet.children.remove(hyperlinks);
}

void _setWorksheetHyperlink(
  XmlElement node,
  RelationshipCollection relationships,
  String target, {
  bool wasExternal = false,
}) {
  const r = OfficeNamespaces.r;
  node.removeAttribute('id', namespaceUri: r);
  node.removeAttribute('location', namespaceUri: '');
  final external =
      !target.startsWith('#') &&
      (Uri.tryParse(target)?.hasScheme == true ||
          wasExternal && !target.contains('!'));
  if (!external) {
    node.setAttribute(
      'location',
      target.startsWith('#') ? target.substring(1) : target,
    );
    return;
  }

  final link =
      relationships
          .byType(RelationshipTypes.hyperlink)
          .where(
            (link) =>
                link.targetMode == RelationshipTargetMode.external &&
                link.target == target,
          )
          .firstOrNull ??
      relationships.add(
        type: RelationshipTypes.hyperlink,
        target: target,
        targetMode: RelationshipTargetMode.external,
      );
  node.setAttribute(
    'r',
    r,
    prefix: 'xmlns',
    namespaceUri: 'http://www.w3.org/2000/xmlns/',
  );
  node.setAttribute('id', link.id, prefix: 'r', namespaceUri: r);
}

void _readPivots(SmlWorksheet sheet, OpcPackage package, String sheetUri) {
  final rels = package.relationshipsFor(sheetUri);
  for (final relationship in rels.byType(_pivotType)) {
    final uri = rels.resolve(relationship);
    final part = package.getPart(uri);
    if (part == null) continue;
    final root = XmlDocument.parse(part.readText()).root!;
    final cacheRels = package.relationshipsFor(uri);
    final cache = cacheRels.firstByType(_cacheType);
    if (cache == null) continue;
    final cacheUri = cacheRels.resolve(cache);
    final cachePart = package.getPart(cacheUri);
    if (cachePart == null) continue;
    final source = XmlDocument.parse(
      cachePart.readText(),
    ).root?.firstChild('cacheSource')?.firstChild('worksheetSource');
    final ref = source?.getAttribute('ref');
    if (ref == null) continue;
    sheet.pivots.add(
      SmlPivotTable(
        source: SmlRange.parse(ref),
        rowField:
            int.tryParse(
              root
                      .firstChild('rowFields')
                      ?.firstChild('field')
                      ?.getAttribute('x') ??
                  '0',
            ) ??
            0,
        dataField:
            int.tryParse(
              root
                      .firstChild('dataFields')
                      ?.firstChild('dataField')
                      ?.getAttribute('fld') ??
                  '1',
            ) ??
            1,
        name: root.getAttribute('name') ?? 'Pivot',
        sourcePartUri: uri,
        cachePartUri: cacheUri,
        sourceSheetName: source?.getAttribute('sheet'),
      ),
    );
  }
}

void _writePivots(
  SmlWorkbook book,
  SmlWorksheet sheet,
  OpcPackage package,
  String sheetUri,
) {
  final rels = package.relationshipsFor(sheetUri);
  final active = <String>{};
  final workbook = XmlDocument.parse(
    package.getPart('/xl/workbook.xml')!.readText(),
  );
  XmlElement? caches = workbook.root!.firstChild('pivotCaches');
  final wbRels = package.relationshipsFor('/xl/workbook.xml');
  for (final pivot in sheet.pivots) {
    final sourceSheet =
        book.sheets
            .where((s) => s.name == (pivot.sourceSheetName ?? sheet.name))
            .firstOrNull ??
        sheet;
    final range = '${pivot.source.start.a1}:${pivot.source.end.a1}';
    String? uri = pivot.sourcePartUri;
    String? cacheUri = pivot.cachePartUri;
    if (uri == null || cacheUri == null) {
      var n = 1;
      while (package.getPart('/xl/pivotTables/pivotTable$n.xml') != null ||
          package.getPart('/xl/pivotCache/pivotCacheDefinition$n.xml') !=
              null) {
        n++;
      }
      uri = '/xl/pivotTables/pivotTable$n.xml';
      cacheUri = '/xl/pivotCache/pivotCacheDefinition$n.xml';
      var cacheId = 1;
      final ids =
          caches
              ?.childrenNamed('pivotCache')
              .map((e) => int.tryParse(e.getAttribute('cacheId') ?? '') ?? 0)
              .toSet() ??
          <int>{};
      while (ids.contains(cacheId)) {
        cacheId++;
      }
      final fields = pivot.source.maxCol - pivot.source.minCol + 1;
      final cache = XmlWriter()
        ..writeStartDocument()
        ..writeStartElement('pivotCacheDefinition')
        ..writeAttribute('xmlns', OfficeNamespaces.x)
        ..writeAttribute('refreshOnLoad', '1')
        ..writeAttribute('saveData', '0');
      cache.writeStartElement('cacheSource');
      cache.writeAttribute('type', 'worksheet');
      cache.writeEmptyElement(
        'worksheetSource',
        attributes: {'ref': range, 'sheet': sourceSheet.name},
      );
      cache.writeEndElement();
      cache.writeStartElement('cacheFields');
      cache.writeAttribute('count', '$fields');
      for (int col = 0; col < fields; col++) {
        final title = sourceSheet
            .cell(SmlCellRef(pivot.source.minCol + col, pivot.source.minRow))
            .asString;
        cache.writeEmptyElement(
          'cacheField',
          attributes: {'name': title.isEmpty ? 'Column ${col + 1}' : title},
        );
      }
      cache.writeEndElement();
      cache.writeEndElement();
      package.createPart(
        cacheUri,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.pivotCacheDefinition+xml',
        utf8.encode(cache.toXml()),
      );
      final table = XmlWriter()
        ..writeStartDocument()
        ..writeStartElement('pivotTableDefinition')
        ..writeAttribute('xmlns', OfficeNamespaces.x)
        ..writeAttribute('name', pivot.name)
        ..writeAttribute('cacheId', '$cacheId')
        ..writeAttribute('dataCaption', 'Values');
      final origin = SmlCellRef(pivot.source.maxCol + 2, 0);
      table.writeEmptyElement(
        'location',
        attributes: {
          'ref': '${origin.a1}:${SmlCellRef(origin.col + 1, 2).a1}',
          'firstHeaderRow': '1',
          'firstDataRow': '1',
          'firstDataCol': '1',
        },
      );
      table.writeStartElement('pivotFields');
      table.writeAttribute('count', '$fields');
      for (int col = 0; col < fields; col++) {
        table.writeEmptyElement(
          'pivotField',
          attributes: {
            if (col == pivot.rowField) 'axis': 'axisRow',
            if (col == pivot.dataField) 'dataField': '1',
          },
        );
      }
      table.writeEndElement();
      table.writeStartElement('rowFields');
      table.writeAttribute('count', '1');
      table.writeEmptyElement('field', attributes: {'x': '${pivot.rowField}'});
      table.writeEndElement();
      table.writeStartElement('dataFields');
      table.writeAttribute('count', '1');
      table.writeEmptyElement(
        'dataField',
        attributes: {
          'name': 'Sum',
          'fld': '${pivot.dataField}',
          'subtotal': 'sum',
        },
      );
      table.writeEndElement();
      table.writeEndElement();
      package.createPart(
        uri,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.pivotTable+xml',
        utf8.encode(table.toXml()),
      );
      package
          .relationshipsFor(uri)
          .add(type: _cacheType, target: OpcUris.relativize(uri, cacheUri));
      final cacheRel = wbRels.add(
        type: _cacheType,
        target: OpcUris.relativize('/xl/workbook.xml', cacheUri),
      );
      caches ??= XmlElement(localName: 'pivotCaches');
      caches.addChild(
        XmlElement(localName: 'pivotCache')
          ..setAttribute('cacheId', '$cacheId')
          ..setAttribute('id', cacheRel.id, prefix: 'r'),
      );
      pivot.sourcePartUri = uri;
      pivot.cachePartUri = cacheUri;
      pivot.sourceSheetName = sourceSheet.name;
    } else {
      final table = XmlDocument.parse(package.getPart(uri)!.readText());
      // The cache belongs to the pivot table through its package relationship
      // and cacheId, not an r:id attribute on pivotTableDefinition. Some
      // producers emit both; retain the relationship and normalize that XML.
      table.root!.removeAttribute('id', namespaceUri: OfficeNamespaces.r);
      table.root!.setAttribute('name', pivot.name);
      table.root!
          .firstChild('rowFields')
          ?.firstChild('field')
          ?.setAttribute('x', '${pivot.rowField}');
      table.root!
          .firstChild('dataFields')
          ?.firstChild('dataField')
          ?.setAttribute('fld', '${pivot.dataField}');
      package.getPart(uri)!.writeText(table.toXmlString());
      final cache = XmlDocument.parse(package.getPart(cacheUri)!.readText());
      final source = cache.root!
          .firstChild('cacheSource')
          ?.firstChild('worksheetSource');
      source?.setAttribute('ref', range);
      source?.setAttribute('sheet', sourceSheet.name);
      cache.root!.setAttribute('refreshOnLoad', '1');
      package.getPart(cacheUri)!.writeText(cache.toXmlString());
    }
    final rel =
        rels
            .byType(_pivotType)
            .where((r) => rels.resolve(r) == uri)
            .firstOrNull ??
        rels.add(type: _pivotType, target: OpcUris.relativize(sheetUri, uri));
    active.add(rel.id);
  }
  for (final rel in rels.byType(_pivotType).toList()) {
    if (!active.contains(rel.id)) rels.removeById(rel.id);
  }
  if (caches != null) {
    workbook.root!.setAttribute('r', OfficeNamespaces.r, prefix: 'xmlns');
    if (workbook.root!.firstChild('pivotCaches') == null) {
      workbook.root!.addChild(caches);
    }
    package.getPart('/xl/workbook.xml')!.writeText(workbook.toXmlString());
  }
}
