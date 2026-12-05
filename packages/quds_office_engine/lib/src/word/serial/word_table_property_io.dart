import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_writer.dart';
import '../properties/wml_properties.dart';
import 'word_property_io.dart';

/// Preserve direct table properties separately from resolved style values.
abstract final class WordTablePropertyIo {
  static const contentAutoFitNamespace = 'urn:crispoffice:xmlns:word-table:1.0';
  static const contentAutoFitAttribute = 'fit-contents';
  static const keepTogetherAttribute = 'keep-together';

  static const projectedRowSplitAttribute = 'projected-cant-split';
  static const _originalKeepNextAttribute = 'original-keep-next';
  static const _xmlns = 'http://www.w3.org/2000/xmlns/';

  /// Add a native row-to-row link while retaining the authored paragraph value.
  static void projectTableKeepNext(XmlElement paragraphProperties) {
    var keep = _directKeepNext(paragraphProperties);
    final nativeValue = keep?.attributes
        .where(
          (attribute) =>
              attribute.localName == 'val' &&
              (attribute.namespaceUri == OfficeNamespaces.w ||
                  (attribute.namespaceUri.isEmpty && attribute.prefix == 'w')),
        )
        .firstOrNull;
    final originalValue = nativeValue?.value;
    if (keep != null && !_isOff(originalValue)) return;
    if (keep == null) {
      keep = XmlElement(
        localName: 'keepNext',
        prefix: 'w',
        namespaceUri: OfficeNamespaces.w,
        parent: paragraphProperties,
      );
      keep.setAttribute(
        'w',
        OfficeNamespaces.w,
        prefix: 'xmlns',
        namespaceUri: _xmlns,
      );
      final style = paragraphProperties.childElements
          .where((element) => element.localName == 'pStyle' && _isWord(element))
          .lastOrNull;
      final index = style == null
          ? 0
          : paragraphProperties.children.indexOf(style) + 1;
      paragraphProperties.children.insert(index, keep);
    } else {
      nativeValue!.value = '1';
    }

    final prefixes = {
      for (final element in [paragraphProperties, keep])
        for (final attribute in element.attributes)
          if (attribute.prefix == 'xmlns')
            attribute.localName
          else
            attribute.prefix,
      paragraphProperties.prefix,
      keep.prefix,
    };
    String prefixFor(String base) {
      var prefix = base;
      for (var index = 2; prefixes.contains(prefix); index++) {
        prefix = '$base$index';
      }
      return prefix;
    }

    final prefix = prefixFor('crispKeep');
    final compatibility = keep.attributes
        .where(
          (attribute) =>
              attribute.localName == 'Ignorable' &&
              attribute.namespaceUri == OfficeNamespaces.mc,
        )
        .firstOrNull;
    if (compatibility == null) {
      final compatibilityPrefix = prefixFor('mc');
      keep.setAttribute(
        compatibilityPrefix,
        OfficeNamespaces.mc,
        prefix: 'xmlns',
        namespaceUri: _xmlns,
      );
      keep.setAttribute(
        'Ignorable',
        prefix,
        prefix: compatibilityPrefix,
        namespaceUri: OfficeNamespaces.mc,
      );
    } else {
      compatibility.value = '${compatibility.value} $prefix';
    }
    keep
      ..setAttribute(
        prefix,
        contentAutoFitNamespace,
        prefix: 'xmlns',
        namespaceUri: _xmlns,
      )
      ..setAttribute(
        _originalKeepNextAttribute,
        originalValue ?? 'absent',
        prefix: prefix,
        namespaceUri: contentAutoFitNamespace,
      );
  }

