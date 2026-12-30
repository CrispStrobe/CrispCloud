import 'dart:typed_data';

import '../../builders/office_markup.dart';
import '../../opc/opc_archive.dart';
import '../../opc/relationships.dart';
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../model/wml_document.dart';
import 'word_opaque_io.dart';

/// Embedded objects (`w:object`), as equations and tables of other programs
/// are, and pictures of old documents (`w:pict`). The original elements and
/// their relationships accompany the preview.
abstract final class WordObjectIo {
  static const _v = OfficeNamespaces.v;
  static const _w10 = 'urn:schemas-microsoft-com:office:word';

  /// The preview of [element], if its geometry can be represented.
  static OfficeVisual? read(
    XmlElement element,
    OpcPackage package,
    String owner, {
    bool allowFloating = false,
  }) {
    final images = <(XmlElement, XmlElement)>[];
    var others = false;
    void look(XmlElement parent) {
      for (final child in parent.childElements) {
        if (child.namespaceUri == _v && child.localName == 'imagedata') {
          images.add((parent, child));
        } else if (child.namespaceUri == _v &&
            const {'textbox', 'textpath', 'group'}.contains(child.localName)) {
          others = true;
        } else if (child.localName != 'shapetype') {
          look(child);
        }
      }
    }

    look(element);
    if (others || images.length != 1) return null;
    final (shape, image) = images.single;
    if (shape.parent != element && shape.parent?.parent != element) return null;
    final style = _style(shape);
    if (style['visibility'] == 'hidden') return null;
    if (style['position'] == 'relative') return null;
    if (style['position'] == 'absolute' && !allowFloating) return null;
    final id = image.getAttribute('id', namespaceUri: OfficeNamespaces.r);
    final relationships = package.relationshipsFor(owner);
    final relationship = id == null ? null : relationships.byId(id);
    if (relationship == null ||
        relationship.targetMode == RelationshipTargetMode.external) {
      return null;
    }
    final bytes = package
        .getPart(relationships.resolve(relationship))
        ?.bytesView;
    if (bytes == null || bytes.isEmpty) return null;
    final width = _points(style['width']) ?? _twips(element, 'dxaOrig');
    final height = _points(style['height']) ?? _twips(element, 'dyaOrig');
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    final WmlOpaqueBlock content;
    try {
      content = WordOpaqueIo.of(element, package, owner);
    } on FormatException {
      return null;
    }
    final rotation = double.tryParse(style['rotation'] ?? '');
    final border = _readBorder(shape);
    final picture = PictureAdjust(
      cropLeft: _part(image.getAttribute('cropleft')),
      cropTop: _part(image.getAttribute('croptop')),
      cropRight: _part(image.getAttribute('cropright')),
      cropBottom: _part(image.getAttribute('cropbottom')),
      rotationDeg: rotation != null && rotation.isFinite ? rotation % 360 : 0,
      borderColor: border.color,
      borderWidth: border.width,
      altDescription: shape.getAttribute('alt') ?? '',
    );
    final position = _readPlacement(shape, style, picture);
    if (position == null) return null;
    final (x, y) = position;
    return OfficeVisual(
      kind: OfficeVisualKind.picture,
      title: shape.getAttribute('alt') ?? '',
      imageBytes: bytes,
      width: width,
      height: height,
      offsetX: x,
      offsetY: y,
      picture: picture,
      object: OfficeVisualObject(
        content,
        bytes,
        width: width,
        height: height,
        picture: picture.copy(),
        offsetX: x,
        offsetY: y,
      ),
    );
  }

