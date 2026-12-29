import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../builders/image_fit.dart';
import '../../odf/odf_text.dart';
import '../../opc/zip/zip_reader.dart';
import '../../sheet/legacy/ods_charts.dart';
import '../../sheet/serial/native_charts.dart';
import '../../visual/office_media.dart';
import '../../visual/office_visual.dart';
import '../../xml/xml_node.dart';
import '../model/word_zotero_note_image.dart';
import 'odt_reader_styles.dart';

const _draw = 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0';
const _svg = 'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0';
const _style = 'urn:oasis:names:tc:opendocument:xmlns:style:1.0';
const _fo = 'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0';
const _xlink = 'http://www.w3.org/1999/xlink';
const _xml = 'http://www.w3.org/XML/1998/namespace';
const _loext =
    'urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0';

/// Shared bounded raster qualification for native ODT pictures.
///
/// Each instance owns the existing Zotero note raster budgets for a complete
/// document. The same bytes, dimensions, orientation and pixel validation apply
/// to native ODT input and the explicit editable Zotero copy export.
final class OdtInlineImageValidator {
  final _reader = WordZoteroNoteImageReader();

  OfficeVisual decode(
    Uint8List bytes, {
    required double width,
    required double height,
    String title = '',
    String description = '',
  }) {
    if (bytes.length > WordZoteroNoteImageReader.maxImageBytes) {
      throw const FormatException('ODT inline picture exceeds 4 MiB.');
    }
    if (!width.isFinite ||
        !height.isFinite ||
        width < 1 ||
        height < 1 ||
        width > 4000 ||
        height > 4000) {
      throw const FormatException(
        'ODT inline picture dimensions are out of bounds.',
      );
    }
    final mime = bytes.length >= 8 && bytes[0] == 137 && bytes[1] == 80
        ? 'image/png'
        : bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8
        ? 'image/jpeg'
        : throw UnsupportedError(
            'ODT inline pictures require PNG or JPEG data.',
          );
    // The reused decoder accepts CSS pixels, while ODF/native extents use
    // points. Retain exact admitted ODF extents after byte/raster validation.
    final visual = _reader.read({
      'src': 'data:$mime;base64,${base64.encode(bytes)}',
      'width': (width / 0.75).toString(),
      'height': (height / 0.75).toString(),
      'title': title,
      'alt': description,
    });
    visual.width = width;
    visual.height = height;
    return visual;
  }

  void validateVisual(OfficeVisual visual) {
    final picture = visual.picture;
    if (!visual.isPicture ||
        visual.imageBytes == null ||
        visual.offsetX != 0 ||
        visual.offsetY != 0 ||
        picture.wrap != PictureWrap.inline ||
        picture.cropLeft != 0 ||
        picture.cropTop != 0 ||
        picture.cropRight != 0 ||
        picture.cropBottom != 0 ||
        picture.rotationDeg != 0 ||
        picture.brightness != 0 ||
        picture.contrast != 1 ||
        picture.transparency != 0 ||
        picture.borderColor.isNotEmpty ||
        picture.borderWidth != 0 ||
        !picture.lockAspect ||
        picture.flipH ||
        picture.flipV ||
        picture.shadow) {
      throw UnsupportedError(
        'Editable Zotero ODT requires unadjusted inline PNG or JPEG pictures.',
      );
    }
    decode(
      visual.imageBytes!,
      width: visual.width,
      height: visual.height,
      title: picture.altTitle,
      description: picture.altDescription,
    );
  }
}

/// Reads complete embedded rasters with supported inline or floating anchors.
/// The body parser qualifies the dedicated anchor before allowing a float.
final class OdtReaderImages {
  OdtReaderImages(this.zip, this.styles);

  final ZipReader zip;
  final OdtReaderStyles styles;
  final _rasters = OdtInlineImageValidator();

  /// Character styles for a link's visited state do not paint glyphs when
  /// its entire content is pictures. Actual frames/styles are still validated
  /// by [read]; this predicate never licenses an unsupported frame or story.
  static bool isImageOnlyLink(XmlElement link) {
    var frames = 0;
    bool content(XmlElement owner) {
      for (final child in owner.children) {
        if (child is XmlText || child is XmlCdata) {
          final value = child is XmlText
              ? child.text
              : (child as XmlCdata).text;
          // Literal XML whitespace can become an authored underlined space.
          // This exemption therefore requires no text between the pictures.
          if (value.isNotEmpty) return false;
        } else if (child is XmlElement) {
          if (child.namespaceUri == _draw && child.localName == 'frame') {
            frames++;
          } else if (child.namespaceUri == odfTextNamespace &&
              child.localName == 'span') {
            if (!content(child)) return false;
          } else {
            return false;
          }
        }
      }
      return true;
    }

    return content(link) && frames > 0;
  }

