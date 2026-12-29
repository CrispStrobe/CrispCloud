import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../builders/image_fit.dart';
import '../../opc/content_types.dart';
import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../sheet/serial/native_charts.dart';
import '../../visual/drawingml_visual_io.dart';
import '../../visual/office_media.dart';
import '../../visual/office_visual.dart';
import '../../visual/png_bytes.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../../xml/xml_writer.dart';
import '../model/wml_document.dart';
import '../properties/wml_properties.dart';
import 'word_object_io.dart';

/// Word inline pictures (`w:drawing` / `wp:inline` / `pic:pic`).
abstract final class WordDrawingIo {
  static const _outlineNamespace = 'urn:crispoffice:xmlns:word-picture:1.0';
  static const _maskAttribute = 'wrapMask';
  static const _outlineDigestAttribute = 'outlineDigest';

  /// emuPerPoint API.
  static const int emuPerPoint = 12700;

  /// pictureUri API.
  static const String pictureUri =
      'http://schemas.openxmlformats.org/drawingml/2006/picture';

  /// mimeOf API.
  static String mimeOf(Uint8List bytes) =>
      OfficeMedia.of(bytes)?.mime ?? 'image/png';

  /// extensionOf API.
  static String extensionOf(String mime) => OfficeMedia.partExtension(mime);

  /// pointsToEmu API.
  static int pointsToEmu(double points) =>
      (points.clamp(8, 2000) * emuPerPoint).round();

  /// Position offsets may be 0 (page edge) and as tall as A4.
  static int offsetToEmu(double points) =>
      (points.clamp(-2000, 4000) * emuPerPoint).round();

  /// Shape / picture extent — allows a full A4 edge.
  static int sizeToEmu(double points) =>
      (points.clamp(1, 4000) * emuPerPoint).round();

  // Wrap distances use unsigned EMUs and may be zero or below the minimum
  // visible picture size. Size clamping would add padding to imported images.
  static int _wrapDistanceToEmu(double points) =>
      (points * emuPerPoint).clamp(0, 0xFFFFFFFF).round();

  /// emuToPoints API.
  static double emuToPoints(int emu) => emu / emuPerPoint;

  /// cropToSrc API.
  static int cropToSrc(double fraction) =>
      (fraction.clamp(0.0, 0.99) * 100000).round();

  /// srcToCrop API.
  static double srcToCrop(String? raw) {
    final int? value = int.tryParse(raw ?? '');
    if (value == null || value <= 0) {
      return 0;
    }
    return (value / 100000).clamp(0.0, 0.99);
  }

  /// syncVisuals API.
  static Map<OfficeVisual, String> syncVisuals(
    Iterable<OfficeVisual> visuals,
    OpcPackage package, {
    String partUri = '/word/document.xml',
    String mediaPrefix = 'image',
  }) {
    final List<WmlVisualImage> images = <WmlVisualImage>[];
    final RelationshipCollection rels = package.relationshipsFor(partUri);
    var chartIndex = 1;
    final Map<OfficeVisual, String> ids = <OfficeVisual, String>{};
    for (final OfficeVisual visual in visuals) {
      if (visual.isChart) {
        final chart = NativeCharts.chartXml(visual, rtl: false);
        final String uri = chart.native
            ? NativeCharts.store(
                package,
                visual,
                chart.xml,
                folder: '/word/charts',
              )
            : _storePayload(
                package,
                '/word/charts/${mediaPrefix == 'image' ? '' : mediaPrefix}chart${chartIndex++}.xml',
                OfficeContentTypes.drawingChart,
                Uint8List.fromList(utf8.encode(chart.xml)),
              );
        final String target = OpcUris.relativize(partUri, uri);
        PackageRelationship? found;
        for (final PackageRelationship rel in rels.items) {
          if (rel.target == target && rel.type == RelationshipTypes.chart) {
            found = rel;
            break;
          }
        }
        found ??= rels.add(type: RelationshipTypes.chart, target: target);
        ids[visual] = found.id;
        continue;
      }
      if (WordObjectIo.contentOf(visual, package) != null) continue;
      images.add(
        WmlVisualImage(bytes: PngBytes.fromVisual(visual), visual: visual),
      );
    }
    final Map<WmlVisualImage, String> raw = syncMedia(
      images,
      package,
      partUri: partUri,
      mediaPrefix: mediaPrefix,
    );
    for (final MapEntry<WmlVisualImage, String> e in raw.entries) {
      ids[e.key.visual] = e.value;
    }
    return ids;
  }

  /// syncMedia API.
  static Map<WmlVisualImage, String> syncMedia(
    Iterable<WmlVisualImage> images,
    OpcPackage package, {
    String partUri = '/word/document.xml',
    String mediaPrefix = 'image',
  }) {
    final Map<WmlVisualImage, String> ids = <WmlVisualImage, String>{};
    var index = 1;
    for (final WmlVisualImage image in images) {
      final Uint8List bytes = image.bytes;
      final String mime = mimeOf(bytes);
      final String uri = _storePayload(
        package,
        '/word/media/$mediaPrefix$index${extensionOf(mime)}',
        mime,
        bytes,
      );
      index++;
      final String target = OpcUris.relativize(partUri, uri);
      final RelationshipCollection rels = package.relationshipsFor(partUri);
      PackageRelationship? found;
      for (final PackageRelationship rel in rels.items) {
        if (rel.target == target && rel.type == RelationshipTypes.image) {
          found = rel;
          break;
        }
      }
      found ??= rels.add(type: RelationshipTypes.image, target: target);
      ids[image] = found.id;
    }
    return ids;
  }

