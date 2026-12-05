import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';

/// The modeled header and footer serializer may repeat namespace bindings.
/// Core metadata follows the fixture policy. Other parts keep their bytes.
Object wordPartFidelitySnapshot(
  PackagePart part, {
  required Object Function(String) coreMetadata,
}) {
  if (part.uri == '/docProps/core.xml') return coreMetadata(part.readText());
  return switch (part.contentType) {
    OfficeContentTypes.wordHeader || OfficeContentTypes.wordFooter =>
      _storyXmlWithoutRedundantNamespaces(part.readText()),
    _ => base64Encode(part.readBytes()),
  };
}

String _storyXmlWithoutRedundantNamespaces(String source) {
  final document = XmlDocument.parse(source);
  void visit(XmlElement element, Map<String, String> inherited) {
    final namespaces = {...inherited};
    element.attributes.removeWhere((attribute) {
      final String? prefix = switch (attribute.qualifiedName) {
        'xmlns' => '',
        _ when attribute.prefix == 'xmlns' => attribute.localName,
        _ => null,
      };
      if (prefix == null) return false;
      if (inherited[prefix] == attribute.value) return true;
      namespaces[prefix] = attribute.value;
      return false;
    });
    for (final child in element.childElements) {
      visit(child, namespaces);
    }
  }

  visit(document.root!, const {});
  return document.toXmlString();
}
