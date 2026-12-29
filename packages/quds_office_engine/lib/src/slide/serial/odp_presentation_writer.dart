import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../odf/odf_shape_writer.dart';
import '../../odf/odf_text.dart';
import '../../opc/zip/zip_writer.dart';
import '../../sheet/legacy/ods_charts.dart';
import '../../sheet/serial/native_charts.dart';
import '../../sheet/serial/sheet_drawing_io.dart';
import '../../visual/office_media.dart';
import '../../xml/xml_writer.dart';
import '../anim/pml_motion.dart';
import '../model/pml_presentation.dart';

/// Bounded new-document ODP writer for the shared slide model.
///
/// Emits slides, positioned text shapes, pictures, tables, fills/strokes and
/// speaker notes. Page transitions use bounded ODF/SMIL mappings and the three
/// standard speed buckets; unsupported effects fall back to a crossfade.
/// Shape animations, exact effect durations, per-slide click suppression,
/// master inheritance and arbitrary imported ODF XML are not reconstructed.
abstract final class OdpPresentationWriter {
  /// Serializes [presentation] as a new ODP package.
  static Uint8List writeBytes(PmlPresentation presentation) {
    final layout = _OdpLayout(presentation);
    final body = XmlWriter();
    body.writeStartElement('presentation', prefix: 'office');
    for (var index = 0; index < presentation.slides.length; index++) {
      _writeSlide(body, presentation.slides[index], index, layout);
    }
    body.writeEndElement();

    final content = XmlWriter();
    content.writeStartDocument();
    content.writeStartElement('document-content', prefix: 'office');
    _namespaces(content);
    content.writeAttribute('office:version', '1.3');
    content.writeStartElement('automatic-styles', prefix: 'office');
    layout.writeStyles(content);
    content.writeEndElement();
    content.writeStartElement('body', prefix: 'office');
    content.writeRaw(body.toXml());
    content.writeEndElement();
    content.writeEndElement();

    final styles = _stylesXml(presentation, layout);
    final manifest = _manifestXml(layout.media, layout.objects.keys);
    final meta = _metaXml(presentation);
    final zip = ZipWriter();
    zip.addFile(
      'mimetype',
      utf8.encode('application/vnd.oasis.opendocument.presentation'),
      store: true,
    );
    zip.addFile('META-INF/manifest.xml', utf8.encode(manifest));
    zip.addFile('content.xml', utf8.encode(content.toXml()));
    zip.addFile('styles.xml', utf8.encode(styles));
    zip.addFile('meta.xml', utf8.encode(meta));
    for (final entry in layout.mediaBytes.entries) {
      zip.addFile(entry.key, entry.value);
    }
    for (final MapEntry(key: path, value: xml) in layout.objects.entries) {
      zip.addFile('$path/content.xml', utf8.encode(xml));
    }
    return zip.close();
  }

  static void _writeSlide(
    XmlWriter w,
    PmlSlide slide,
    int index,
    _OdpLayout layout,
  ) {
    final pageStyle = layout.pageStyle(slide);
    w.writeStartElement('page', prefix: 'draw');
    w.writeAttribute('draw:name', 'page${index + 1}');
    w.writeAttribute('draw:style-name', pageStyle);
    w.writeAttribute('draw:master-page-name', layout.masterOf(slide));
    for (final shape in slide.shapes) {
      _writeShape(w, slide, shape, layout, layout.shapes);
    }
    if (slide.notes.isNotEmpty) {
      w.writeStartElement('notes', prefix: 'presentation');
      w.writeStartElement('frame', prefix: 'draw');
      w.writeAttribute('draw:layer', 'layout');
      w.writeAttribute('svg:x', '1in');
      w.writeAttribute('svg:y', '1in');
      w.writeAttribute('svg:width', '8in');
      w.writeAttribute('svg:height', '2in');
      w.writeStartElement('text-box', prefix: 'draw');
      _writeParagraphs(w, slide.notes, layout);
      w.writeEndElement();
      w.writeEndElement();
      w.writeEndElement();
    }
    w.writeEndElement();
  }