  /// Undo only the projection made during export, before style resolution or
  /// sparse-property retention records it as an authored paragraph setting.
  static void restoreTableKeepNext(XmlElement paragraphProperties) {
    final keep = _directKeepNext(paragraphProperties);
    if (keep == null) return;
    final marker = keep.attributes
        .where(
          (attribute) =>
              attribute.localName == _originalKeepNextAttribute &&
              attribute.namespaceUri == contentAutoFitNamespace,
        )
        .firstOrNull;
    if (marker == null || (marker.value != 'absent' && !_isOff(marker.value))) {
      return;
    }
    final nativeValue = keep.attributes
        .where(
          (attribute) =>
              attribute.localName == 'val' &&
              attribute.namespaceUri == OfficeNamespaces.w,
        )
        .firstOrNull;
    final value = nativeValue?.value;
    if (marker.value == 'absent' && !_isOff(value)) {
      paragraphProperties.children.remove(keep);
      return;
    }
    if (nativeValue == null) {
      final wordPrefix = keep.prefix.isEmpty ? 'w' : keep.prefix;
      if (keep.prefix.isEmpty) {
        keep.setAttribute(
          'w',
          OfficeNamespaces.w,
          prefix: 'xmlns',
          namespaceUri: _xmlns,
        );
      }
      keep.setAttribute(
        'val',
        marker.value,
        prefix: wordPrefix,
        namespaceUri: OfficeNamespaces.w,
      );
    } else if (!_isOff(value)) {
      nativeValue.value = marker.value;
    }
    keep.attributes.remove(marker);
    final compatibility = keep.getAttribute(
      'Ignorable',
      namespaceUri: OfficeNamespaces.mc,
    );
    if (compatibility != null) {
      final remaining = compatibility
          .split(RegExp(r'\s+'))
          .where((prefix) => prefix.isNotEmpty && prefix != marker.prefix)
          .join(' ');
      if (remaining.isEmpty) {
        keep.removeAttribute('Ignorable', namespaceUri: OfficeNamespaces.mc);
      } else {
        keep.setAttribute(
          'Ignorable',
          remaining,
          namespaceUri: OfficeNamespaces.mc,
        );
      }
    }
    keep.attributes.removeWhere(
      (attribute) =>
          attribute.prefix == 'xmlns' &&
          attribute.localName == marker.prefix &&
          attribute.value == contentAutoFitNamespace,
    );
  }

  static bool _isOff(String? value) =>
      const {'0', 'false', 'off'}.contains(value?.toLowerCase());

  static XmlElement? _directKeepNext(XmlElement paragraphProperties) =>
      paragraphProperties.childElements
          .where(
            (element) => element.localName == 'keepNext' && _isWord(element),
          )
          .firstOrNull;

  static bool _isWord(XmlElement element) =>
      element.namespaceUri == OfficeNamespaces.w ||
      (element.namespaceUri.isEmpty && element.prefix == 'w');

  static Map<String, String> values(
    WmlTableProps properties,
  ) => <String, String>{
    'tblStyle': '${properties.styleId}',
    'tblLook': '${properties.styleLook.nativeMask}',
    'tblW': '${properties.preferredWidthPercent}',
    'tblLayout': '${properties.fixedLayout}|${properties.reflowsToContents}',
    'tblCaption': '${properties.title}',
    'tblDescription': '${properties.description}',
    'bidiVisual': '${properties.rightToLeft}',
    'jc': '${properties.alignment}',
    'tblBorders':
        '${properties.borders}|${properties.borderColor}|${properties.borderWidth}|${properties.borderStyle}',
    'shd': '${properties.fillColor}',
    'tblCellSpacing': '${properties.cellSpacingTwips}',
    'tblCellMar': '${properties.cellMargin}',
    'tblInd': '${properties.leadingIndent}',
  };

  static double? percentWidth(String? type, String? raw) {
    if (raw == null) return null;
    final value = raw.trim();
    final hasPercent = value.endsWith('%');
    if (!hasPercent && type != 'pct') return null;
    final number = hasPercent
        ? double.tryParse(value.substring(0, value.length - 1))
        : int.tryParse(value)?.toDouble();
    if (number == null || !number.isFinite || number <= 0) return null;
    final percent = hasPercent ? number : number / 50;
    return percent * 50 <= 32767 ? percent : null;
  }

