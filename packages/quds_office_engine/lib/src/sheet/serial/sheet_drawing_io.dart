import 'dart:convert';
import 'dart:typed_data';

import '../../builders/drawingml_charts.dart';
import '../../builders/office_markup.dart';
import '../../opc/content_types.dart';
import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../visual/drawingml_visual_io.dart';
import '../../visual/office_emf_bitmap.dart';
import '../../visual/office_visual.dart';
import '../../visual/png_bytes.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../../xml/xml_writer.dart';
import '../model/sml_workbook.dart';

/// Native group anchors occupy slots among the editable top-level anchors.
/// Save their original fragments so unsupported drawing features survive edits
/// to neighboring objects.
class _GroupedDrawing {
  _GroupedDrawing(this.prefix, this.rootAttributes, this.namespaces);

  final String prefix;
  final Map<String, String> rootAttributes;
  final Map<String, String> namespaces;
  final List<String?> anchorSlots = [];
  final Set<int> drawingIds = {};
  final Set<String> partUris = {};

  static _GroupedDrawing? read(String xml, RelationshipCollection relations) {
    if (!xml.contains('grpSp')) return null;
    final reader = XmlPullReader(xml);
    while (reader.next() && reader.eventType != XmlEventType.startElement) {}
    if (reader.localName != 'wsDr' ||
        reader.namespaceUri != OfficeNamespaces.xdr) {
      return null;
    }
    final result = _GroupedDrawing(reader.prefix, {
      for (var index = 0; index < reader.attributeCount; index++)
        reader.attributeQualifiedName(index): reader.attributeValue(index),
    }, reader.inScopeNamespaces);
    var hasGroups = false;
    while (reader.next()) {
      if (reader.eventType != XmlEventType.startElement || reader.depth != 2) {
        continue;
      }
      final anchor = reader.readRawElement();
      final fragment = XmlPullReader(
        anchor,
        inheritedNamespaces: result.namespaces,
      );
      final ids = <int>{};
      final relativeIds = <String>{};
      var isGrouped = false;
      while (fragment.next()) {
        if (fragment.eventType != XmlEventType.startElement) continue;
        if (fragment.namespaceUri == OfficeNamespaces.xdr) {
          if (fragment.localName == 'grpSp') isGrouped = true;
          if (fragment.localName == 'cNvPr') {
            final id = int.tryParse(fragment.getAttribute('id') ?? '');
            if (id != null) ids.add(id);
          }
        }
        for (var index = 0; index < fragment.attributeCount; index++) {
          if (fragment.attributeNamespace(index) == OfficeNamespaces.r) {
            relativeIds.add(fragment.attributeValue(index));
          }
        }
      }
      result.anchorSlots.add(isGrouped ? anchor : null);
      if (!isGrouped) continue;
      hasGroups = true;
      result.drawingIds.addAll(ids);
      for (final id in relativeIds) {
        final rel = relations.byId(id);
        if (rel != null && rel.targetMode == RelationshipTargetMode.internal) {
          result.partUris.add(relations.resolve(rel));
        }
      }
    }
    return hasGroups ? result : null;
  }
}

/// SpreadsheetML drawings (`xdr:wsDr` / `xdr:oneCellAnchor`).
abstract final class SheetDrawingIo {
  /// pictureUri API.
  static const String pictureUri =
      'http://schemas.openxmlformats.org/drawingml/2006/picture';

  /// syncSheet API.
  static void syncSheet(
    SmlWorksheet sheet,
    OpcPackage package,
    String sheetUri,
    int drawingIndex, {
    SmlWorkbook? workbook,
  }) {
    final source = sheet.sourceDrawingAttachment;
    if (sheet.drawings.isEmpty && source?.editable != true) return;
    final sheetRels = package.relationshipsFor(sheetUri);
    final attached = _attachedDrawing(sheet, package, sheetRels);
    final imported = attached?.relationship;
    _GroupedDrawing? groups;
    if (sheet.drawings.isEmpty) {
      if (attached != null) {
        groups = _GroupedDrawing.read(
          attached.part.readText(),
          package.relationshipsFor(attached.part.uri),
        );
      }
      if (groups == null) {
        // The drawing part and its media can still belong to another worksheet.
        if (imported != null) sheetRels.removeById(imported.id);
        sheet.sourceDrawingAttachment = null;
        return;
      }
    }
    final sheetOwner = sheetUri.split('/').last.replaceAll('.xml', '');
    var owner = sheetOwner;
    const drawingSuffix = '_drawing.xml';
    String drawingUri;
    if (imported == null) {
      bool usesOwner(String stem, String drawing) => package.parts.any(
        (part) =>
            part.uri == drawing ||
            part.uri.startsWith('/xl/media/${stem}_image') ||
            part.uri.startsWith('/xl/charts/${stem}_chart'),
      );
      drawingUri = '/xl/drawings/$owner$drawingSuffix';
      for (var index = 2; usesOwner(owner, drawingUri); index++) {
        owner = '${sheetOwner}_$index';
        drawingUri = '/xl/drawings/$owner$drawingSuffix';
      }
    } else {
      drawingUri = sheetRels.resolve(imported);
      final drawingName = drawingUri.split('/').last;
      // Retain the distinct media and chart namespace of a replacement drawing.
      if (drawingName.startsWith('${sheetOwner}_') &&
          drawingName.endsWith(drawingSuffix)) {
        owner = drawingName.substring(
          0,
          drawingName.length - drawingSuffix.length,
        );
      }
    }
    final String target = OpcUris.relativize(sheetUri, drawingUri);
    // A worksheet owns exactly one drawing relationship. Imported producers
    // may use an absolute package URI while our writer uses a relative target;
    // keep the matching one so a save never adds a second relationship.
    final found =
        imported ??
        sheetRels.add(type: RelationshipTypes.drawing, target: target);
    for (final rel in sheetRels.byType(RelationshipTypes.drawing).toList()) {
      if (rel.id != found.id) sheetRels.removeById(rel.id);
    }
    final RelationshipCollection drawingRels = package.relationshipsFor(
      drawingUri,
    );
    if (attached != null && sheet.drawings.isNotEmpty) {
      if (_retainsPictureDrawing(sheet, package, drawingRels)) return;
      groups = _GroupedDrawing.read(attached.part.readText(), drawingRels);
    }
    final List<String> embedIds = <String>[];
    var mediaIndex = 1;
    var chartIndex = 1;
    for (final SmlDrawing drawing in sheet.drawings) {
      final OfficeVisual visual = drawing.visual;
      if (visual.isChart) {
        final preserve =
            drawing.sourceChartPartUri != null &&
            package.getPart(drawing.sourceChartPartUri!) != null &&
            drawing.sourceChartState == chartState(drawing, sheet);
        String uri;
        if (preserve) {
          uri = drawing.sourceChartPartUri!;
          chartIndex++;
        } else {
          do {
            uri = '/xl/charts/${owner}_chart${chartIndex++}.xml';
          } while (groups?.partUris.contains(uri) ?? false);
        }
        if (!preserve) {
          _writePart(
            package,
            uri,
            OfficeContentTypes.drawingChart,
            utf8.encode(chartState(drawing, sheet, includeValues: true)),
          );
        } else if (drawing.sourceFromA1 != null &&
            (drawing.sourceSheetName == null ||
                drawing.sourceSheetName == sheet.name ||
                (workbook?.sheets.any(
                      (source) => source.name == drawing.sourceSheetName,
                    ) ??
                    false))) {
          // Keep native series/title formulas and metadata, while publishing
          // the evaluated values of the modeled first series in its cache.
          final part = package.getPart(uri)!;
          final native = XmlDocument.parse(part.readText());
          final generated = XmlDocument.parse(
            chartState(drawing, sheet, includeValues: true),
          );
          XmlElement? first(XmlElement node, String name) {
            if (node.localName == name) return node;
            for (final child in node.childElements) {
              final found = first(child, name);
              if (found != null) return found;
            }
            return null;
          }

          final target = first(
            native.root!,
            'ser',
          )?.firstChild('val')?.firstChild('numRef');
          final cache = first(
            generated.root!,
            'ser',
          )?.firstChild('val')?.firstChild('numRef')?.firstChild('numCache');
          if (target != null && cache != null) {
            final copy = cache.copy();
            void prefix(XmlElement node) {
              node.prefix = target.prefix;
              for (final child in node.childElements) {
                prefix(child);
              }
            }

            prefix(copy);
            final existing = target.firstChild('numCache');
            if (existing == null) {
              target.addChild(copy);
              part.writeText(native.toXmlString());
            } else {
              // A native cache can be sparse and carry a producer-specific
              // number format. Refresh only mapped values, retaining point
              // indices, missing points, formatting and extension metadata.
              final count = int.tryParse(
                copy.firstChild('ptCount')?.getAttribute('val') ?? '',
              );
              final oldCount = int.tryParse(
                existing.firstChild('ptCount')?.getAttribute('val') ?? '',
              );
              final values = <int, String>{};
              for (final point in copy.childrenNamed('pt')) {
                final index = int.tryParse(point.getAttribute('idx') ?? '');
                if (index != null && point.firstChild('v') != null) {
                  values[index] = point.firstChild('v')!.text;
                }
              }
              final points = existing.childrenNamed('pt');
              final indices = [
                for (final point in points)
                  int.tryParse(point.getAttribute('idx') ?? ''),
              ];
              if (count != null &&
                  count == oldCount &&
                  indices.toSet().length == indices.length &&
                  indices.every(
                    (index) => index != null && values.containsKey(index),
                  ) &&
                  points.every((point) => point.firstChild('v') != null)) {
                for (var index = 0; index < points.length; index++) {
                  points[index].firstChild('v')!.text = values[indices[index]]!;
                }
                part.writeText(native.toXmlString());
              }
            }
          }
        }
        if (preserve && workbook != null) {
          final part = package.getPart(uri)!;
          if (visual.importedLineChart case final chart?) {
            _refreshSecondaryChartCaches(
              workbook,
              sheet,
              part,
              'lineChart',
              chart.nativeSeriesIndices,
              chart.series,
            );
          } else if (visual.importedBarChart case final chart?) {
            _refreshSecondaryChartCaches(
              workbook,
              sheet,
              part,
              'barChart',
              Iterable<int>.generate(chart.series.length),
              chart.series,
            );
          }
        }
        embedIds.add(
          _ensureRel(
            drawingRels,
            RelationshipTypes.chart,
            OpcUris.relativize(drawingUri, uri),
          ),
        );
      } else {
        final Uint8List bytes = PngBytes.fromVisual(visual);
        final String mime = WordLikeMedia.mimeOf(bytes);
        final extension = WordLikeMedia.extensionOf(mime);
        String uri;
        do {
          uri = '/xl/media/${owner}_image${mediaIndex++}$extension';
        } while (groups?.partUris.contains(uri) ?? false);
        _writePart(package, uri, mime, bytes);
        embedIds.add(
          _ensureRel(
            drawingRels,
            RelationshipTypes.image,
            OpcUris.relativize(drawingUri, uri),
          ),
        );
      }
    }
    _writePart(
      package,
      drawingUri,
      OfficeContentTypes.spreadsheetDrawing,
      utf8.encode(_drawingXml(sheet, embedIds, groups: groups)),
    );
    sheet.sourceDrawingAttachment = (
      relationship: found,
      part: package.getPart(drawingUri)!,
      editable: sheet.drawings.isNotEmpty,
      pictureSource: null,
    );
  }