  static const _maxChartBytes = 24 * 1024 * 1024;
  var _chartBytes = 0;

  /// The chart in [frame], or null if there is something else in it.
  OfficeVisual? readChart(XmlElement frame) {
    final object = frame.firstChild('object', namespaceUri: _draw);
    final href = object?.getAttribute('href', namespaceUri: _xlink);
    final path = RegExp(
      r'^(?:\./)?([^/\\:?#%]+)/?$',
    ).firstMatch(href ?? '')?[1];
    if (path == null || path.startsWith('.')) return null;
    final part = '$path/content.xml';
    if (!zip.contains(part)) return null;
    final bytes = zip.read(part, maxBytes: _maxChartBytes - _chartBytes);
    _chartBytes += bytes.length;
    final root = XmlDocument.parse(utf8.decode(bytes)).root;
    final chart = root == null || !OdsCharts.isChart(root)
        ? null
        : OdsCharts.readAlone(root);
    if (chart == null) return null;
    final visual = NativeCharts.fromXml(
      chart.xml,
      name: chart.title,
      width: _dimension(frame.getAttribute('width', namespaceUri: _svg)),
      height: _dimension(frame.getAttribute('height', namespaceUri: _svg)),
    );
    if (!visual.isChart) return null;
    if (!chart.framed) visual.chart.ground = 'FFFFFF';
    return visual;
  }