  /// Reads supported edges without filling omitted sides. Transitional
  /// left/right are aliases for start/end. Modern names win within a layer.
  /// Null leaves malformed or unsupported margin containers opaque.
  static Map<String, double>? readCellMargins(XmlElement element) {
    if (element.namespaceUri != OfficeNamespaces.w ||
        element.localName != 'tblCellMar' ||
        element.attributes.any((attribute) => !_namespace(attribute)) ||
        !_whitespaceOnly(element)) {
      return null;
    }
    final sides = <String, double>{};
    for (final edge in element.childElements) {
      if (edge.namespaceUri != OfficeNamespaces.w ||
          !const {
            'top',
            'left',
            'bottom',
            'right',
            'start',
            'end',
          }.contains(edge.localName) ||
          sides.containsKey(edge.localName) ||
          edge.childElements.isNotEmpty ||
          !_whitespaceOnly(edge)) {
        return null;
      }
      final attributes = <String>{};
      for (final attribute in edge.attributes) {
        if (_namespace(attribute)) continue;
        if (attribute.namespaceUri != OfficeNamespaces.w ||
            !const {'w', 'type'}.contains(attribute.localName) ||
            !attributes.add(attribute.localName)) {
          return null;
        }
      }
      final raw = edge.getAttribute('w', namespaceUri: OfficeNamespaces.w);
      if (edge.getAttribute('type', namespaceUri: OfficeNamespaces.w) !=
              'dxa' ||
          raw == null ||
          !RegExp(r'^[ \t\r\n]*\+?[0-9]+[ \t\r\n]*$').hasMatch(raw)) {
        return null;
      }
      final twips = int.tryParse(raw.trim());
      // The physical left/right margin type uses a signed 16-bit width.
      if (twips == null || twips < 0 || twips > 32767) return null;
      sides[edge.localName] = twipsToPoints(twips);
    }
    final left = sides.remove('left');
    final right = sides.remove('right');
    if (left != null) sides['start'] ??= left;
    if (right != null) sides['end'] ??= right;
    return sides;
  }

  static bool _namespace(XmlAttribute attribute) =>
      attribute.prefix == 'xmlns' || attribute.qualifiedName == 'xmlns';

  static bool _whitespaceOnly(XmlElement element) => element.children.every(
    (node) => switch (node) {
      XmlText() => RegExp(r'^[ \t\r\n]*$').hasMatch(node.text),
      XmlCdata() => RegExp(r'^[ \t\r\n]*$').hasMatch(node.text),
      _ => true,
    },
  );

  /// Cell property margins use Word's logical edges. A nil edge inherits.
  static Map<String, double> readCellMarginOverrides(XmlElement margin) {
    double? side(String name, [String? legacy]) {
      final child =
          margin.firstChild(name, namespaceUri: OfficeNamespaces.w) ??
          (legacy == null
              ? null
              : margin.firstChild(legacy, namespaceUri: OfficeNamespaces.w));
      if (child == null) return null;
      final type = child.getAttribute('type', namespaceUri: OfficeNamespaces.w);
      final width = int.tryParse(
        child.getAttribute('w', namespaceUri: OfficeNamespaces.w) ?? '',
      );
      return (type == null || type == 'dxa') && width != null && width >= 0
          ? twipsToPoints(width)
          : null;
    }

    return {
      'start': ?side('start', 'left'),
      'top': ?side('top'),
      'end': ?side('end', 'right'),
      'bottom': ?side('bottom'),
    };
  }

  static void writeCellSpacing(XmlWriter writer, int twips) {
    RangeError.checkValueInInterval(twips, 0, 32767, 'cellSpacingTwips');
    writer.writeEmptyElement(
      'tblCellSpacing',
      prefix: 'w',
      attributes: {'w:type': 'dxa', 'w:w': '$twips'},
    );
  }