  // A media part can be shared by several stories, including XML that the
  // editor does not interpret. Never replace it merely because its filename
  // matches our sequential allocator. Reuse identical payloads and allocate a
  // deterministic content-addressed alternative for changed content.
  static String _storePayload(
    OpcPackage package,
    String preferredUri,
    String contentType,
    Uint8List bytes,
  ) {
    bool matches(PackagePart part) {
      if (part.contentType != contentType || part.length != bytes.length) {
        return false;
      }
      final Uint8List old = part.bytesView;
      for (int i = 0; i < bytes.length; i++) {
        if (old[i] != bytes[i]) return false;
      }
      return true;
    }

    // Reuse an identical payload wherever it already lives. Imported
    // packages name media freely (image1.jpg vs our image1.jpeg, other
    // indices, header-specific names), and preserved XML may still point at
    // the original part; matching only the preferred name stored a second
    // copy of the same image on every save.
    for (final PackagePart part in package.parts) {
      if (part.uri.startsWith('/word/media/') && matches(part)) {
        return part.uri;
      }
    }
    final int dot = preferredUri.lastIndexOf('.');
    final String stem = preferredUri.substring(0, dot);
    final String extension = preferredUri.substring(dot);
    String uri = preferredUri;
    String? digest;
    int collision = 0;
    while (true) {
      final PackagePart? part = package.getPart(uri);
      if (part == null) {
        package.createPart(uri, contentType, bytes);
        return uri;
      }
      if (matches(part)) return uri;
      digest ??= sha256.convert(bytes).toString();
      final String suffix = collision++ == 0 ? '' : '-$collision';
      uri = '$stem-$digest$suffix$extension';
    }
  }

  /// writeInline API.
  static void writeInline(
    XmlWriter w, {
    required String relationshipId,
    required OfficeVisual visual,
    required int docPrId,
    double? docxHorizontalOffset,
  }) {
    w.writeStartElement('p', prefix: 'w');
    w.writeStartElement('r', prefix: 'w');
    writeInlineDrawing(
      w,
      relationshipId: relationshipId,
      visual: visual,
      docPrId: docPrId,
      docxHorizontalOffset: docxHorizontalOffset,
    );
    w.writeEndElement(); // w:r
    w.writeEndElement(); // w:p
  }

  /// The `w:drawing` element of a picture, for use inside an existing run
  /// (inline pictures in a line of text) or by [writeInline].
  static void writeInlineDrawing(
    XmlWriter w, {
    required String relationshipId,
    required OfficeVisual visual,
    required int docPrId,
    double paragraphLeftIndent = 0,
    double? paragraphMarginOffset,
    double? docxHorizontalOffset,
  }) {
    if (visual.isChart) {
      _writeChartDrawing(
        w,
        relationshipId: relationshipId,
        visual: visual,
        docPrId: docPrId,
        paragraphLeftIndent: paragraphLeftIndent,
        docxHorizontalOffset: docxHorizontalOffset ?? paragraphMarginOffset,
      );
      return;
    }
    final int cx = sizeToEmu(visual.width);
    final int cy = sizeToEmu(visual.height);
    final PictureAdjust adj = visual.picture;
    final String name = visual.title.isEmpty ? 'Picture' : visual.title;
    final String descr = adj.altDescription.isNotEmpty
        ? adj.altDescription
        : (adj.altTitle.isNotEmpty ? adj.altTitle : name);
    w.writeStartElement('drawing', prefix: 'w');
    _writeAnchorOrInline(
      w,
      visual: visual,
      paragraphLeftIndent: paragraphLeftIndent,
      docxHorizontalOffset: docxHorizontalOffset ?? paragraphMarginOffset,
      cx: cx,
      cy: cy,
    );
    w.writeEmptyElement(
      'extent',
      prefix: 'wp',
      attributes: <String, String>{'cx': '$cx', 'cy': '$cy'},
    );
    w.writeEmptyElement(
      'effectExtent',
      prefix: 'wp',
      attributes: <String, String>{
        'l': '0',
        't': '0',
        'r': adj.shadow ? '50800' : '0',
        'b': adj.shadow ? '38100' : '0',
      },
    );
    _writeWrap(w, adj);
    w.writeStartElement('docPr', prefix: 'wp');
    w.writeAttribute('id', '$docPrId');
    w.writeAttribute('name', name);
    if (adj.altTitle.isNotEmpty) w.writeAttribute('title', adj.altTitle);
    w.writeAttribute('descr', descr);
    w.writeEndElement();
    w.writeStartElement('cNvGraphicFramePr', prefix: 'wp');
    w.writeEmptyElement(
      'graphicFrameLocks',
      prefix: 'a',
      attributes: <String, String>{
        'noChangeAspect': adj.lockAspect ? '1' : '0',
      },
    );
    w.writeEndElement();
    w.writeStartElement('graphic', prefix: 'a');
    w.writeStartElement('graphicData', prefix: 'a');
    w.writeAttribute('uri', pictureUri);
    w.writeStartElement('pic', prefix: 'pic');
    w.writeStartElement('nvPicPr', prefix: 'pic');
    w.writeStartElement('cNvPr', prefix: 'pic');
    w.writeAttribute('id', '0');
    w.writeAttribute('name', name);
    if (adj.altTitle.isNotEmpty) w.writeAttribute('title', adj.altTitle);
    w.writeAttribute('descr', descr);
    w.writeEndElement();
    w.writeStartElement('cNvPicPr', prefix: 'pic');
    w.writeEmptyElement(
      'picLocks',
      prefix: 'a',
      attributes: <String, String>{
        'noChangeAspect': adj.lockAspect ? '1' : '0',
      },
    );
    w.writeEndElement();
    w.writeEndElement();
    w.writeStartElement('blipFill', prefix: 'pic');
    DrawingmlVisualIo.writeBlip(w, relationshipId: relationshipId, adj: adj);
    DrawingmlVisualIo.writeSrcRect(w, adj);
    w.writeStartElement('stretch', prefix: 'a');
    w.writeEmptyElement('fillRect', prefix: 'a');
    w.writeEndElement();
    w.writeEndElement();
    w.writeStartElement('spPr', prefix: 'pic');
    DrawingmlVisualIo.writeXfrm(w, cx: cx, cy: cy, adj: adj);
    w.writeStartElement('prstGeom', prefix: 'a');
    w.writeAttribute('prst', 'rect');
    w.writeEmptyElement('avLst', prefix: 'a');
    w.writeEndElement();
    DrawingmlVisualIo.writeLine(w, adj);
    DrawingmlVisualIo.writeShadow(w, adj);
    w.writeEndElement(); // pic:spPr
    w.writeEndElement(); // pic:pic
    w.writeEndElement(); // a:graphicData
    w.writeEndElement(); // a:graphic
    w.writeEndElement(); // wp:inline or wp:anchor
    w.writeEndElement(); // w:drawing
  }