  static SmlDrawingAttachment? _attachedDrawing(
    SmlWorksheet sheet,
    OpcPackage package,
    RelationshipCollection sheetRels,
  ) {
    final source = sheet.sourceDrawingAttachment;
    if (source == null) return null;
    final link = source.relationship;
    return identical(sheetRels.byId(link.id), link) &&
            identical(package.getPart(sheetRels.resolve(link)), source.part)
        ? source
        : null;
  }

  static bool _retainsPictureDrawing(
    SmlWorksheet sheet,
    OpcPackage package,
    RelationshipCollection relationships,
  ) {
    final attachment = sheet.sourceDrawingAttachment!;
    final source = attachment.pictureSource;
    if (source == null ||
        sheet.drawings.length != source.drawings.length ||
        !identical(attachment.part.bytesView, source.markup)) {
      return false;
    }

    for (var index = 0; index < sheet.drawings.length; index++) {
      final drawing = sheet.drawings[index];
      final picture = source.pictures[index];
      final link = picture.relationship;
      if (!identical(drawing, source.drawings[index]) ||
          !drawing.visual.isPicture ||
          !identical(relationships.byId(link.id), link) ||
          !identical(package.getPart(picture.media.uri), picture.media) ||
          !identical(picture.media.bytesView, picture.mediaBytes)) {
        return false;
      }
      final bytes = drawing.visual.imageBytes;
      if (bytes == null || bytes.length != picture.mediaBytes.length) {
        return false;
      }
      for (var offset = 0; offset < bytes.length; offset++) {
        if (bytes[offset] != picture.mediaBytes[offset]) return false;
      }
    }

    // Compare the editable anchor, name, and picture adjustments using the
    // normal writer. Preserve the native transform and extension markup when
    // the editable projection and embedded images have not changed.
    return _drawingXml(sheet, const []) == source.projection;
  }

  /// Refresh secondary values and source-linked labels from local cells.
  /// Read native formulas so worksheet renames use the saved references.
  static void refreshNativeLineSeries(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    SmlDrawing drawing,
    double? Function(SmlWorksheet sheet, SmlCellRef cell) valueAt,
  ) {
    final chart = drawing.visual.importedLineChart;
    final uri = drawing.sourceChartPartUri;
    if (chart == null || uri == null || chart.nativeSeriesIndices.isEmpty) {
      return;
    }
    final part = workbook.package?.getPart(uri);
    if (part == null) return;
    final native = XmlDocument.parse(part.readText());
    final sources = _chartSources(
      workbook,
      owner,
      native,
      'lineChart',
      chart.nativeSeriesIndices,
    );
    final refreshed = chart.series.toList();
    final labels = List.generate(
      refreshed.length,
      (_) => <int, LinkedLinePointLabel>{},
    );
    final styles = workbook.styles;
    for (final source in sources) {
      final original = refreshed[source.index];
      final range = source.range;
      final first = source.nativeIndex == 0;
      final usesCurrentRange =
          !first ||
          (source.sheet.name == (drawing.sourceSheetName ?? owner.name) &&
              range.start.a1 == drawing.sourceFromA1 &&
              range.end.a1 == drawing.sourceToA1);
      final linkLabels =
          styles != null &&
          chart.labelFormats.elementAtOrNull(source.index) != null &&
          usesCurrentRange;
      final seriesLabels = labels[source.index];
      final format =
          source.seriesLabels?.firstChild('numFmt') ??
          source.sharedLabels?.firstChild('numFmt');
      final pointLabels = {
        if (linkLabels)
          for (final label
              in source.seriesLabels?.childrenNamed('dLbl') ?? <XmlElement>[])
            int.tryParse(label.firstChild('idx')?.getAttribute('val') ?? ''):
                label,
      };
      final vertical = range.minCol == range.maxCol;
      final count = vertical
          ? range.maxRow - range.minRow + 1
          : range.maxCol - range.minCol + 1;
      final points = original.points
          .map((point) {
            final index = point.x!.toInt();
            if (index < 0 || index >= count) return point;
            final row = range.minRow + (vertical ? index : 0);
            final col = range.minCol + (vertical ? 0 : index);
            final ref = SmlCellRef(col, row);
            final value = valueAt(source.sheet, ref);
            if (value == null || !value.isFinite) return point;
            final pointLabel = pointLabels[index];
            if (linkLabels &&
                pointLabel?.firstChild('tx') == null &&
                _lineLabelIsLinked(
                  pointLabel?.firstChild('numFmt') ?? format,
                )) {
              final cell = source.sheet.cellOrNull(ref);
              if (cell != null) {
                final label = styles.format(
                  value,
                  cell.styleIndex,
                  locale: workbook.formulaLocale ?? chart.locale,
                  uses1904Dates: workbook.uses1904Dates,
                );
                final red = value < 0 && label.startsWith('RED:');
                seriesLabels[index] = (
                  text: red ? label.substring(4) : label,
                  color: red ? 'FF0000' : null,
                );
              }
            }
            return first || value == point.value
                ? point
                : point.copyWith(value: value);
          })
          .toList(growable: false);
      refreshed[source.index] = ChartSeries(
        name: original.name,
        color: original.color,
        points: List.unmodifiable(points),
      );
    }
    drawing.visual.importedLineChart = chart.withSeries(
      refreshed,
      linkedPointLabels: labels,
      axisLocale: workbook.formulaLocale ?? chart.locale,
    );
  }

  static bool _lineLabelIsLinked(XmlElement? format) {
    final linked = format?.getAttribute('sourceLinked');
    return format == null || linked == '1' || linked == 'true';
  }