  static void _writeShape(
    XmlWriter w,
    PmlSlide slide,
    PmlShape own,
    _OdpLayout layout,
    OdfShapeWriter shapes,
  ) {
    final text = layout.presentation.resolveText(own, slide);
    final shape = text == own.text
        ? own
        : (own.copy()
            ..text = text
            ..richText = []);
    final transform = shape.transform;
    if (shape.visual == null &&
        shape.table == null &&
        (shape.preset != PmlShapePreset.rect ||
            shape.path.isNotEmpty ||
            transform.flipH ||
            transform.flipV)) {
      w.writeRaw(
        shapes.write(
          shape,
          left: transform.xPoints * 96 / 72,
          top: transform.yPoints * 96 / 72,
          width: transform.widthPoints * 96 / 72,
          height: transform.heightPoints * 96 / 72,
          attributes: const {'draw:layer': 'layout'},
        ),
      );
      return;
    }
    final image = shape.visual?.imageBytes;
    // Resolve fallback data before selecting the rotation-preserving table
    // path. Images and explicitly modeled tables retain their precedence.
    final chart = image == null || image.isEmpty
        ? _chartObject(shape, layout)
        : null;
    final table = chart == null && (image == null || image.isEmpty)
        ? shape.table ?? _chartFallbackTable(shape)
        : null;
    if (table != null && transform.rot % (360 * 60000) != 0) {
      _writeRotatedTable(w, shape, table, layout);
      return;
    }
    w.writeStartElement('frame', prefix: 'draw');
    w.writeAttribute('draw:name', shape.name);
    w.writeAttribute('draw:layer', 'layout');
    w.writeAttribute('draw:style-name', shapes.styleOf(shape));
    _writeFrameGeometry(w, transform);
    if (image != null && image.isNotEmpty) {
      final path = layout.addMedia(image);
      w.writeEmptyElement(
        'image',
        prefix: 'draw',
        attributes: {'xlink:href': path, 'xlink:type': 'simple'},
      );
    } else if (chart != null) {
      w.writeEmptyElement(
        'object',
        prefix: 'draw',
        attributes: {
          'xlink:href': './$chart',
          'xlink:type': 'simple',
          'xlink:show': 'embed',
          'xlink:actuate': 'onLoad',
        },
      );
    } else if (table != null) {
      _writeTable(w, table, transform, layout);
    } else {
      w.writeStartElement('text-box', prefix: 'draw');
      if (shape.text.isEmpty) {
        w.writeEmptyElement('p', prefix: 'text');
      } else {
        shapes.writeText(w, shape);
      }
      w.writeEndElement();
    }
    w.writeEndElement();
  }

  /// The path of the chart of [shape], or null if it has none or one that is
  /// turned: programs show objects upright only.
  static String? _chartObject(PmlShape shape, _OdpLayout layout) {
    final visual = shape.visual;
    if (visual == null ||
        !visual.isChart ||
        (visual.points.isEmpty && visual.source == null) ||
        shape.table != null ||
        shape.transform.rot % (360 * 60000) != 0) {
      return null;
    }
    final source = NativeCharts.portable(visual);
    final xml = OdsCharts.writeAlone(
      SheetDrawingIo.withInheritedLooks(source.xml),
      width: shape.transform.widthPoints,
      height: shape.transform.heightPoints,
      titled: source.native || visual.title.isNotEmpty,
      ink: visual.chart.ink,
    );
    if (xml == null) return null;
    final path = 'Object ${layout.objects.length + 1}';
    layout.objects[path] = xml;
    return path;
  }

  static PmlTable? _chartFallbackTable(PmlShape shape) {
    final visual = shape.visual;
    if (visual == null || !visual.isChart || visual.points.isEmpty) return null;
    return PmlTable(
      rows: [
        [PmlTableCell(text: 'Label'), PmlTableCell(text: 'Value')],
        for (final point in visual.points)
          [
            PmlTableCell(text: point.label),
            PmlTableCell(text: '${point.value}'),
          ],
      ],
    );
  }

