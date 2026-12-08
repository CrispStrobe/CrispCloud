import '../../../xml/xml_node.dart';
import '../../../xml/xml_reader.dart';
import '../../../xml/xml_writer.dart';
import '../model/pdf_annot.dart';
import '../model/pdf_file.dart';
import '../model/pdf_form.dart';

/// XFDF import/export (ISO 32000-1 §12.7.8 / XFDF spec subset).
abstract final class PdfXfdf {
  static const _namespace = 'http://ns.adobe.com/xfdf/';
  static const _annotationTypes = {
    'highlight': 'Highlight',
    'underline': 'Underline',
    'strikeout': 'StrikeOut',
    'squiggly': 'Squiggly',
    'text': 'Text',
    'ink': 'Ink',
    'square': 'Square',
    'circle': 'Circle',
  };

  /// Exports field values and supported markup annotations.
  static String exportXml(PdfFile file) {
    final xml = XmlWriter()
      ..writeStartDocument()
      ..writeStartElement('xfdf', namespaceUri: _namespace)
      ..writeAttribute('xml:space', 'preserve')
      ..writeStartElement('fields');
    for (final field in file.form.namedFields.values) {
      if (field.type == 'Sig' || field.isPassword || field.isPushButton) {
        continue;
      }
      xml
        ..writeStartElement('field')
        ..writeAttribute('name', field.name)
        ..writeStartElement('value')
        ..writeText(field.value)
        ..writeEndElement()
        ..writeEndElement();
    }
    xml
      ..writeEndElement()
      ..writeStartElement('annots');
    for (var page = 0; page < file.pageCount; page++) {
      for (final annot in file.annotsOn(page)) {
        final tag = annot.subtype.toLowerCase();
        if (!_annotationTypes.containsKey(tag)) continue;
        final rect = annot.rect;
        xml
          ..writeStartElement(tag)
          ..writeAttribute('page', '$page')
          ..writeAttribute(
            'rect',
            [
              rect.x,
              rect.y,
              rect.x + rect.width,
              rect.y + rect.height,
            ].join(','),
          )
          ..writeAttribute(
            'color',
            '#${(annot.color & 0xffffff).toRadixString(16).padLeft(6, '0')}',
          );
        if (annot.contents.isNotEmpty) {
          xml
            ..writeStartElement('contents')
            ..writeText(annot.contents)
            ..writeEndElement();
        }
        xml.writeEndElement();
      }
    }
    xml
      ..writeEndElement()
      ..writeEndElement();
    return xml.toString();
  }

  /// Applies field values and simple annotations. Returns whether any changed.
  static bool importXml(PdfFile file, String source) {
    final root = _readRoot(source);
    if (root == null) return false;
    final namespace = root.namespaceUri;
    final fields = file.form.namedFields;
    var changed = false;
    for (final child in root.childElements) {
      if (child.namespaceUri != namespace) continue;
      // Accept direct children exported by older clients as well.
      switch (child.localName) {
        case 'fields':
          changed =
              _importFields(child.childElements, namespace, fields) || changed;
        case 'field':
          changed = _importFields([child], namespace, fields) || changed;
        case 'annots':
          for (final annot in child.childElements) {
            changed = _importAnnot(file, annot, namespace) || changed;
          }
        default:
          changed = _importAnnot(file, child, namespace) || changed;
      }
    }
    return changed;
  }

  static XmlElement? _readRoot(String source) {
    if (source.length > 4 * 1024 * 1024) return null;
    try {
      final scan = XmlPullReader(source);
      var rootCount = 0;
      while (scan.next()) {
        if (scan.depth > 32 || scan.eventType == XmlEventType.dtd) return null;
        switch (scan.eventType) {
          case XmlEventType.startElement:
            if (scan.depth == 1) {
              if (++rootCount > 1 ||
                  scan.localName != 'xfdf' ||
                  (scan.namespaceUri.isNotEmpty &&
                      scan.namespaceUri != _namespace)) {
                return null;
              }
            }
          case XmlEventType.characters:
            if (scan.depth == 0 && !scan.isWhitespace) return null;
          case XmlEventType.cdata:
            if (scan.depth == 0) return null;
          default:
            break;
        }
      }
      if (rootCount != 1 || scan.depth != 0) return null;
      final reader = XmlPullReader(source, preserveTextCarriageReturns: true);
      while (reader.next()) {
        if (reader.eventType == XmlEventType.startElement) {
          return XmlDocument.readElement(reader);
        }
      }
    } on XmlParseException {
      return null;
    }
    return null;
  }

  static bool _importFields(
    Iterable<XmlElement> nodes,
    String namespace,
    Map<String, PdfFormField> fields, [
    String prefix = '',
  ]) {
    var changed = false;
    for (final node in nodes) {
      if (node.localName != 'field' || node.namespaceUri != namespace) {
        continue;
      }
      final name = node.getAttribute('name', namespaceUri: '');
      if (name == null || name.isEmpty) continue;
      final qualified = prefix.isEmpty ? name : '$prefix.$name';
      final candidates = node.childrenNamed('value', namespaceUri: namespace);
      final field = fields[qualified];
      // Multi-value choices and rich values remain outside this import subset.
      if (field != null && candidates.length == 1) {
        final candidate = candidates.single;
        if (candidate.childElements.isEmpty) {
          final value = candidate.text;
          if (!field.isPassword &&
              field.value != value &&
              field.acceptsValue(value)) {
            field.value = value;
            changed = true;
          }
        }
      }
      changed =
          _importFields(node.childElements, namespace, fields, qualified) ||
          changed;
    }
    return changed;
  }

  static bool _importAnnot(PdfFile file, XmlElement node, String namespace) {
    final subtype = _annotationTypes[node.localName.toLowerCase()];
    if (subtype == null || node.namespaceUri != namespace) return false;
    final page = int.tryParse(
      node.getAttribute('page', namespaceUri: '') ?? '',
    );
    if (page == null || page < 0 || page >= file.pageCount) return false;
    final parts = node.getAttribute('rect', namespaceUri: '')?.split(',');
    if (parts == null || parts.length != 4) return false;
    final coords = parts.map(double.tryParse).toList();
    if (coords.any((value) => value == null || !value.isFinite)) return false;
    final [x, y, x2, y2] = coords.cast<double>();
    final width = (x2 - x).abs();
    final height = (y2 - y).abs();
    if (!width.isFinite || !height.isFinite || width == 0 || height == 0) {
      return false;
    }
    final rgb = RegExp(
      r'^#([0-9a-f]{6})$',
      caseSensitive: false,
    ).firstMatch(node.getAttribute('color', namespaceUri: '') ?? '')?.group(1);
    file.addAnnot(
      page,
      PdfAnnot(
        id: 0,
        subtype: subtype,
        rect: PdfRect(
          x: x < x2 ? x : x2,
          y: y < y2 ? y : y2,
          width: width,
          height: height,
        ),
        color: rgb == null
            ? 0xFFFFE066
            : 0xFF000000 | int.parse(rgb, radix: 16),
        contents:
            node.firstChild('contents', namespaceUri: namespace)?.text ?? '',
      ),
    );
    return true;
  }
}