  OfficeVisual read(
    XmlElement frame, {
    bool floating = false,
    bool inTableCell = false,
  }) {
    final transform = frame.getAttribute('transform', namespaceUri: _draw);
    final inlineRotation = !floating && transform != null;
    if (!floating &&
        !{
          null,
          '0',
        }.contains(frame.getAttribute('z-index', namespaceUri: _draw))) {
      _unsupported();
    }
    _attributes(frame, {
      odfTextNamespace: {'anchor-type'},
      _draw: {'name', 'style-name', 'transform', 'z-index', 'text-style-name'},
      _svg: {
        'width',
        'height',
        if (floating) ...{'x', 'y'},
      },
      _xml: {'id'},
    });
    final anchor = frame.getAttribute(
      'anchor-type',
      namespaceUri: odfTextNamespace,
    );
    final characterAnchored = floating && !inTableCell && anchor == 'char';
    if (!characterAnchored && anchor != (floating ? 'paragraph' : 'as-char')) {
      _unsupported();
    }
    final adjustment = _graphicStyle(
      frame.getAttribute('style-name', namespaceUri: _draw),
      floating: floating,
      inTableCell: inTableCell,
      characterAnchored: characterAnchored,
    );
    final width = _dimension(frame.getAttribute('width', namespaceUri: _svg));
    final height = _dimension(frame.getAttribute('height', namespaceUri: _svg));
    XmlElement? image;
    XmlElement? contour;
    String? title;
    String? description;
    for (final child in frame.children) {
      if (child is XmlText || child is XmlCdata) {
        final value = child is XmlText ? child.text : (child as XmlCdata).text;
        if (!_xmlWhitespace(value)) _unsupported();
      } else if (child is XmlElement) {
        if (child.namespaceUri == _draw && child.localName == 'image') {
          if (image != null) _unsupported();
          image = child;
        } else if (floating &&
            child.namespaceUri == _draw &&
            child.localName == 'contour-polygon') {
          if (contour != null) _unsupported();
          contour = child;
        } else if (child.namespaceUri == _svg &&
            (child.localName == 'title' || child.localName == 'desc')) {
          _attributes(child, {});
          if (child.childElements.isNotEmpty) _unsupported();
          if (child.localName == 'title') {
            if (title != null) _unsupported();
            title = child.text;
          } else {
            if (description != null) _unsupported();
            description = child.text;
          }
        } else {
          _unsupported();
        }
      }
    }
    if (image == null) _unsupported();
    final contourMode =
        adjustment.wrap == PictureWrap.tight ||
        adjustment.wrap == PictureWrap.through;
    if (contourMode != (contour != null)) _unsupported();
    _attributes(image, {
      _xlink: {'href', 'type', 'show', 'actuate'},
      _draw: {'mime-type'},
    });
    final fallback = image.childElements.take(2).toList();
    if (!_xmlWhitespace(image.text)) _unsupported();
    if (fallback.isNotEmpty) {
      // LibreOffice saves an empty fallback paragraph under the raster.
      if (fallback.length != 1) _unsupported();
      final paragraph = fallback.single;
      if (paragraph.namespaceUri != odfTextNamespace ||
          paragraph.localName != 'p' ||
          paragraph.childElements.isNotEmpty) {
        _unsupported();
      }
      _attributes(paragraph, {});
    }
    final textStyle = frame.getAttribute(
      'text-style-name',
      namespaceUri: _draw,
    );
    if (textStyle != null && fallback.isEmpty) _unsupported();
    for (final entry in {
      'type': 'simple',
      'show': 'embed',
      'actuate': 'onLoad',
    }.entries) {
      final value = image.getAttribute(entry.key, namespaceUri: _xlink);
      if (value != null && value != entry.value) _unsupported();
    }
    final path = _packagePath(image.getAttribute('href', namespaceUri: _xlink));
    if (!zip.contains(path)) {
      throw const FormatException('Missing embedded ODT picture.');
    }
    final bytes = zip.read(
      path,
      maxBytes: WordZoteroNoteImageReader.maxImageBytes,
    );
    final kind = OfficeMedia.of(bytes);
    final raster =
        kind == null || kind == OfficeMedia.png || kind == OfficeMedia.jpeg;
    final visual = raster
        ? _rasters.decode(
            bytes,
            width: width,
            height: height,
            title: title ?? '',
            description: description ?? '',
          )
        : OfficeVisual(
            kind: OfficeVisualKind.picture,
            title: title ?? '',
            imageBytes: bytes,
            width: width,
            height: height,
            picture: PictureAdjust(altDescription: description ?? ''),
          );
    final declaredMime = image.getAttribute('mime-type', namespaceUri: _draw);
    if (declaredMime != null &&
        raster &&
        declaredMime != (bytes[0] == 137 ? 'image/png' : 'image/jpeg')) {
      throw const FormatException(
        'ODT picture MIME type does not match its bytes.',
      );
    }
    visual
      ..title = frame.getAttribute('name', namespaceUri: _draw) ?? title ?? ''
      ..picture.flipH = adjustment.flipH
      ..picture.flipV = adjustment.flipV
      ..picture.transparency = adjustment.transparency;
    if (inlineRotation) {
      visual.picture.rotationDeg = _readInlineRotation(
        transform,
        width,
        height,
      );
    }
    if (floating) {
      final outline = contour == null ? null : _readContour(contour, visual);
      final x = frame.getAttribute('x', namespaceUri: _svg);
      final y = frame.getAttribute('y', namespaceUri: _svg);
      if (transform != null) {
        if (x != null || y != null) _unsupported();
        final (rotation, offsetX, offsetY) = _readRotation(
          transform,
          width,
          height,
        );
        visual
          ..offsetX = adjustment.horizontalAlignment == null ? offsetX : 0
          ..offsetY = adjustment.verticalAlignment == null ? offsetY : 0
          ..picture.rotationDeg = rotation;
      } else {
        if (adjustment.horizontalAlignment == null) {
          visual.offsetX = _floatingLength(x, signed: true);
        } else if (x != null) {
          // A stored coordinate is ignored by positional alignment.
          _floatingLength(x, signed: true);
        }
        if (adjustment.verticalAlignment == null) {
          final offset = _floatingLength(y, signed: true);
          visual.offsetY =
              adjustment.verticalReference == PictureVerticalReference.line
              ? -offset
              : offset;
        } else if (y != null) {
          _floatingLength(y, signed: true);
        }
      }
      visual.picture
        ..wrap = adjustment.wrap
        ..wrapSide = adjustment.wrapSide
        ..anchorToCharacter = adjustment.anchorToCharacter
        ..horizontalReference = adjustment.horizontalReference
        ..verticalReference = adjustment.verticalReference
        ..verticalAlignment = adjustment.verticalAlignment
        ..verticalAlignmentUsesWrapDistance =
            adjustment.verticalAlignmentUsesWrapDistance
        ..horizontalOffsetFromInside = adjustment.horizontalOffsetFromInside
        ..horizontalAlignment = adjustment.horizontalAlignment
        ..horizontalAlignmentUsesParagraphIndent =
            adjustment.horizontalAlignmentUsesParagraphIndent
        ..horizontalAlignmentUsesWrapDistance =
            adjustment.horizontalAlignmentUsesWrapDistance
        ..wrapOnlyFirstParagraph = adjustment.wrapOnlyFirstParagraph
        ..wrapOutline = outline
        ..wrapDistT = adjustment.wrapDistT
        ..wrapDistB = adjustment.wrapDistB
        ..wrapDistL = adjustment.wrapDistL
        ..wrapDistR = adjustment.wrapDistR;
    }
    return visual;
  }

