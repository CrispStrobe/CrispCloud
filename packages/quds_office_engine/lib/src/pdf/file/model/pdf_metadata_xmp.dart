import '../../../xml/xml_node.dart';
import '../../../xml/xml_reader.dart';
import '../../../xml/xml_writer.dart';
import 'pdf_page_info.dart';

const _rdf = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
const _dc = 'http://purl.org/dc/elements/1.1/';
const _pdf = 'http://ns.adobe.com/pdf/1.3/';
const _xmp = 'http://ns.adobe.com/xap/1.0/';
const _xml = 'http://www.w3.org/XML/1998/namespace';
const _pdfa = 'http://www.aiim.org/pdfa/ns/id/';

enum _PropertyShape { text, alternative, sequence }

/// The scalar properties shared by the Info dictionary and XMP.
enum PdfMetadataField {
  title(
    'Title',
    'dc',
    _dc,
    'title',
    _PropertyShape.alternative,
    legacyAlias: 'Title',
  ),
  author(
    'Author',
    'dc',
    _dc,
    'creator',
    _PropertyShape.sequence,
    legacyAlias: 'Author',
  ),
  subject(
    'Subject',
    'dc',
    _dc,
    'description',
    _PropertyShape.alternative,
    legacyAlias: 'Subject',
  ),
  keywords('Keywords', 'pdf', _pdf, 'Keywords', _PropertyShape.text),
  creator(
    'Creator',
    'xmp',
    _xmp,
    'CreatorTool',
    _PropertyShape.text,
    legacyAlias: 'Creator',
  );

  const PdfMetadataField(
    this.infoKey,
    this.prefix,
    this.namespace,
    this.localName,
    this._shape, {
    this.legacyAlias,
  });

  final String infoKey;
  final String prefix;
  final String namespace;
  final String localName;
  final _PropertyShape _shape;
  final String? legacyAlias;

  String valueIn(PdfDocInfo info) => switch (this) {
    title => info.title,
    author => info.author,
    subject => info.subject,
    keywords => info.keywords,
    creator => info.creator,
  };
}

/// Parsed document-level XMP. Structural copies preserve custom schemas,
/// alternate languages and other RDF subjects when editable fields change.
final class PdfMetadataXmp {
  PdfMetadataXmp._(this._root);

  static const int maxPacketLength = 4 * 1024 * 1024;

  final XmlElement _root;