  /// Refreshes the plotted series from their original worksheet references.
  static void refreshNativeBarSeries(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    SmlDrawing drawing,
    double? Function(SmlWorksheet sheet, SmlCellRef cell) valueAt,
    String Function(SmlWorksheet sheet, SmlCellRef cell) labelAt,
  ) {
    final chart = drawing.visual.importedBarChart;
    final uri = drawing.sourceChartPartUri;
    if (chart == null || uri == null) return;
    final part = workbook.package?.getPart(uri);
    if (part == null) return;
    final document = XmlDocument.parse(part.readText());
    final native = document.root
        ?.firstChild('chart')
        ?.firstChild('plotArea')
        ?.firstChild('barChart')
        ?.childrenNamed('ser');
    if (native == null || native.length != chart.series.length) return;
    final categories = chart.categories.toList();
    void extendCategories(int length) {
      if (length > categories.length) {
        categories.addAll(List.filled(length - categories.length, ''));
      }
    }

    final series = chart.series.toList();
    var budget = 65536;
    for (final source in _chartSources(
      workbook,
      owner,
      document,
      'barChart',
      Iterable<int>.generate(series.length),
    )) {
      final original = series[source.index];
      final range = source.range;
      final vertical = range.minCol == range.maxCol;
      final count = vertical
          ? range.maxRow - range.minRow + 1
          : range.maxCol - range.minCol + 1;
      final fromCells = _cachePoints(
        source.reference.firstChild('numCache'),
      ).isEmpty;
      budget -= fromCells ? count : original.points.length;
      if (count > _maxChartCategories || budget < 0) return;
      final points = <ChartPoint>[];
      ChartPoint? read(int index, ChartPoint? previous) {
        if (index >= count) return previous;
        final value = valueAt(
          source.sheet,
          SmlCellRef(
            range.minCol + (vertical ? 0 : index),
            range.minRow + (vertical ? index : 0),
          ),
        );
        if (value == null || !value.isFinite) return previous;
        return previous?.copyWith(value: value) ??
            ChartPoint(
              label: '',
              value: value,
              x: index.toDouble(),
              color: original.color ?? VisualPalette.fills.first,
            );
      }

      if (fromCells) {
        extendCategories(count);
        for (var index = 0; index < count; index++) {
          if (read(index, null) case final point?) points.add(point);
        }
      } else {
        for (final point in original.points) {
          points.add(read(point.x!.toInt(), point)!);
        }
      }
      series[source.index] = ChartSeries(
        name: original.name,
        color: original.color,
        points: List.unmodifiable(points),
      );
    }
    final category = native.first.firstChild('cat');
    final source = _seriesRange(
      category?.childElements.firstOrNull?.firstChild('f')?.text,
    );
    if (source != null) {
      final sheet = source.sheet == null
          ? owner
          : workbook.sheetByName(source.sheet!);
      final range = source.range;
      final vertical = range.minCol == range.maxCol;
      final count = vertical
          ? range.maxRow - range.minRow + 1
          : range.maxCol - range.minCol + 1;
      if (sheet != null &&
          count <= _maxChartCategories &&
          (vertical || range.minRow == range.maxRow)) {
        extendCategories(count);
        for (var index = 0; index < count; index++) {
          final cell = SmlCellRef(
            range.minCol + (vertical ? 0 : index),
            range.minRow + (vertical ? index : 0),
          );
          if (sheet.cellOrNull(cell) != null) {
            categories[index] = labelAt(sheet, cell);
          }
        }
      }
    }
    drawing.visual.importedBarChart = chart.withSeries(
      series,
      categories: categories,
    );
  }

  static void _refreshSecondaryChartCaches(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    PackagePart part,
    String chartElement,
    Iterable<int> indices,
    List<ChartSeries> series,
  ) {
    if (!indices.any((index) => index > 0)) return;
    final native = XmlDocument.parse(part.readText());
    var changed = false;
    for (final source in _chartSources(
      workbook,
      owner,
      native,
      chartElement,
      indices,
    )) {
      if (source.nativeIndex == 0) continue;
      final cache = source.reference.firstChild('numCache');
      if (cache == null) continue;
      final values = {
        for (final point in series[source.index].points)
          point.x!.toInt(): point.value,
      };
      // Keep native cache shape, formatting, and the original XML spelling
      // of values that compare equal.
      for (final point in cache.childrenNamed('pt')) {
        final index = int.tryParse(point.getAttribute('idx') ?? '');
        final value = values[index];
        final field = point.firstChild('v');
        if (value == null ||
            field == null ||
            double.tryParse(field.text) == value) {
          continue;
        }
        field.text = value.toString();
        changed = true;
      }
    }
    if (changed) part.writeText(native.toXmlString());
  }

  static Iterable<
    ({
      int index,
      int nativeIndex,
      SmlWorksheet sheet,
      SmlRange range,
      XmlElement reference,
      XmlElement? seriesLabels,
      XmlElement? sharedLabels,
    })
  >
  _chartSources(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    XmlDocument document,
    String chartElement,
    Iterable<int> indices,
  ) sync* {
    final chart = document.root
        ?.firstChild('chart')
        ?.firstChild('plotArea')
        ?.firstChild(chartElement);
    if (chart == null) return;
    final native = chart.childrenNamed('ser');
    final sharedLabels = chart.firstChild('dLbls');
    for (final (index, nativeIndex) in indices.indexed) {
      if (nativeIndex < 0 || nativeIndex >= native.length) continue;
      final reference = native[nativeIndex]
          .firstChild('val')
          ?.firstChild('numRef');
      if (reference == null) continue;
      final source = _seriesRange(reference.firstChild('f')?.text);
      if (source == null) continue;
      final range = source.range;
      if (range.minCol != range.maxCol && range.minRow != range.maxRow) {
        continue;
      }
      final sheet = source.sheet == null
          ? owner
          : workbook.sheetByName(source.sheet!);
      if (sheet != null) {
        yield (
          index: index,
          nativeIndex: nativeIndex,
          sheet: sheet,
          range: range,
          reference: reference,
          seriesLabels: native[nativeIndex].firstChild('dLbls'),
          sharedLabels: sharedLabels,
        );
      }
    }
  }

  /// Native charts are reusable while their editable projection is unchanged.
  /// Optional names calculate a rename snapshot without mutating the drawing.
  static String chartState(
    SmlDrawing drawing,
    SmlWorksheet sheet, {
    String? ownerName,
    String? sourceName,
    bool includeValues = false,
  }) {
    // Cell-driven values are refreshed independently; changing source data
    // must not discard other native chart series or title formulas.
    final visual = !includeValues && drawing.sourceFromA1 != null
        ? drawing.visual.copy()
        : drawing.visual;
    if (!includeValues && drawing.sourceFromA1 != null) {
      for (var i = 0; i < visual.points.length; i++) {
        visual.points[i] = ChartPoint(
          label: '',
          value: 0,
          color: visual.points[i].color,
        );
      }
    }
    return _bindChartRefs(
      _chartXml(visual, sheetRtl: sheet.rightToLeft),
      SmlDrawing(
        visual: drawing.visual,
        sourceFromA1: drawing.sourceFromA1,
        sourceToA1: drawing.sourceToA1,
        sourceSheetName: sourceName ?? drawing.sourceSheetName,
        labelsFromA1: drawing.labelsFromA1,
        labelsToA1: drawing.labelsToA1,
      ),
      ownerName ?? sheet.name,
    );
  }

  /// drawingRelationshipId API.
  static String? drawingRelationshipId(
    SmlWorksheet sheet,
    OpcPackage package,
    String sheetUri,
  ) => _attachedDrawing(
    sheet,
    package,
    package.relationshipsFor(sheetUri),
  )?.relationship.id;

  /// readSheet API.
  static void readSheet(
    SmlWorksheet sheet,
    OpcPackage package,
    String sheetUri, {
    required String? relationshipId,
    List<String> themeColors = const [],
    String? themeTextFamily,
  }) {
    sheet.sourceDrawingAttachment = null;
    if (relationshipId == null) return;
    final sheetRels = package.relationshipsFor(sheetUri);
    final rel = sheetRels.byId(relationshipId);
    if (rel == null ||
        rel.type != RelationshipTypes.drawing ||
        rel.targetMode != RelationshipTargetMode.internal) {
      return;
    }
    final String drawingUri = sheetRels.resolve(rel);
    final PackagePart? part = package.getPart(drawingUri);
    if (part == null) {
      return;
    }
    final (:drawings, :pictures) = _parse(
      part.readText(),
      package,
      drawingUri,
      sheet,
      themeColors,
      themeTextFamily,
    );
    sheet.drawings
      ..clear()
      ..addAll(drawings);
    // Every editable drawing must be backed by a known embedded picture.
    // Opaque anchors remain in the native part alongside that projection.
    final pictureSource =
        pictures.isNotEmpty && pictures.length == drawings.length
        ? (
            markup: part.bytesView,
            projection: _drawingXml(sheet, const []),
            drawings: drawings,
            pictures: pictures,
          )
        : null;
    sheet.sourceDrawingAttachment = (
      relationship: rel,
      part: part,
      editable: drawings.isNotEmpty,
      pictureSource: pictureSource,
    );
  }