  static void write(XmlWriter writer, WmlTableProps properties) {
    final XmlElement generated = _generated(properties);
    final String? source = properties.sourcePropertiesXml;
    final Map<String, String>? imported = properties.importedValues;
    if (source == null || imported == null) {
      generated.writeTo(writer);
      return;
    }
    final XmlElement result = WordPropertyIo.parse(source, 'tblPr');
    final Map<String, String> current = values(properties);
    for (final String key in current.keys) {
      if (current[key] == imported[key] &&
          !(key == 'tblCellMar' && properties.writeCellMargins)) {
        continue;
      }
      if (key == 'tblLook') {
        final look = result.firstChild(key, namespaceUri: OfficeNamespaces.w);
        if (look != null) {
          _writeLook(look, properties.styleLook);
          continue;
        }
      }
      result.children.removeWhere(
        (XmlNode node) =>
            node is XmlElement &&
            node.namespaceUri == OfficeNamespaces.w &&
            node.localName == key,
      );
      for (final XmlElement child in generated.childrenNamed(key)) {
        result.addChild(
          child.copy()..setAttribute(
            'w',
            OfficeNamespaces.w,
            prefix: 'xmlns',
            namespaceUri: 'http://www.w3.org/2000/xmlns/',
          ),
        );
      }
    }
    const order = <String>[
      'tblStyle',
      'tblpPr',
      'tblOverlap',
      'bidiVisual',
      'tblStyleRowBandSize',
      'tblStyleColBandSize',
      'tblW',
      'jc',
      'tblCellSpacing',
      'tblInd',
      'tblBorders',
      'shd',
      'tblLayout',
      'tblCellMar',
      'tblLook',
      'tblCaption',
      'tblDescription',
      'tblPrChange',
    ];
    int rank(XmlNode node) {
      final int index = node is XmlElement ? order.indexOf(node.localName) : -1;
      return index < 0 ? order.length : index;
    }

    result.children.sort((XmlNode a, XmlNode b) => rank(a).compareTo(rank(b)));
    result.writeTo(writer);
  }

  static void _writeLook(XmlElement element, WmlTableStyleLook look) {
    const word = OfficeNamespaces.w;
    var prefix = element.prefix;
    if (prefix.isEmpty) {
      // A default namespace cannot qualify an attribute. Prefer a native
      // alias already in use, otherwise introduce an unused local alias.
      prefix =
          element.attributes
              .where((a) => a.namespaceUri == word && a.prefix.isNotEmpty)
              .firstOrNull
              ?.prefix ??
          '';
      if (prefix.isEmpty) {
        final used = <String>{};
        for (XmlElement? scope = element; scope != null; scope = scope.parent) {
          for (final attribute in scope.attributes) {
            if (attribute.prefix == 'xmlns') used.add(attribute.localName);
          }
        }
        prefix = 'tblLookW';
        while (used.contains(prefix)) {
          prefix += '_';
        }
        element.setAttribute(
          prefix,
          word,
          prefix: 'xmlns',
          namespaceUri: 'http://www.w3.org/2000/xmlns/',
        );
      }
    }
    final previous =
        int.tryParse(
          element.getAttribute('val', namespaceUri: word) ?? '',
          radix: 16,
        ) ??
        0;
    final mask =
        (previous & 0xFFFF & ~WmlTableStyleLook.nativeRegionBits) |
        look.nativeMask;
    element.setAttribute(
      'val',
      mask.toRadixString(16).padLeft(4, '0').toUpperCase(),
      prefix: prefix,
      namespaceUri: word,
    );
    for (final (name, enabled) in [
      ('firstRow', look.firstRow),
      ('lastRow', look.lastRow),
      ('firstColumn', look.firstColumn),
      ('lastColumn', look.lastColumn),
      ('noHBand', !look.bandedRows),
      ('noVBand', !look.bandedColumns),
    ]) {
      element.setAttribute(
        name,
        enabled ? '1' : '0',
        prefix: prefix,
        namespaceUri: word,
      );
    }
  }