  static void _writeAnchorOrInline(
    XmlWriter w, {
    required OfficeVisual visual,
    double paragraphLeftIndent = 0,
    double? docxHorizontalOffset,
    required int cx,
    required int cy,
  }) {
    final PictureAdjust adj = visual.picture;
    final bool floating = adj.wrap != PictureWrap.inline;
    if (!floating) {
      w.writeStartElement('inline', prefix: 'wp');
      _writeWrapDistances(w, adj);
      return;
    }
    w.writeStartElement('anchor', prefix: 'wp');
    _writeWrapDistances(w, adj);
    w.writeAttribute('simplePos', '0');
    w.writeAttribute('relativeHeight', '251658240');
    w.writeAttribute('behindDoc', adj.wrap == PictureWrap.behind ? '1' : '0');
    w.writeAttribute('locked', '0');
    w.writeAttribute('layoutInCell', '1');
    w.writeAttribute('allowOverlap', '1');
    w.writeEmptyElement(
      'simplePos',
      prefix: 'wp',
      attributes: <String, String>{'x': '0', 'y': '0'},
    );
    w.writeStartElement('positionH', prefix: 'wp');
    final paragraphMargin = adj.horizontalReference?.isParagraphMargin == true;
    w.writeAttribute(
      'relativeFrom',
      (paragraphMargin ? 'column' : adj.horizontalReference?.name) ??
          (adj.wrap == PictureWrap.behind || adj.wrap == PictureWrap.inFront
              ? 'page'
              : 'column'),
    );
    final alignment = paragraphMargin ? null : adj.horizontalAlignment;
    w.writeStartElement(
      alignment == null ? 'posOffset' : 'align',
      prefix: 'wp',
    );
    // DOCX measures a column offset from its edge. Translate an ODT offset
    // measured from the indented text area to keep the picture in place.
    final offsetX =
        docxHorizontalOffset ??
        (adj.horizontalReference == PictureHorizontalReference.column &&
                adj.horizontalAlignmentUsesParagraphIndent
            ? visual.offsetX + paragraphLeftIndent
            : visual.offsetX);
    w.writeText(alignment?.name ?? '${offsetToEmu(offsetX)}');
    w.writeEndElement();
    w.writeEndElement();
    w.writeStartElement('positionV', prefix: 'wp');
    w.writeAttribute(
      'relativeFrom',
      adj.verticalReference?.name ??
          (adj.wrap == PictureWrap.behind || adj.wrap == PictureWrap.inFront
              ? 'page'
              : 'paragraph'),
    );
    final verticalAlignment = adj.verticalAlignment;
    w.writeStartElement(
      verticalAlignment == null ? 'posOffset' : 'align',
      prefix: 'wp',
    );
    w.writeText(verticalAlignment?.name ?? '${offsetToEmu(visual.offsetY)}');
    w.writeEndElement();
    w.writeEndElement();
  }

  static void _writeWrap(XmlWriter w, PictureAdjust adj) {
    if (adj.wrap == PictureWrap.inline) {
      return;
    }
    switch (adj.wrap) {
      case PictureWrap.square:
        w.writeEmptyElement(
          'wrapSquare',
          prefix: 'wp',
          attributes: <String, String>{'wrapText': adj.wrapSide.name},
        );
      case PictureWrap.tight:
        _writeOutlineWrap(w, 'wrapTight', adj);
      case PictureWrap.through:
        _writeOutlineWrap(w, 'wrapThrough', adj);
      case PictureWrap.topAndBottom:
        w.writeEmptyElement('wrapTopAndBottom', prefix: 'wp');
      case PictureWrap.behind:
      case PictureWrap.inFront:
        w.writeEmptyElement('wrapNone', prefix: 'wp');
      case PictureWrap.inline:
        break;
    }
  }