  static void _writeFrameGeometry(
    XmlWriter w,
    PmlTransform transform, {
    double? left,
    double? top,
    double? width,
    double? height,
  }) {
    // DrawingML and the shared slide renderer rotate clockwise about the
    // frame center. ODF transforms act on the frame coordinates, including
    // svg:x/y. Start rotated frames at the local origin and then translate
    // their rotated corners back around the authored center.
    final frameLeft = left ?? transform.xPoints;
    final frameTop = top ?? transform.yPoints;
    final frameWidth = width ?? transform.widthPoints;
    final frameHeight = height ?? transform.heightPoints;
    final rotation = transform.rot % (360 * 60000);
    w.writeAttribute(
      'svg:x',
      rotation == 0 ? '${frameLeft.toStringAsFixed(2)}pt' : '0pt',
    );
    w.writeAttribute(
      'svg:y',
      rotation == 0 ? '${frameTop.toStringAsFixed(2)}pt' : '0pt',
    );
    w.writeAttribute(
      'svg:width',
      '${frameWidth.toStringAsFixed(rotation == 0 ? 2 : 6)}pt',
    );
    w.writeAttribute(
      'svg:height',
      '${frameHeight.toStringAsFixed(rotation == 0 ? 2 : 6)}pt',
    );
    if (rotation != 0) {
      final radians = rotation * math.pi / (180 * 60000);
      final cosine = math.cos(radians);
      final sine = math.sin(radians);
      final centerX = transform.xPoints + transform.widthPoints / 2;
      final centerY = transform.yPoints + transform.heightPoints / 2;
      final offsetX = frameLeft - centerX;
      final offsetY = frameTop - centerY;
      final x = centerX + cosine * offsetX - sine * offsetY;
      final y = centerY + sine * offsetX + cosine * offsetY;
      // Matrix coefficients avoid the angle-unit ambiguity of rotate() in
      // older ODF specifications/readers. Translation carries explicit units.
      String coefficient(double value) =>
          (value.abs() < 1e-12 ? 0.0 : value).toStringAsFixed(12);
      w.writeAttribute(
        'draw:transform',
        'matrix(${coefficient(cosine)} ${coefficient(sine)} '
            '${coefficient(-sine)} ${coefficient(cosine)} 0 0) '
            'translate(${x.toStringAsFixed(6)}pt ${y.toStringAsFixed(6)}pt)',
      );
    }
  }

  static void _writeRotatedTable(
    XmlWriter w,
    PmlShape shape,
    PmlTable table,
    _OdpLayout layout,
  ) {
    // Impress applies table translation while ignoring table rotation. Use
    // ordinary text frames for this visual export, keeping native table
    // structure for unrotated tables. The shared center rotates cell positions
    // and their content together. One background covers ragged/empty positions
    // without expanding a potentially large logical rectangle.
    final transform = shape.transform;
    final columns = table.colCount < 1 ? 1 : table.colCount;
    final rows = table.rowCount < 1 ? 1 : table.rowCount;
    final cellWidth = transform.widthPoints / columns;
    final cellHeight = transform.heightPoints / rows;
    w.writeStartElement('g', prefix: 'draw');
    w.writeAttribute('draw:name', shape.name);
    void emptyFrame(String suffix, String style) {
      w.writeStartElement('frame', prefix: 'draw');
      w.writeAttribute('draw:name', '${shape.name} $suffix');
      w.writeAttribute('draw:layer', 'layout');
      w.writeAttribute('draw:style-name', style);
      _writeFrameGeometry(w, transform);
      w.writeStartElement('text-box', prefix: 'draw');
      w.writeEmptyElement('p', prefix: 'text');
      w.writeEndElement();
      w.writeEndElement();
    }

    emptyFrame('background', layout.cellFrameStyle('FFFFFF'));
    for (var rowIndex = 0; rowIndex < table.rows.length; rowIndex++) {
      final row = table.rows[rowIndex];
      for (var column = 0; column < row.length; column++) {
        final cell = row[column];
        final physicalColumn = table.rightToLeft
            ? columns - 1 - column
            : column;
        w.writeStartElement('frame', prefix: 'draw');
        w.writeAttribute(
          'draw:name',
          '${shape.name} cell ${rowIndex + 1}:${column + 1}',
        );
        w.writeAttribute('draw:layer', 'layout');
        w.writeAttribute(
          'draw:style-name',
          layout.cellFrameStyle(
            cell.fillColor.isEmpty ? 'FFFFFF' : cell.fillColor,
          ),
        );
        _writeFrameGeometry(
          w,
          transform,
          left: transform.xPoints + physicalColumn * cellWidth,
          top: transform.yPoints + rowIndex * cellHeight,
          width: cellWidth,
          height: cellHeight,
        );
        w.writeStartElement('text-box', prefix: 'draw');
        _writeParagraphs(
          w,
          cell.text,
          layout,
          textColor: cell.textColor.isEmpty ? '1A1A1A' : cell.textColor,
          rightToLeft: table.rightToLeft,
        );
        w.writeEndElement();
        w.writeEndElement();
      }
    }
    // Draw an authored outer stroke last so cell fills cannot cover it. This
    // does not invent gridlines or a table template absent from the source.
    if (shape.strokeColor.isNotEmpty) {
      emptyFrame(
        'outline',
        layout.cellFrameStyle(
          '',
          stroke: shape.strokeColor,
          strokeWidth: shape.strokeWidth,
        ),
      );
    }
    w.writeEndElement();
  }