  PictureAdjust _graphicStyle(
    String? name, {
    required bool floating,
    required bool inTableCell,
    required bool characterAnchored,
  }) {
    final values = <String, String>{};
    for (final definition in styles.styleChain('graphic', name)) {
      for (final properties in definition.childElements) {
        if (properties.localName == 'graphic-properties') {
          if (properties.childElements.isNotEmpty ||
              !_xmlWhitespace(properties.text)) {
            _unsupported();
          }
          for (final attribute in properties.attributes) {
            if (attribute.prefix == 'xmlns' ||
                attribute.qualifiedName == 'xmlns') {
              continue;
            }
            values['${attribute.namespaceUri}/${attribute.localName}'] =
                attribute.value;
          }
        } else {
          // These properties format text inside the drawing object. This
          // parser admits exactly one image and metadata, never a text box.
          // Only the observed empty paragraph/tab and text-property shapes
          // are inert; embedded children are not silently dropped.
          if (!_xmlWhitespace(_directText(properties))) _unsupported();
          for (final child in properties.childElements) {
            if (properties.localName != 'paragraph-properties' ||
                child.namespaceUri != _style ||
                child.localName != 'tab-stops' ||
                child.childElements.isNotEmpty ||
                !_xmlWhitespace(child.text)) {
              _unsupported();
            }
            _attributes(child, {});
          }
        }
      }
    }
    String? take(String namespace, String local) =>
        values.remove('$namespace/$local');
    void oneOf(String namespace, String local, Set<String> accepted) {
      final value = take(namespace, local);
      if (value != null && !accepted.contains(value)) _unsupported();
    }

    void zeroLength(String namespace, String local) {
      final value = take(namespace, local);
      if (value != null && !_isZeroLength(value)) _unsupported();
    }

    // No explicit paint/effect may be enabled. Stored fill colours require an
    // explicit no-fill setting: ODF otherwise leaves that fallback to the
    // consumer. Inactive raster-frame stroke/shadow defaults are bounded below.
    oneOf(_draw, 'stroke', {'none'});
    final fill = take(_draw, 'fill');
    if (fill != null && fill != 'none') _unsupported();
    oneOf(_draw, 'shadow', {'hidden'});
    for (final key in [
      (_svg, 'stroke-color'),
      (_draw, 'fill-color'),
      if (fill == 'none') (_draw, 'secondary-fill-color'),
    ]) {
      final color = take(key.$1, key.$2);
      if (key.$2 == 'fill-color' && color != null && fill != 'none') {
        _unsupported();
      }
      if (color != null && !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(color)) {
        _unsupported();
      }
    }
    // LibreOffice writes inactive fill presets even for unfilled frames.
    // Consume the references without resolving their gradients or bitmaps.
    if (fill == 'none') {
      for (final key in [
        'fill-gradient-name',
        'fill-hatch-name',
        'fill-image-name',
      ]) {
        take(_draw, key);
      }
      oneOf(_draw, 'gradient-step-count', {'0'});
      oneOf(_draw, 'fill-hatch-solid', {'false'});
      oneOf(_draw, 'opacity', {'100%'});
      zeroLength(_draw, 'fill-image-width');
      zeroLength(_draw, 'fill-image-height');
      oneOf(_style, 'repeat', {'repeat'});
      oneOf(_draw, 'fill-image-ref-point-x', {'0%'});
      oneOf(_draw, 'fill-image-ref-point-y', {'0%'});
      oneOf(_draw, 'fill-image-ref-point', {'center'});
      oneOf(_draw, 'tile-repeat-offset', {'0% horizontal'});
    }
    for (final key in [
      'shadow-offset-x',
      'shadow-offset-y',
      'start-line-spacing-horizontal',
      'start-line-spacing-vertical',
      'end-line-spacing-horizontal',
      'end-line-spacing-vertical',
    ]) {
      final value = take(_draw, key);
      if (value != null && !_boundedLength(value)) _unsupported();
    }

    // Explicit text:anchor-type="as-char" on the frame is authoritative.
    // Writer inherits the following floating-frame defaults even for inline
    // images. Nondefault inline positioning, spacing or contour effects are
    // still outside the native baseline-picture contract.
    final inheritedAnchor = take(odfTextNamespace, 'anchor-type');
    if (inheritedAnchor != null &&
        inheritedAnchor != 'paragraph' &&
        inheritedAnchor != 'as-char' &&
        !(characterAnchored && inheritedAnchor == 'char')) {
      _unsupported();
    }
    zeroLength(_svg, 'x');
    zeroLength(_svg, 'y');
    final horizontal = take(_style, 'horizontal-pos');
    final horizontalRelative = take(_style, 'horizontal-rel');
    final vertical = take(_style, 'vertical-pos');
    final verticalRelative = take(_style, 'vertical-rel');
    PictureAdjust? adjustment;
    if (floating) {
      final wrap = take(_style, 'wrap');
      final relation = wrap == 'run-through' ? 'page' : 'paragraph';
      final paragraphOverlay =
          wrap == 'run-through' &&
          verticalRelative == 'paragraph' &&
          vertical == 'from-top';
      final cellOverlay =
          paragraphOverlay &&
          horizontalRelative == 'paragraph' &&
          horizontal == 'from-left';
      final horizontalAlignment = PictureHorizontalAlignment.values
          .asNameMap()[horizontal];
      final bindingOffset = horizontal == 'from-inside';
      final mirroredPosition =
          bindingOffset || horizontalAlignment?.isMirrored == true;
      final usesDefaultReference =
          horizontal == 'from-left' &&
          horizontalRelative == relation &&
          !(characterAnchored && horizontalRelative == 'paragraph');
      final horizontalReference =
          usesDefaultReference || (inTableCell && !cellOverlay)
          ? null
          : switch (horizontalRelative) {
              'page' => PictureHorizontalReference.page,
              'page-content' => PictureHorizontalReference.margin,
              'page-start-margin' =>
                mirroredPosition
                    ? PictureHorizontalReference.insideMargin
                    : PictureHorizontalReference.leftMargin,
              'page-end-margin' =>
                mirroredPosition
                    ? PictureHorizontalReference.outsideMargin
                    : PictureHorizontalReference.rightMargin,
              'paragraph' ||
              'paragraph-content' => PictureHorizontalReference.column,
              'paragraph-start-margin' =>
                PictureHorizontalReference.paragraphStartMargin,
              'paragraph-end-margin' =>
                PictureHorizontalReference.paragraphEndMargin,
              'char' when characterAnchored =>
                PictureHorizontalReference.character,
              _ => null,
            };
      final supportedInsideOffset =
          bindingOffset && horizontalReference != null;
      final lineRelative = characterAnchored && verticalRelative == 'line';
      final verticalAlignment = switch (vertical) {
        'top' =>
          lineRelative
              ? PictureVerticalAlignment.bottom
              : PictureVerticalAlignment.top,
        'middle' => PictureVerticalAlignment.center,
        'bottom' =>
          lineRelative
              ? PictureVerticalAlignment.top
              : PictureVerticalAlignment.bottom,
        _ => null,
      };
      final usesDefaultVerticalReference =
          vertical == 'from-top' && verticalRelative == relation;
      final verticalReference =
          usesDefaultVerticalReference || (inTableCell && !cellOverlay)
          ? null
          : switch (verticalRelative) {
              'page' => PictureVerticalReference.page,
              'page-content' => PictureVerticalReference.margin,
              'line' when characterAnchored => PictureVerticalReference.line,
              'paragraph' when paragraphOverlay =>
                PictureVerticalReference.paragraph,
              _ => null,
            };
      if ((characterAnchored &&
              wrap != 'run-through' &&
              !lineRelative &&
              horizontalReference != PictureHorizontalReference.character &&
              horizontalReference != PictureHorizontalReference.column &&
              horizontalReference?.isParagraphMargin != true) ||
          (horizontalAlignment == null &&
              horizontal != 'from-left' &&
              !supportedInsideOffset) ||
          (!usesDefaultReference && horizontalReference == null) ||
          (vertical != 'from-top' && verticalAlignment == null) ||
          (!usesDefaultVerticalReference && verticalReference == null)) {
        _unsupported();
      }
      // The layer value applies only to run-through wrap. LibreOffice
      // also writes its default value on ordinary floating pictures.
      final layer = take(_style, 'run-through');
      if (layer != null && !{'background', 'foreground'}.contains(layer)) {
        _unsupported();
      }
      final (mode, side) = switch ((
        wrap,
        wrap == 'run-through' ? layer ?? 'foreground' : null,
      )) {
        ('none', null) => (PictureWrap.topAndBottom, PictureWrapSide.bothSides),
        ('parallel', null) => (PictureWrap.square, PictureWrapSide.bothSides),
        ('left', null) => (PictureWrap.square, PictureWrapSide.left),
        ('right', null) => (PictureWrap.square, PictureWrapSide.right),
        ('biggest', null) => (PictureWrap.square, PictureWrapSide.largest),
        ('run-through', 'background') => (
          PictureWrap.behind,
          PictureWrapSide.bothSides,
        ),
        ('run-through', 'foreground') => (
          PictureWrap.inFront,
          PictureWrapSide.bothSides,
        ),
        _ => _unsupported(),
      };
      oneOf(_fo, 'border', {'none'});
      oneOf(_fo, 'background-color', {'transparent'});
      zeroLength(_fo, 'padding');
      final margin = take(_fo, 'margin');
      double distance(String side) {
        final value = take(_fo, 'margin-$side') ?? margin;
        return value == null ? 0 : _floatingLength(value);
      }

      final contour = take(_style, 'wrap-contour');
      final contourMode = take(_style, 'wrap-contour-mode');
      final adjustedMode = switch ((contour, contourMode, mode)) {
        (null || 'false' || '0', null, _) => mode,
        ('true' || '1', 'outside', PictureWrap.square) => PictureWrap.tight,
        ('true' || '1', 'full', PictureWrap.square) => PictureWrap.through,
        _ => _unsupported(),
      };
      adjustment =
          PictureAdjust(
              wrap: adjustedMode,
              anchorToCharacter: characterAnchored && wrap == 'run-through',
              wrapSide: side,
              horizontalReference: horizontalReference,
              verticalReference: verticalReference,
              verticalAlignment: verticalAlignment,
              verticalAlignmentUsesWrapDistance:
                  verticalAlignment != null && !lineRelative,
              horizontalAlignment: horizontalAlignment,
              horizontalOffsetFromInside:
                  supportedInsideOffset && !horizontalReference.isBindingMargin,
              horizontalAlignmentUsesWrapDistance: horizontalAlignment != null,
              horizontalAlignmentUsesParagraphIndent:
                  horizontalRelative == 'paragraph-content',
            )
            ..wrapDistT = distance('top')
            ..wrapDistB = distance('bottom')
            ..wrapDistL = distance('left')
            ..wrapDistR = distance('right');
    } else {
      if ((horizontal != null || horizontalRelative != null) &&
          !(horizontalRelative == 'paragraph' &&
              (horizontal == 'from-left' ||
                  (inheritedAnchor == 'paragraph' &&
                      horizontal == 'center')))) {
        _unsupported();
      }
      if ((vertical != null || verticalRelative != null) &&
          !(inheritedAnchor == 'paragraph' &&
              vertical == 'top' &&
              verticalRelative == 'paragraph') &&
          !(vertical == 'top' && verticalRelative == 'baseline')) {
        _unsupported();
      }
      oneOf(_style, 'wrap', {'dynamic', 'none'});
      oneOf(_style, 'run-through', {'background'});
      oneOf(_style, 'wrap-contour', {'false'});
      for (final side in ['top', 'bottom', 'left', 'right']) {
        zeroLength(_fo, 'margin-$side');
      }
    }
    final cellFloat = floating && inTableCell;
    final paragraphLimit = take(_style, 'number-wrapped-paragraphs');
    if (paragraphLimit == '1' &&
        cellFloat &&
        adjustment != null &&
        (adjustment.wrap == PictureWrap.square ||
            adjustment.wrap == PictureWrap.tight ||
            adjustment.wrap == PictureWrap.through)) {
      adjustment.wrapOnlyFirstParagraph = true;
    } else if (paragraphLimit != null && paragraphLimit != 'no-limit') {
      _unsupported();
    }
    oneOf(_style, 'flow-with-text', {
      'false',
      '0',
      if (cellFloat) ...{'true', '1'},
    });
    oneOf(_draw, 'wrap-influence-on-position', {'once-concurrent'});
    oneOf(_loext, 'decorative', {'false'});
    oneOf(_loext, 'allow-overlap', {'true'});
    oneOf(_fo, 'wrap-option', {'no-wrap'});

    final mirror = take(
      _style,
      'mirror',
    )?.trim().replaceAll(RegExp(r'\s+'), ' ');
    final (flipH, flipV) = switch (mirror) {
      null || 'none' => (false, false),
      'horizontal' => (true, false),
      'vertical' => (false, true),
      'horizontal vertical' || 'vertical horizontal' => (true, true),
      _ => _unsupported(),
    };
    final clip = take(_fo, 'clip');
    if (clip != null) {
      final match = RegExp(r'^rect\(([^()]*)\)$').firstMatch(clip);
      final parts = match?.group(1)?.trim().split(RegExp(r'[ ,]+'));
      if (parts == null || parts.length != 4 || !parts.every(_isZeroLength)) {
        _unsupported();
      }
    }
    for (final channel in ['luminance', 'contrast', 'red', 'green', 'blue']) {
      oneOf(_draw, channel, {'0%'});
    }
    oneOf(_draw, 'gamma', {'100%'});
    final opacity = take(_draw, 'image-opacity')?.trim() ?? '100%';
    if (opacity.length > 32 ||
        !RegExp(r'^\+?(?:\d+(?:\.\d*)?|\.\d+)%$').hasMatch(opacity)) {
      _unsupported();
    }
    final opacityPercent = double.parse(
      opacity.substring(0, opacity.length - 1),
    );
    if (opacityPercent > 100) _unsupported();
    oneOf(_draw, 'color-inversion', {'false'});
    oneOf(_draw, 'color-mode', {'standard'});
    if (values.isNotEmpty) _unsupported();
    return (adjustment ?? PictureAdjust())
      ..flipH = flipH
      ..flipV = flipV
      ..transparency = 1 - opacityPercent / 100;
  }

