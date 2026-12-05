part of 'sheet_serial.dart';

const _strictBase = OfficeNamespaces.strictBase;
const _strictRelationships = '$_strictBase/officeDocument/relationships';
const _strictSpreadsheet = '$_strictBase/spreadsheetml/main';
const _sheetNamespaces = {
  _strictSpreadsheet: OfficeNamespaces.x,
  _strictRelationships: OfficeNamespaces.r,
  '$_strictBase/drawingml/main': OfficeNamespaces.a,
  '$_strictBase/drawingml/chart': OfficeNamespaces.c,
  '$_strictBase/drawingml/spreadsheetDrawing': OfficeNamespaces.xdr,
  '$_strictBase/officeDocument/extendedProperties':
      OfficeNamespaces.extendedProperties,
  '$_strictBase/officeDocument/customProperties':
      OfficeNamespaces.customProperties,
  '$_strictBase/officeDocument/docPropsVTypes': OfficeNamespaces.docPropsVt,
};

const _strictOfficeXmlTypes = {
  OfficeContentTypes.spreadsheetDrawing,
  OfficeContentTypes.theme,
  OfficeContentTypes.extendedProperties,
  'application/vnd.openxmlformats-officedocument.themeoverride+xml',
  'application/vnd.openxmlformats-officedocument.custom-properties+xml',
};

bool _isStrictOfficeXml(String contentType) {
  final type = contentType.toLowerCase();
  return _strictOfficeXmlTypes.contains(type) ||
      type.startsWith(
        'application/vnd.openxmlformats-officedocument.spreadsheetml.',
      ) ||
      type.startsWith(
        'application/vnd.openxmlformats-officedocument.drawingml.',
      );
}

// The sheet writer emits Transitional Open XML. Convert the source package
// before import so preserved parts and newly written parts agree on namespaces
// and relationship types. Keep IDs, targets, extensions and payloads intact.
bool _convertStrictSpreadsheet(
  OpcPackage package,
  PackagePart workbook,
  String workbookXml,
) {
  if (!workbookXml.contains(_strictBase)) return false;
  final probe = XmlPullReader(workbookXml);
  while (probe.next()) {
    if (probe.eventType != XmlEventType.startElement) continue;
    if (probe.localName != 'workbook' ||
        probe.namespaceUri != _strictSpreadsheet) {
      return false;
    }
    break;
  }
  if (probe.eventType != XmlEventType.startElement) return false;

  void convertLinks(RelationshipCollection relationships) {
    for (final link in relationships.items) {
      if (!link.type.startsWith('$_strictRelationships/')) continue;
      relationships.removeById(link.id);
      relationships.add(
        id: link.id,
        type:
            OfficeNamespaces.r +
            link.type.substring(_strictRelationships.length),
        target: link.target,
        targetMode: link.targetMode,
      );
    }
  }

  convertLinks(package.packageRelationships);
  for (final part in package.parts) {
    convertLinks(package.relationshipsFor(part.uri));
    // Custom XML and media can contain any encoding or namespace.
    if (part != workbook && !_isStrictOfficeXml(part.contentType)) continue;
    final loaded = package.getPart(part.uri)!;
    final xml = part == workbook ? workbookXml : loaded.readText();
    if (!xml.contains(_strictBase)) continue;
    final converted = _convertSheetNamespaces(xml);
    if (converted != xml) loaded.writeText(converted);
  }
  final document = XmlDocument.parse(workbook.readText());
  final root = document.root!;
  final strictMarker =
      root.getAttribute('conformance', namespaceUri: '') == 'strict';
  final properties = root.firstChild(
    'workbookPr',
    namespaceUri: OfficeNamespaces.x,
  );
  final dateCompatibility =
      properties?.getAttribute('dateCompatibility', namespaceUri: '') != null;
  if (strictMarker || dateCompatibility) {
    // Drop Strict-specific metadata from the Transitional workbook.
    if (strictMarker) root.removeAttribute('conformance', namespaceUri: '');
    if (dateCompatibility) {
      properties!.removeAttribute('dateCompatibility', namespaceUri: '');
    }
    workbook.writeText(document.toXmlString());
  }
  return true;
}

String _convertSheetNamespaces(String xml) {
  final reader = XmlPullReader(xml);
  final rewritten = StringBuffer();
  var from = 0;
  while (reader.next()) {
    if (reader.eventType != XmlEventType.startElement) continue;
    for (var index = 0; index < reader.attributeCount; index++) {
      if (reader.attributeQualifiedName(index) != 'xmlns' &&
          reader.attributePrefix(index) != 'xmlns') {
        continue;
      }
      final replacement = _sheetNamespaces[reader.attributeValue(index)];
      if (replacement == null) continue;
      final range = reader.attributeValueRange(index);
      rewritten
        ..write(xml.substring(from, range.start))
        ..write(replacement);
      from = range.end;
    }
  }
  if (from == 0) return xml;
  rewritten.write(xml.substring(from));
  return rewritten.toString();
}

final _isoDate = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})(?:T([\d:.]+))?'
  r'(Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)?$',
);
final _isoClock = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?$');

double? _isoDateSerial(String value, bool uses1904Dates) {
  final text = value.trim();
  if (_isoClock.hasMatch(text)) {
    // ISO time-only cells represent a fraction of a day in either epoch.
    final clock = DateTime.parse('1970-01-01T${text}Z');
    return clock.microsecondsSinceEpoch / Duration.microsecondsPerDay;
  }
  final fields = _isoDate.firstMatch(text);
  if (fields == null) return null;
  final year = int.parse(fields[1]!);
  final month = int.parse(fields[2]!);
  final day = int.parse(fields[3]!);
  final civil = DateTime.utc(year, month, day);
  // Dart normalizes out-of-range calendar fields, which would change the
  // authored value into a different date. Leave malformed values as text.
  if (year == 0 ||
      civil.year != year ||
      civil.month != month ||
      civil.day != day) {
    return null;
  }
  final clock = fields[4] ?? '00:00:00';
  if (!_isoClock.hasMatch(clock)) return null;
  final zone = fields[5] ?? 'Z';
  final utc = DateTime.parse(
    '${fields[1]}-${fields[2]}-${fields[3]}T$clock$zone',
  );
  final epoch = uses1904Dates ? DateTime.utc(1904) : DateTime.utc(1899, 12, 31);
  final distance = utc.difference(epoch);
  final days = distance.inDays;
  final fraction =
      (distance.inMicroseconds % Duration.microsecondsPerDay) /
      Duration.microsecondsPerDay;
  final serial = distance.isNegative && fraction != 0
      ? days - 1 + fraction
      : days + fraction;
  return !uses1904Dates && serial >= 60 ? serial + 1 : serial;
}