  static void _writeTable(
    XmlWriter w,
    PmlTable table,
    PmlTransform transform,
    _OdpLayout layout,
  ) {
    // The slide model uses an equally sized, rectangular grid. Pad missing
    // positions in the output without calling the mutating cellAt accessor.
    final columns = table.colCount < 1 ? 1 : table.colCount;
    final rows = table.rowCount < 1 ? 1 : table.rowCount;
    w.writeStartElement('table', prefix: 'table');
    w.writeAttribute('table:name', 'Table${layout.tableCount++}');
    w.writeAttribute(
      'table:style-name',
      layout.tableStyle(transform.widthPoints),
    );
    // Impress omits rows wrapped in table-header-rows. Keep presentation rows
    // direct and retain the first-row styling flag without a pagination wrapper.
    w.writeAttribute(
      'table:use-first-row-styles',
      '${table.headerRow && table.rowCount > 0}',
    );
    w.writeEmptyElement(
      'table-column',
      prefix: 'table',
      attributes: {
        'table:style-name': layout.columnStyle(transform.widthPoints / columns),
        if (columns > 1) 'table:number-columns-repeated': '$columns',
      },
    );
    final rowStyle = layout.rowStyle(transform.heightPoints / rows);
    for (var index = 0; index < rows; index++) {
      final row = index < table.rowCount
          ? table.rows[index]
          : const <PmlTableCell>[];
      w.writeStartElement('table-row', prefix: 'table');
      w.writeAttribute('table:style-name', rowStyle);
      final missing = columns - row.length;
      // Presentation readers do not consistently implement table writing-mode.
      // Serialize physical left-to-right positions while keeping each cell's
      // paragraph direction. The source model remains in logical column order.
      if (table.rightToLeft) {
        _writeEmptyTableCells(w, missing, layout, rightToLeft: true);
      }
      for (final cell in table.rightToLeft ? row.reversed : row) {
        w.writeStartElement('table-cell', prefix: 'table');
        w.writeAttribute(
          'table:style-name',
          layout.cellStyle(cell.fillColor.isEmpty ? 'FFFFFF' : cell.fillColor),
        );
        _writeParagraphs(
          w,
          cell.text,
          layout,
          textColor: cell.textColor.isEmpty ? '1A1A1A' : cell.textColor,
          rightToLeft: table.rightToLeft,
        );
        w.writeEndElement();
      }
      if (!table.rightToLeft) {
        _writeEmptyTableCells(w, missing, layout, rightToLeft: false);
      }
      w.writeEndElement();
    }
    w.writeEndElement();
  }

  static void _writeEmptyTableCells(
    XmlWriter w,
    int count,
    _OdpLayout layout, {
    required bool rightToLeft,
  }) {
    if (count <= 0) return;
    w.writeStartElement('table-cell', prefix: 'table');
    if (count > 1) w.writeAttribute('table:number-columns-repeated', '$count');
    w.writeAttribute('table:style-name', layout.cellStyle('FFFFFF'));
    _writeParagraphs(w, '', layout, rightToLeft: rightToLeft);
    w.writeEndElement();
  }

  static void _writeParagraphs(
    XmlWriter w,
    String text,
    _OdpLayout layout, {
    String? textColor,
    bool? rightToLeft,
  }) {
    final lines = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    if (lines.isEmpty) {
      w.writeEmptyElement('p', prefix: 'text');
      return;
    }
    final paragraphStyle = layout.paragraphStyle(rightToLeft: rightToLeft);
    final textStyle = layout.textStyle(textColor ?? '');
    for (final line in lines) {
      w.writeStartElement('p', prefix: 'text');
      w.writeAttribute('text:style-name', paragraphStyle);
      if (line.isNotEmpty) {
        w.writeStartElement('span', prefix: 'text');
        w.writeAttribute('text:style-name', textStyle);
        writeOdfText(w, line);
        w.writeEndElement();
      }
      w.writeEndElement();
    }
  }