  static PdfMetadataXmp? parse(String packet) {
    if (packet.isEmpty || packet.length > maxPacketLength) return null;
    try {
      final scanner = XmlPullReader(packet);
      var roots = 0;
      var elements = 0;
      final reader = XmlPullReader(packet, preserveTextCarriageReturns: true);
      while (scanner.next()) {
        if (scanner.eventType == XmlEventType.dtd) return null;
        if (scanner.eventType == XmlEventType.characters &&
            scanner.depth == 0 &&
            !scanner.isWhitespace) {
          return null;
        }
        if (scanner.eventType == XmlEventType.startElement) {
          if (scanner.depth > 128 || ++elements > 100000) return null;
          if (scanner.depth == 1 && ++roots != 1) return null;
          if (scanner.prefix.isNotEmpty && scanner.namespaceUri.isEmpty) {
            return null;
          }
          for (var index = 0; index < scanner.attributeCount; index++) {
            final prefix = scanner.attributePrefix(index);
            if (prefix.isNotEmpty &&
                prefix != 'xmlns' &&
                scanner.attributeNamespace(index).isEmpty) {
              return null;
            }
          }
        }
      }
      while (reader.next()) {
        if (reader.eventType == XmlEventType.startElement) {
          final root = XmlDocument.readElement(reader);
          return _graph(root) == null ? null : PdfMetadataXmp._(root);
        }
      }
    } on XmlParseException {
      return null;
    } on StateError {
      return null;
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
    return null;
  }

  /// XMP fallback used by PDFs whose legacy Info keys are absent.
  String? read(PdfMetadataField field, {bool allowPdfAlias = true}) {
    final subjects = _subjects(_graph(_root)!);
    for (final subject in subjects) {
      final property = subject.firstChild(
        field.localName,
        namespaceUri: field.namespace,
      );
      if (property != null) {
        final container = property.firstChild(
          field._shape == _PropertyShape.sequence ? 'Seq' : 'Alt',
          namespaceUri: _rdf,
        );
        if (container != null) {
          final entries = container.childrenNamed('li', namespaceUri: _rdf);
          if (field._shape == _PropertyShape.alternative) {
            for (final item in entries) {
              if (_isDefault(item)) return item.text;
            }
            return entries.firstOrNull?.text;
          }
          return entries.isEmpty
              ? null
              : entries.map((item) => item.text).join('; ');
        }
        if (property.childElements.isEmpty) return property.text;
      }
      final value = subject.getAttribute(
        field.localName,
        namespaceUri: field.namespace,
      );
      if (value != null) return value;
    }
    final alias = field.legacyAlias;
    if (!allowPdfAlias || alias == null) return null;
    for (final subject in subjects) {
      final value = _simple(subject, alias, _pdf);
      if (value != null) return value;
    }
    return null;
  }

  /// Collect scalar claims from the XMP document subject. Preserve multiple
  /// occurrences and represent a non-scalar property with a null entry so
  /// inspection can distinguish ambiguity from missing metadata.
  Map<String, Set<String?>> identificationValues(
    String namespaceUri,
    Set<String> keys,
  ) {
    final result = <String, Set<String?>>{};
    void add(String key, String? value) =>
        result.putIfAbsent(key, () => <String?>{}).add(value);
    for (final subject in _subjects(_graph(_root)!)) {
      for (final attribute in subject.attributes) {
        if (attribute.namespaceUri == namespaceUri &&
            keys.contains(attribute.localName)) {
          add(attribute.localName, attribute.value.trim());
        }
      }
      for (final child in subject.childElements) {
        if (child.namespaceUri == namespaceUri &&
            keys.contains(child.localName)) {
          add(
            child.localName,
            child.childElements.isEmpty ? child.text.trim() : null,
          );
        }
      }
    }
    return result;
  }

  String? get producer => _readSimple('Producer', _pdf);
  String? get creationDate => _readSimple('CreateDate', _xmp);
  String? get modificationDate => _readSimple('ModifyDate', _xmp);

  String? _readSimple(String key, String ns) {
    for (final subject in _subjects(_graph(_root)!)) {
      final value = _simple(subject, key, ns);
      if (value != null) return value;
    }
    return null;
  }

  (String?, String?) get pdfAIdentification {
    Set<String> values(String name) => {
      for (final node in _subjects(_graph(_root)!)) ...[
        if (node.getAttribute(name, namespaceUri: _pdfa) case final value?)
          value.trim(),
        for (final child in node.childrenNamed(name, namespaceUri: _pdfa))
          if (child.childElements.isEmpty) child.text.trim(),
      ],
    };
    final parts = values('part');
    final levels = values('conformance');
    if (parts.length != 1 ||
        !RegExp(r'^[1-9][0-9]*$').hasMatch(parts.single) ||
        levels.length > 1) {
      return (null, null);
    }
    final level = levels.singleOrNull;
    return (
      parts.single,
      level != null && RegExp(r'^[A-Z]$').hasMatch(level) ? level : null,
    );
  }

  /// Updates the selected properties of an existing packet, or creates one
  /// from the available standard fields when the source has no metadata.
  static String update(
    PdfMetadataXmp? source,
    PdfDocInfo info,
    Iterable<PdfMetadataField> changed,
  ) {
    final root =
        source?._root.copy() ??
        (_element('x', 'adobe:ns:meta/', 'xmpmeta')
          ..addChild(_element('rdf', _rdf, 'RDF')));
    final graph = _graph(root)!;
    final subjects = _subjects(graph);
    if (subjects.isEmpty) {
      final subject = _element('rdf', _rdf, 'Description')
        ..setAttribute('about', '', prefix: 'rdf', namespaceUri: _rdf);
      graph.addChild(subject);
      subjects.add(subject);
    }
    for (final field in source == null ? PdfMetadataField.values : changed) {
      final value = field.valueIn(info);
      if (PdfDocInfo.isValidText(value)) _setField(subjects, field, value);
    }
    if (source == null &&
        info.producer.isNotEmpty &&
        PdfDocInfo.isValidText(info.producer)) {
      subjects.first.addChild(
        _element('pdf', _pdf, 'Producer')..addText(info.producer),
      );
    }
    final writer = XmlWriter()
      ..writeProcessingInstruction(
        'xpacket',
        'begin="\ufeff" id="W5M0MpCehiHzreSzNTczkc9d"',
      )
      ..writeRaw('\n');
    _writeElement(writer, root);
    writer
      ..writeRaw('\n')
      ..writeProcessingInstruction('xpacket', 'end="w"');
    return writer.toXml();
  }

  static void _setField(
    List<XmlElement> subjects,
    PdfMetadataField field,
    String value,
  ) {
    XmlElement? property;
    XmlElement? owner;
    for (final subject in subjects) {
      subject.removeAttribute(field.localName, namespaceUri: field.namespace);
      final alias = field.legacyAlias;
      if (alias != null) {
        subject.removeAttribute(alias, namespaceUri: _pdf);
        subject.children.removeWhere(
          (node) =>
              node is XmlElement &&
              node.localName == alias &&
              node.namespaceUri == _pdf,
        );
      }
      for (final node in subject.childrenNamed(
        field.localName,
        namespaceUri: field.namespace,
      )) {
        if (property == null) {
          property = node;
          owner = subject;
        } else {
          subject.children.remove(node);
        }
      }
    }
    final destination = owner ?? subjects.first;
    final alternate = field._shape == _PropertyShape.alternative
        ? property?.firstChild('Alt', namespaceUri: _rdf)
        : null;
    final translated =
        alternate
            ?.childrenNamed('li', namespaceUri: _rdf)
            .any((item) => !_isDefault(item)) ??
        false;
    if (value.isEmpty && !translated) {
      if (property != null) destination.children.remove(property);
      return;
    }
    if (alternate != null) {
      alternate.children.removeWhere(
        (node) =>
            node is XmlElement &&
            node.localName == 'li' &&
            node.namespaceUri == _rdf &&
            _isDefault(node),
      );
      final item = _alternateItem(value)..parent = alternate;
      alternate.children.insert(0, item);
      return;
    }

    final next = _element(field.prefix, field.namespace, field.localName);
    switch (field._shape) {
      case _PropertyShape.text:
        next.addText(value);
      case _PropertyShape.alternative:
        next.addChild(
          _element('rdf', _rdf, 'Alt')..addChild(_alternateItem(value)),
        );
      case _PropertyShape.sequence:
        next.addChild(
          _element('rdf', _rdf, 'Seq')
            ..addChild(_element('rdf', _rdf, 'li')..addText(value)),
        );
    }
    if (property == null) {
      destination.addChild(next);
    } else {
      next.parent = destination;
      destination.children[destination.children.indexOf(property)] = next;
    }
  }

  static XmlElement? _graph(XmlElement root) =>
      root.localName == 'RDF' && root.namespaceUri == _rdf
      ? root
      : root.firstChild('RDF', namespaceUri: _rdf);

  static List<XmlElement> _subjects(XmlElement graph) =>
      graph.childrenNamed('Description', namespaceUri: _rdf).where((element) {
        final about = element.getAttribute('about', namespaceUri: _rdf);
        return (about == null || about.isEmpty) &&
            element.getAttribute('ID', namespaceUri: _rdf) == null &&
            element.getAttribute('nodeID', namespaceUri: _rdf) == null;
      }).toList();

  static String? _simple(XmlElement subject, String key, String ns) {
    final element = subject.firstChild(key, namespaceUri: ns);
    if (element != null && element.childElements.isEmpty) return element.text;
    return subject.getAttribute(key, namespaceUri: ns);
  }

  static bool _isDefault(XmlElement item) =>
      item.getAttribute('lang', namespaceUri: _xml)?.toLowerCase() ==
      'x-default';

  static XmlElement _alternateItem(String value) => _element('rdf', _rdf, 'li')
    ..setAttribute('lang', 'x-default', prefix: 'xml', namespaceUri: _xml)
    ..addText(value);

  static XmlElement _element(String prefix, String ns, String name) =>
      XmlElement(localName: name, prefix: prefix, namespaceUri: ns)
        ..attributes.add(
          XmlAttribute(localName: prefix, prefix: 'xmlns', value: ns),
        );

  // Escape preserved text carriage returns explicitly. A literal CR in XML
  // would otherwise reopen as a line feed, disagreeing with the PDF string.
  static void _writeElement(XmlWriter writer, XmlElement node) {
    writer.writeStartElement(
      node.localName,
      prefix: node.prefix.isEmpty ? null : node.prefix,
    );
    for (final attribute in node.attributes) {
      writer.writeAttribute(attribute.qualifiedName, attribute.value);
    }
    for (final child in node.children) {
      if (child is XmlElement) {
        _writeElement(writer, child);
      } else if (child is XmlText && child.text.contains('\r')) {
        writer.writeRaw(encodeXmlText(child.text).replaceAll('\r', '&#13;'));
      } else {
        child.writeTo(writer);
      }
    }
    writer.writeEndElement();
  }
}