  static ({List<SmlDrawing> drawings, List<SmlSourcePicture> pictures}) _parse(
    String xml,
    OpcPackage package,
    String drawingUri,
    SmlWorksheet sheet,
    List<String> themeColors,
    String? themeTextFamily,
  ) {
    final drawings = <SmlDrawing>[];
    final pictures = <SmlSourcePicture>[];
    final drawingRels = package.relationshipsFor(drawingUri);
    final XmlPullReader reader = XmlPullReader(xml);
    String? embed;
    String? svgEmbed;
    String? chartId;
    var cx = 0;
    var cy = 0;
    var col = 0;
    var row = 0;
    var colOff = 0;
    var rowOff = 0;
    int? endCol;
    int? endRow;
    var endColOff = 0;
    var endRowOff = 0;
    String? marker;
    String? editAs;
    var twoCell = false;
    var oneCell = false;
    (int, int)? oneCellExtent;
    final PictureAdjust adj = PictureAdjust();
    String name = 'Picture';
    void flush() {
      OfficeVisual? visual;
      ({Uint8List artwork, Uint8List preview})? svgPicture;
      String? sourceChartUri;
      ({String? sheet, SmlRange range})? values;
      ({String? sheet, SmlRange range})? labels;
      final fixedPictureExtent =
          twoCell && editAs == 'oneCell' && embed != null && cx > 0 && cy > 0
          ? (
              width: DrawingmlVisualIo.emuToPoints(cx),
              height: DrawingmlVisualIo.emuToPoints(cy),
            )
          : null;
      SmlDrawingMarker? twoCellEnd;
      final lastCol = endCol;
      final lastRow = endRow;
      if (twoCell &&
          lastCol != null &&
          lastCol >= col &&
          lastCol < SmlWorksheet.excelColumnCount &&
          lastRow != null &&
          lastRow >= row &&
          lastRow < SmlWorksheet.excelRowCount &&
          col >= 0 &&
          row >= 0) {
        final width =
            sheet.columnLeft(lastCol) -
            sheet.columnLeft(col) +
            DrawingmlVisualIo.emuToPixels(endColOff - colOff);
        final height =
            sheet.rowTop(lastRow) -
            sheet.rowTop(row) +
            DrawingmlVisualIo.emuToPixels(endRowOff - rowOff);
        if (width > 0 && height > 0) {
          cx = DrawingmlVisualIo.pixelsToEmu(width);
          cy = DrawingmlVisualIo.pixelsToEmu(height);
          twoCellEnd = (
            col: lastCol,
            row: lastRow,
            colEmu: endColOff,
            rowEmu: endRowOff,
          );
        }
      }
      final String? chartRel = chartId;
      final String? embedRel = embed;
      if (chartRel != null) {
        final rel = drawingRels.byId(chartRel);
        if (rel != null && rel.targetMode != RelationshipTargetMode.external) {
          sourceChartUri = drawingRels.resolve(rel);
        }
        final String? chartXml = _readChartPart(package, drawingUri, chartRel);
        if (chartXml != null) {
          visual = DrawingmlVisualIo.parseChart(
            chartXml,
            name: name,
            width: cx > 0 ? DrawingmlVisualIo.emuToPoints(cx) : 360,
            height: cy > 0 ? DrawingmlVisualIo.emuToPoints(cy) : 180,
          );
          if (visual.kind == OfficeVisualKind.chartLine) {
            _projectLineChart(chartXml, visual, name);
          } else if (visual.kind == OfficeVisualKind.chartPie) {
            _projectPieChart(chartXml, visual, themeColors);
          } else if (visual.kind == OfficeVisualKind.chartBar) {
            _projectBarChart(chartXml, visual, themeColors, themeTextFamily);
          }
          final ({String? categories, String? values}) refs =
              DrawingmlVisualIo.chartSeriesRefs(chartXml);
          values = _seriesRange(refs.values);
          labels = _seriesRange(refs.categories);
          if (labels != null && labels.sheet != values?.sheet) {
            labels = null;
          }
        }
      } else if (embedRel != null) {
        final link = drawingRels.byId(embedRel);
        final media = link == null
            ? null
            : package.getPart(drawingRels.resolve(link));
        if (media != null) {
          final (pictureWidth, pictureHeight) = oneCellExtent ?? (cx, cy);
          final preview = media.readBytes();
          visual = OfficeVisual(
            kind: OfficeVisualKind.picture,
            title: name,
            imageBytes: preview,
            width: pictureWidth > 0
                ? DrawingmlVisualIo.emuToPoints(pictureWidth)
                : 240,
            height: pictureHeight > 0
                ? DrawingmlVisualIo.emuToPoints(pictureHeight)
                : 140,
            picture: adj.copy(),
          );
          final svgId = svgEmbed;
          final svgLink = svgId == null ? null : drawingRels.byId(svgId);
          if (svgLink != null &&
              svgLink.type == RelationshipTypes.image &&
              svgLink.targetMode == RelationshipTargetMode.internal) {
            final part = package.getPart(drawingRels.resolve(svgLink));
            if (part != null &&
                part.contentType == 'image/svg+xml' &&
                part.length > 0 &&
                part.length <= 256 * 1024) {
              svgPicture = (artwork: part.readBytes(), preview: preview);
            }
          }
          if (media.length > 0 &&
              link!.type == RelationshipTypes.image &&
              link.targetMode == RelationshipTargetMode.internal) {
            pictures.add((
              relationship: link,
              media: media,
              mediaBytes: media.bytesView,
            ));
          }
        }
      }
      if (visual != null) {
        drawings.add(
          SmlDrawing(
            visual: visual,
            col: col,
            row: row,
            offsetX: DrawingmlVisualIo.emuToPixels(colOff),
            offsetY: DrawingmlVisualIo.emuToPixels(rowOff),
            sourceFromA1: values?.range.start.a1,
            sourceToA1: values?.range.end.a1,
            sourceSheetName: values?.sheet,
            labelsFromA1: labels?.range.start.a1,
            labelsToA1: labels?.range.end.a1,
            sourceChartPartUri: sourceChartUri,
            importedEndMarker: twoCellEnd,
            twoCellEditAs: editAs,
            importedOneCellPicture: visual.isPicture && oneCellExtent != null,
            importedFixedPictureExtent: visual.isPicture
                ? fixedPictureExtent
                : null,
            importedSvgPicture: svgPicture,
          ),
        );
      }
      embed = null;
      svgEmbed = null;
      chartId = null;
      cx = 0;
      cy = 0;
      col = 0;
      row = 0;
      colOff = 0;
      rowOff = 0;
      endCol = endRow = null;
      endColOff = endRowOff = 0;
      marker = editAs = null;
      twoCell = oneCell = false;
      oneCellExtent = null;
      adj.reset();
      name = 'Picture';
    }

    while (reader.next()) {
      if (reader.eventType == XmlEventType.endElement) {
        if (reader.localName == 'from' || reader.localName == 'to') {
          marker = null;
        } else if (reader.localName == 'oneCellAnchor' ||
            reader.localName == 'twoCellAnchor' ||
            reader.localName == 'absoluteAnchor') {
          flush();
        }
        continue;
      }
      if (reader.eventType != XmlEventType.startElement) {
        continue;
      }
      if (reader.localName == 'grpSp' &&
          reader.namespaceUri == OfficeNamespaces.xdr) {
        // A group has its own child coordinate space and can contain several
        // related pictures. Its children aren't standalone editable drawings.
        if (!reader.isEmptyElement) reader.skip();
        continue;
      }
      switch (reader.localName) {
        case 'oneCellAnchor':
          oneCell =
              reader.namespaceUri == OfficeNamespaces.xdr && reader.depth == 2;
        case 'twoCellAnchor':
          twoCell = true;
          editAs = reader.getAttribute('editAs');
        case 'from':
        case 'to':
          marker = reader.isEmptyElement ? null : reader.localName;
        case 'col':
          if (marker == 'from') col = int.tryParse(_text(reader)) ?? col;
          if (marker == 'to') endCol = int.tryParse(_text(reader));
        case 'row':
          if (marker == 'from') row = int.tryParse(_text(reader)) ?? row;
          if (marker == 'to') endRow = int.tryParse(_text(reader));
        case 'colOff':
          if (marker == 'from') colOff = int.tryParse(_text(reader)) ?? colOff;
          if (marker == 'to') endColOff = int.tryParse(_text(reader)) ?? 0;
        case 'rowOff':
          if (marker == 'from') rowOff = int.tryParse(_text(reader)) ?? rowOff;
          if (marker == 'to') endRowOff = int.tryParse(_text(reader)) ?? 0;
        case 'ext':
        case 'extent':
          final extentX = int.tryParse(reader.getAttribute('cx') ?? '');
          final extentY = int.tryParse(reader.getAttribute('cy') ?? '');
          cx = extentX ?? cx;
          cy = extentY ?? cy;
          if (oneCell &&
              reader.localName == 'ext' &&
              reader.depth == 3 &&
              reader.namespaceUri == OfficeNamespaces.xdr &&
              extentX != null &&
              extentY != null &&
              extentX > 0 &&
              extentY > 0) {
            oneCellExtent = (extentX, extentY);
          }
        case 'cNvPr':
        case 'docPr':
          name =
              reader.getAttribute('name') ??
              reader.getAttribute('descr') ??
              name;
          adj.altTitle = name;
          adj.altDescription = reader.getAttribute('descr') ?? '';
        case 'blip':
          embed =
              reader.getAttribute('embed', namespaceUri: OfficeNamespaces.r) ??
              reader.getAttribute('embed') ??
              embed;
        case 'svgBlip':
          if (reader.namespaceUri ==
              'http://schemas.microsoft.com/office/drawing/2016/SVG/main') {
            svgEmbed = reader.getAttribute(
              'embed',
              namespaceUri: OfficeNamespaces.r,
            );
          }
        case 'chart':
          chartId =
              reader.getAttribute('id', namespaceUri: OfficeNamespaces.r) ??
              reader.getAttribute('id') ??
              chartId;
        case 'srcRect':
          DrawingmlVisualIo.applySrcRect(adj, reader);
        case 'xfrm':
          DrawingmlVisualIo.applyXfrm(adj, reader);
        case 'lum':
          DrawingmlVisualIo.applyLum(adj, reader);
        case 'alphaModFix':
          adj.transparency = DrawingmlVisualIo.alphaToTransparency(
            reader.getAttribute('amt'),
          );
        case 'outerShdw':
          adj.shadow = true;
        case 'ln':
          final int? wEmu = int.tryParse(reader.getAttribute('w') ?? '');
          if (wEmu != null) {
            adj.borderWidth = DrawingmlVisualIo.emuToBorder(wEmu);
          }
        case 'srgbClr':
          if (adj.borderWidth > 0) {
            adj.borderColor = reader.getAttribute('val') ?? adj.borderColor;
          }
        case 'graphicFrameLocks':
        case 'picLocks':
          final String? lock = reader.getAttribute('noChangeAspect');
          adj.lockAspect = lock != '0' && lock?.toLowerCase() != 'false';
      }
    }
    return (drawings: drawings, pictures: pictures);
  }

