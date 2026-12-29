part of 'sheet_serial.dart';

const _protectionAttributes = [
  'password',
  'algorithmName',
  'hashValue',
  'saltValue',
  'spinCount',
  'sheet',
  'objects',
  'scenarios',
  'formatCells',
  'formatColumns',
  'formatRows',
  'insertColumns',
  'insertRows',
  'insertHyperlinks',
  'deleteColumns',
  'deleteRows',
  'selectLockedCells',
  'sort',
  'autoFilter',
  'pivotTables',
  'selectUnlockedCells',
];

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
  // Each reference has its number, even if nothing is known of its file.
  book.externalBooks
    ..clear()
    ..addAll([for (final _ in references) SmlExternalBook('')]);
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
    final targetId = externalBook?.getAttribute(
      'id',
      namespaceUri: OfficeNamespaces.r,
    );
    final target = targetId == null
        ? null
        : package.relationshipsFor(part.uri).byId(targetId)?.target;
    book.externalBooks[index] = SmlExternalBook(
      target ?? '',
      sheets: [
        for (final name in names ?? const <XmlElement>[])
          name.getAttribute('val') ?? '',
      ],
    );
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

/// Writes what [book] knows of other files, and returns the relationships of
/// the new parts. Packages that have such parts keep them.
List<String> _writeExternalBooks(
  SmlWorkbook book,
  OpcPackage package,
  RelationshipCollection relationships,
) {
  if (book.externalBooks.isEmpty) return const [];
  final source = package.getPart('/xl/workbook.xml')?.readText() ?? '';
  if (source.contains('externalReferences')) return const [];
  const r = OfficeNamespaces.r;
  final ids = <String>[];
  for (final (index, external) in book.externalBooks.indexed) {
    final values = <String, List<(SmlCellRef, Object)>>{};
    for (final MapEntry(key: (number, sheet, address), :value)
        in book.externalCellValues.entries) {
      if (number != index + 1) continue;
      (values[sheet] ??= []).add((SmlCellRef.parse(address), value));
    }
    final w = XmlWriter()
      ..writeStartDocument()
      ..writeStartElement('externalLink')
      ..writeAttribute('xmlns', OfficeNamespaces.x)
      ..writeStartElement('externalBook')
      ..writeNamespace('r', r)
      ..writeAttribute('r:id', 'rId1');
    if (external.sheets.isNotEmpty) {
      w.writeStartElement('sheetNames');
      for (final name in external.sheets) {
        w.writeEmptyElement('sheetName', attributes: {'val': name});
      }
      w
        ..writeEndElement()
        ..writeStartElement('sheetDataSet');
      for (final (sheet, name) in external.sheets.indexed) {
        final cells = values[name.toLowerCase()] ?? const [];
        w
          ..writeStartElement('sheetData')
          ..writeAttribute('sheetId', '$sheet');
        final rows = <int, List<(SmlCellRef, Object)>>{};
        for (final cell in cells) {
          (rows[cell.$1.row] ??= []).add(cell);
        }
        for (final row in rows.keys.toList()..sort()) {
          w
            ..writeStartElement('row')
            ..writeAttribute('r', '${row + 1}');
          for (final (ref, value)
              in rows[row]!..sort((a, b) => a.$1.col.compareTo(b.$1.col))) {
            w
              ..writeStartElement('cell')
              ..writeAttribute('r', ref.a1);
            final type = switch (value) {
              bool() => 'b',
              FormulaErrorValue() => 'e',
              num() => null,
              _ => 'str',
            };
            if (type != null) w.writeAttribute('t', type);
            w
              ..writeStartElement('v')
              ..writeText(switch (value) {
                final bool value => value ? '1' : '0',
                final double value
                    when value == value.roundToDouble() && value.abs() < 1e15 =>
                  '${value.toInt()}',
                _ => '$value',
              })
              ..writeEndElement()
              ..writeEndElement();
          }
          w.writeEndElement();
        }
        w.writeEndElement();
      }
      w.writeEndElement();
    }
    w
      ..writeEndElement()
      ..writeEndElement();
    var number = index + 1;
    while (package.getPart('/xl/externalLinks/externalLink$number.xml') !=
        null) {
      number++;
    }
    final uri = '/xl/externalLinks/externalLink$number.xml';
    package.createPart(
      uri,
      'application/vnd.openxmlformats-officedocument.spreadsheetml'
      '.externalLink+xml',
      utf8.encode(w.toXml()),
    );
    package
        .relationshipsFor(uri)
        .add(
          type: '$r/externalLinkPath',
          target: external.target.isEmpty ? 'unknown.xlsx' : external.target,
          id: 'rId1',
          targetMode: RelationshipTargetMode.external,
        );
    ids.add(
      relationships
          .add(
            type: '$r/externalLink',
            target: 'externalLinks/externalLink$number.xml',
          )
          .id,
    );
  }
  return ids;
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