  static void _writeOutlineWrap(
    XmlWriter writer,
    String element,
    PictureAdjust adjust,
  ) {
    final outline = adjust.wrapOutline;
    const edge = PictureWrapOutline.extent;
    final points = outline != null && outline.points.length >= 3
        ? outline.points
        : const <PictureWrapPoint>[
            (x: 0, y: 0),
            (x: 0, y: edge),
            (x: edge, y: edge),
            (x: edge, y: 0),
            (x: 0, y: 0),
          ];
    writer.writeStartElement(element, prefix: 'wp');
    writer.writeAttribute('wrapText', adjust.wrapSide.name);
    writer.writeStartElement('wrapPolygon', prefix: 'wp');
    final edited = outline?.edited;
    if (edited != null) writer.writeAttribute('edited', edited ? '1' : '0');
    final mask = outline?.sourceMask;
    if (mask != null) {
      writer.writeNamespace('crispPic', _outlineNamespace);
      writer.writeNamespace('mc', OfficeNamespaces.mc);
      writer.writeAttribute('mc:Ignorable', 'crispPic');
      writer.writeAttribute(
        'crispPic:$_maskAttribute',
        base64Encode([mask.width, mask.height, ...mask.bits]),
      );
      writer.writeAttribute(
        'crispPic:$_outlineDigestAttribute',
        _outlineDigest(points),
      );
    }
    for (var index = 0; index < points.length; index++) {
      final point = points[index];
      writer.writeEmptyElement(
        index == 0 ? 'start' : 'lineTo',
        prefix: 'wp',
        attributes: {'x': '${point.x}', 'y': '${point.y}'},
      );
    }
    writer.writeEndElement(); // wp:wrapPolygon
    writer.writeEndElement(); // wp:wrapTight or wp:wrapThrough
  }

  static PictureWrapOutline? _readOutline(XmlPullReader reader) {
    final element = XmlDocument.readElement(reader);
    final start = element.firstChild(
      'start',
      namespaceUri: OfficeNamespaces.wp,
    );
    if (start == null) return null;
    final points = <PictureWrapPoint>[];
    for (final node in [
      start,
      ...element.childrenNamed('lineTo', namespaceUri: OfficeNamespaces.wp),
    ]) {
      final x = int.tryParse(node.getAttribute('x') ?? '');
      final y = int.tryParse(node.getAttribute('y') ?? '');
      if (x == null || y == null) return null;
      points.add((x: x, y: y));
    }
    if (points.length < 3) return null;
    return PictureWrapOutline(
      points,
      edited: switch (element.getAttribute('edited')) {
        '1' || 'true' || 'on' => true,
        '0' || 'false' || 'off' => false,
        _ => null,
      },
      sourceMask: _readOutlineMask(element, points),
    );
  }

  static String _outlineDigest(List<PictureWrapPoint> points) => sha256
      .convert(utf8.encode(points.map((p) => '${p.x},${p.y}').join(';')))
      .toString();

  static PictureWrapMask? _readOutlineMask(
    XmlElement element,
    List<PictureWrapPoint> points,
  ) {
    final encoded = element.getAttribute(
      _maskAttribute,
      namespaceUri: _outlineNamespace,
    );
    // Two dimension bytes, up to 512 sample bytes, and Base64 padding.
    const maxLength =
        ((2 + PictureWrapMask.maxSide * PictureWrapMask.maxSide ~/ 8 + 2) ~/
            3) *
        4;
    if (encoded == null ||
        encoded.length > maxLength ||
        points.length > 256 ||
        element.getAttribute(
              _outlineDigestAttribute,
              namespaceUri: _outlineNamespace,
            ) !=
            _outlineDigest(points)) {
      return null;
    }
    try {
      final decoded = base64Decode(encoded);
      if (decoded.length < 3) return null;
      return PictureWrapMask.fromBits(
        decoded[0],
        decoded[1],
        Uint8List.sublistView(decoded, 2),
      );
    } on FormatException {
      return null;
    }
  }

  /// writeChart API.
  static void writeChart(
    XmlWriter w, {
    required String relationshipId,
    required OfficeVisual visual,
    required int docPrId,
  }) {
    w.writeStartElement('p', prefix: 'w');
    w.writeStartElement('r', prefix: 'w');
    _writeChartDrawing(
      w,
      relationshipId: relationshipId,
      visual: visual,
      docPrId: docPrId,
    );
    w.writeEndElement(); // w:r
    w.writeEndElement(); // w:p
  }