  static bool? _titleOverlay(XmlElement? title) {
    if (title == null) return false;
    final overlay = title.firstChild('overlay');
    final value = overlay?.getAttribute('val');
    return overlay == null ? null : value != '0' && value != 'false';
  }

  static void _applyTitleStyle(XmlElement? node, ChartDisplay display) {
    display.titleOverlay = _titleOverlay(node);
    final rich = node?.firstChild('tx')?.firstChild('rich');
    final paragraph = rich?.firstChild('p');
    final run = paragraph?.firstChild('r')?.firstChild('rPr');
    final defaults = paragraph?.firstChild('pPr')?.firstChild('defRPr');
    final size = int.tryParse(
      run?.getAttribute('sz') ?? defaults?.getAttribute('sz') ?? '',
    );
    if (size != null && size >= 600 && size <= 7200) {
      display.titleSize = size / 100;
    }
    final bold = run?.getAttribute('b') ?? defaults?.getAttribute('b');
    if (bold != null) display.titleBold = bold == '1' || bold == 'true';
    display.titleFamily =
        run?.firstChild('latin')?.getAttribute('typeface') ??
        defaults?.firstChild('latin')?.getAttribute('typeface');
  }

  static void _applyLegendStyle(XmlElement? chart, ChartDisplay display) {
    final properties = chart
        ?.firstChild('legend')
        ?.firstChild('txPr')
        ?.firstChild('p')
        ?.firstChild('pPr')
        ?.firstChild('defRPr');
    final size = int.tryParse(properties?.getAttribute('sz') ?? '');
    if (size != null && size >= 600 && size <= 3600) {
      display.legendSize = size / 100;
    }
    display.legendFamily = properties
        ?.firstChild('latin')
        ?.getAttribute('typeface');
  }

  static void _projectPieChart(
    String xml,
    OfficeVisual visual,
    List<String> themeColors,
  ) {
    final chart = XmlDocument.parse(xml).root?.firstChild('chart');
    final pie = chart?.firstChild('plotArea')?.firstChild('pieChart');
    final series = pie?.firstChild('ser');
    if (series == null) return;
    _applyTitleStyle(chart?.firstChild('title'), visual.chart);
    _applyLegendStyle(chart, visual.chart);
    final labels = series.firstChild('dLbls') ?? pie?.firstChild('dLbls');
    final labelStyle = labels
        ?.firstChild('txPr')
        ?.firstChild('p')
        ?.firstChild('pPr')
        ?.firstChild('defRPr');
    final labelSize = int.tryParse(labelStyle?.getAttribute('sz') ?? '');
    if (labelSize != null && labelSize >= 600 && labelSize <= 3600) {
      visual.chart.dataLabelSize = labelSize / 100;
    }
    visual.chart.dataLabelFamily = labelStyle
        ?.firstChild('latin')
        ?.getAttribute('typeface');
    final labelColor = labelStyle
        ?.firstChild('solidFill')
        ?.firstChild('srgbClr')
        ?.getAttribute('val');
    if (labelColor != null &&
        RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(labelColor)) {
      visual.chart.dataLabelColor = labelColor.toUpperCase();
    }
    final labelBold = labelStyle?.getAttribute('b');
    visual.chart.dataLabelBold = labelBold == '1' || labelBold == 'true';
    final legend = chart?.firstChild('legend');
    final overlay = legend?.firstChild('overlay')?.getAttribute('val');
    visual.chart.spreadsheetPieLayout =
        labels?.firstChild('dLblPos')?.getAttribute('val') == 'bestFit' &&
        overlay != '1' &&
        overlay != 'true' &&
        legend?.firstChild('layout')?.firstChild('manualLayout') == null &&
        chart
                ?.firstChild('plotArea')
                ?.firstChild('layout')
                ?.firstChild('manualLayout') ==
            null;
    final explicit = <int, String>{};
    for (final point in series.childrenNamed('dPt')) {
      final index = int.tryParse(
        point.firstChild('idx')?.getAttribute('val') ?? '',
      );
      final fill = point.firstChild('spPr')?.firstChild('solidFill');
      final rgb = fill?.firstChild('srgbClr')?.getAttribute('val');
      final scheme = fill?.firstChild('schemeClr')?.getAttribute('val');
      final accent = scheme != null && scheme.startsWith('accent')
          ? int.tryParse(scheme.substring(6))
          : null;
      if (index == null || index < 0) continue;
      if (rgb != null && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(rgb)) {
        explicit[index] = rgb.toUpperCase();
      } else if (accent != null &&
          accent >= 1 &&
          accent <= 6 &&
          accent + 3 < themeColors.length) {
        explicit[index] = themeColors[accent + 3];
      }
    }
    final colors = themeColors.length >= 10
        ? themeColors.sublist(4, 10)
        : VisualPalette.fills;
    for (var i = 0; i < visual.points.length; i++) {
      final color = explicit[i] ?? colors[i % colors.length];
      visual.points[i] = visual.points[i].copyWith(color: color);
    }
  }

  static const _maxChartCategories = 16384;

  static Map<int, String> _cachePoints(XmlElement? cache) {
    final result = <int, String>{};
    if (cache == null) return result;
    for (final point in cache.childrenNamed('pt')) {
      final index = int.tryParse(point.getAttribute('idx') ?? '');
      final value = point.firstChild('v')?.text;
      if (index != null &&
          index >= 0 &&
          index < _maxChartCategories &&
          value != null) {
        result[index] = value;
      }
    }
    return result;
  }

  static XmlElement? _seriesCache(XmlElement? region) {
    final source = region?.childElements.firstOrNull;
    return switch (source?.localName) {
      'strRef' => source?.firstChild('strCache'),
      'numRef' => source?.firstChild('numCache'),
      'strLit' || 'numLit' => source,
      _ => null,
    };
  }