  /// What to write for [visual] in place of a picture. Null if it is only a
  /// picture, has got another one, or if [package] lacks parts of its object.
  /// An old picture that has got a look which it can't have becomes a new one.
  /// An object keeps its embedded data and updates the modeled properties of
  /// its VML preview.
  static WmlOpaqueBlock? contentOf(OfficeVisual visual, OpcPackage package) {
    final object = visual.object;
    if (object == null ||
        !_same(object.preview, visual.imageBytes) ||
        !WordOpaqueIo.fits(object.content, package)) {
      return null;
    }
    final look = visual.picture, old = object.picture;
    final sized =
        (visual.width - object.width).abs() >= .01 ||
        (visual.height - object.height).abs() >= .01;
    final cropped =
        look.cropLeft != old.cropLeft ||
        look.cropTop != old.cropTop ||
        look.cropRight != old.cropRight ||
        look.cropBottom != old.cropBottom;
    final named = look.altDescription != old.altDescription;
    final root = XmlDocument.parse(object.content.xml).root!;
    if (root.localName == 'pict' && !_sameLook(look, old)) return null;
    final rotated =
        look.rotationDeg.isFinite && look.rotationDeg != old.rotationDeg;
    final borderChanged =
        look.borderColor != old.borderColor ||
        look.borderWidth != old.borderWidth;
    final placementChanged =
        !_samePlacement(look, old) ||
        (look.wrap != PictureWrap.inline &&
            (visual.offsetX != object.offsetX ||
                visual.offsetY != object.offsetY));
    final placement = placementChanged ? _writablePlacement(visual) : null;
    if (!sized &&
        !cropped &&
        !named &&
        !rotated &&
        !borderChanged &&
        placement == null) {
      return object.content;
    }
    void change(XmlElement shape) {
      final image = shape.firstChild('imagedata', namespaceUri: _v);
      if (image == null) {
        shape.childElements.forEach(change);
        return;
      }
      if (sized || rotated || placement != null) {
        final style = _style(shape);
        if (sized) {
          style['width'] = '${_number(visual.width)}pt';
          style['height'] = '${_number(visual.height)}pt';
        }
        if (rotated) style['rotation'] = _number(look.rotationDeg % 360);
        if (placement != null) {
          _writePlacement(shape, style, visual, placement);
        }
        shape.setAttribute(
          'style',
          style.entries.map((part) => '${part.key}:${part.value}').join(';'),
        );
      }
      if (borderChanged) _writeBorder(shape, look);
      if (named) shape.setAttribute('alt', look.altDescription);
      if (cropped) {
        for (final (name, part) in [
          ('cropleft', look.cropLeft),
          ('croptop', look.cropTop),
          ('cropright', look.cropRight),
          ('cropbottom', look.cropBottom),
        ]) {
          image.setAttribute(name, '${(part * 65536).round()}f');
        }
      }
    }

    change(root);
    return WmlOpaqueBlock(
      xml: XmlDocument(root: root).toXmlString(declaration: false),
      sourcePartUri: object.content.sourcePartUri,
      relationships: object.content.relationships,
    );
  }

  static const _horizontalBases = {
    'page': PictureHorizontalReference.page,
    'margin': PictureHorizontalReference.margin,
    'text': PictureHorizontalReference.column,
    'char': PictureHorizontalReference.character,
  };
  static const _verticalBases = {
    'page': PictureVerticalReference.page,
    'margin': PictureVerticalReference.margin,
    'text': PictureVerticalReference.paragraph,
    'line': PictureVerticalReference.line,
  };
  static const _wrapSides = {
    'both': PictureWrapSide.bothSides,
    'left': PictureWrapSide.left,
    'right': PictureWrapSide.right,
    'largest': PictureWrapSide.largest,
  };

  static (double, double)? _readPlacement(
    XmlElement shape,
    Map<String, String> style,
    PictureAdjust picture,
  ) {
    if (style['position'] != 'absolute') return (0.0, 0.0);
    // Percentages and alignment-based anchors need a different coordinate
    // model. Keep their source markup if they cannot be placed reliably.
    const fromOffset = {null, 'absolute'};
    if (!fromOffset.contains(style['mso-position-horizontal']) ||
        !fromOffset.contains(style['mso-position-vertical']) ||
        style.containsKey('mso-left-percent') ||
        style.containsKey('mso-top-percent')) {
      return null;
    }
    final x = _points(style['margin-left'] ?? style['left']);
    final y = _points(style['margin-top'] ?? style['top']);
    if (x == null || y == null || !x.isFinite || !y.isFinite) return null;
    final wrap = shape.firstChild('wrap', namespaceUri: _w10);
    final layer = int.tryParse(style['z-index'] ?? '');
    final mode = switch (wrap?.getAttribute('type') ??
        style['mso-wrap-style']) {
      'square' => PictureWrap.square,
      'topAndBottom' => PictureWrap.topAndBottom,
      'none' when layer != null =>
        layer < 0 ? PictureWrap.behind : PictureWrap.inFront,
      _ => null,
    };
    final horizontal =
        _horizontalBases[style['mso-position-horizontal-relative'] ??
            wrap?.getAttribute('anchorx') ??
            'text'];
    final vertical =
        _verticalBases[style['mso-position-vertical-relative'] ??
            wrap?.getAttribute('anchory') ??
            'text'];
    final side = _wrapSides[wrap?.getAttribute('side') ?? 'both'];
    if (mode == null ||
        horizontal == null ||
        vertical == null ||
        side == null) {
      return null;
    }
    double? distance(String edge) {
      final raw = style['mso-wrap-distance-$edge'];
      final value = raw == null ? 0.0 : _points(raw);
      return value != null && value.isFinite && value >= 0 ? value : null;
    }

    final t = distance('top'), b = distance('bottom');
    final l = distance('left'), r = distance('right');
    if (t == null || b == null || l == null || r == null) return null;
    picture
      ..wrap = mode
      ..horizontalReference = horizontal
      ..verticalReference = vertical
      ..anchorToCharacter =
          horizontal == PictureHorizontalReference.character ||
          vertical == PictureVerticalReference.line
      ..wrapSide = side
      ..wrapDistT = t
      ..wrapDistB = b
      ..wrapDistL = l
      ..wrapDistR = r;
    return (x, y);
  }