  static String _stylesXml(PmlPresentation presentation, _OdpLayout layout) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('document-styles', prefix: 'office');
    _namespaces(w);
    w.writeAttribute('office:version', '1.3');
    w.writeStartElement('styles', prefix: 'office');
    for (final definition in {
      ...layout.shapes.definitions,
      ...layout.decorations.definitions,
    }) {
      w.writeRaw(definition);
    }
    w.writeStartElement('default-style', prefix: 'style');
    w.writeAttribute('style:family', 'drawing-page');
    w.writeEndElement();
    w.writeEndElement();
    w.writeStartElement('automatic-styles', prefix: 'office');
    w.writeStartElement('page-layout', prefix: 'style');
    w.writeAttribute('style:name', 'pm1');
    w.writeStartElement('page-layout-properties', prefix: 'style');
    w.writeAttribute(
      'fo:page-width',
      '${(presentation.slideWidth / 12700).toStringAsFixed(2)}pt',
    );
    w.writeAttribute(
      'fo:page-height',
      '${(presentation.slideHeight / 12700).toStringAsFixed(2)}pt',
    );
    w.writeAttribute(
      'style:print-orientation',
      presentation.slideWidth > presentation.slideHeight
          ? 'landscape'
          : 'portrait',
    );
    w.writeEndElement();
    w.writeEndElement();
    layout.decorations.styles.forEach(w.writeRaw);
    layout.backgrounds.values.forEach(w.writeRaw);
    w.writeEndElement();
    w.writeStartElement('master-styles', prefix: 'office');
    if (layout.masters.isEmpty) layout.masterOf(PmlSlide(id: 0));
    for (final MapEntry(key: look, value: name) in layout.masters.entries) {
      w.writeStartElement('master-page', prefix: 'style');
      w.writeAttribute('style:name', name);
      w.writeAttribute('style:page-layout-name', 'pm1');
      w.writeAttribute('draw:style-name', look.$1);
      w.writeRaw(look.$2);
      w.writeEndElement();
    }
    w.writeEndElement();
    w.writeEndElement();
    return w.toXml();
  }

  static String _manifestXml(List<String> media, Iterable<String> objects) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement(
      'manifest',
      prefix: 'manifest',
      namespaceUri: 'urn:oasis:names:tc:opendocument:xmlns:manifest:1.0',
    );
    w.writeAttribute('manifest:version', '1.3');
    void entry(String path, String type) {
      w.writeEmptyElement(
        'file-entry',
        prefix: 'manifest',
        attributes: {'manifest:full-path': path, 'manifest:media-type': type},
      );
    }

    entry('/', 'application/vnd.oasis.opendocument.presentation');
    entry('content.xml', 'text/xml');
    entry('styles.xml', 'text/xml');
    entry('meta.xml', 'text/xml');
    for (final path in media) {
      entry(path, _mediaType(path));
    }
    for (final path in objects) {
      entry('$path/', OdsCharts.mime);
      entry('$path/content.xml', 'text/xml');
    }
    w.writeEndElement();
    return w.toXml();
  }

  static String _metaXml(PmlPresentation presentation) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('document-meta', prefix: 'office');
    _namespaces(w);
    w.writeAttribute('office:version', '1.3');
    w.writeStartElement('meta', prefix: 'office');
    void value(String tag, String prefix, String text) {
      if (text.isEmpty) return;
      w.writeStartElement(tag, prefix: prefix);
      w.writeText(text);
      w.writeEndElement();
    }

    value('title', 'dc', presentation.properties.title);
    value('subject', 'dc', presentation.properties.subject);
    value('creator', 'dc', presentation.properties.creator);
    value('description', 'dc', presentation.properties.description);
    value('keyword', 'meta', presentation.properties.keywords);
    value('initial-creator', 'meta', presentation.properties.creator);
    value('creation-date', 'meta', presentation.properties.createdIso);
    value('date', 'dc', presentation.properties.modifiedIso);
    value('generator', 'meta', 'CrispOffice');
    w.writeEndElement();
    w.writeEndElement();
    return w.toXml();
  }

  static void _namespaces(XmlWriter w) {
    w.writeNamespace(
      'office',
      'urn:oasis:names:tc:opendocument:xmlns:office:1.0',
    );
    w.writeNamespace(
      'style',
      'urn:oasis:names:tc:opendocument:xmlns:style:1.0',
    );
    w.writeNamespace('text', 'urn:oasis:names:tc:opendocument:xmlns:text:1.0');
    w.writeNamespace(
      'draw',
      'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0',
    );
    w.writeNamespace(
      'presentation',
      'urn:oasis:names:tc:opendocument:xmlns:presentation:1.0',
    );
    w.writeNamespace(
      'smil',
      'urn:oasis:names:tc:opendocument:xmlns:smil-compatible:1.0',
    );
    w.writeNamespace(
      'svg',
      'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0',
    );
    w.writeNamespace('xlink', 'http://www.w3.org/1999/xlink');
    w.writeNamespace(
      'table',
      'urn:oasis:names:tc:opendocument:xmlns:table:1.0',
    );
    w.writeNamespace(
      'fo',
      'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0',
    );
    w.writeNamespace('dc', 'http://purl.org/dc/elements/1.1/');
    w.writeNamespace(
      'loext',
      'urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0',
    );
    w.writeNamespace('meta', 'urn:oasis:names:tc:opendocument:xmlns:meta:1.0');
  }

  static String _mediaType(String path) =>
      OfficeMedia.named(path)?.mime ?? 'application/octet-stream';
}