  static void _projectBarChart(
    String xml,
    OfficeVisual visual,
    List<String> themeColors,
    String? themeTextFamily,
  ) {
    final root = XmlDocument.parse(xml).root;
    final chart = root?.firstChild('chart');
    final plot = chart?.firstChild('plotArea');
    final bar = plot?.firstChild('barChart');
    final native = bar?.childrenNamed('ser');
    if (native == null ||
        native.length < 2 ||
        native.length > 255 ||
        bar?.firstChild('grouping')?.getAttribute('val') != 'clustered') {
      return;
    }
    final categoryAxis = plot?.firstChild('catAx');
    final valueAxis = plot?.firstChild('valAx');
    final scaling = valueAxis?.firstChild('scaling');
    if (scaling?.firstChild('logBase') != null ||
        scaling?.firstChild('orientation')?.getAttribute('val') == 'maxMin') {
      return;
    }
    final labels = <int, String>{};
    final series = <ChartSeries>[];
    final palette = themeColors.length >= 10
        ? themeColors.sublist(4, 10)
        : VisualPalette.fills;
    var count = 0;
    var budget = 65536;
    for (final (index, item) in native.indexed) {
      final cat = _seriesCache(item.firstChild('cat'));
      final val = _seriesCache(item.firstChild('val'));
      final values = _cachePoints(val);
      final categories = _cachePoints(cat);
      budget -= values.length + categories.length;
      if (budget < 0) return;
      for (final entry in categories.entries) {
        labels.putIfAbsent(entry.key, () => entry.value);
      }
      for (final node in [cat, val]) {
        final declared =
            int.tryParse(
              node?.firstChild('ptCount')?.getAttribute('val') ?? '',
            ) ??
            0;
        if (declared > _maxChartCategories) return;
        if (declared > count) count = declared;
      }
      for (final i in [...categories.keys, ...values.keys]) {
        if (i >= count) count = i + 1;
      }
      final tx = item.firstChild('tx');
      final fill = item.firstChild('spPr')?.firstChild('solidFill');
      final rgb = fill?.firstChild('srgbClr')?.getAttribute('val');
      final scheme = fill?.firstChild('schemeClr')?.getAttribute('val');
      final accent = scheme != null && scheme.startsWith('accent')
          ? int.tryParse(scheme.substring(6))
          : null;
      final color = rgb != null && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(rgb)
          ? rgb.toUpperCase()
          : accent != null && accent >= 1 && accent <= 6
          ? palette[(accent - 1) % palette.length]
          : palette[index % palette.length];
      series.add(
        ChartSeries(
          name:
              tx?.firstChild('v')?.text ??
              _cachePoints(_seriesCache(tx))[0] ??
              'Series ${index + 1}',
          color: color,
          points: List.unmodifiable([
            for (final entry in values.entries)
              if (double.tryParse(entry.value) case final value?)
                if (value.isFinite)
                  ChartPoint(
                    label: categories[entry.key] ?? '',
                    value: value,
                    x: entry.key.toDouble(),
                    color: color,
                  ),
          ]),
        ),
      );
    }
    final hasValues = series.any((item) => item.points.isNotEmpty);
    final hasReferences = native.any(
      (item) =>
          _seriesRange(
            item.firstChild('val')?.firstChild('numRef')?.firstChild('f')?.text,
          ) !=
          null,
    );
    if (!hasValues && !hasReferences) return;
    double? finite(XmlElement? element) {
      final value = double.tryParse(element?.getAttribute('val') ?? '');
      return value != null && value.isFinite ? value : null;
    }

    ChartGridStroke? gridStroke(XmlElement? axis) {
      final line = axis
          ?.firstChild('majorGridlines')
          ?.firstChild('spPr')
          ?.firstChild('ln');
      if (line == null) return null;
      final fill = line.firstChild('solidFill');
      final rgb = fill?.firstChild('srgbClr')?.getAttribute('val');
      final color = rgb != null && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(rgb)
          ? rgb.toUpperCase()
          : 'D9D9D9';
      final width = int.tryParse(line.getAttribute('w') ?? '');
      return (
        color: color,
        width: width != null ? (width / 12700).clamp(.05, 20.0) : .75,
        dashed: line.firstChild('prstDash')?.getAttribute('val') == 'dash',
      );
    }

    ({double size, String? family}) labelsFor(XmlElement? axis) {
      final style = axis
          ?.firstChild('txPr')
          ?.firstChild('p')
          ?.firstChild('pPr')
          ?.firstChild('defRPr');
      final size = int.tryParse(style?.getAttribute('sz') ?? '');
      return (
        size: size != null && size >= 600 && size <= 3600 ? size / 100 : 10,
        family: style?.firstChild('latin')?.getAttribute('typeface'),
      );
    }

    final categoryLabels = labelsFor(categoryAxis);
    final valueLabels = labelsFor(valueAxis);
    final gap = finite(bar?.firstChild('gapWidth')) ?? 150;
    visual.chart.titleBold = false;
    _applyTitleStyle(chart?.firstChild('title'), visual.chart);
    _applyLegendStyle(chart, visual.chart);
    visual.importedBarChart = OfficeBarChart(
      categories: List.unmodifiable([
        for (var i = 0; i < count; i++) labels[i] ?? '',
      ]),
      series: List.unmodifiable(series),
      gapWidth: gap.clamp(0, 500) / 100,
      reverseCategories:
          categoryAxis
              ?.firstChild('scaling')
              ?.firstChild('orientation')
              ?.getAttribute('val') !=
          'maxMin',
      categoryGridlines: categoryAxis?.firstChild('majorGridlines') != null,
      categoryStroke: gridStroke(categoryAxis),
      valueStroke: gridStroke(valueAxis),
      labelFamily: themeTextFamily ?? 'Calibri',
      categoryLabelSize: categoryLabels.size,
      categoryLabelFamily: categoryLabels.family,
      valueLabelSize: valueLabels.size,
      valueLabelFamily: valueLabels.family,
      valueGridlines: valueAxis?.firstChild('majorGridlines') != null,
      axisFormat:
          (valueAxis?.firstChild('numFmt')?.getAttribute('sourceLinked') != '0'
              ? _seriesCache(
                  native.first.firstChild('val'),
                )?.firstChild('formatCode')?.text
              : null) ??
          valueAxis?.firstChild('numFmt')?.getAttribute('formatCode') ??
          '#,##0.###',
      locale:
          root?.firstChild('lang')?.getAttribute('val')?.replaceAll('-', '_') ??
          'en_US',
      minimum: finite(scaling?.firstChild('min')),
      maximum: finite(scaling?.firstChild('max')),
      majorUnit: finite(valueAxis?.firstChild('majorUnit')),
    );
  }