  static bool _samePlacement(PictureAdjust a, PictureAdjust b) =>
      a.wrap == b.wrap &&
      a.horizontalReference == b.horizontalReference &&
      a.verticalReference == b.verticalReference &&
      a.horizontalAlignment == b.horizontalAlignment &&
      a.verticalAlignment == b.verticalAlignment &&
      a.horizontalOffsetFromInside == b.horizontalOffsetFromInside &&
      a.wrapSide == b.wrapSide &&
      a.wrapDistT == b.wrapDistT &&
      a.wrapDistB == b.wrapDistB &&
      a.wrapDistL == b.wrapDistL &&
      a.wrapDistR == b.wrapDistR;

  static ({String horizontal, String vertical, String wrap})?
  _writablePlacement(OfficeVisual visual) {
    final p = visual.picture;
    if (p.wrap == PictureWrap.inline) {
      return (horizontal: '', vertical: '', wrap: '');
    }
    final type = switch (p.wrap) {
      PictureWrap.square => 'square',
      PictureWrap.topAndBottom => 'topAndBottom',
      PictureWrap.behind || PictureWrap.inFront => 'none',
      _ => null,
    };
    final horizontal =
        p.horizontalReference ??
        (type == 'none'
            ? PictureHorizontalReference.page
            : PictureHorizontalReference.column);
    final vertical =
        p.verticalReference ??
        (type == 'none'
            ? PictureVerticalReference.page
            : PictureVerticalReference.paragraph);
    if (type == null ||
        p.horizontalAlignment != null ||
        p.verticalAlignment != null ||
        p.horizontalOffsetFromInside ||
        !visual.offsetX.isFinite ||
        !visual.offsetY.isFinite) {
      return null;
    }
    final xBase = _horizontalBases.entries
        .where((e) => e.value == horizontal)
        .firstOrNull;
    final yBase = _verticalBases.entries
        .where((e) => e.value == vertical)
        .firstOrNull;
    if (xBase == null || yBase == null) return null;
    return (horizontal: xBase.key, vertical: yBase.key, wrap: type);
  }

  static void _writePlacement(
    XmlElement shape,
    Map<String, String> style,
    OfficeVisual visual,
    ({String horizontal, String vertical, String wrap}) placement,
  ) {
    final wrap = shape.firstChild('wrap', namespaceUri: _w10);
    final oldLayer = int.tryParse(style['z-index'] ?? '');
    style.removeWhere(
      (key, _) => const {
        'left',
        'top',
        'margin-left',
        'margin-top',
        'position',
        'z-index',
        'mso-position-horizontal',
        'mso-position-horizontal-relative',
        'mso-position-vertical',
        'mso-position-vertical-relative',
        'mso-wrap-style',
        'mso-wrap-distance-top',
        'mso-wrap-distance-bottom',
        'mso-wrap-distance-left',
        'mso-wrap-distance-right',
      }.contains(key),
    );
    if (visual.picture.wrap == PictureWrap.inline) {
      shape.children.remove(wrap);
      return;
    }
    final p = visual.picture;
    style
      ..['position'] = 'absolute'
      ..['margin-left'] = '${_number(visual.offsetX)}pt'
      ..['margin-top'] = '${_number(visual.offsetY)}pt'
      ..['mso-position-horizontal'] = 'absolute'
      ..['mso-position-vertical'] = 'absolute'
      ..['mso-position-horizontal-relative'] = placement.horizontal
      ..['mso-position-vertical-relative'] = placement.vertical
      ..['mso-wrap-style'] = placement.wrap == 'square' ? 'square' : 'none'
      ..['z-index'] = p.wrap == PictureWrap.behind
          ? '${oldLayer != null && oldLayer < 0 ? oldLayer : -1}'
          : '${oldLayer != null && oldLayer >= 0 ? oldLayer : 251659264}';
    for (final (edge, value) in [
      ('top', p.wrapDistT),
      ('bottom', p.wrapDistB),
      ('left', p.wrapDistL),
      ('right', p.wrapDistR),
    ]) {
      if (value.isFinite && value >= 0) {
        style['mso-wrap-distance-$edge'] = '${_number(value)}pt';
      }
    }
    final node =
        wrap ??
        XmlElement(localName: 'wrap', prefix: 'w10', namespaceUri: _w10);
    if (wrap == null) {
      node.setAttribute('w10', _w10, prefix: 'xmlns');
      shape.addChild(node);
    }
    node
      ..setAttribute('type', placement.wrap)
      ..setAttribute('anchorx', placement.horizontal)
      ..setAttribute('anchory', placement.vertical)
      ..setAttribute(
        'side',
        _wrapSides.entries.firstWhere((e) => e.value == p.wrapSide).key,
      );
  }