  static PictureWrapOutline _readContour(
    XmlElement element,
    OfficeVisual visual,
  ) {
    _attributes(element, {
      _svg: {'width', 'height', 'viewBox'},
      _draw: {'points', 'recreate-on-edit'},
    });
    final recreate = element.getAttribute(
      'recreate-on-edit',
      namespaceUri: _draw,
    );
    if (element.childElements.isNotEmpty ||
        !_xmlWhitespace(element.text) ||
        (recreate != null && recreate != 'false' && recreate != '0')) {
      _unsupported();
    }
    final width = element.getAttribute('width', namespaceUri: _svg);
    final height = element.getAttribute('height', namespaceUri: _svg);
    final inPixels = width?.endsWith('px') == true;
    if (inPixels != (height?.endsWith('px') == true)) _unsupported();
    double pixelLength(String value) {
      if (value.length > 32) _unsupported();
      final parsed = double.tryParse(value.substring(0, value.length - 2));
      if (parsed == null || !parsed.isFinite || parsed <= 0) _unsupported();
      return parsed;
    }

    // LibreOffice may resave a reduced viewport around the outline. Its
    // pixel extents are relative to the original raster, not the viewport.
    final imageSize = inPixels ? ImageFit.readSize(visual.imageBytes!) : null;
    if (inPixels && imageSize == null) _unsupported();
    final scales = imageSize == null
        ? [
            _floatingLength(width) / visual.width,
            _floatingLength(height) / visual.height,
          ]
        : [
            pixelLength(width!) / imageSize.widthPx,
            pixelLength(height!) / imageSize.heightPx,
          ];
    if (scales.any((scale) => scale <= 0 || scale > 16)) _unsupported();

    List<double> numbers(String? raw, int limit) {
      if (raw == null || raw.length > 16000) _unsupported();
      final tokens = raw.trim().split(RegExp(r'[\s,]+'));
      if (tokens.length > limit) _unsupported();
      return [
        for (final token in tokens)
          if (double.tryParse(token) case final value?
              when value.isFinite && value.abs() <= 1e9)
            value
          else
            _unsupported(),
      ];
    }

    final view = numbers(
      element.getAttribute('viewBox', namespaceUri: _svg),
      4,
    );
    if (view.length != 4 || view[2] <= 0 || view[3] <= 0) _unsupported();
    final points = numbers(
      element.getAttribute('points', namespaceUri: _draw),
      (PictureWrapOutline.maxEditableVertices + 1) * 2,
    );
    if (points.length < 6 || points.length.isOdd) _unsupported();
    int coordinate(double point, int axis) {
      final normalized =
          (point - view[axis]) /
          view[axis + 2] *
          scales[axis] *
          PictureWrapOutline.extent;
      if (!normalized.isFinite ||
          normalized.abs() > PictureWrapOutline.maxEditableCoordinate) {
        _unsupported();
      }
      return normalized.round();
    }

    return PictureWrapOutline.manual([
          for (var index = 0; index < points.length; index += 2)
            (
              x: coordinate(points[index], 0),
              y: coordinate(points[index + 1], 1),
            ),
        ]) ??
        _unsupported();
  }