  static void _writeChartDrawing(
    XmlWriter w, {
    required String relationshipId,
    required OfficeVisual visual,
    required int docPrId,
    double paragraphLeftIndent = 0,
    double? docxHorizontalOffset,
  }) {
    final int cx = sizeToEmu(visual.width);
    final int cy = sizeToEmu(visual.height);
    final String name = visual.title.isEmpty ? 'Chart' : visual.title;
    w.writeStartElement('drawing', prefix: 'w');
    _writeAnchorOrInline(
      w,
      visual: visual,
      paragraphLeftIndent: paragraphLeftIndent,
      docxHorizontalOffset: docxHorizontalOffset,
      cx: cx,
      cy: cy,
    );
    w.writeEmptyElement(
      'extent',
      prefix: 'wp',
      attributes: <String, String>{'cx': '$cx', 'cy': '$cy'},
    );
    _writeWrap(w, visual.picture);
    w.writeStartElement('docPr', prefix: 'wp');
    w.writeAttribute('id', '$docPrId');
    w.writeAttribute('name', name);
    if (visual.picture.altTitle.isNotEmpty) {
      w.writeAttribute('title', visual.picture.altTitle);
    }
    w.writeAttribute(
      'descr',
      visual.picture.altDescription.isNotEmpty
          ? visual.picture.altDescription
          : name,
    );
    w.writeEndElement();
    w.writeStartElement('graphic', prefix: 'a');
    w.writeStartElement('graphicData', prefix: 'a');
    w.writeAttribute('uri', OfficeNamespaces.c);
    w.writeEmptyElement(
      'chart',
      prefix: 'c',
      attributes: <String, String>{'r:id': relationshipId},
    );
    w.writeEndElement(); // a:graphicData
    w.writeEndElement(); // a:graphic
    w.writeEndElement(); // wp:inline or wp:anchor
    w.writeEndElement(); // w:drawing
  }

  /// read API.
  static OfficeVisual? read(
    XmlPullReader reader,
    OpcPackage package,
    String docUri,
  ) {
    final WmlBlock? block = readBlock(reader, package, docUri);
    return block is WmlVisual ? block.visual : null;
  }

