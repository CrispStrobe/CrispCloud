import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_writer.dart';

/// An existing named table style and its effective shading and band sizes.
typedef WordDocumentTableStyle = ({
  String id,
  String label,
  Map<String, String?> fills,
  int? rowBandSize,
  int? columnBandSize,
  int? cellSpacingTwips,
});

/// Built-in shading styles shared by the Writer gallery and DOCX export.
enum WordTableStylePreset {
  plain('CrispOfficePlain', 'Plain', null, null),
  slate('CrispOfficeSlate', 'Slate', 'CAD5E0', 'F1F4F7'),
  ocean('CrispOfficeOcean', 'Ocean', 'BCDDF1', 'ECF6FC'),
  meadow('CrispOfficeMeadow', 'Meadow', 'CAE3CC', 'EDF7EE'),
  sand('CrispOfficeSand', 'Sand', 'F0D8B2', 'FBF4E7'),
  accent1('CrispOfficeAccent1', 'Theme accent 1', 'AFDBEF', 'DCEFF8', 1),
  accent2('CrispOfficeAccent2', 'Theme accent 2', 'F6C4AA', 'FBE5D9', 2),
  accent3('CrispOfficeAccent3', 'Theme accent 3', 'B0E8B7', 'DCF5DF', 3),
  accent4('CrispOfficeAccent4', 'Theme accent 4', '9FE0F8', 'D5F1FC', 4),
  accent5('CrispOfficeAccent5', 'Theme accent 5', 'ECACE5', 'F6DAF3', 5),
  accent6('CrispOfficeAccent6', 'Theme accent 6', 'BBE8AB', 'E1F5DA', 6);

  const WordTableStylePreset(
    this.id,
    this.label,
    this.heading,
    this.band, [
    this.themeAccent,
  ]);

  final String id;
  final String label;
  final String? heading;
  final String? band;
  final int? themeAccent;

  String? get themeRole => themeAccent == null ? null : 'accent$themeAccent';

  static const headingTint = 0x66;
  static const bandTint = 0x2D;

  Map<String, String?> get fills => Map.unmodifiable({
    if (heading != null) 'firstRow': heading,
    if (band != null) 'band1Horz': band,
    if (band != null) 'band1Vert': band,
  });

  /// A native table style definition with its own namespace binding.
  XmlElement definition({Map<String, String?>? resolvedFills}) {
    final w = XmlWriter();
    w.writeStartElement('style', prefix: 'w');
    w.writeNamespace('w', OfficeNamespaces.w);
    w.writeAttribute('w:type', 'table');
    w.writeAttribute('w:customStyle', '1');
    w.writeAttribute('w:styleId', id);
    w.writeEmptyElement(
      'name',
      prefix: 'w',
      attributes: {'w:val': 'CrispOffice $label'},
    );
    final theme = themeRole;
    for (final entry in (resolvedFills ?? fills).entries) {
      w.writeStartElement('tblStylePr', prefix: 'w');
      w.writeAttribute('w:type', entry.key);
      w.writeStartElement('tcPr', prefix: 'w');
      w.writeEmptyElement(
        'shd',
        prefix: 'w',
        attributes: {
          'w:val': 'clear',
          'w:color': 'auto',
          'w:fill': entry.value!,
          if (theme != null) ...{
            'w:themeFill': theme,
            'w:themeFillTint':
                (entry.key == 'firstRow' ? headingTint : bandTint)
                    .toRadixString(16)
                    .padLeft(2, '0')
                    .toUpperCase(),
          },
        },
      );
      w.writeEndElement();
      w.writeEndElement();
    }
    w.writeEndElement();
    return XmlDocument.parse(w.toXml()).root!;
  }

  bool matches(XmlElement source) {
    final copy = source.copy();
    if (themeAccent != null) {
      // The RGB fallback can differ with the document's saved theme. Keep
      // comparing the role, tint and all other native properties exactly.
      final fallback = fills;
      for (final region in copy.childrenNamed(
        'tblStylePr',
        namespaceUri: OfficeNamespaces.w,
      )) {
        final name = region.getAttribute(
          'type',
          namespaceUri: OfficeNamespaces.w,
        );
        final shading = region
            .firstChild('tcPr', namespaceUri: OfficeNamespaces.w)
            ?.firstChild('shd', namespaceUri: OfficeNamespaces.w);
        if (fallback[name] case final fill?
            when shading?.getAttribute(
                  'fill',
                  namespaceUri: OfficeNamespaces.w,
                ) !=
                null) {
          shading!.setAttribute('fill', fill, namespaceUri: OfficeNamespaces.w);
        }
      }
    }
    return XmlDocument(root: copy).toXmlString(declaration: false) ==
        XmlDocument(root: definition()).toXmlString(declaration: false);
  }
}