  static double _readInlineRotation(String value, double width, double height) {
    if (value.length > 200) _unsupported();
    const length = r'([^\s(),]+)';
    final match = RegExp(
      '^translate\\s*\\(\\s*$length[\\s,]+$length\\s*\\)\\s*'
      r'rotate\s*\(\s*([+\-.\deE]+)\s*\)\s*'
      'translate\\s*\\(\\s*$length[\\s,]+$length\\s*\\)\$',
    ).firstMatch(value.trim());
    if (match == null) _unsupported();
    final centers = [-width / 2, -height / 2, width / 2, height / 2];
    for (final (index, group) in [1, 2, 4, 5].indexed) {
      final point = OdtReaderStyles.lengthPoints(
        match[group]!,
        allowNegative: true,
      );
      // LibreOffice rounds frame dimensions separately from the transform.
      if ((point - centers[index]).abs() > 0.02) _unsupported();
    }
    final angle = double.tryParse(match[3]!);
    if (angle == null || !angle.isFinite || angle.abs() > 2 * math.pi + 1e-8) {
      _unsupported();
    }
    return -angle * 180 / math.pi;
  }

  static (double, double, double) _readRotation(
    String value,
    double width,
    double height,
  ) {
    if (value.length > 128) _unsupported();
    final match = RegExp(
      r'^rotate\s*\(\s*([+\-.\deE]+)\s*\)\s*'
      r'translate\s*\(\s*([^\s(),]+)[\s,]+([^\s(),]+)\s*\)$',
    ).firstMatch(value.trim());
    if (match == null) _unsupported();
    final angle = double.tryParse(match[1]!);
    if (angle == null || !angle.isFinite || angle.abs() > 2 * math.pi + 1e-8) {
      _unsupported();
    }
    final radians = -angle;
    final cosine = math.cos(radians);
    final sine = math.sin(radians);
    final cx = width / 2;
    final cy = height / 2;
    final x =
        OdtReaderStyles.lengthPoints(match[2]!, allowNegative: true) -
        (cx - cosine * cx + sine * cy);
    final y =
        OdtReaderStyles.lengthPoints(match[3]!, allowNegative: true) -
        (cy - sine * cx - cosine * cy);
    if (x.abs() > 4000.000001 || y.abs() > 4000.000001) {
      throw const FormatException(
        'ODT floating picture length is out of bounds.',
      );
    }
    return (radians * 180 / math.pi, x, y);
  }

