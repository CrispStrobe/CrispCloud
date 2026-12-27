import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_writer.dart';
import '../model/wml_document.dart';

/// Text watermarks in the headers of a Word file.
///
/// The model has one text for the whole document
/// ([WmlDocument.watermark]). A file has a shape for it in each header:
///
/// * A shape that this serializer wrote leaves the header story on import and
///   is written afresh on save. It would multiply otherwise.
/// * A shape of another program stays in the header story, with its font,
///   color and place ([WmlDocument.headerWatermark]). Only its text follows
///   the model.
abstract final class WordWatermarkIo {
  /// Word adds a number to this name, so the bare name marks our own shapes.
  static const String _shapeId = 'PowerPlusWaterMarkObject';

  /// The text of the watermark in a header part, or an empty string.
  static String textOf(String headerXml) {
    if (!headerXml.contains('textpath')) return '';
    var native = '';
    var generated = '';
    for (final path in _paths(XmlDocument.parse(headerXml).root)) {
      final text = path.getAttribute('string') ?? '';
      if (_isGenerated(path)) {
        // Earlier versions added a shape with each save. The last is current.
        if (text.isNotEmpty) generated = text;
      } else if (native.isEmpty) {
        native = text;
      }
    }
    return generated.isNotEmpty ? generated : native;
  }

  /// Whether [paragraph] holds nothing but a watermark that we wrote.
  static bool isGenerated(WmlParagraph paragraph) {
    if (paragraph.inlines.isEmpty) return false;
    for (final inline in paragraph.inlines) {
      if (inline is WmlRun &&
          inline.text.isEmpty &&
          inline.inlineVisual == null &&
          inline.noteRefId == null &&
          inline.fieldInstruction == null) {
        continue;
      }
      if (inline is! WmlOpaqueInline ||
          !inline.content.xml.contains('id="$_shapeId"')) {
        return false;
      }
    }
    return paragraph.inlines.any((inline) => inline is WmlOpaqueInline);
  }

  /// Whether a header of [document] still has a watermark shape of its own
  /// with [text].
  static bool isInHeaders(WmlDocument document, String text) {
    if (text.isEmpty) return false;
    bool has(String xml) =>
        xml.contains('textpath') &&
        _paths(
          XmlDocument.parse(xml).root,
        ).any((path) => path.getAttribute('string') == text);
    for (final section in document.sections) {
      for (final (name, story) in [
        ('header', section.header),
        ('firstHeader', section.firstHeader),
        ('evenHeader', section.evenHeader),
      ]) {
        final preserved = section.preservedStories[name];
        if (preserved != null && has(preserved.xml)) return true;
        for (final paragraph in story) {
          for (final inline in paragraph.inlines) {
            if (inline is WmlOpaqueInline && has(inline.content.xml)) {
              return true;
            }
          }
        }
      }
    }
    return false;
  }

  /// Whether the empty [story] of the section at [index] must be written
  /// because the watermark has no other place on these pages.
  static bool needsStory(WmlDocument document, int index, String story) {
    if (index != 0 || document.watermark.isEmpty) return false;
    final section = document.sections[index];
    final wanted = switch (story) {
      'header' => true,
      'firstHeader' => section.differentFirstPage,
      'evenHeader' => section.differentOddEven,
      _ => false,
    };
    return wanted && !isInHeaders(document, document.headerWatermark);
  }

  /// Brings the written [headerUris] in line with [WmlDocument.watermark].
  static void sync(
    WmlDocument document,
    OpcPackage package,
    Iterable<String> headerUris,
  ) {
    final text = document.watermark;
    final native = document.headerWatermark;
    final hasNative = isInHeaders(document, native);
    if (hasNative ? native == text : text.isEmpty) return;
    for (final uri in headerUris.toSet()) {
      final PackagePart part = package.getPart(uri)!;
      final header = XmlDocument.parse(part.readText());
      final root = header.root!;
      if (hasNative) {
        final paths = [
          for (final path in _paths(root))
            if (path.getAttribute('string') == native) path,
        ];
        if (paths.isEmpty) continue;
        for (final path in paths) {
          text.isEmpty ? _removeRun(path) : path.setAttribute('string', text);
        }
      } else {
        root.addChild(_paragraph(text));
      }
      part.writeText(header.toXmlString());
    }
  }

  static Iterable<XmlElement> _paths(XmlElement? node) sync* {
    if (node == null) return;
    if (node.localName == 'textpath' &&
        node.namespaceUri == OfficeNamespaces.v) {
      yield node;
    }
    for (final child in node.childElements) {
      yield* _paths(child);
    }
  }

  static bool _isGenerated(XmlElement path) =>
      path.parent?.getAttribute('id') == _shapeId;

  static void _removeRun(XmlElement path) {
    XmlElement node = path;
    while (node.parent != null &&
        !(node.localName == 'r' && node.namespaceUri == OfficeNamespaces.w)) {
      node = node.parent!;
    }
    node.parent?.children.remove(node);
  }

  static XmlElement _paragraph(String text) {
    final w = XmlWriter();
    w.writeStartElement('p', prefix: 'w');
    w.writeNamespace('w', OfficeNamespaces.w);
    w.writeNamespace('v', OfficeNamespaces.v);
    w.writeStartElement('r', prefix: 'w');
    w.writeStartElement('pict', prefix: 'w');
    w.writeStartElement('shape', prefix: 'v');
    w.writeAttribute('id', _shapeId);
    w.writeAttribute(
      'style',
      'position:absolute;margin-left:0;margin-top:0;width:528pt;height:132pt;rotation:315;z-index:-251658752;mso-position-horizontal:center;mso-position-vertical:center',
    );
    w.writeAttribute('fillcolor', 'silver');
    w.writeAttribute('stroked', 'f');
    w.writeStartElement('textpath', prefix: 'v');
    w.writeAttribute('on', 't');
    w.writeAttribute('string', text);
    w.writeAttribute('style', 'font-family:Calibri;font-size:1pt');
    w.writeEndElement();
    w.writeEndElement();
    w.writeEndElement();
    w.writeEndElement();
    w.writeEndElement();
    return XmlDocument.parse(w.toXml()).root!;
  }
}
