import 'dart:convert';

import '../../office/office_ai_origin.dart';
import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_writer.dart';
import '../model/wml_document.dart';

/// CrispOffice's bounded AI-origin extension for Word and ODF containers.
///
/// The DOCX carrier uses an owned OPC relationship and a JSON part. It is not
/// a standard OOXML custom-XML schema, a signature, or a C2PA manifest. Other
/// applications may remove an unknown extension when rewriting a document.
abstract final class WordAiOriginIo {
  static const relationshipType = 'urn:crispoffice:relationships:ai-origin';
  static const contentType = 'application/vnd.crispoffice.ai-origin+json';
  static const odtMetadataName = 'CrispOfficeAiOrigin';
  static const _odfOffice = 'urn:oasis:names:tc:opendocument:xmlns:office:1.0';
  static const _odfMeta = 'urn:oasis:names:tc:opendocument:xmlns:meta:1.0';
  static const _maxCarrierBytes = OfficeAiOriginLimits.maxCarrierBytes;
  static const _base64Prefix = 'base64:';
  static const _maxEncodedLength = 7 + 4 * ((_maxCarrierBytes + 2) ~/ 3);

  static void read(
    WmlDocument document,
    OpcPackage package,
    String mainPartUri,
  ) {
    final part = _carrier(package, mainPartUri);
    document.aiOrigin = part == null
        ? null
        : OfficeAiOriginData.parse(part.readText());
  }

  /// Validates ownership before the serializer changes any package parts.
  /// The immutable model value is the sole source of truth, including null.
  static void Function() prepareWrite(
    WmlDocument document,
    OpcPackage package,
    String mainPartUri,
  ) {
    final previous = _carrier(package, mainPartUri);
    final relationships = package.relationshipsFor(mainPartUri);
    final owned = relationships.byType(relationshipType).toList();
    final data = document.aiOrigin;
    final bytes = data == null ? null : utf8.encode(data.rawJson);
    if (bytes != null && bytes.length > _maxCarrierBytes) {
      throw const FormatException('AI-origin carrier exceeds 256 KiB.');
    }
    final canReplace =
        previous != null && !_hasOtherOwnership(package, mainPartUri, previous);
    return () {
      if (bytes == null) {
        for (final relationship in owned) {
          relationships.removeById(relationship.id);
        }
        if (canReplace) package.deletePart(previous.uri);
        return;
      }
      if (canReplace) {
        previous.writeBytes(bytes);
        return;
      }
      // A shared part is retained for its other owners. A colliding pathname,
      // unowned JSON part or arbitrary custom XML never establishes ownership.
      final uri = _allocateUri(package);
      package.createPart(uri, contentType, bytes);
      for (final relationship in owned) {
        relationships.removeById(relationship.id);
      }
      relationships.add(
        type: relationshipType,
        target: OpcUris.relativize(mainPartUri, uri),
      );
    };
  }

  static PackagePart? _carrier(OpcPackage package, String mainPartUri) {
    final relationships = package.relationshipsFor(mainPartUri);
    final targets = <String>{};
    for (final relationship in relationships.byType(relationshipType)) {
      if (relationship.targetMode != RelationshipTargetMode.internal) {
        throw const FormatException('AI-origin carriers must be internal.');
      }
      targets.add(relationships.resolve(relationship));
    }
    if (targets.isEmpty) return null;
    if (targets.length != 1) {
      throw const FormatException('Ambiguous AI-origin carrier ownership.');
    }
    final part = package.getPart(targets.single);
    if (part == null || part.contentType != contentType) {
      throw const FormatException('Invalid AI-origin carrier part.');
    }
    if (part.length > _maxCarrierBytes) {
      throw const FormatException('AI-origin carrier exceeds 256 KiB.');
    }
    return part;
  }

  static bool _hasOtherOwnership(
    OpcPackage package,
    String mainPartUri,
    PackagePart part,
  ) {
    // Outgoing relationships are also retained, even though the CrispOffice
    // JSON extension itself does not use any.
    if (package.relationshipsFor(part.uri).isNotEmpty) return true;
    for (final relationships in <RelationshipCollection>[
      package.packageRelationships,
      for (final uri in package.partNames) package.relationshipsFor(uri),
    ]) {
      for (final relationship in relationships.items) {
        if (relationship.targetMode == RelationshipTargetMode.internal &&
            relationships.resolve(relationship) == part.uri &&
            !(relationships.sourcePartUri == mainPartUri &&
                relationship.type == relationshipType)) {
          return true;
        }
      }
    }
    return false;
  }

  static String _allocateUri(OpcPackage package) {
    var index = 1;
    while (true) {
      final suffix = index == 1 ? '' : '$index';
      final uri = '/customXml/crispOfficeAiOrigin$suffix.json';
      if (!package.partNames.contains(uri)) return uri;
      index++;
    }
  }

  static void readOdt(WmlDocument document, XmlElement? root) {
    document.aiOrigin = null;
    if (root == null ||
        root.localName != 'document-meta' ||
        root.namespaceUri != _odfOffice) {
      return;
    }
    final carriers = <XmlElement>[
      for (final metadata in root.childrenNamed(
        'meta',
        namespaceUri: _odfOffice,
      ))
        for (final element in metadata.childrenNamed(
          'user-defined',
          namespaceUri: _odfMeta,
        ))
          if (element.getAttribute('name', namespaceUri: _odfMeta) ==
              odtMetadataName)
            element,
    ];
    if (carriers.isEmpty) return;
    if (carriers.length != 1 ||
        carriers.single.childElements.isNotEmpty ||
        carriers.single.getAttribute('value-type', namespaceUri: _odfMeta) !=
            'string') {
      throw const FormatException(
        'Ambiguous or unsupported ODT AI-origin carrier.',
      );
    }
    final stored = carriers.single.text;
    if (stored.length > _maxEncodedLength) {
      throw const FormatException('ODT AI-origin carrier exceeds its limit.');
    }
    var raw = stored;
    if (stored.startsWith(_base64Prefix)) {
      try {
        final bytes = base64Decode(stored.substring(_base64Prefix.length));
        if (bytes.length > _maxCarrierBytes) {
          throw const FormatException('AI-origin carrier exceeds 256 KiB.');
        }
        raw = utf8.decode(bytes);
      } on FormatException {
        // Keep a bounded, unreadable encoded carrier as malformed data. It
        // must never become an absent or apparently valid declaration.
        raw = stored;
      }
    }
    document.aiOrigin = OfficeAiOriginData.parse(raw);
  }

  static void writeOdt(WmlDocument document, XmlWriter writer) {
    final data = document.aiOrigin;
    if (data == null) return;
    writer.writeStartElement('user-defined', prefix: 'meta');
    writer.writeAttribute('meta:name', odtMetadataName);
    writer.writeAttribute('meta:value-type', 'string');
    // XML newline normalization and invalid-character replacement must not
    // alter malformed or future-version JSON. The explicit envelope keeps
    // the exact bounded UTF-8 payload across the ODF string property.
    writer.writeText(
      '$_base64Prefix${base64Encode(utf8.encode(data.rawJson))}',
    );
    writer.writeEndElement();
  }
}