  static double _floatingLength(String? value, {bool signed = false}) {
    if (value == null || value.length > 32) _unsupported();
    final points = OdtReaderStyles.lengthPoints(value, allowNegative: signed);
    if (points.abs() > 4000) {
      throw const FormatException(
        'ODT floating picture length is out of bounds.',
      );
    }
    return points;
  }

  static String _packagePath(String? href) {
    if (href == null || href.isEmpty || href.length > 2048) _unsupported();
    final uri = Uri.tryParse(href);
    if (uri == null ||
        uri.hasScheme ||
        uri.hasAuthority ||
        uri.hasQuery ||
        uri.hasFragment ||
        href.startsWith('/') ||
        href.contains('\\')) {
      _unsupported();
    }
    // Uri normalizes dot segments during parsing. Check the original decoded
    // segments before any normalization so an alias cannot traverse or escape
    // the explicit package picture namespace.
    final segments = href.split('/').map(Uri.decodeComponent).toList();
    if (segments.length < 2 ||
        segments.first != 'Pictures' ||
        segments.any(
          (part) =>
              part.isEmpty ||
              part == '.' ||
              part == '..' ||
              part.contains('/') ||
              part.contains('\\') ||
              part.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f),
        )) {
      _unsupported();
    }
    return segments.join('/');
  }

  static double _dimension(String? value) {
    if (value == null || value.length > 32) _unsupported();
    final match = RegExp(
      r'^((?:\d+(?:\.\d*)?|\.\d+))(pt|in|cm|mm|pc)$',
    ).firstMatch(value);
    if (match == null) _unsupported();
    final factor = switch (match.group(2)) {
      'in' => 72.0,
      'cm' => 72 / 2.54,
      'mm' => 72 / 25.4,
      'pc' => 12.0,
      _ => 1.0,
    };
    final points = double.parse(match.group(1)!) * factor;
    if (!points.isFinite || points < 1 || points > 4000) _unsupported();
    return points;
  }
}