  static void _projectLineChart(String xml, OfficeVisual visual, String name) {
    final chart = XmlDocument.parse(xml).root?.firstChild('chart');
    final plot = chart?.firstChild('plotArea');
    final line = plot?.firstChild('lineChart');
    if (chart == null || plot == null || line == null) return;
    final grouping = line.firstChild('grouping')?.getAttribute('val');
    if (grouping != null && grouping != 'standard') return;

    String titleText(XmlElement? title) {
      final text = title?.firstChild('tx');
      final cached = text?.firstChild('strRef')?.firstChild('strCache');
      return (text?.firstChild('rich')?.text ??
              cached?.firstChild('pt')?.firstChild('v')?.text ??
              '')
          .trim();
    }

    final labels = <int, String>{};
    final series = <ChartSeries>[];
    final nativeSeriesIndices = <int>[];
    final smoothSeries = <bool>[];
    final labelFormats = <String?>[];
    final labelStyles = <LinePointLabelStyle>[];
    final labelPositions = <LineLabelPosition>[];
    XmlElement? labelProperties(XmlElement? node) => node
        ?.firstChild('txPr')
        ?.firstChild('p')
        ?.firstChild('pPr')
        ?.firstChild('defRPr');
    final sharedSettings = line.firstChild('dLbls');
    final sharedProperties = labelProperties(sharedSettings);
    final lineWidths = <double?>[];
    final markerSizes = <double?>[];
    var categoryCount = 0;
    var sampleBudget = 65536;
    final blanks = chart.firstChild('dispBlanksAs')?.getAttribute('val');
    for (final (nativeIndex, item) in line.childrenNamed('ser').indexed) {
      final categoryCache = _seriesCache(item.firstChild('cat'));
      final valueCache = _seriesCache(item.firstChild('val'));
      final categories = _cachePoints(categoryCache);
      final values = _cachePoints(valueCache);
      for (final entry in categories.entries) {
        labels.putIfAbsent(entry.key, () => entry.value);
      }
      final declared =
          int.tryParse(
            valueCache?.firstChild('ptCount')?.getAttribute('val') ?? '',
          ) ??
          0;
      var size = declared.clamp(0, _maxChartCategories);
      for (final index in [...categories.keys, ...values.keys]) {
        if (index >= size) size = index + 1;
      }
      sampleBudget -= blanks == 'zero' ? size : values.length;
      if (sampleBudget < 0) return;
      if (size > categoryCount) categoryCount = size;
      final title = item.firstChild('tx');
      final seriesName =
          title?.firstChild('v')?.text ??
          _cachePoints(_seriesCache(title))[0] ??
          '';
      final stroke = item.firstChild('spPr')?.firstChild('ln');
      final rgb = stroke
          ?.firstChild('solidFill')
          ?.firstChild('srgbClr')
          ?.getAttribute('val');
      final color = rgb != null && RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(rgb)
          ? rgb.toUpperCase()
          : VisualPalette.fills[series.length % VisualPalette.fills.length];
      final samples = <ChartPoint>[];
      final indices = blanks == 'zero'
          ? Iterable<int>.generate(size)
          : (values.keys.toList()..sort());
      for (final index in indices) {
        final value =
            double.tryParse(values[index] ?? '') ??
            (blanks == 'zero' ? 0.0 : null);
        if (value != null && value.isFinite) {
          samples.add(
            ChartPoint(
              label: categories[index] ?? '',
              value: value,
              x: index.toDouble(),
              color: color,
            ),
          );
        }
      }
      if (samples.isEmpty) continue;
      nativeSeriesIndices.add(nativeIndex);
      // Excel smooths a series with no setting of its own, even when the
      // chart-level flag is off.
      final smooth = item.firstChild('smooth')?.getAttribute('val');
      smoothSeries.add(smooth == null || smooth == '1' || smooth == 'true');
      final strokeWidth = int.tryParse(stroke?.getAttribute('w') ?? '');
      lineWidths.add(
        strokeWidth != null && strokeWidth >= 0 && strokeWidth <= 254000
            ? strokeWidth / 12700
            : null,
      );
      final marker = item.firstChild('marker');
      final markerSize = int.tryParse(
        marker?.firstChild('size')?.getAttribute('val') ?? '',
      );
      final markerSymbol = marker?.firstChild('symbol')?.getAttribute('val');
      markerSizes.add(
        markerSymbol == 'none'
            ? 0
            : markerSymbol == 'circle' &&
                  markerSize != null &&
                  markerSize >= 2 &&
                  markerSize <= 72
            ? markerSize.toDouble()
            : null,
      );
      final labelSettings = item.firstChild('dLbls');
      final position =
          labelSettings?.firstChild('dLblPos')?.getAttribute('val') ??
          sharedSettings?.firstChild('dLblPos')?.getAttribute('val');
      labelPositions.add(switch (position) {
        't' => LineLabelPosition.above,
        'b' => LineLabelPosition.below,
        'l' => LineLabelPosition.left,
        'ctr' => LineLabelPosition.center,
        _ => LineLabelPosition.right,
      });
      final properties = labelProperties(labelSettings);
      final labelSize = int.tryParse(
        properties?.getAttribute('sz') ??
            sharedProperties?.getAttribute('sz') ??
            '',
      );
      final bold =
          properties?.getAttribute('b') ?? sharedProperties?.getAttribute('b');
      String? textColor(XmlElement? style) => style
          ?.firstChild('solidFill')
          ?.firstChild('srgbClr')
          ?.getAttribute('val');
      final colorValue = textColor(properties) ?? textColor(sharedProperties);
      labelStyles.add((
        size: labelSize != null && labelSize >= 100 && labelSize <= 7200
            ? labelSize / 100
            : 7,
        family:
            properties?.firstChild('latin')?.getAttribute('typeface') ??
            sharedProperties?.firstChild('latin')?.getAttribute('typeface'),
        color:
            colorValue != null &&
                RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(colorValue)
            ? colorValue.toUpperCase()
            : '222222',
        bold: bold == '1' || bold == 'true',
      ));
      final show =
          labelSettings?.firstChild('showVal')?.getAttribute('val') ??
          sharedSettings?.firstChild('showVal')?.getAttribute('val');
      labelFormats.add(
        show == '1' || show == 'true'
            ? labelSettings?.firstChild('numFmt')?.getAttribute('formatCode') ??
                  sharedSettings
                      ?.firstChild('numFmt')
                      ?.getAttribute('formatCode') ??
                  valueCache?.firstChild('formatCode')?.text ??
                  '#,##0'
            : null,
      );
      series.add(
        ChartSeries(
          name: seriesName.isEmpty ? 'Series ${series.length + 1}' : seriesName,
          points: List.unmodifiable(samples),
          color: color,
        ),
      );
    }

    _applyTitleStyle(chart.firstChild('title'), visual.chart);
    _applyLegendStyle(chart, visual.chart);
    final axis = plot.firstChild('valAx');
    final categoryAxis = plot.firstChild('catAx');
    final scaling = axis?.firstChild('scaling');
    final axisLabels = axis
        ?.firstChild('txPr')
        ?.firstChild('p')
        ?.firstChild('pPr')
        ?.firstChild('defRPr');
    final axisSize = int.tryParse(axisLabels?.getAttribute('sz') ?? '');
    double? axisNumber(XmlElement? node, String child) {
      final value = double.tryParse(
        node?.firstChild(child)?.getAttribute('val') ?? '',
      );
      return value != null && value.isFinite ? value : null;
    }

    final title = titleText(chart.firstChild('title'));
    visual.title = title.isEmpty ? name : title;
    visual.chart
      ..showTitle = chart.firstChild('title') != null
      ..categoryTitle = titleText(categoryAxis?.firstChild('title'))
      ..categoryTitleOverlay = _titleOverlay(categoryAxis?.firstChild('title'))
      ..valueTitle = titleText(axis?.firstChild('title'))
      ..valueTitleOverlay = _titleOverlay(axis?.firstChild('title'));
    if (series.isNotEmpty) {
      visual.importedLineChart = OfficeLineChart(
        categories: [
          for (var i = 0; i < categoryCount; i++) labels[i] ?? '${i + 1}',
        ],
        series: series,
        labelFormats: labelFormats,
        labelStyles: labelStyles,
        labelPositions: labelPositions,
        lineWidths: lineWidths,
        markerSizes: markerSizes,
        nativeSeriesIndices: nativeSeriesIndices,
        smoothSeries: smoothSeries,
        spreadsheetAxis: axis != null,
        minimum: axisNumber(scaling, 'min'),
        maximum: axisNumber(scaling, 'max'),
        majorUnit: axisNumber(axis, 'majorUnit'),
        axisFormat: axis?.firstChild('numFmt')?.getAttribute('formatCode'),
        axisLabelSize: axisSize != null && axisSize >= 600 && axisSize <= 3600
            ? axisSize / 100
            : null,
        axisLabelFamily: axisLabels
            ?.firstChild('latin')
            ?.getAttribute('typeface'),
        locale:
            chart.parent?.firstChild('lang')?.getAttribute('val') ?? 'en_US',
        connectGaps: blanks == 'span',
        betweenCategories:
            axis?.firstChild('crossBetween')?.getAttribute('val') == 'between',
        labelsAtZero:
            axis?.firstChild('crosses')?.getAttribute('val') == 'autoZero' &&
            categoryAxis?.firstChild('tickLblPos')?.getAttribute('val') ==
                'nextTo',
      );
    }
  }

  static const _drawingNamespaces = {
    'xdr': OfficeNamespaces.xdr,
    'a': OfficeNamespaces.a,
    'r': OfficeNamespaces.r,
    'c': OfficeNamespaces.c,
  };

  static String _drawingXml(
    SmlWorksheet sheet,
    List<String> embedIds, {
    _GroupedDrawing? groups,
  }) {
    final XmlWriter w = XmlWriter();
    w.writeStartDocument();
    final additionalNamespaces = <String, String>{};
    if (groups == null) {
      w.writeStartElement('wsDr', prefix: 'xdr');
      _drawingNamespaces.forEach(w.writeNamespace);
    } else {
      w.writeStartElement('wsDr', prefix: groups.prefix);
      groups.rootAttributes.forEach(w.writeAttribute);
      for (final entry in _drawingNamespaces.entries) {
        if (groups.namespaces[entry.key] != entry.value) {
          additionalNamespaces[entry.key] = entry.value;
        }
      }
    }

    var i = 0;
    var nextId = 2;
    void writeNext() {
      if (i >= sheet.drawings.length) return;
      final SmlDrawing drawing = sheet.drawings[i];
      final String rId = i < embedIds.length ? embedIds[i] : 'rId${i + 1}';
      while (groups?.drawingIds.contains(nextId) ?? false) {
        nextId++;
      }
      _writeAnchor(w, drawing, rId, nextId++, additionalNamespaces);
      i++;
    }

    for (final anchor in groups?.anchorSlots ?? const <String?>[]) {
      if (anchor == null) {
        writeNext();
      } else {
        w.writeRaw(anchor);
      }
    }
    while (i < sheet.drawings.length) {
      writeNext();
    }
    w.writeEndElement();
    return w.toXml();
  }

  static void _writeAnchor(
    XmlWriter w,
    SmlDrawing drawing,
    String relationshipId,
    int nvId,
    Map<String, String> namespaces,
  ) {
    final OfficeVisual visual = drawing.visual;
    final end = drawing.twoCellEnd;
    final fixedPicture = end == null
        ? null
        : drawing.importedFixedPictureExtent;
    final cx = DrawingmlVisualIo.pointsToEmu(
      fixedPicture?.width ?? visual.width,
    );
    final cy = DrawingmlVisualIo.pointsToEmu(
      fixedPicture?.height ?? visual.height,
    );
    w.writeStartElement(
      end == null ? 'oneCellAnchor' : 'twoCellAnchor',
      prefix: 'xdr',
    );
    namespaces.forEach(w.writeNamespace);
    if (end != null && drawing.twoCellEditAs != null) {
      w.writeAttribute('editAs', drawing.twoCellEditAs!);
    }
    _writeMarker(w, 'from', (
      col: drawing.col,
      row: drawing.row,
      colEmu: DrawingmlVisualIo.pixelsToEmu(drawing.offsetX),
      rowEmu: DrawingmlVisualIo.pixelsToEmu(drawing.offsetY),
    ));
    if (end != null) {
      _writeMarker(w, 'to', end);
    } else {
      w.writeEmptyElement(
        'ext',
        prefix: 'xdr',
        attributes: <String, String>{'cx': '$cx', 'cy': '$cy'},
      );
    }
    if (visual.isChart) {
      _writeChartFrame(w, visual, relationshipId, nvId, cx, cy);
    } else {
      _writePic(w, visual, relationshipId, nvId, cx, cy);
    }
    w.writeEmptyElement('clientData', prefix: 'xdr');
    w.writeEndElement();
  }

  static void _writeMarker(
    XmlWriter writer,
    String name,
    SmlDrawingMarker marker,
  ) {
    writer.writeStartElement(name, prefix: 'xdr');
    for (final (tag, value) in [
      ('col', marker.col),
      ('colOff', marker.colEmu),
      ('row', marker.row),
      ('rowOff', marker.rowEmu),
    ]) {
      writer.writeStartElement(tag, prefix: 'xdr');
      writer.writeText('$value');
      writer.writeEndElement();
    }
    writer.writeEndElement();
  }