class _OdpLayout {
  _OdpLayout(this.presentation);

  final PmlPresentation presentation;
  final List<String> media = <String>[];
  final Map<String, Uint8List> mediaBytes = <String, Uint8List>{};
  final Map<String, String> _pages = <String, String>{};
  final Map<String, String> _graphics = <String, String>{};

  /// Shapes of the slides, and those behind them.
  late final shapes = OdfShapeWriter(
    font: '',
    fontSize: 18,
    stylePrefix: 's',
    addMedia: addMedia,
  );
  late final decorations = OdfShapeWriter(
    font: '',
    fontSize: 18,
    stylePrefix: 'm',
    addMedia: addMedia,
  );

  /// The styles of the backgrounds, by their colors.
  final backgrounds = <String, String>{};

  /// The charts, by their paths.
  final objects = <String, String>{};

  /// The names of the master pages, by the style of their background and the
  /// shapes on them.
  final masters = <(String, String), String>{};

  /// The master page with what is behind the shapes of [slide].
  String masterOf(PmlSlide slide) {
    final color = slide
        .resolveBackground(presentation.master.background)
        .toLowerCase();
    backgrounds.putIfAbsent(
      color,
      () =>
          '<style:style style:name="Mdp$color" style:family="drawing-page">'
          '<style:drawing-page-properties draw:fill="solid" '
          'draw:fill-color="#$color"/></style:style>',
    );
    final w = XmlWriter();
    for (final shape in presentation.shapesBehind(slide)) {
      // The styles of tables are only for slides.
      if (shape.table != null || (shape.visual?.isChart ?? false)) continue;
      OdpPresentationWriter._writeShape(w, slide, shape, this, decorations);
    }
    return masters.putIfAbsent((
      'Mdp$color',
      w.toXml(),
    ), () => 'mp${masters.length + 1}');
  }

  final Map<String, String> _paragraphs = <String, String>{};
  final Map<String, String> _texts = <String, String>{};
  final Map<String, String> _cells = <String, String>{};
  final Map<String, String> _tables = <String, String>{};
  final Map<String, String> _columns = <String, String>{};
  final Map<String, String> _rows = <String, String>{};
  final List<String> _buffers = <String>[];
  int tableCount = 0;

  final _paths = Map<Uint8List, String>.identity();

  String addMedia(Uint8List bytes) =>
      _paths.putIfAbsent(bytes, () => _addMedia(bytes));

  String _addMedia(Uint8List bytes) {
    final ext = _extension(bytes);
    final path = 'Pictures/image${media.length + 1}.$ext';
    media.add(path);
    mediaBytes[path] = bytes;
    return path;
  }