void _attributes(XmlElement element, Map<String, Set<String>> allowed) {
  for (final attribute in element.attributes) {
    if (attribute.prefix == 'xmlns' || attribute.qualifiedName == 'xmlns') {
      continue;
    }
    if (allowed[attribute.namespaceUri]?.contains(attribute.localName) !=
        true) {
      _unsupported();
    }
  }
}

bool _xmlWhitespace(String value) => value.codeUnits.every(
  (unit) => unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d,
);

String _directText(XmlElement element) => element.children
    .where((node) => node is XmlText || node is XmlCdata)
    .map((node) => node is XmlText ? node.text : (node as XmlCdata).text)
    .join();

bool _isZeroLength(String value) =>
    RegExp(r'^[+-]?0+(?:\.0*)?(?:pt|in|cm|mm|pc)$').hasMatch(value);

bool _boundedLength(String value) {
  if (value.length > 32) return false;
  final match = RegExp(
    r'^([+-]?(?:\d+(?:\.\d*)?|\.\d+))(pt|in|cm|mm|pc)$',
  ).firstMatch(value);
  if (match == null) return false;
  final number = double.tryParse(match.group(1)!);
  return number != null && number.isFinite && number.abs() <= 4000;
}

Never _unsupported() => throw UnsupportedError(
  'Native ODT picture properties or package reference are unsupported.',
);