  static void _writePic(
    XmlWriter w,
    OfficeVisual visual,
    String relationshipId,
    int nvId,
    int cx,
    int cy,
  ) {
    final PictureAdjust adj = visual.picture;
    final String name = adj.altTitle.isNotEmpty
        ? adj.altTitle
        : (visual.title.isEmpty ? 'Picture' : visual.title);
    final String descr = adj.altDescription.isNotEmpty
        ? adj.altDescription
        : name;
    w.writeStartElement('pic', prefix: 'xdr');
    w.writeStartElement('nvPicPr', prefix: 'xdr');
    w.writeStartElement('cNvPr', prefix: 'xdr');
    w.writeAttribute('id', '$nvId');
    w.writeAttribute('name', name);
    w.writeAttribute('descr', descr);
    w.writeEndElement();
    w.writeStartElement('cNvPicPr', prefix: 'xdr');
    w.writeEmptyElement(
      'picLocks',
      prefix: 'a',
      attributes: <String, String>{
        'noChangeAspect': adj.lockAspect ? '1' : '0',
      },
    );
    w.writeEndElement();
    w.writeEndElement();
    w.writeStartElement('blipFill', prefix: 'xdr');
    DrawingmlVisualIo.writeBlip(w, relationshipId: relationshipId, adj: adj);
    DrawingmlVisualIo.writeSrcRect(w, adj);
    w.writeStartElement('stretch', prefix: 'a');
    w.writeEmptyElement('fillRect', prefix: 'a');
    w.writeEndElement();
    w.writeEndElement();
    w.writeStartElement('spPr', prefix: 'xdr');
    DrawingmlVisualIo.writeXfrm(w, cx: cx, cy: cy, adj: adj);
    w.writeStartElement('prstGeom', prefix: 'a');
    w.writeAttribute('prst', 'rect');
    w.writeEmptyElement('avLst', prefix: 'a');
    w.writeEndElement();
    DrawingmlVisualIo.writeLine(w, adj);
    DrawingmlVisualIo.writeShadow(w, adj);
    w.writeEndElement();
    w.writeEndElement();
  }

  static void _writeChartFrame(
    XmlWriter w,
    OfficeVisual visual,
    String relationshipId,
    int nvId,
    int cx,
    int cy,
  ) {
    final String name = visual.title.isEmpty ? 'Chart' : visual.title;
    w.writeStartElement('graphicFrame', prefix: 'xdr');
    w.writeStartElement('nvGraphicFramePr', prefix: 'xdr');
    w.writeStartElement('cNvPr', prefix: 'xdr');
    w.writeAttribute('id', '$nvId');
    w.writeAttribute('name', name);
    w.writeEndElement();
    w.writeEmptyElement('cNvGraphicFramePr', prefix: 'xdr');
    w.writeEndElement();
    DrawingmlVisualIo.writeXfrm(
      w,
      cx: cx,
      cy: cy,
      adj: visual.picture,
      prefix: 'xdr',
    );
    w.writeStartElement('graphic', prefix: 'a');
    w.writeStartElement('graphicData', prefix: 'a');
    w.writeAttribute('uri', OfficeNamespaces.c);
    w.writeEmptyElement(
      'chart',
      prefix: 'c',
      attributes: <String, String>{'r:id': relationshipId},
    );
    w.writeEndElement();
    w.writeEndElement();
    w.writeEndElement();
  }

  static String _bindChartRefs(
    String xml,
    SmlDrawing drawing,
    String sheetName,
  ) {
    if (drawing.sourceFromA1 == null || drawing.sourceToA1 == null) return xml;
    final document = XmlDocument.parse(xml);
    XmlElement? find(XmlElement node, String name) {
      if (node.localName == name) return node;
      for (final c in node.childElements) {
        final match = find(c, name);
        if (match != null) return match;
      }
      return null;
    }

    final series = find(document.root!, 'ser');
    if (series == null) return xml;
    final source = (drawing.sourceSheetName ?? sheetName).replaceAll("'", "''");
    for (final kind in ['cat', 'val']) {
      final from = kind == 'val' ? drawing.sourceFromA1 : drawing.labelsFromA1;
      final to = kind == 'val' ? drawing.sourceToA1 : drawing.labelsToA1;
      if (from == null || to == null) continue;
      final region = series.firstChild(kind);
      if (region == null) continue;
      final literal = region.childElements.firstOrNull;
      final numeric = kind == 'val';
      final reference = XmlElement(
        localName: numeric ? 'numRef' : 'strRef',
        prefix: 'c',
      );
      reference.addChild(
        XmlElement(localName: 'f', prefix: 'c')..addText("'$source'!$from:$to"),
      );
      if (literal != null) {
        final cache = literal.copy()
          ..localName = numeric ? 'numCache' : 'strCache';
        reference.addChild(cache);
      }
      region.children.clear();
      region.addChild(reference);
    }
    return document.toXmlString();
  }

  static String _chartXml(OfficeVisual visual, {bool sheetRtl = false}) {
    final String title = visual.title.isEmpty ? 'Chart' : visual.title;
    final List<ChartPoint> points = visual.points.isEmpty
        ? OfficeVisual.sampleSeries()
        : visual.points;
    final bool rtl = visual.chart.rtl || sheetRtl;
    return switch (visual.kind) {
      OfficeVisualKind.chartPie => DrawingmlCharts.pie(
        title: title,
        series: points,
        rtl: rtl,
        display: visual.chart,
      ),
      OfficeVisualKind.chartLine => DrawingmlCharts.line(
        title: title,
        series: <ChartSeries>[ChartSeries(name: title, points: points)],
        rtl: rtl,
        display: visual.chart,
      ),
      OfficeVisualKind.chartBar => DrawingmlCharts.bar(
        title: title,
        series: points,
        rtl: rtl,
        display: visual.chart,
      ),
      _ => DrawingmlCharts.bar(
        title: title,
        series: points,
        rtl: rtl,
        horizontal: false,
        display: visual.chart,
      ),
    };
  }

  static String? _readChartPart(
    OpcPackage package,
    String drawingUri,
    String relationshipId,
  ) {
    final PackageRelationship? rel = package
        .relationshipsFor(drawingUri)
        .byId(relationshipId);
    if (rel == null) {
      return null;
    }
    return package
        .getPart(package.relationshipsFor(drawingUri).resolve(rel))
        ?.readText();
  }

  /// `'Sheet 1'!$B$1:$B$3` → sheet name and range. Null for multi-area or
  /// unparseable references.
  static ({String? sheet, SmlRange range})? _seriesRange(String? formula) {
    if (formula == null || formula.isEmpty || formula.contains(',')) {
      return null;
    }
    final int bang = formula.lastIndexOf('!');
    String? sheet = bang < 0 ? null : formula.substring(0, bang);
    if (sheet != null &&
        sheet.length >= 2 &&
        sheet.startsWith("'") &&
        sheet.endsWith("'")) {
      sheet = sheet.substring(1, sheet.length - 1).replaceAll("''", "'");
    }
    final String a1 = formula.substring(bang + 1).replaceAll(r'$', '');
    try {
      return (sheet: sheet, range: SmlRange.parse(a1));
    } on FormatException {
      return null;
    } on RangeError {
      return null;
    }
  }

  static void _writePart(
    OpcPackage package,
    String uri,
    String contentType,
    List<int> bytes,
  ) {
    final PackagePart? existing = package.getPart(uri);
    if (existing == null) {
      package.createPart(uri, contentType, bytes);
    } else {
      existing.writeBytes(Uint8List.fromList(bytes));
    }
  }

  static String _ensureRel(
    RelationshipCollection rels,
    String type,
    String target,
  ) {
    for (final PackageRelationship rel in rels.items) {
      if (rel.target == target && rel.type == type) {
        return rel.id;
      }
    }
    return rels.add(type: type, target: target).id;
  }

  static String _text(XmlPullReader reader) {
    if (reader.isEmptyElement) {
      return '';
    }
    final StringBuffer buffer = StringBuffer();
    final int depth = reader.depth;
    while (reader.next() && reader.depth >= depth) {
      if (reader.eventType == XmlEventType.characters) {
        buffer.write(reader.text);
      }
    }
    return buffer.toString();
  }
}

/// Class WordLikeMedia.
abstract final class WordLikeMedia {
  /// mimeOf API.
  static String mimeOf(Uint8List bytes) {
    if (bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
      return 'image/jpeg';
    }
    if (OfficeEmfBitmap.hasSignature(bytes)) return 'image/x-emf';
    return 'image/png';
  }

  /// extensionOf API.
  static String extensionOf(String mime) {
    if (mime == 'image/jpeg') {
      return '.jpeg';
    }
    if (mime == 'image/x-emf') return '.emf';
    if (mime == 'image/gif') {
      return '.gif';
    }
    return '.png';
  }
}