  String pageStyle(PmlSlide slide) {
    final transition = slide.transition;
    // ODF 1.3 section 17.25 places transition properties on the referenced
    // drawing-page style, not on draw:page itself.
    final properties = <String, String>{
      'presentation:background-visible': 'true',
      'presentation:background-objects-visible': 'true',
      if (slide.hidden) 'presentation:visibility': 'hidden',
    };
    final advance = transition.advanceAfterMs;
    if (advance != null && advance > 0) {
      properties['presentation:transition-type'] = 'automatic';
      properties['presentation:duration'] = _duration(advance);
    }
    if (!transition.isNone &&
        transition.kind != PmlTransitionKind.cut &&
        transition.durationMs > 0) {
      properties.addAll(_transitionEffect(transition));
      properties['presentation:transition-speed'] = transition.durationMs <= 500
          ? 'fast'
          : transition.durationMs >= 1000
          ? 'slow'
          : 'medium';
    }
    final key = properties.entries.map((e) => '${e.key}=${e.value}').join('|');
    return _pages.putIfAbsent(key, () {
      final name = 'dp${_pages.length + 1}';
      final w = XmlWriter();
      w.writeStartElement('style', prefix: 'style');
      w.writeAttribute('style:name', name);
      w.writeAttribute('style:family', 'drawing-page');
      w.writeEmptyElement(
        'drawing-page-properties',
        prefix: 'style',
        attributes: properties,
      );
      w.writeEndElement();
      _buffers.add(w.toXml());
      return name;
    });
  }

  static String _duration(int milliseconds) {
    final seconds = milliseconds ~/ 1000;
    final fraction = (milliseconds % 1000)
        .toString()
        .padLeft(3, '0')
        .replaceFirst(RegExp(r'0+$'), '');
    return 'PT$seconds${fraction.isEmpty ? '' : '.$fraction'}S';
  }

  static Map<String, String> _transitionEffect(PmlSlideTransition transition) {
    final direction = transition.direction;
    final vertical =
        direction == PmlTransitionDir.vertical ||
        direction == PmlTransitionDir.up ||
        direction == PmlTransitionDir.down;
    // Direction names describe motion: pushing left brings the new page in
    // from the right. SMIL subtypes name that incoming edge instead.
    final incoming = switch (direction) {
      PmlTransitionDir.right => 'fromLeft',
      PmlTransitionDir.up || PmlTransitionDir.vertical => 'fromBottom',
      PmlTransitionDir.down => 'fromTop',
      _ => 'fromRight',
    };
    return switch (transition.kind) {
      PmlTransitionKind.push => {
        'smil:type': 'pushWipe',
        'smil:subtype': incoming,
      },
      PmlTransitionKind.cover || PmlTransitionKind.uncover => {
        'smil:type': 'slideWipe',
        'smil:subtype': incoming,
        if (transition.kind == PmlTransitionKind.uncover)
          'smil:direction': 'reverse',
      },
      PmlTransitionKind.wipe => {
        'smil:type': 'barWipe',
        'smil:subtype':
            direction == PmlTransitionDir.up ||
                direction == PmlTransitionDir.down
            ? 'topToBottom'
            : 'leftToRight',
        if (direction == PmlTransitionDir.right ||
            direction == PmlTransitionDir.down)
          'smil:direction': 'reverse',
      },
      PmlTransitionKind.split || PmlTransitionKind.doors => {
        'smil:type': 'barnDoorWipe',
        // Match the shared renderer's strips closing inward from both edges.
        'smil:subtype': vertical ? 'horizontal' : 'vertical',
        'smil:direction': 'reverse',
      },
      PmlTransitionKind.clock => {
        'smil:type': 'clockWipe',
        'smil:subtype': 'clockwiseTwelve',
      },
      PmlTransitionKind.shapeCircle => {
        'smil:type': 'ellipseWipe',
        'smil:subtype': 'circle',
      },
      PmlTransitionKind.shapeDiamond => {
        'smil:type': 'irisWipe',
        'smil:subtype': 'diamond',
      },
      // These effects have standard legacy ODF tokens, but no corresponding
      // simple family in SMIL 2.0's transition taxonomy.
      PmlTransitionKind.dissolve => {
        'presentation:transition-style': 'dissolve',
      },
      PmlTransitionKind.checkerboard => {
        'presentation:transition-style': 'horizontal-checkerboard',
      },
      PmlTransitionKind.blinds => {
        'presentation:transition-style': vertical
            ? 'vertical-stripes'
            : 'horizontal-stripes',
      },
      PmlTransitionKind.randomBars => {
        'presentation:transition-style': vertical
            ? 'vertical-lines'
            : 'horizontal-lines',
      },
      _ => {'smil:type': 'fade', 'smil:subtype': 'crossfade'},
    };
  }