  static XmlElement _generated(WmlTableProps properties) {
    final XmlWriter writer = XmlWriter();
    writer.writeStartElement('tblPr', prefix: 'w');
    writer.writeNamespace('w', OfficeNamespaces.w);
    if (properties.styleId != null) {
      writer.writeEmptyElement(
        'tblStyle',
        prefix: 'w',
        attributes: <String, String>{'w:val': properties.styleId!},
      );
    }
    if (properties.rightToLeft || properties.importedValues != null) {
      writer.writeEmptyElement(
        'bidiVisual',
        prefix: 'w',
        attributes: <String, String>{
          // bidiVisual uses ST_OnOffOnly, unlike most Word boolean flags.
          // The native enumeration accepts on/off, not numeric booleans.
          'w:val': properties.rightToLeft ? 'on' : 'off',
        },
      );
    }
    if (properties.preferredWidthPercent case final percent?) {
      writer.writeEmptyElement(
        'tblW',
        prefix: 'w',
        attributes: {'w:type': 'pct', 'w:w': '${(percent * 50).round()}'},
      );
    } else if (properties.importedValues?['tblW'] case final previous?
        when previous != 'null') {
      // Explicitly reset a removed percentage to native grid-based sizing.
      writer.writeEmptyElement(
        'tblW',
        prefix: 'w',
        attributes: {'w:type': 'auto', 'w:w': '0'},
      );
    }
    writer.writeEmptyElement(
      'jc',
      prefix: 'w',
      attributes: <String, String>{
        'w:val': switch (properties.alignment) {
          WmlJustification.center => 'center',
          WmlJustification.right => 'right',
          WmlJustification.justify => 'both',
          WmlJustification.distributed => 'distribute',
          WmlJustification.left => 'left',
        },
      },
    );
    if (properties.cellSpacingTwips case final twips?) {
      writeCellSpacing(writer, twips);
    }
    if (properties.leadingIndent case final indent?) {
      writer.writeEmptyElement(
        'tblInd',
        prefix: 'w',
        attributes: {'w:type': 'dxa', 'w:w': '${pointsToTwips(indent)}'},
      );
    }
    // An explicit off edit must override inherited table-style borders. Merely
    // deleting tblBorders would allow those inherited borders to reappear.
    if (properties.borders ||
        properties.importedValues != null ||
        properties.styleId != null) {
      writer.writeStartElement('tblBorders', prefix: 'w');
      for (final String edge in <String>[
        'top',
        'left',
        'bottom',
        'right',
        'insideH',
        'insideV',
      ]) {
        writer.writeEmptyElement(
          edge,
          prefix: 'w',
          attributes: <String, String>{
            'w:val': properties.borders ? properties.borderStyle : 'nil',
            if (properties.borders) ...<String, String>{
              'w:sz': '${(properties.borderWidth * 8).round()}',
              'w:space': '0',
              'w:color': properties.borderColor ?? '000000',
            },
          },
        );
      }
      writer.writeEndElement();
    }
    if (properties.fillColor case final fill?) {
      writer.writeEmptyElement(
        'shd',
        prefix: 'w',
        attributes: {'w:val': 'clear', 'w:fill': fill},
      );
    }
    if ((properties.reflowsToContents ? false : properties.fixedLayout)
        case final fixed?) {
      writer.writeEmptyElement(
        'tblLayout',
        prefix: 'w',
        attributes: {
          'w:type': fixed ? 'fixed' : 'autofit',
          if (properties.reflowsToContents) ...{
            'xmlns:crisp': contentAutoFitNamespace,
            'xmlns:mc':
                'http://schemas.openxmlformats.org/markup-compatibility/2006',
            'mc:Ignorable': 'crisp',
            'crisp:$contentAutoFitAttribute': '1',
          },
        },
      );
    }
    writer.writeStartElement('tblCellMar', prefix: 'w');
    final insets = properties.cellInsets;
    for (final (edge, points) in [
      ('top', insets.top),
      ('left', properties.rightToLeft ? insets.right : insets.left),
      ('bottom', insets.bottom),
      ('right', properties.rightToLeft ? insets.left : insets.right),
    ]) {
      final marginTwips = points * 20;
      if (!marginTwips.isFinite || marginTwips < 0 || marginTwips > 32767) {
        throw ArgumentError.value(
          points,
          'cellMargin',
          'Table cell margins must be finite, nonnegative and at most 32767 twips.',
        );
      }
      writer.writeEmptyElement(
        edge,
        prefix: 'w',
        attributes: {'w:w': '${marginTwips.round()}', 'w:type': 'dxa'},
      );
    }
    writer.writeEndElement();
    final lookMask = properties.styleLook.nativeMask;
    final previousLook = properties.importedValues?['tblLook'];
    if (properties.styleId != null ||
        lookMask != const WmlTableStyleLook().nativeMask ||
        (previousLook != null && previousLook != '$lookMask')) {
      final look = XmlElement(
        localName: 'tblLook',
        prefix: 'w',
        namespaceUri: OfficeNamespaces.w,
      );
      _writeLook(look, properties.styleLook);
      look.writeTo(writer);
    }
    for (final (name, value) in [
      ('tblCaption', properties.title),
      ('tblDescription', properties.description),
    ]) {
      if (value != null) {
        writer.writeEmptyElement(
          name,
          prefix: 'w',
          attributes: {'w:val': value},
        );
      }
    }
    writer.writeEndElement();
    return XmlDocument.parse(writer.toXml()).root!;
  }
}