  /// Reads a picture, chart, or absolutely positioned frame.
  static WmlBlock? readBlock(
    XmlPullReader reader,
    OpcPackage package,
    String docUri, {
    WmlParagraph Function(XmlPullReader reader)? readParagraph,
    List<WmlBlock> Function(XmlPullReader reader)? readBlockContent,
    void Function(WmlVisual picture)? onParagraphPicture,
    bool pictureInTableCell = false,
  }) {
    if (reader.localName != 'drawing') {
      return null;
    }
    String? embed;
    String? chartId;
    String name = 'Picture';
    String descr = '';
    String? documentName;
    String? pictureName;
    String? documentTitle;
    String? pictureTitle;
    String? documentDescription;
    String? pictureDescription;
    var cx = 0;
    var cy = 0;
    int? frameCx;
    int? frameCy;
    var offsetX = 0.0;
    var offsetY = 0.0;
    var verticalPos = false;
    var positionDepth = -1;
    String? horizontalReference;
    String? verticalReference;
    var horizontalOffset = false;
    PictureHorizontalAlignment? horizontalAlignment;
    var verticalOffset = false;
    PictureVerticalAlignment? verticalAlignment;
    var simplePosition = false;
    var layoutInCell = false;
    var behindDoc = false;
    var wrap = PictureWrap.inline;
    var sawShape = false;
    var inSolidFill = false;
    var inLine = false;
    var frameAnchor = WmlFrameAnchor.page;
    var frameWrap = WmlFrameWrap.none;
    String? frameBodyProperties;
    var frameLineProperties = '';
    // ECMA-376 bodyPr defaults: horizontal 91440 EMU, vertical 45720 EMU.
    final frameInsets = <String, double>{
      'lIns': 7.2,
      'tIns': 3.6,
      'rIns': 7.2,
      'bIns': 3.6,
    };
    String? fill;
    String? stroke;
    final List<WmlBlock> frameBlocks = <WmlBlock>[];
    var sawTextBox = false;
    final PictureAdjust adj = PictureAdjust();
    if (!reader.isEmptyElement) {
      final int depth = reader.depth;
      while (reader.next() && reader.depth >= depth) {
        if (reader.eventType == XmlEventType.endElement) {
          if (reader.localName == 'solidFill') {
            inSolidFill = false;
          } else if (reader.localName == 'ln') {
            inLine = false;
          }
          continue;
        }
        if (reader.eventType != XmlEventType.startElement) {
          continue;
        }
        if (reader.localName == 'wsp' ||
            reader.localName == 'txbx' ||
            reader.localName == 'txbxContent') {
          sawShape = true;
        }
        if (reader.localName == 'txbx' || reader.localName == 'txbxContent') {
          sawTextBox = true;
        }
        if (reader.localName == 'txbxContent' && readBlockContent != null) {
          frameBlocks.addAll(readBlockContent(reader));
        } else if (reader.localName == 'bodyPr' &&
            reader.namespaceUri == OfficeNamespaces.wps) {
          final source = XmlDocument.readElement(reader);
          frameBodyProperties = XmlDocument(
            root: source,
          ).toXmlString(declaration: false);
          for (final name in frameInsets.keys) {
            final value = int.tryParse(source.getAttribute(name) ?? '');
            if (value != null) frameInsets[name] = emuToPoints(value);
          }
        } else if (reader.localName == 'inline') {
          wrap = PictureWrap.inline;
          _readWrapDist(adj, reader);
        } else if (reader.localName == 'anchor') {
          layoutInCell = const {
            '1',
            'true',
          }.contains(reader.getAttribute('layoutInCell'));
          final simple = reader.getAttribute('simplePos');
          simplePosition = simple == '1' || simple == 'true';
          behindDoc = reader.getAttribute('behindDoc') == '1';
          wrap = behindDoc ? PictureWrap.behind : PictureWrap.inFront;
          _readWrapDist(adj, reader);
        } else if (reader.localName == 'wrapPolygon' &&
            reader.namespaceUri == OfficeNamespaces.wp) {
          adj.wrapOutline = _readOutline(reader);
        } else if (reader.namespaceUri == OfficeNamespaces.wp &&
            reader.localName.startsWith('wrap')) {
          wrap = DrawingmlVisualIo.wrapFromDrawing(
            localName: reader.localName,
            behindDoc: behindDoc,
          );
          adj.wrapSide =
              PictureWrapSide.values.asNameMap()[reader.getAttribute(
                'wrapText',
              )] ??
              PictureWrapSide.bothSides;
          if (reader.localName == 'wrapTopAndBottom') {
            frameWrap = WmlFrameWrap.topBottom;
          } else if (reader.localName == 'wrapSquare' ||
              reader.localName == 'wrapTight' ||
              reader.localName == 'wrapThrough') {
            frameWrap = WmlFrameWrap.square;
          }
        } else if (reader.localName == 'positionH') {
          verticalPos = false;
          if (reader.namespaceUri == OfficeNamespaces.wp) {
            positionDepth = reader.depth;
            horizontalReference = reader.getAttribute('relativeFrom');
            horizontalOffset = false;
            horizontalAlignment = null;
          }
          if (reader.getAttribute('relativeFrom') == 'margin') {
            frameAnchor = WmlFrameAnchor.margin;
          }
        } else if (reader.localName == 'positionV') {
          verticalPos = true;
          if (reader.namespaceUri == OfficeNamespaces.wp) {
            positionDepth = reader.depth;
            verticalReference = reader.getAttribute('relativeFrom');
            verticalOffset = false;
            verticalAlignment = null;
          }
        } else if (reader.localName == 'align' &&
            reader.namespaceUri == OfficeNamespaces.wp &&
            reader.depth == positionDepth + 1) {
          final token = _elementText(reader).trim();
          if (verticalPos) {
            verticalAlignment = PictureVerticalAlignment.values
                .asNameMap()[token];
          } else {
            horizontalAlignment = PictureHorizontalAlignment.values
                .asNameMap()[token];
          }
        } else if (reader.localName == 'posOffset') {
          final isWordPosition =
              reader.namespaceUri == OfficeNamespaces.wp &&
              reader.depth == positionDepth + 1;
          final int? emu = int.tryParse(_elementText(reader));
          if (emu != null) {
            final double points = emuToPoints(emu);
            if (verticalPos) {
              offsetY = points;
              verticalOffset = isWordPosition;
            } else {
              offsetX = points;
              horizontalOffset = isWordPosition;
            }
          }
        } else if (reader.localName == 'blip') {
          embed =
              reader.getAttribute('embed', namespaceUri: OfficeNamespaces.r) ??
              reader.getAttribute('embed') ??
              embed;
        } else if (reader.localName == 'lum') {
          DrawingmlVisualIo.applyLum(adj, reader);
        } else if (reader.localName == 'alphaModFix') {
          adj.transparency = DrawingmlVisualIo.alphaToTransparency(
            reader.getAttribute('amt'),
          );
        } else if (reader.localName == 'outerShdw') {
          adj.shadow = true;
        } else if (reader.localName == 'solidFill') {
          inSolidFill = true;
        } else if (reader.localName == 'ln' &&
            reader.namespaceUri == OfficeNamespaces.a &&
            sawShape) {
          final source = XmlDocument.readElement(reader);
          frameLineProperties = XmlDocument(
            root: source,
          ).toXmlString(declaration: false);
          stroke = source
              .firstChild('solidFill')
              ?.firstChild('srgbClr')
              ?.getAttribute('val')
              ?.toUpperCase();
        } else if (reader.localName == 'ln') {
          inLine = true;
          final int? wEmu = int.tryParse(reader.getAttribute('w') ?? '');
          if (wEmu != null) {
            adj.borderWidth = DrawingmlVisualIo.emuToBorder(wEmu);
          }
        } else if (reader.localName == 'srgbClr') {
          final String? val = reader.getAttribute('val');
          if (val != null && val.isNotEmpty) {
            if (inLine) {
              stroke = val.toUpperCase();
              if (adj.borderWidth > 0) {
                adj.borderColor = val;
              }
            } else if (inSolidFill) {
              fill = val.toUpperCase();
            }
          }
        } else if (reader.localName == 'p' &&
            reader.namespaceUri == OfficeNamespaces.w &&
            readParagraph != null) {
          frameBlocks.add(readParagraph(reader));
        } else if (reader.localName == 'graphicFrameLocks' ||
            reader.localName == 'picLocks') {
          final String? lock = reader.getAttribute('noChangeAspect');
          adj.lockAspect = lock != '0' && lock?.toLowerCase() != 'false';
        } else if (reader.localName == 'chart' &&
            (reader.prefix == 'c' ||
                reader.namespaceUri == OfficeNamespaces.c)) {
          chartId =
              reader.getAttribute('id', namespaceUri: OfficeNamespaces.r) ??
              reader.getAttribute('id') ??
              chartId;
        } else if (reader.localName == 'extent' &&
            reader.namespaceUri == OfficeNamespaces.wp) {
          frameCx = int.tryParse(reader.getAttribute('cx') ?? '');
          frameCy = int.tryParse(reader.getAttribute('cy') ?? '');
        } else if (reader.localName == 'extent' || reader.localName == 'ext') {
          cx = int.tryParse(reader.getAttribute('cx') ?? '') ?? cx;
          cy = int.tryParse(reader.getAttribute('cy') ?? '') ?? cy;
        } else if (reader.localName == 'docPr') {
          documentName = reader.getAttribute('name');
          documentTitle = reader.getAttribute('title');
          documentDescription = reader.getAttribute('descr');
        } else if (reader.localName == 'cNvPr') {
          pictureName = reader.getAttribute('name');
          pictureTitle = reader.getAttribute('title');
          pictureDescription = reader.getAttribute('descr');
        } else if (reader.localName == 'srcRect') {
          DrawingmlVisualIo.applySrcRect(adj, reader);
        } else if (reader.localName == 'xfrm') {
          DrawingmlVisualIo.applyXfrm(adj, reader);
        }
      }
    }
    if (frameCx != null && frameCx > 0) cx = frameCx;
    if (frameCy != null && frameCy > 0) cy = frameCy;
    name = documentName ?? pictureName ?? name;
    descr = documentDescription ?? pictureDescription ?? descr;
    adj
      ..wrap = wrap
      ..altTitle = documentTitle ?? pictureTitle ?? name
      ..altDescription = descr;
    if (chartId != null) {
      final OfficeVisual? chart = _readChart(
        package,
        docUri,
        chartId,
        name: name,
        cx: cx,
        cy: cy,
      );
      if (chart == null) return null;
      chart
        ..picture = adj
        ..offsetX = offsetX
        ..offsetY = offsetY;
      return WmlVisual(visual: chart);
    }
    if (embed != null) {
      final PackageRelationship? rel = package
          .relationshipsFor(docUri)
          .byId(embed);
      if (rel != null && rel.targetMode == RelationshipTargetMode.internal) {
        final String target = package.relationshipsFor(docUri).resolve(rel);
        final PackagePart? part = package.getPart(target);
        if (part != null) {
          final Uint8List bytes = part.readBytes();
          if (bytes.isNotEmpty) {
            final ImageSize? size = ImageFit.readSize(bytes);
            final picture = WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                title: name,
                imageBytes: bytes,
                width: cx > 0
                    ? emuToPoints(cx)
                    : (size?.widthPx.toDouble() ?? 240),
                height: cy > 0
                    ? emuToPoints(cy)
                    : (size?.heightPx.toDouble() ?? 140),
                offsetX: offsetX,
                offsetY: offsetY,
                picture: adj,
              ),
            );
            final pageRelative =
                wrap == PictureWrap.behind || wrap == PictureWrap.inFront;
            final cellOverlay =
                layoutInCell &&
                pageRelative &&
                horizontalReference == 'column' &&
                verticalReference == 'paragraph' &&
                horizontalAlignment == null &&
                verticalAlignment == null &&
                offsetX.isFinite &&
                offsetY.isFinite;
            final mirroredAlignment =
                horizontalAlignment == PictureHorizontalAlignment.inside ||
                horizontalAlignment == PictureHorizontalAlignment.outside;
            final mirroredPosition =
                mirroredAlignment || horizontalAlignment == null;
            final defaultReference = pageRelative ? 'page' : 'column';
            final usesDefaultReference =
                horizontalReference == defaultReference &&
                horizontalAlignment == null;
            final explicitReference = usesDefaultReference
                ? null
                : switch (horizontalReference) {
                    'page' => PictureHorizontalReference.page,
                    'margin' => PictureHorizontalReference.margin,
                    'leftMargin' when !mirroredAlignment =>
                      PictureHorizontalReference.leftMargin,
                    'rightMargin' when !mirroredAlignment =>
                      PictureHorizontalReference.rightMargin,
                    'insideMargin' when mirroredPosition =>
                      PictureHorizontalReference.insideMargin,
                    'outsideMargin' when mirroredPosition =>
                      PictureHorizontalReference.outsideMargin,
                    'column' when !pictureInTableCell || cellOverlay =>
                      PictureHorizontalReference.column,
                    'character' when !pictureInTableCell =>
                      PictureHorizontalReference.character,
                    _ => null,
                  };
            final defaultVerticalReference = pageRelative
                ? 'page'
                : 'paragraph';
            final usesDefaultVerticalReference =
                verticalReference == defaultVerticalReference &&
                verticalAlignment == null;
            final explicitVerticalReference = usesDefaultVerticalReference
                ? null
                : switch (verticalReference) {
                    'page' => PictureVerticalReference.page,
                    'margin' => PictureVerticalReference.margin,
                    'line' when !pictureInTableCell =>
                      PictureVerticalReference.line,
                    'paragraph'
                        when verticalAlignment == null &&
                            (!pictureInTableCell || cellOverlay) =>
                      PictureVerticalReference.paragraph,
                    _ => null,
                  };
            final hasHorizontalPosition = horizontalAlignment == null
                ? horizontalOffset
                : !horizontalOffset;
            final hasVerticalPosition = verticalAlignment == null
                ? verticalOffset
                : !verticalOffset;
            if (onParagraphPicture != null &&
                (!pictureInTableCell ||
                    (layoutInCell &&
                        usesDefaultReference &&
                        usesDefaultVerticalReference &&
                        picture.visual.canAnchorInTableCell) ||
                    cellOverlay) &&
                wrap != PictureWrap.inline &&
                !simplePosition &&
                hasHorizontalPosition &&
                (usesDefaultReference || explicitReference != null) &&
                hasVerticalPosition &&
                (usesDefaultVerticalReference ||
                    explicitVerticalReference != null)) {
              adj.anchorToCharacter = pageRelative && !pictureInTableCell;
              adj.horizontalReference = explicitReference;
              adj.verticalReference = explicitVerticalReference;
              adj.verticalAlignment = verticalAlignment;
              adj.horizontalAlignment = horizontalAlignment;
              onParagraphPicture(picture);
            }
            return picture;
          }
        }
      }
    }
    if (sawShape) {
      return WmlFrame(
        x: offsetX,
        y: offsetY,
        width: cx > 0 ? emuToPoints(cx) : 200,
        height: cy > 0 ? emuToPoints(cy) : 120,
        anchor: frameAnchor,
        wrap: frameWrap,
        fillColor: fill,
        strokeColor: stroke,
        insetLeft: frameInsets['lIns']!,
        insetTop: frameInsets['tIns']!,
        insetRight: frameInsets['rIns']!,
        insetBottom: frameInsets['bIns']!,
        sourceBodyPropertiesXml: frameBodyProperties,
        importedInsets: frameInsets,
        sourceLinePropertiesXml: frameLineProperties,
        importedStrokeColor: stroke,
        hasTextBox: sawTextBox,
        blocks: frameBlocks,
      );
    }
    return null;
  }

  static void _writeWrapDistances(XmlWriter writer, PictureAdjust picture) {
    for (final (edge, name, value) in [
      (PictureWrapDistanceEdge.top, 'distT', picture.wrapDistT),
      (PictureWrapDistanceEdge.bottom, 'distB', picture.wrapDistB),
      (PictureWrapDistanceEdge.left, 'distL', picture.wrapDistL),
      (PictureWrapDistanceEdge.right, 'distR', picture.wrapDistR),
    ]) {
      if (picture.writesWrapDistance(edge)) {
        writer.writeAttribute(name, '${_wrapDistanceToEmu(value)}');
      }
    }
  }

  static void _readWrapDist(PictureAdjust adj, XmlPullReader reader) {
    adj.wrapDistT = emuToPoints(
      int.tryParse(reader.getAttribute('distT') ?? '') ?? 0,
    );
    adj.wrapDistB = emuToPoints(
      int.tryParse(reader.getAttribute('distB') ?? '') ?? 0,
    );
    adj.wrapDistL = emuToPoints(
      int.tryParse(reader.getAttribute('distL') ?? '') ?? 0,
    );
    adj.wrapDistR = emuToPoints(
      int.tryParse(reader.getAttribute('distR') ?? '') ?? 0,
    );
    adj.retainWrapDistanceAttributes([
      if (reader.getAttribute('distT') != null) PictureWrapDistanceEdge.top,
      if (reader.getAttribute('distB') != null) PictureWrapDistanceEdge.bottom,
      if (reader.getAttribute('distL') != null) PictureWrapDistanceEdge.left,
      if (reader.getAttribute('distR') != null) PictureWrapDistanceEdge.right,
    ]);
  }

  static OfficeVisual? _readChart(
    OpcPackage package,
    String docUri,
    String relationshipId, {
    required String name,
    required int cx,
    required int cy,
  }) {
    final PackageRelationship? rel = package
        .relationshipsFor(docUri)
        .byId(relationshipId);
    if (rel == null || rel.targetMode != RelationshipTargetMode.internal) {
      return null;
    }
    final String target = package.relationshipsFor(docUri).resolve(rel);
    final PackagePart? part = package.getPart(target);
    if (part == null) {
      return null;
    }
    final theme = package.getPart('/word/theme/theme1.xml')?.readText();
    final visual = NativeCharts.read(
      package,
      part.uri,
      name: name,
      width: cx > 0 ? emuToPoints(cx) : 360,
      height: cy > 0 ? emuToPoints(cy) : 180,
      themeColors: NativeCharts.themeColors(theme),
    );
    if (NativeCharts.isFrameless(visual)) visual.chart.ground = 'FFFFFF';
    // Light letters are for a ground that is not shown.
    final ink = NativeCharts.inkOf(visual);
    if (ink != null && !NativeCharts.isLight(ink)) visual.chart.ink = ink;
    return visual;
  }

  static String _elementText(XmlPullReader reader) {
    if (reader.isEmptyElement) {
      return '';
    }
    final StringBuffer buffer = StringBuffer();
    final int depth = reader.depth;
    while (reader.next() && reader.depth >= depth) {
      if (reader.eventType == XmlEventType.characters ||
          reader.eventType == XmlEventType.cdata) {
        buffer.write(reader.text);
      }
    }
    return buffer.toString();
  }
}

/// Class WmlVisualImage.
class WmlVisualImage {
  /// WmlVisualImage API.
  WmlVisualImage({required this.bytes, required this.visual});

  /// bytes API.
  final Uint8List bytes;

  /// visual API.
  final OfficeVisual visual;
}