  static ({String color, double width}) _readBorder(XmlElement shape) {
    final stroke = shape.firstChild('stroke', namespaceUri: _v);
    final enabled = shape.getAttribute('stroked')?.toLowerCase();
    final on = stroke?.getAttribute('on')?.toLowerCase();
    const off = {'f', 'false', '0'};
    if (off.contains(enabled) || off.contains(on)) return (color: '', width: 0);

    final color =
        stroke?.getAttribute('color') ?? shape.getAttribute('strokecolor');
    final weight =
        stroke?.getAttribute('weight') ?? shape.getAttribute('strokeweight');
    // Picture shapetypes commonly suppress the outline. Only project a border
    // when the preview explicitly enables or styles its stroke.
    if (enabled == null && on == null && color == null && weight == null) {
      return (color: '', width: 0);
    }
    final rgb = _borderColor(color ?? '000000');
    final width = weight == null ? 1.0 : _points(weight);
    if (rgb == null || width == null || !width.isFinite || width <= 0) {
      return (color: '', width: 0);
    }
    return (color: rgb, width: width);
  }

  static final _rgb = RegExp(r'^#?(?:[a-fA-F0-9]{3}|[a-fA-F0-9]{6})$');

  static String? _borderColor(String color) {
    final value = color.trim();
    if (value.toLowerCase() == 'black') return '000000';
    if (value.toLowerCase() == 'white') return 'FFFFFF';
    return _rgb.hasMatch(value) ? OfficeMarkup.srgb(value) : null;
  }

  static void _writeBorder(XmlElement shape, PictureAdjust picture) {
    final stroke = shape.firstChild('stroke', namespaceUri: _v);
    final color = _borderColor(picture.borderColor);
    final width = picture.borderWidth;
    final enabled = color != null && width.isFinite && width > 0;
    shape.setAttribute('stroked', enabled ? 't' : 'f');
    stroke?.setAttribute('on', enabled ? 't' : 'f');
    if (enabled) {
      final weight = '${_number(width)}pt';
      shape.setAttribute('strokecolor', '#$color');
      shape.setAttribute('strokeweight', weight);
      stroke?.setAttribute('color', '#$color');
      stroke?.setAttribute('weight', weight);
    }
  }

  static bool _sameLook(PictureAdjust a, PictureAdjust b) =>
      a.rotationDeg == b.rotationDeg &&
      a.brightness == b.brightness &&
      a.contrast == b.contrast &&
      a.transparency == b.transparency &&
      a.borderColor == b.borderColor &&
      a.borderWidth == b.borderWidth &&
      a.flipH == b.flipH &&
      a.flipV == b.flipV &&
      a.wrap == b.wrap &&
      a.shadow == b.shadow &&
      a.outerShadow == b.outerShadow;

  static bool _same(Uint8List a, Uint8List? b) {
    if (identical(a, b)) return true;
    if (b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Map<String, String> _style(XmlElement shape) => {
    for (final part in (shape.getAttribute('style') ?? '').split(';'))
      if (part.indexOf(':') case final colon when colon > 0)
        part.substring(0, colon).trim(): part.substring(colon + 1).trim(),
  };

  static double? _twips(XmlElement element, String name) {
    final value = double.tryParse(
      element.getAttribute(name, namespaceUri: OfficeNamespaces.w) ?? '',
    );
    return value == null ? null : value / 20;
  }

  static double? _points(String? text) {
    final match = RegExp(r'^(-?[\d.]+)\s*([a-z]*)$').firstMatch(text ?? '');
    final value = double.tryParse(match?[1] ?? '');
    final unit = switch (match?[2]) {
      'pt' => 1.0,
      'in' => 72.0,
      'cm' => 72 / 2.54,
      'mm' => 72 / 25.4,
      'pc' => 12.0,
      'px' || '' => .75,
      _ => null,
    };
    return value == null || unit == null ? null : value * unit;
  }

  /// A part of a side, which is written as `16384f`, `.25` or `25%`.
  static double _part(String? text) {
    if (text == null) return 0;
    final (number, unit) = text.endsWith('f')
        ? (text.substring(0, text.length - 1), 65536)
        : text.endsWith('%')
        ? (text.substring(0, text.length - 1), 100)
        : (text, 1);
    final value = (double.tryParse(number) ?? 0) / unit;
    return value.abs() < 1 ? value : 0;
  }

  static String _number(double value) =>
      value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}