  String cellFrameStyle(
    String fill, {
    String stroke = '',
    double strokeWidth = 1,
  }) => _graphics.putIfAbsent(
    'table-cell|${fill.toLowerCase()}|${stroke.toLowerCase()}|$strokeWidth',
    () {
      final name = 'gr${_graphics.length + 1}';
      final w = XmlWriter();
      w.writeStartElement('style', prefix: 'style');
      w.writeAttribute('style:name', name);
      w.writeAttribute('style:family', 'graphic');
      w.writeEmptyElement(
        'graphic-properties',
        prefix: 'style',
        attributes: {
          'draw:fill': fill.isEmpty ? 'none' : 'solid',
          if (fill.isNotEmpty) 'draw:fill-color': '#${fill.toLowerCase()}',
          'draw:stroke': stroke.isEmpty ? 'none' : 'solid',
          if (stroke.isNotEmpty) 'svg:stroke-color': '#${stroke.toLowerCase()}',
          if (stroke.isNotEmpty)
            'svg:stroke-width': '${strokeWidth.toStringAsFixed(2)}pt',
          'draw:auto-grow-height': 'false',
          'draw:auto-grow-width': 'false',
          'fo:padding': '0pt',
        },
      );
      w.writeEndElement();
      _buffers.add(w.toXml());
      return name;
    },
  );

  String paragraphStyle({bool? rightToLeft}) =>
      _paragraphs.putIfAbsent('$rightToLeft', () {
        final name = 'P${_paragraphs.length + 1}';
        final direction = switch (rightToLeft) {
          null => '',
          final rtl =>
            ' style:writing-mode="${rtl ? 'rl-tb' : 'lr-tb'}"'
                ' style:writing-mode-automatic="false"',
        };
        _buffers.add(
          '<style:style style:name="$name" style:family="paragraph">'
          '<style:paragraph-properties fo:text-align="start"$direction/>'
          '</style:style>',
        );
        return name;
      });

  String textStyle(String textColor) {
    final color = textColor.toLowerCase();
    return _texts.putIfAbsent(color, () {
      final name = 'T${_texts.length + 1}';
      _buffers.add(
        '<style:style style:name="$name" style:family="text">'
        '<style:text-properties'
        '${color.isEmpty ? '' : ' fo:color="#$color"'}/></style:style>',
      );
      return name;
    });
  }

  String tableStyle(double width) {
    final length = _positiveLength(width);
    return _tables.putIfAbsent(length ?? '', () {
      final name = 'Ta${_tables.length + 1}';
      _buffers.add(
        '<style:style style:name="$name" style:family="table">'
        '<style:table-properties style:writing-mode="lr-tb"'
        '${length == null ? '' : ' style:width="$length"'}/>'
        '</style:style>',
      );
      return name;
    });
  }

  String columnStyle(double width) {
    final length = _positiveLength(width);
    return _columns.putIfAbsent(length ?? '', () {
      final name = 'Co${_columns.length + 1}';
      _buffers.add(
        '<style:style style:name="$name" style:family="table-column">'
        '<style:table-column-properties'
        '${length == null ? '' : ' style:column-width="$length" style:use-optimal-column-width="false"'}/>'
        '</style:style>',
      );
      return name;
    });
  }

  String rowStyle(double height) {
    final length = _positiveLength(height);
    return _rows.putIfAbsent(length ?? '', () {
      final name = 'Ro${_rows.length + 1}';
      _buffers.add(
        '<style:style style:name="$name" style:family="table-row">'
        '<style:table-row-properties'
        '${length == null ? '' : ' style:row-height="$length" style:use-optimal-row-height="false"'}/>'
        '</style:style>',
      );
      return name;
    });
  }

  // Match frame precision and leave unrepresentable/invalid dimensions to the
  // consumer rather than emitting a zero or nonfinite positiveLength value.
  static String? _positiveLength(double points) {
    if (!points.isFinite || points <= 0) return null;
    final value = points.toStringAsFixed(2);
    return double.parse(value) > 0 ? '${value}pt' : null;
  }

  String cellStyle(String fill) {
    return _cells.putIfAbsent(fill, () {
      final name = 'Ce${_cells.length + 1}';
      _buffers.add(
        '<style:style style:name="$name" style:family="table-cell">'
        '<style:table-cell-properties fo:background-color="#${fill.toLowerCase()}"/>'
        '</style:style>',
      );
      return name;
    });
  }

  void writeStyles(XmlWriter w) {
    _buffers.forEach(w.writeRaw);
    shapes.styles.forEach(w.writeRaw);
  }

  static String _extension(Uint8List bytes) =>
      OfficeMedia.of(bytes)?.extension ?? 'bin';
}
