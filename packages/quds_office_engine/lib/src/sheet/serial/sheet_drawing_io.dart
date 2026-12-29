import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../builders/drawingml_charts.dart';
import '../../builders/office_markup.dart';
import '../../opc/content_types.dart';
import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../visual/drawingml_visual_io.dart';
import '../../visual/office_media.dart';
import '../../visual/office_visual.dart';
import '../../visual/png_bytes.dart';
import '../../visual/sheet_chart_data.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../../xml/xml_writer.dart';
import '../model/sheet_rename.dart';
import '../model/sml_workbook.dart';
import 'sheet_charts.dart';

/// The anchors that are no editable drawings (groups, text boxes, arrows and
/// other shapes, diagrams, slicers) occupy slots among those that are. Save
/// their original fragments, so that they survive edits to their neighbors.
class _KeptAnchors {
  _KeptAnchors(this.prefix, this.rootAttributes, this.namespaces);

  final String prefix;
  final Map<String, String> rootAttributes;
  final Map<String, String> namespaces;
  final List<String?> anchorSlots = [];
  final Set<int> drawingIds = {};
  final Set<String> partUris = {};

  /// What the anchors refer to, if their drawing is a new one.
  final List<PackageRelationship> links = [];

  static _KeptAnchors? read(
    String xml,
    RelationshipCollection relations,
    OpcPackage package,
  ) {
    final reader = XmlPullReader(xml);
    while (reader.next() && reader.eventType != XmlEventType.startElement) {}
    if (reader.localName != 'wsDr' ||
        reader.namespaceUri != OfficeNamespaces.xdr) {
      return null;
    }
    final result = _KeptAnchors(reader.prefix, {
      for (var index = 0; index < reader.attributeCount; index++)
        reader.attributeQualifiedName(index): reader.attributeValue(index),
    }, reader.inScopeNamespaces);
    PackagePart? partOf(String? id) {
      final rel = id == null ? null : relations.byId(id);
      return rel == null ? null : package.getPart(relations.resolve(rel));
    }

    var keeps = false;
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
      String? chart;
      String? picture;
      while (fragment.next()) {
        if (fragment.eventType != XmlEventType.startElement) continue;
        if (fragment.namespaceUri == OfficeNamespaces.xdr) {
          if (fragment.localName == 'grpSp') isGrouped = true;
          if (fragment.localName == 'cNvPr') {
            final id = int.tryParse(fragment.getAttribute('id') ?? '');
            if (id != null) ids.add(id);
          }
        }
        const r = OfficeNamespaces.r;
        if (fragment.localName == 'chart') {
          chart =
              fragment.getAttribute('id', namespaceUri: r) ??
              fragment.getAttribute('id') ??
              chart;
        } else if (fragment.localName == 'blip') {
          picture =
              fragment.getAttribute('embed', namespaceUri: r) ??
              fragment.getAttribute('embed') ??
              picture;
        }
        for (var index = 0; index < fragment.attributeCount; index++) {
          if (fragment.attributeNamespace(index) == r) {
            relativeIds.add(fragment.attributeValue(index));
          }
        }
      }
      final kept = isGrouped || partOf(chart ?? picture) == null;
      result.anchorSlots.add(kept ? anchor : null);
      if (!kept) continue;
      keeps = true;
      result.drawingIds.addAll(ids);
      for (final id in relativeIds) {
        final rel = relations.byId(id);
        if (rel != null && rel.targetMode == RelationshipTargetMode.internal) {
          result.partUris.add(relations.resolve(rel));
        }
      }
    }
    return keeps ? result : null;
  }
}

/// Cells of a chart; without a sheet they are on the one with the chart.
typedef SmlChartCells = ({String? sheet, SmlRange range});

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
  }) => _syncSheet(sheet, package, sheetUri, workbook: workbook);

  static void _syncSheet(
    SmlWorksheet sheet,
    OpcPackage package,
    String sheetUri, {
    SmlWorkbook? workbook,
    _KeptAnchors? added,
  }) {
    final source = sheet.sourceDrawingAttachment;
    if (added == null && sheet.drawings.isEmpty && source?.editable != true) {
      return;
    }
    final sheetRels = package.relationshipsFor(sheetUri);
    final attached = _attachedDrawing(sheet, package, sheetRels);
    final imported = attached?.relationship;
    var groups = added;
    if (sheet.drawings.isEmpty && added == null) {
      if (attached != null && !_isShared(package, sheetUri, attached.part)) {
        groups = _KeptAnchors.read(
          attached.part.readText(),
          package.relationshipsFor(attached.part.uri),
          package,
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
    for (final link in added?.links ?? const <PackageRelationship>[]) {
      drawingRels.add(
        id: link.id,
        type: link.type,
        target: link.target,
        targetMode: link.targetMode,
      );
    }
    if (attached != null && sheet.drawings.isNotEmpty) {
      if (_retainsPictureDrawing(sheet, package, drawingRels)) return;
      groups = _KeptAnchors.read(
        attached.part.readText(),
        drawingRels,
        package,
      );
    }
    final List<String> embedIds = <String>[];
    var mediaIndex = 1;
    var chartIndex = 1;
    for (final SmlDrawing drawing in sheet.drawings) {
      final OfficeVisual visual = drawing.visual;
      if (visual.isChart) {
        // A chart that was changed keeps all of its series.
        if (workbook != null &&
            identical(workbook.package, package) &&
            (visual.importedRings?.length ??
                    visual.importedBarChart?.series.length ??
                    visual.importedLineChart?.series.length ??
                    0) >
                1) {
          changeNativeChart(workbook, sheet, drawing);
        }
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
              chart.element,
              chart.nativeSeriesIndices,
              chart.series,
              followsCells: drawing.followsCells,
              all: visual.importedBarChart != null,
            );
          }
          if (visual.importedRings case final rings?) {
            _refreshSecondaryChartCaches(
              workbook,
              sheet,
              part,
              'doughnutChart',
              Iterable<int>.generate(rings.length),
              rings,
              followsCells: drawing.followsCells,
            );
          }
          if (visual.importedBarChart case final chart?) {
            _refreshSecondaryChartCaches(
              workbook,
              sheet,
              part,
              chart.element,
              Iterable<int>.generate(chart.series.length),
              chart.series,
              followsCells: drawing.followsCells,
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

  /// Puts [shapes] on a [sheet] that has no drawing in the package of [book],
  /// each over as many of its charts and pictures as it says. They are the text
  /// of anchors that use the prefixes in [namespaces].
  static void addShapes(
    SmlWorkbook book,
    SmlWorksheet sheet,
    List<({int below, String anchor})> shapes,
    Map<String, String> namespaces,
  ) {
    if (shapes.isEmpty || sheet.sourceDrawingAttachment != null) return;
    final package = book.ensurePackage();
    // The sheets have their places in the package before they are written.
    for (final (index, tab) in book.sheets.indexed) {
      tab.sourcePartUri ??= '/xl/worksheets/sheet${index + 1}.xml';
    }
    final kept = _KeptAnchors('xdr', {
      for (final MapEntry(:key, :value) in namespaces.entries)
        'xmlns:$key': value,
    }, namespaces);
    var drawings = 0;
    for (final (:below, :anchor) in shapes) {
      for (; drawings < math.min(below, sheet.drawings.length); drawings++) {
        kept.anchorSlots.add(null);
      }
      kept.anchorSlots.add(anchor);
      kept.drawingIds.addAll([
        for (final id in RegExp(r'cNvPr id="(\d+)"').allMatches(anchor))
          int.parse(id[1]!),
      ]);
    }
    _syncSheet(
      sheet,
      package,
      sheet.sourcePartUri!,
      workbook: book,
      added: kept,
    );
  }

  /// Puts the shapes of the sheet [from] on its copy [to], which already has
  /// copies of the charts and pictures. Controls and slicers have more parts
  /// than their shape and stay behind.
  static void copyShapes(SmlWorkbook book, SmlWorksheet from, SmlWorksheet to) {
    final package = book.package;
    final part = from.sourceDrawingAttachment?.part;
    if (package == null || part == null) return;
    final relations = package.relationshipsFor(part.uri);
    final source = _KeptAnchors.read(part.readText(), relations, package);
    if (source == null) return;
    final kept = _KeptAnchors(
      source.prefix,
      source.rootAttributes,
      source.namespaces,
    );
    final ids = <String>{};
    for (final anchor in source.anchorSlots) {
      if (anchor == null) {
        kept.anchorSlots.add(null);
      } else if (!RegExp(r'compatExt|[sS]licer').hasMatch(anchor)) {
        kept.anchorSlots.add(
          anchor.replaceAllMapped(
            RegExp(r'(\stextlink=")([^"]+)"'),
            (match) =>
                '${match[1]}${_renamedLink(match[2]!, from.name, to.name)}"',
          ),
        );
        ids.addAll([
          for (final id in RegExp('="([^"]*)"').allMatches(anchor)) id[1]!,
        ]);
      }
    }
    if (kept.anchorSlots.every((anchor) => anchor == null)) return;
    kept.drawingIds.addAll(source.drawingIds);
    // The part of the copy exists from now on, but is not saved unless the
    // copy is in the workbook.
    final taken = {for (final sheet in book.sheets) ?sheet.sourcePartUri};
    var number = 1;
    String uri() => '/xl/worksheets/sheet$number.xml';
    while (taken.contains(uri()) || package.getPart(uri()) != null) {
      number++;
    }
    to.sourcePartUri = uri();
    package
      ..createPart(uri(), OfficeContentTypes.sheetWorksheet, const [])
      ..detachedParts.add(uri());
    for (final link in relations.items) {
      if (!ids.contains(link.id)) continue;
      var target = link.target;
      if (link.targetMode == RelationshipTargetMode.internal &&
          !target.startsWith('#')) {
        target = relations.resolve(link);
        if (link.type == RelationshipTypes.chart) {
          target = _copyChartPart(package, target, from, to) ?? target;
        }
        kept.partUris.add(target);
      }
      kept.links.add(
        PackageRelationship(
          id: link.id,
          type: link.type,
          target: target,
          targetMode: link.targetMode,
        ),
      );
    }
    _syncSheet(to, package, uri(), workbook: book, added: kept);
  }

  /// The cell that a shape shows, as written in its attribute.
  static String _renamedLink(String link, String from, String to) {
    try {
      final formula = XmlDocument.parse('<f f="$link"/>').root!;
      return SheetRename.rewriteFormula(formula.getAttribute('f')!, from, to)
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('"', '&quot;');
    } on FormatException {
      return link;
    }
  }

  /// A copy of the chart at [uri] that shows the cells of the sheet [to].
  static String? _copyChartPart(
    OpcPackage package,
    String uri,
    SmlWorksheet from,
    SmlWorksheet to,
  ) {
    final part = package.getPart(uri);
    if (part == null) return null;
    final native = XmlDocument.parse(part.readText());
    void rename(XmlElement node) {
      if (node.localName == 'f') {
        node.text = SheetRename.rewriteFormula(node.text, from.name, to.name);
      }
      node.childElements.forEach(rename);
    }

    if (native.root case final root?) rename(root);
    final copy = _freeChartUri(package);
    package.createPart(
      copy,
      OfficeContentTypes.drawingChart,
      utf8.encode(native.toXmlString()),
    );
    return copy;
  }

  /// Whether [part] has anchors besides those of editable drawings.
  static bool keepsAnchors(OpcPackage package, PackagePart part) =>
      _KeptAnchors.read(
        part.readText(),
        package.relationshipsFor(part.uri),
        package,
      ) !=
      null;

  /// Whether another sheet than the one at [sheetUri] has the [drawing], too.
  static bool _isShared(
    OpcPackage package,
    String sheetUri,
    PackagePart drawing,
  ) => package.parts.any((part) {
    if (part.uri == sheetUri || !part.uri.startsWith('/xl/worksheets/')) {
      return false;
    }
    final relations = package.relationshipsFor(part.uri);
    return relations
        .byType(RelationshipTypes.drawing)
        .any(
          (link) =>
              link.targetMode == RelationshipTargetMode.internal &&
              relations.resolve(link) == drawing.uri,
        );
  });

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
    String Function(SmlWorksheet sheet, SmlCellRef cell, String? format)
    labelAt,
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
      chart.element,
      chart.nativeSeriesIndices,
    );
    final refreshed = chart.series.toList();
    _refreshNames(
      workbook,
      owner,
      drawing,
      native,
      chart.element,
      chart.nativeSeriesIndices,
      refreshed,
      labelAt,
    );
    final labels = List.generate(
      refreshed.length,
      (_) => <int, LinkedLinePointLabel>{},
    );
    final styles = workbook.styles;
    final zeros =
        native.root
            ?.firstChild('chart')
            ?.firstChild('dispBlanksAs')
            ?.getAttribute('val') ==
        'zero';
    for (final source in sources) {
      final original = refreshed[source.index];
      final range = source.range;
      // The first series is refreshed with the points of the drawing, unless
      // these are the columns under the lines.
      final first =
          source.nativeIndex == 0 && drawing.visual.importedBarChart == null;
      final usesCurrentRange =
          !first ||
          (source.sheet.name == (drawing.sourceSheetName ?? owner.name) &&
              range.start.a1 == drawing.sourceFromA1 &&
              (range.end.a1 == drawing.sourceToA1 ||
                  source.whole.end.a1 == drawing.sourceToA1));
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
      final now = usesCurrentRange
          ? _withNewNumbers(
              drawing,
              source.sheet,
              range,
              original,
              valueAt,
              zeros: zeros,
            )
          : original.points;
      final points = now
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
    final categories = chart.categories.toList();
    _refreshCategories(
      workbook,
      owner,
      native,
      chart.element,
      categories,
      labelAt,
    );
    drawing.visual.importedLineChart = chart.withSeries(
      refreshed,
      categories: categories.length == chart.categories.length
          ? categories
          : null,
      linkedPointLabels: labels,
      axisLocale: workbook.formulaLocale ?? chart.locale,
    );
  }

  static bool _lineLabelIsLinked(XmlElement? format) {
    final linked = format?.getAttribute('sourceLinked');
    return format == null || linked == '1' || linked == 'true';
  }

  /// Refreshes the rings of a chart with several from their cells.
  static void refreshNativeRings(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    SmlDrawing drawing,
    double? Function(SmlWorksheet sheet, SmlCellRef cell) valueAt,
    String Function(SmlWorksheet sheet, SmlCellRef cell, String? format)
    labelAt,
  ) {
    final rings = drawing.visual.importedRings?.toList();
    final uri = drawing.sourceChartPartUri;
    final part = uri == null ? null : workbook.package?.getPart(uri);
    if (rings == null || part == null) return;
    final document = XmlDocument.parse(part.readText());
    _refreshNames(
      workbook,
      owner,
      drawing,
      document,
      'doughnutChart',
      Iterable<int>.generate(rings.length),
      rings,
      labelAt,
    );
    for (final source in _chartSources(
      workbook,
      owner,
      document,
      'doughnutChart',
      Iterable<int>.generate(rings.length),
    )) {
      final ring = rings[source.index];
      final range = source.range;
      final vertical = range.minCol == range.maxCol;
      final count = vertical
          ? range.maxRow - range.minRow + 1
          : range.maxCol - range.minCol + 1;
      ChartPoint fresh(ChartPoint point) {
        final index = point.x!.toInt();
        if (index >= count) return point;
        final value = valueAt(
          source.sheet,
          SmlCellRef(
            range.minCol + (vertical ? 0 : index),
            range.minRow + (vertical ? index : 0),
          ),
        );
        return value == null || !value.isFinite
            ? point
            : point.copyWith(value: value);
      }

      rings[source.index] = ChartSeries(
        name: ring.name,
        color: ring.color,
        points: List.unmodifiable(
          _withNewNumbers(
            drawing,
            source.sheet,
            range,
            ring,
            valueAt,
          ).map(fresh),
        ),
      );
    }
    drawing.visual.importedRings = rings;
  }

  /// Gives the [series] the names in their cells, and tells the drawing where
  /// their values are.
  static void _refreshNames(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    SmlDrawing drawing,
    XmlDocument document,
    String element,
    Iterable<int> indices,
    List<ChartSeries> series,
    String Function(SmlWorksheet sheet, SmlCellRef cell, String? format)
    labelAt,
  ) {
    final lines = element == drawing.visual.importedLineChart?.element;
    drawing.seriesCells.removeWhere((key, _) => key.line == lines);
    for (final source in _chartSources(
      workbook,
      owner,
      document,
      element,
      indices,
    )) {
      drawing.seriesCells[(line: lines, index: source.index)] = (
        sheet: identical(source.sheet, owner) ? null : source.sheet.name,
        range: source.range,
      );
    }
    final native = document.root
        ?.firstChild('chart')
        ?.firstChild('plotArea')
        ?.firstChild(element)
        ?.childrenNamed('ser');
    for (final (index, place) in indices.indexed) {
      final source = seriesRange(
        native
            ?.elementAtOrNull(place)
            ?.firstChild('tx')
            ?.firstChild('strRef')
            ?.firstChild('f')
            ?.text,
      );
      final sheet = source?.sheet == null
          ? owner
          : workbook.sheetByName(source!.sheet!);
      if (source == null || sheet == null) continue;
      final name = [
        for (final cell in _cellsOf(source.range))
          if (!_isBlank(sheet, cell)) labelAt(sheet, cell, null),
      ].join(' ');
      final old = series[index];
      if (name.isEmpty || name == old.name) continue;
      series[index] = ChartSeries(
        name: name,
        color: old.color,
        points: old.points,
      );
    }
  }

  /// The points of [series], with those of cells that have a number by now, and
  /// without those of cells that are empty by now.
  static List<ChartPoint> _withNewNumbers(
    SmlDrawing drawing,
    SmlWorksheet sheet,
    SmlRange range,
    ChartSeries series,
    double? Function(SmlWorksheet sheet, SmlCellRef cell) valueAt, {
    bool zeros = false,
  }) {
    final cells = _cellsOf(range);
    if (cells.isEmpty) return series.points;
    drawing.followsCells =
        drawing.followsCells || cells.any((ref) => !_isBlank(sheet, ref));
    if (!drawing.followsCells) return series.points;
    final known = {for (final point in series.points) point.x!.toInt(): point};
    final points = <ChartPoint>[
      // What the file says of places outside of the range.
      for (final MapEntry(key: index, value: point) in known.entries)
        if (index >= cells.length) point,
    ];
    for (final (index, ref) in cells.indexed) {
      final blank = _isBlank(sheet, ref);
      if (blank && !zeros) continue;
      if (known[index] case final point?) {
        points.add(blank ? point.copyWith(value: 0) : point);
        continue;
      }
      final value = blank ? 0.0 : valueAt(sheet, ref);
      if (value == null || !value.isFinite) continue;
      points.add(
        ChartPoint(
          label: '',
          value: value,
          x: index.toDouble(),
          color: series.color ?? VisualPalette.fills.first,
        ),
      );
    }
    points.sort((a, b) => a.x!.compareTo(b.x!));
    return points;
  }

  /// The cells of a row or a column, or none if there are too many.
  static List<SmlCellRef> _cellsOf(SmlRange range) =>
      range.maxCol - range.minCol + range.maxRow - range.minRow >=
          _maxChartCategories
      ? const []
      : range.cells.toList();

  static bool _isBlank(SmlWorksheet sheet, SmlCellRef ref) {
    final cell = sheet.cellOrNull(ref);
    return cell == null || cell.value == null && (cell.formula ?? '').isEmpty;
  }

  /// Refreshes the plotted series from their original worksheet references.
  static void refreshNativeBarSeries(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    SmlDrawing drawing,
    double? Function(SmlWorksheet sheet, SmlCellRef cell) valueAt,
    String Function(SmlWorksheet sheet, SmlCellRef cell, String? format)
    labelAt,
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
        ?.firstChild(chart.element)
        ?.childrenNamed('ser');
    if (native == null || native.length != chart.series.length) return;
    final categories = chart.categories.toList();
    void extendCategories(int length) {
      if (length > categories.length) {
        categories.addAll(List.filled(length - categories.length, ''));
      }
    }

    final series = chart.series.toList();
    _refreshNames(
      workbook,
      owner,
      drawing,
      document,
      chart.element,
      Iterable<int>.generate(series.length),
      series,
      labelAt,
    );
    var budget = 65536;
    for (final source in _chartSources(
      workbook,
      owner,
      document,
      chart.element,
      Iterable<int>.generate(series.length),
    )) {
      if (chart.scatter != null && source.index == 0) {
        drawing.pointCells = (
          sheet: identical(source.sheet, owner) ? null : source.sheet.name,
          range: source.range,
        );
      }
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
        final now = _withNewNumbers(
          drawing,
          source.sheet,
          range,
          original,
          valueAt,
        );
        for (final point in now) {
          points.add(read(point.x!.toInt(), point)!);
        }
      }
      series[source.index] = ChartSeries(
        name: original.name,
        color: original.color,
        points: List.unmodifiable(points),
      );
    }
    _refreshCategories(
      workbook,
      owner,
      document,
      chart.element,
      categories,
      labelAt,
    );
    ChartScatter? scatter;
    if (chart.scatter case final old? when old.series.length == native.length) {
      List<double?> fresh(XmlElement? data, List<double?> before) {
        final source = seriesRange(
          data?.childElements.firstOrNull?.firstChild('f')?.text,
        );
        final sheet = source?.sheet == null
            ? owner
            : workbook.sheetByName(source!.sheet!);
        if (source == null || sheet == null) return before;
        final range = SheetChartData.usedPart(sheet, source.range);
        if (range.minCol != range.maxCol && range.minRow != range.maxRow ||
            range.maxCol - range.minCol + range.maxRow - range.minRow >=
                _maxChartCategories) {
          return before;
        }
        final values = [for (final cell in range.cells) valueAt(sheet, cell)];
        return values.every((value) => value == null) ? before : values;
      }

      scatter = old.withSeries([
        for (final (index, look) in old.series.indexed)
          (
            x: fresh(native[index].firstChild('xVal'), look.x),
            sizes: fresh(native[index].firstChild('bubbleSize'), look.sizes),
            line: look.line,
            smooth: look.smooth,
            dots: look.dots,
          ),
      ]);
    }
    drawing.visual.importedBarChart = chart.withSeries(
      series,
      categories: categories,
      scatter: scatter,
    );
  }

  /// Puts what the cells of the categories show into [categories].
  static void _refreshCategories(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    XmlDocument document,
    String element,
    List<String> categories,
    String Function(SmlWorksheet sheet, SmlCellRef cell, String? format)
    labelAt,
  ) {
    final plot = document.root?.firstChild('chart')?.firstChild('plotArea');
    final source = seriesRange(
      plot
          ?.firstChild(element)
          ?.firstChild('ser')
          ?.firstChild('cat')
          ?.childElements
          .firstOrNull
          ?.firstChild('f')
          ?.text,
    );
    if (source == null) return;
    final sheet = source.sheet == null
        ? owner
        : workbook.sheetByName(source.sheet!);
    if (sheet == null) return;
    final range = SheetChartData.usedPart(sheet, source.range);
    if (range.minCol != range.maxCol && range.minRow != range.maxRow) return;
    final format = _categoryFormat(plot);
    final cells = _cellsOf(range);
    if (cells.length > categories.length) {
      categories.addAll(List.filled(cells.length - categories.length, ''));
    }
    for (final (index, cell) in cells.indexed) {
      if (sheet.cellOrNull(cell) != null) {
        categories[index] = labelAt(sheet, cell, format);
      }
    }
  }

  /// The format that the axis of the categories has instead of that of the
  /// cells.
  static String? _categoryFormat(XmlElement? plot) {
    final axis = plot?.firstChild('dateAx') ?? plot?.firstChild('catAx');
    final format = axis?.firstChild('numFmt');
    final code = format?.getAttribute('formatCode');
    return code == null ||
            code == 'General' ||
            !const {'0', 'false'}.contains(format?.getAttribute('sourceLinked'))
        ? null
        : code;
  }

  /// The texts of the categories in [data], where numbers have their format.
  static Map<int, String> _categoryTexts(XmlElement? data, XmlElement? plot) {
    final cache = _seriesCache(data);
    final points = _cachePoints(cache);
    if (cache == null || !cache.localName.startsWith('num')) return points;
    final code =
        _categoryFormat(plot) ??
        cache.firstChild('formatCode')?.text ??
        'General';
    return {
      for (final MapEntry(:key, :value) in points.entries)
        key: switch (double.tryParse(value)) {
          final number? => SheetChartData.numberText(number, code),
          _ => value,
        },
    };
  }

  /// The numbers of the points in [data], up to [count].
  static List<double?> _numbers(XmlElement? data, int count) {
    final points = _cachePoints(_seriesCache(data));
    return _numbered([
      for (var i = 0; i < count; i++) double.tryParse(points[i] ?? ''),
    ]);
  }

  /// Points that have no numbers at all, or words, are counted.
  static List<double?> _numbered(List<double?> values) =>
      values.any((value) => value != null)
      ? values
      : [for (var i = 1; i <= values.length; i++) i.toDouble()];

  static void _refreshSecondaryChartCaches(
    SmlWorkbook workbook,
    SmlWorksheet owner,
    PackagePart part,
    String chartElement,
    Iterable<int> indices,
    List<ChartSeries> series, {
    required bool followsCells,
    bool all = false,
  }) {
    final native = XmlDocument.parse(part.readText());
    var changed = false;
    for (final source in _chartSources(
      workbook,
      owner,
      native,
      chartElement,
      indices,
    )) {
      final cache = source.reference.firstChild('numCache');
      if (cache == null) continue;
      final values = {
        for (final point in series[source.index].points)
          point.x!.toInt(): point.value,
      };
      if (followsCells &&
          _refillCache(cache, source.sheet, source.range, values)) {
        changed = true;
      }
      if (source.nativeIndex == 0 && !all) continue;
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

  /// Adds the points of [values] that [cache] lacks, and removes those of cells
  /// that are empty by now.
  static bool _refillCache(
    XmlElement cache,
    SmlWorksheet sheet,
    SmlRange range,
    Map<int, double> values,
  ) {
    final cells = _cellsOf(range);
    int? place(XmlElement point) =>
        int.tryParse(point.getAttribute('idx') ?? '');
    final before = cache.children.length;
    cache.children.removeWhere((node) {
      if (node is! XmlElement || node.localName != 'pt') return false;
      final index = place(node);
      return index != null &&
          index >= 0 &&
          index < cells.length &&
          _isBlank(sheet, cells[index]);
    });
    var changed = cache.children.length != before;
    final known = cache.childrenNamed('pt').map(place).toSet();
    for (final MapEntry(key: index, :value) in values.entries) {
      if (index >= cells.length ||
          _isBlank(sheet, cells[index]) ||
          !known.add(index)) {
        continue;
      }
      final after = cache.children.lastIndexWhere(
        (node) =>
            node is XmlElement &&
            (const {'formatCode', 'ptCount'}.contains(node.localName) ||
                node.localName == 'pt' && (place(node) ?? 0) < index),
      );
      final point = XmlElement(localName: 'pt', prefix: cache.prefix)
        ..setAttribute('idx', '$index')
        ..addChild(
          XmlElement(localName: 'v', prefix: cache.prefix)
            ..addText(value.toString()),
        )
        ..parent = cache;
      cache.children.insert(after + 1, point);
      changed = true;
    }
    return changed;
  }

  static Iterable<
    ({
      int index,
      int nativeIndex,
      SmlWorksheet sheet,
      SmlRange range,
      SmlRange whole,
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
      final data =
          native[nativeIndex].firstChild('val') ??
          native[nativeIndex].firstChild('yVal');
      final reference = data?.firstChild('numRef');
      if (reference == null) continue;
      final source = seriesRange(reference.firstChild('f')?.text);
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
          range: SheetChartData.usedPart(sheet, range),
          whole: range,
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
    final xml = _bindChartRefs(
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
    if (includeValues) return xml;
    // What the chart of a single series would not show.
    final look = visual.chart;
    return '$xml ${[visual.kind.name, visual.title, look.showTitle, look.showLegend, look.legendPos.name, look.showAxes, look.showGridlines, look.showDataLabels, look.showPercent, look.ring].join(' ')}';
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
      SmlChartCells? values;
      SmlChartCells? labels;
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
          (visual, values, labels) = _projectChart(
            chartXml,
            name: name,
            width: cx > 0 ? DrawingmlVisualIo.emuToPoints(cx) : 360,
            height: cy > 0 ? DrawingmlVisualIo.emuToPoints(cy) : 180,
            themeColors: themeColors,
            themeTextFamily: themeTextFamily,
          );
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

  /// The native chart [xml] of a slide with all of its series, axes and titles.
  static OfficeVisual projectSlideChart(
    String xml, {
    required String name,
    required double width,
    required double height,
    List<String> themeColors = const [],
    String? themeTextFamily,
  }) => _projectChart(
    xml,
    name: name,
    width: width,
    height: height,
    themeColors: themeColors,
    themeTextFamily: themeTextFamily,
    onSlide: true,
  ).$1;

  /// The chart [xml] of a slide, whose titles, axes, labels and legend say for
  /// themselves what they have from the chart as a whole: the size of their
  /// letters, and the name of the only series as the title.
  static String withInheritedLooks(String xml) {
    final document = XmlDocument.parse(xml);
    final root = document.root;
    final chart = root?.firstChild('chart');
    final plot = chart?.firstChild('plotArea');
    if (root == null || chart == null || plot == null) return xml;
    final text = root.firstChild('txPr');
    XmlElement? defaults(XmlElement? text) =>
        text?.firstChild('p')?.firstChild('pPr')?.firstChild('defRPr');
    final common = defaults(text);
    // Programs take ten points if a chart tells no size.
    final size = int.tryParse(common?.getAttribute('sz') ?? '') ?? 1000;
    XmlElement element(String name, [String? namespace]) => XmlElement(
      localName: name,
      prefix: namespace == null ? chart.prefix : 'a',
      namespaceUri: namespace ?? chart.namespaceUri,
    );
    const a = OfficeNamespaces.a;
    root.setAttribute('a', a, prefix: 'xmlns');
    void first(XmlElement parent, XmlElement child) =>
        parent.children.insert(0, child..parent = parent);

    final series = [
      for (final group in plot.childElements)
        if (group.localName.endsWith('Chart')) ...group.childrenNamed('ser'),
    ];
    final deleted = chart.firstChild('autoTitleDeleted')?.getAttribute('val');
    final name = series.length == 1 ? series.single.firstChild('tx') : null;
    if (chart.firstChild('title') == null &&
        deleted != null &&
        (deleted == '0' || deleted == 'false') &&
        name != null) {
      final cached = _cachePoints(_seriesCache(name))[0];
      final title = cached ?? name.firstChild('v')?.text ?? '';
      if (title.isNotEmpty) {
        first(
          chart,
          element('title')
            ..addChild(
              element('tx')..addChild(
                element('rich')
                  ..addChild(element('bodyPr', a))
                  ..addChild(
                    element('p', a)..addChild(
                      element('r', a)
                        ..addChild(element('t', a)..addText(title)),
                    ),
                  ),
              ),
            )
            ..addChild(element('overlay')..setAttribute('val', '0')),
        );
      }
    }

    void letters(XmlElement? node, {bool title = false}) {
      if (node == null) return;
      final paragraph = title
          ? node.firstChild('tx')?.firstChild('rich')?.firstChild('p')
          : node.firstChild('txPr')?.firstChild('p');
      if (paragraph == null) {
        if (title) return;
        final own =
            text?.copy() ??
            (element('txPr')
              ..addChild(element('bodyPr', a))
              ..addChild(
                element('p', a)
                  ..addChild(element('pPr', a)..addChild(element('defRPr', a))),
              ));
        defaults(own)?.setAttribute('sz', '$size');
        node.addChild(own);
        return;
      }
      var properties = paragraph.firstChild('pPr');
      if (properties == null) {
        properties = element('pPr', a);
        first(paragraph, properties);
      }
      var own = properties.firstChild('defRPr');
      if (own == null) {
        own = element('defRPr', a);
        properties.addChild(own);
      }
      if (own.getAttribute('sz') == null) {
        own.setAttribute('sz', '${title ? (size * 1.2).round() : size}');
      }
      if (title && own.getAttribute('b') == null) own.setAttribute('b', '1');
      if (own.firstChild('latin') == null) {
        if (common?.firstChild('latin')?.copy() case final font?) {
          own.addChild(font);
        }
      }
    }

    letters(chart.firstChild('title'), title: true);
    final legend = chart.firstChild('legend');
    letters(legend);
    // The right side is what files leave out, and not the bottom.
    if (legend != null && legend.firstChild('legendPos') == null) {
      first(legend, element('legendPos')..setAttribute('val', 'r'));
    }
    for (final part in plot.childElements) {
      if (part.localName.endsWith('Ax')) {
        letters(part);
        letters(part.firstChild('title'), title: true);
      } else if (part.localName.endsWith('Chart')) {
        letters(part.firstChild('dLbls'));
        for (final item in part.childrenNamed('ser')) {
          letters(item.firstChild('dLbls'));
        }
      }
    }
    return document.toXmlString();
  }

  /// What is shown of a native chart, and the cells of its first series.
  static (OfficeVisual, SmlChartCells?, SmlChartCells?) _projectChart(
    String xml, {
    required String name,
    required double width,
    required double height,
    List<String> themeColors = const [],
    String? themeTextFamily,
    bool onSlide = false,
  }) {
    final visual = DrawingmlVisualIo.parseChart(
      xml,
      name: name,
      width: width,
      height: height,
    );
    if (visual.kind == OfficeVisualKind.chartLine) {
      // Lines on slides have the places of columns, for letters of any size.
      if (!onSlide) _projectLineChart(xml, visual, name, themeColors);
      if (visual.importedLineChart == null) {
        _projectBarChart(
          xml,
          visual,
          themeColors,
          themeTextFamily,
          onSlide: onSlide,
        );
      }
    } else if (visual.kind == OfficeVisualKind.chartPie) {
      _projectPieChart(xml, visual, themeColors);
    } else if (visual.kind == OfficeVisualKind.chartBar ||
        visual.kind == OfficeVisualKind.chartColumn) {
      _projectBarChart(
        xml,
        visual,
        themeColors,
        themeTextFamily,
        onSlide: onSlide,
      );
    }
    final refs = DrawingmlVisualIo.chartSeriesRefs(xml);
    final values = seriesRange(refs.values);
    final labels = seriesRange(refs.categories);
    final title = seriesRange(
      XmlDocument.parse(xml).root
          ?.firstChild('chart')
          ?.firstChild('title')
          ?.firstChild('tx')
          ?.firstChild('strRef')
          ?.firstChild('f')
          ?.text,
    );
    if (title != null) {
      visual.chart.linkedTitle = (cells: title, title: visual.title);
    }
    return (
      visual,
      values,
      labels != null && labels.sheet != values?.sheet ? null : labels,
    );
  }

  /// Shows charts of files that hold no values for them, only their cells, as
  /// many programs that write files leave them.
  static void projectUncached(SmlWorkbook book) {
    for (final sheet in book.sheets) {
      for (final drawing in sheet.drawings) {
        final uri = drawing.sourceChartPartUri;
        final part = uri == null ? null : book.package?.getPart(uri);
        if (part == null || !drawing.visual.isChart) continue;
        final text = part.readText();
        if (text.contains('numCache')) continue;
        final document = XmlDocument.parse(text);
        if (!_fillCaches(book, sheet, document.root)) continue;
        final old = drawing.visual;
        drawing.visual =
            _projectChart(
                document.toXmlString(),
                name: old.title,
                width: old.width,
                height: old.height,
                themeColors: book.styles?.themeColors ?? const [],
                themeTextFamily: old.importedBarChart?.labelFamily,
              ).$1
              ..picture = old.picture
              ..offsetX = old.offsetX
              ..offsetY = old.offsetY;
      }
    }
  }

  /// Adds the values of the cells to the references in [node].
  static bool _fillCaches(
    SmlWorkbook book,
    SmlWorksheet owner,
    XmlElement? node,
  ) {
    if (node == null) return false;
    var filled = false;
    if (node.localName == 'numRef' || node.localName == 'strRef') {
      final numeric = node.localName == 'numRef';
      final name = numeric ? 'numCache' : 'strCache';
      final source = seriesRange(node.firstChild('f')?.text);
      final sheet = source?.sheet == null
          ? owner
          : book.sheetByName(source!.sheet!);
      if (source == null || sheet == null || node.firstChild(name) != null) {
        return false;
      }
      final range = source.range;
      final used = sheet.usedExtent();
      final last = SmlCellRef(
        math.min(range.maxCol, math.max(used.col, range.minCol)),
        math.min(range.maxRow, math.max(used.row, range.minRow)),
      );
      final cells = SmlRange(range.start, last);
      final count =
          (cells.maxCol - cells.minCol + 1) * (cells.maxRow - cells.minRow + 1);
      if (count > _maxChartCategories) return false;
      XmlElement element(String name) =>
          XmlElement(localName: name, prefix: node.prefix);
      final cache = element(name)
        ..addChild(element('ptCount')..setAttribute('val', '$count'));
      for (final (index, ref) in cells.cells.indexed) {
        final cell = sheet.cellOrNull(ref);
        final value = cell == null
            ? null
            : numeric
            // Some programs write their labels as numbers.
            ? cell.asNumber?.toString() ??
                  (node.parent?.localName == 'cat'
                      ? book.shownText(cell)
                      : null)
            : book.shownText(cell);
        if (value == null) continue;
        cache.addChild(
          element('pt')
            ..setAttribute('idx', '$index')
            ..addChild(element('v')..addText(value)),
        );
      }
      node.addChild(cache);
      return true;
    }
    for (final child in node.childElements.toList()) {
      filled = _fillCaches(book, owner, child) || filled;
    }
    return filled;
  }

  /// Puts the native chart [xml] on [sheet], with all of its series.
  static SmlDrawing addNativeChart(
    SmlWorkbook book,
    SmlWorksheet sheet,
    String xml, {
    required String name,
    required int col,
    required int row,
    double offsetX = 0,
    double offsetY = 0,
    double width = 360,
    double height = 180,
    SmlDrawingMarker? endMarker,
    String? twoCellEditAs,
  }) {
    final package = book.ensurePackage();
    final (visual, values, labels) = _projectChart(
      xml,
      name: name,
      width: width,
      height: height,
      themeColors: book.styles?.themeColors ?? const [],
    );
    final uri = _freeChartUri(package);
    package.createPart(uri, OfficeContentTypes.drawingChart, utf8.encode(xml));
    final drawing = SmlDrawing(
      visual: visual,
      col: col,
      row: row,
      offsetX: offsetX,
      offsetY: offsetY,
      sourceFromA1: values?.range.start.a1,
      sourceToA1: values?.range.end.a1,
      sourceSheetName: values?.sheet == sheet.name ? null : values?.sheet,
      labelsFromA1: labels?.range.start.a1,
      labelsToA1: labels?.range.end.a1,
      sourceChartPartUri: uri,
      importedEndMarker: endMarker,
      twoCellEditAs: twoCellEditAs,
    );
    SheetChartData.refreshDrawing(book, sheet, drawing);
    drawing.sourceChartState = chartState(drawing, sheet);
    sheet.drawings.add(drawing);
    return drawing;
  }

  /// Changes the native chart of [drawing] to look as the drawing does now, so
  /// that it keeps all of its series and what else is only known in the file, or
  /// gives it another [shape].
  /// Returns false where there is nothing to change, or no way to do it.
  static bool changeNativeChart(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlDrawing drawing, {
    SheetChartShape? shape,
  }) {
    final uri = drawing.sourceChartPartUri;
    final package = book.package;
    final part = uri == null ? null : package?.getPart(uri);
    if (part == null ||
        !drawing.visual.isChart ||
        shape == null &&
            drawing.sourceChartState == chartState(drawing, sheet)) {
      return false;
    }
    final native = XmlDocument.parse(part.readText());
    _fillCaches(book, sheet, native.root);
    final visual = drawing.visual;
    OfficeVisual project(String xml) =>
        _projectChart(
            xml,
            name: visual.title,
            width: visual.width,
            height: visual.height,
            themeColors: book.styles?.themeColors ?? const [],
            themeTextFamily: visual.importedBarChart?.labelFamily,
          ).$1
          ..picture = visual.picture
          ..offsetX = visual.offsetX
          ..offsetY = visual.offsetY;
    final before = native.toXmlString();
    final xml = SheetCharts.changed(
      before,
      project(before),
      visual,
      shape: shape,
    );
    if (xml == null) return false;
    final shared = book.sheets.any(
      (tab) => tab.drawings.any(
        (other) =>
            !identical(other, drawing) && other.sourceChartPartUri == uri,
      ),
    );
    if (shared) {
      drawing.sourceChartPartUri = _freeChartUri(package!);
      package.createPart(
        drawing.sourceChartPartUri!,
        OfficeContentTypes.drawingChart,
        utf8.encode(xml),
      );
    } else {
      part.writeText(xml);
    }
    visual.restoreFrom(project(xml));
    SheetChartData.refreshDrawing(book, sheet, drawing);
    drawing.sourceChartState = chartState(drawing, sheet);
    return true;
  }

  static String _freeChartUri(OpcPackage package) {
    var n = 1;
    String uri;
    do {
      uri = '/xl/charts/linkedChart${n++}.xml';
    } while (package.getPart(uri) != null);
    return uri;
  }

  /// Gives [copy], a drawing on the copied sheet [to], a native chart like that
  /// of [drawing] on [from].
  static void copyNativeChart(
    SmlWorkbook book,
    SmlWorksheet from,
    SmlDrawing drawing,
    SmlWorksheet to,
    SmlDrawing copy,
  ) {
    final uri = drawing.sourceChartPartUri;
    final package = book.package;
    if (uri == null ||
        package?.getPart(uri) == null ||
        drawing.sourceChartState != chartState(drawing, from)) {
      return;
    }
    copy.sourceChartPartUri = _copyChartPart(package!, uri, from, to);
    copy.sourceChartState = chartState(copy, to);
  }

  /// The chart of [drawing] as it would be saved: the native one with all of
  /// its series, unless the chart was changed since.
  static ({String xml, bool native}) chartXml(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlDrawing drawing,
  ) {
    final uri = drawing.sourceChartPartUri;
    final part = uri == null ? null : book.package?.getPart(uri);
    return part != null &&
            drawing.sourceChartState == chartState(drawing, sheet)
        ? (xml: part.readText(), native: true)
        : (xml: chartState(drawing, sheet, includeValues: true), native: false);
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
    final plot = chart?.firstChild('plotArea');
    final ring = plot?.firstChild('doughnutChart');
    final pie = plot?.firstChild('pieChart') ?? ring;
    visual.chart.ring = ring != null;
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
    final rings = ring?.childrenNamed('ser');
    if (rings == null || rings.length < 2) return;
    visual.importedRings = [
      for (final item in rings)
        ChartSeries(
          name:
              _cachePoints(
                _seriesCache(item.firstChild('tx')),
              ).values.firstOrNull ??
              '',
          points: [
            for (final (own, values) in [
              (
                _pointColors(item, themeColors),
                _cachePoints(_seriesCache(item.firstChild('val'))),
              ),
            ])
              for (final MapEntry(:key, :value) in values.entries)
                ChartPoint(
                  label: visual.points.elementAtOrNull(key)?.label ?? '',
                  value: double.tryParse(value) ?? 0,
                  x: key.toDouble(),
                  color: own[key] ?? colors[key % colors.length],
                ),
          ],
        ),
    ];
  }

  static const _maxChartCategories = SheetChartData.maxPoints;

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

  /// Whether each point of a single series in [group] has its own color.
  static bool variesColors(XmlElement? group) {
    final vary = group?.firstChild('varyColors');
    return vary != null &&
        !const {'0', 'false'}.contains(vary.getAttribute('val'));
  }

  static void _projectBarChart(
    String xml,
    OfficeVisual visual,
    List<String> themeColors,
    String? themeTextFamily, {
    bool onSlide = false,
  }) {
    final root = XmlDocument.parse(xml).root;
    final chart = root?.firstChild('chart');
    final plot = chart?.firstChild('plotArea');
    final columns = visual.kind == OfficeVisualKind.chartColumn;
    final stacks = visual.kind == OfficeVisualKind.chartLine
        ? plot?.firstChild('lineChart')
        : null;
    if (stacks != null &&
        !onSlide &&
        !const {
          'stacked',
          'percentStacked',
        }.contains(stacks.firstChild('grouping')?.getAttribute('val'))) {
      return;
    }
    final area = columns ? plot?.firstChild('areaChart') : null;
    final points = columns
        ? plot?.firstChild('scatterChart') ?? plot?.firstChild('bubbleChart')
        : null;
    final round = columns ? plot?.firstChild('radarChart') : null;
    final prices = columns ? plot?.firstChild('stockChart') : null;
    final bar =
        stacks ??
        plot?.firstChild('barChart') ??
        area ??
        points ??
        round ??
        prices;
    final around = bar != null && bar == round;
    final priced = bar != null && bar == prices;
    final areas = bar != null && bar == area;
    final scattered = bar != null && bar == points;
    final native = bar?.childrenNamed('ser');
    final over = columns
        ? plot?.firstChild('lineChart') ??
              (bar?.localName == 'barChart' ? prices : null)
        : null;
    if (native == null || native.isEmpty || native.length > 255) return;
    if (native.length < 2 &&
        over == null &&
        !areas &&
        !scattered &&
        !around &&
        !priced &&
        stacks == null) {
      _colorSingleSeries(bar!, native.single, visual, themeColors);
      if (!onSlide) return;
    }
    final grouping = bar?.firstChild('grouping')?.getAttribute('val');
    final stacking = switch (grouping) {
      // Columns have this one if they name none.
      'clustered' || 'standard' || null => ChartStacking.none,
      'stacked' => ChartStacking.stacked,
      'percentStacked' => ChartStacking.percent,
      _ => null,
    };
    if (stacking == null || grouping == null && !columns) return;
    Iterable<String?> axesOf(XmlElement? group) =>
        group?.childrenNamed('axId').map((axis) => axis.getAttribute('val')) ??
        const [];
    XmlElement? axis(List<String> kinds, Iterable<String?> ids) {
      final all = [
        for (final node in plot?.childElements ?? const <XmlElement>[])
          if (kinds.contains(node.localName)) node,
      ];
      return all.where((node) => ids.contains(_axisId(node))).firstOrNull ??
          all.firstOrNull;
    }

    final categoryAxis = scattered
        ? plot
              ?.childrenNamed('valAx')
              .where((node) => axesOf(bar).contains(_axisId(node)))
              .firstOrNull
        : axis(const ['catAx', 'dateAx'], axesOf(bar));
    final valueAxes = [
      for (final node in plot?.childrenNamed('valAx') ?? const <XmlElement>[])
        if (axesOf(bar).contains(_axisId(node))) node,
    ];
    // Both axes of points have values. The one below them is named first.
    final valueAxis = scattered
        ? valueAxes.elementAtOrNull(1)
        : axis(const ['valAx'], axesOf(bar));
    final pointAxis = scattered ? valueAxes.firstOrNull : null;
    final scaling = valueAxis?.firstChild('scaling');
    if (scaling?.firstChild('logBase') != null ||
        scaling?.firstChild('orientation')?.getAttribute('val') == 'maxMin') {
      return;
    }
    final labels = <int, String>{};
    final series = <ChartSeries>[];
    final looks = <ChartScatterSeries>[];
    final rounds = <ChartRadarSeries>[];
    final radarStyle = bar?.firstChild('radarStyle')?.getAttribute('val');
    final palette = themeColors.length >= 10
        ? themeColors.sublist(4, 10)
        : VisualPalette.fills;
    var count = 0;
    var budget = 65536;
    for (final (index, item) in native.indexed) {
      final cat = _seriesCache(item.firstChild('cat'));
      final val = _seriesCache(
        item.firstChild('val') ?? item.firstChild('yVal'),
      );
      final values = _cachePoints(val);
      final categories = _categoryTexts(item.firstChild('cat'), plot);
      final colors = _pointColors(item, themeColors);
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
      final marker = item.firstChild('marker');
      final stroke = item.firstChild('spPr')?.firstChild('ln');
      // A single series has the color of the next one at each point.
      final varied =
          native.length == 1 &&
          bar?.localName == 'barChart' &&
          over == null &&
          variesColors(bar) &&
          _fillColor(item.firstChild('spPr'), themeColors) == null;
      final color =
          (scattered || stacks != null || around && radarStyle != 'filled'
              ? _fillColor(marker?.firstChild('spPr'), themeColors) ??
                    _fillColor(stroke, themeColors)
              : null) ??
          _fillColor(item.firstChild('spPr'), themeColors) ??
          palette[index % palette.length];
      final width = int.tryParse(stroke?.getAttribute('w') ?? '');
      if (stacks != null) {
        final symbol = marker?.firstChild('symbol')?.getAttribute('val');
        final marked = stacks.firstChild('marker')?.getAttribute('val');
        rounds.add((
          line: stroke?.firstChild('noFill') != null
              ? 0
              : (width == null ? 2 : width / 12700).clamp(.25, 20).toDouble(),
          dots: symbol == null
              ? marked == '1' || marked == 'true'
              : symbol != 'none',
          smooth: _smooth(item),
        ));
      }
      if (around) {
        final symbol = marker?.firstChild('symbol')?.getAttribute('val');
        rounds.add((
          line: stroke?.firstChild('noFill') != null
              ? 0
              : (width == null ? 1.5 : width / 12700).clamp(.25, 20).toDouble(),
          dots: symbol == null ? radarStyle == 'marker' : symbol != 'none',
          smooth: false,
        ));
      }
      if (priced) rounds.add(_priceLook(item));
      if (scattered) {
        final bubble = bar.localName == 'bubbleChart';
        looks.add((
          x: _numbers(item.firstChild('xVal'), count),
          sizes: bubble
              ? _numbers(item.firstChild('bubbleSize'), count)
              : const [],
          line: bubble || stroke?.firstChild('noFill') != null
              ? 0
              : (width == null ? 1.5 : width / 12700).clamp(.25, 20).toDouble(),
          smooth: const {
            '1',
            'true',
          }.contains(item.firstChild('smooth')?.getAttribute('val')),
          dots:
              bubble ||
              marker?.firstChild('symbol')?.getAttribute('val') != 'none',
        ));
      }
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
                    color:
                        colors[entry.key] ??
                        (varied ? palette[entry.key % palette.length] : color),
                  ),
          ]),
        ),
      );
    }
    final hasValues = series.any((item) => item.points.isNotEmpty);
    final hasReferences = native.any(
      (item) =>
          seriesRange(
            (item.firstChild('val') ?? item.firstChild('yVal'))
                ?.firstChild('numRef')
                ?.firstChild('f')
                ?.text,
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
    final pointScale = pointAxis?.firstChild('scaling');
    final pointFormat = pointAxis?.firstChild('numFmt');
    visual.importedBarChart = OfficeBarChart(
      stackedLines: stacks == null ? null : List.unmodifiable(rounds),
      stock: priced ? _stock(prices!, rounds, themeColors) : null,
      radar: !around
          ? null
          : ChartRadar(
              series: List.unmodifiable(rounds),
              filled: radarStyle == 'filled',
              blanks: switch (chart
                  ?.firstChild('dispBlanksAs')
                  ?.getAttribute('val')) {
                'zero' => ChartBlanks.zero,
                'span' => ChartBlanks.span,
                _ => ChartBlanks.gap,
              },
            ),
      scatter: !scattered
          ? null
          : ChartScatter(
              element: bar.localName,
              series: List.unmodifiable(looks),
              minimum: finite(pointScale?.firstChild('min')),
              maximum: finite(pointScale?.firstChild('max')),
              unit: finite(pointAxis?.firstChild('majorUnit')),
              format:
                  (pointFormat?.getAttribute('sourceLinked') != '0'
                      ? _seriesCache(
                          native.first.firstChild('xVal'),
                        )?.firstChild('formatCode')?.text
                      : null) ??
                  pointFormat?.getAttribute('formatCode') ??
                  'General',
            ),
      categories: List.unmodifiable([
        // Categories without any names are counted.
        for (var i = 0; i < count; i++)
          labels[i] ??
              (scattered || native.any((item) => item.firstChild('cat') != null)
                  ? ''
                  : '${i + 1}'),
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
      axisFormat: stacking == ChartStacking.percent
          ? '0%'
          : (valueAxis?.firstChild('numFmt')?.getAttribute('sourceLinked') !=
                        '0'
                    ? _seriesCache(
                        native.first.firstChild('val') ??
                            native.first.firstChild('yVal'),
                      )?.firstChild('formatCode')?.text
                    : null) ??
                valueAxis?.firstChild('numFmt')?.getAttribute('formatCode') ??
                '#,##0.###',
      stacking: stacking,
      areas: areas,
      betweenCategories:
          valueAxis?.firstChild('crossBetween')?.getAttribute('val') ==
          'between',
      linesOnSecondAxis:
          over != null && axis(const ['valAx'], axesOf(over)) != valueAxis,
      locale:
          root?.firstChild('lang')?.getAttribute('val')?.replaceAll('-', '_') ??
          'en_US',
      minimum: finite(scaling?.firstChild('min')),
      maximum: finite(scaling?.firstChild('max')),
      majorUnit: finite(valueAxis?.firstChild('majorUnit')),
    );
    if (!columns && !onSlide) return;
    final showTitle = visual.chart.showTitle;
    final title = visual.title;
    if (over != null) _projectLineChart(xml, visual, title, themeColors);
    visual
      ..title = title
      ..chart.showTitle = showTitle
      ..chart.categoryTitle = _titleText(categoryAxis?.firstChild('title'))
      ..chart.valueTitle = _titleText(valueAxis?.firstChild('title'));
  }

  static String? _axisId(XmlElement axis) =>
      axis.firstChild('axId')?.getAttribute('val');

  static String _titleText(XmlElement? title) {
    final text = title?.firstChild('tx');
    final cached = text?.firstChild('strRef')?.firstChild('strCache');
    return (text?.firstChild('rich')?.text ??
            cached?.firstChild('pt')?.firstChild('v')?.text ??
            '')
        .trim();
  }

  /// The color that [properties] fill something with, if they have one.
  static String? _fillColor(XmlElement? properties, List<String> themeColors) {
    final fill = properties?.firstChild('solidFill');
    final rgb = fill?.firstChild('srgbClr')?.getAttribute('val');
    if (rgb != null && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(rgb)) {
      return rgb.toUpperCase();
    }
    final scheme = fill?.firstChild('schemeClr')?.getAttribute('val');
    final accent = scheme != null && scheme.startsWith('accent')
        ? int.tryParse(scheme.substring(6))
        : null;
    if (accent == null || accent < 1 || accent > 6) return null;
    return themeColors.length >= 10
        ? themeColors[accent + 3]
        : VisualPalette.fills[accent - 1];
  }

  /// The points of [series] with a color of their own.
  static Map<int, String> _pointColors(
    XmlElement series,
    List<String> themeColors,
  ) => {
    for (final point in series.childrenNamed('dPt'))
      int.tryParse(point.firstChild('idx')?.getAttribute('val') ?? '') ?? -1:
          ?_fillColor(point.firstChild('spPr'), themeColors),
  };

  /// Gives the bars of the only [series] the color that it has in the file.
  static void _colorSingleSeries(
    XmlElement group,
    XmlElement series,
    OfficeVisual visual,
    List<String> themeColors,
  ) {
    final own = _pointColors(series, themeColors);
    final color = _fillColor(series.firstChild('spPr'), themeColors);
    final vary = group.firstChild('varyColors')?.getAttribute('val');
    if (color == null && vary != '0' && vary != 'false' && own.isEmpty) return;
    final palette = themeColors.length >= 10
        ? themeColors.sublist(4, 10)
        : VisualPalette.fills;
    for (var i = 0; i < visual.points.length; i++) {
      visual.points[i] = visual.points[i].copyWith(
        color: own[i] ?? color ?? palette.first,
      );
    }
  }

  /// Whether the line of the series [item] is a curve. Excel smooths one with
  /// no setting of its own, even when the chart-level flag is off.
  static bool _smooth(XmlElement item) => !const {
    '0',
    'false',
  }.contains(item.firstChild('smooth')?.getAttribute('val'));

  /// How the series [item] of a chart of prices is drawn.
  static ChartRadarSeries _priceLook(XmlElement item) {
    final stroke = item.firstChild('spPr')?.firstChild('ln');
    final width = int.tryParse(stroke?.getAttribute('w') ?? '');
    final symbol = item
        .firstChild('marker')
        ?.firstChild('symbol')
        ?.getAttribute('val');
    return (
      line: stroke?.firstChild('solidFill') == null
          ? 0
          : (width == null ? 1.5 : width / 12700).clamp(.25, 20).toDouble(),
      dots: symbol != null && symbol != 'none',
      smooth: false,
    );
  }

  /// The lines and boxes of the native chart [prices].
  static ChartStock _stock(
    XmlElement prices,
    List<ChartRadarSeries> series,
    List<String> themeColors,
  ) {
    final boxes = prices.firstChild('upDownBars');
    String? color(String name, String standard) => boxes == null
        ? null
        : _fillColor(boxes.firstChild(name)?.firstChild('spPr'), themeColors) ??
              standard;
    final gap = double.tryParse(
      boxes?.firstChild('gapWidth')?.getAttribute('val') ?? '',
    );
    return ChartStock(
      series: List.unmodifiable(series),
      range: prices.firstChild('hiLowLines') != null,
      rising: color('upBars', 'FFFFFF'),
      falling: color('downBars', '404040'),
      gapWidth: (gap != null && gap.isFinite ? gap : 150).clamp(0, 500) / 100,
    );
  }

  static void _projectLineChart(
    String xml,
    OfficeVisual visual,
    String name,
    List<String> themeColors,
  ) {
    final chart = XmlDocument.parse(xml).root?.firstChild('chart');
    final plot = chart?.firstChild('plotArea');
    // Prices can lie over the columns of their volumes, as lines do.
    final line =
        plot?.firstChild('lineChart') ??
        (visual.importedBarChart == null
            ? null
            : plot?.firstChild('stockChart'));
    final looks = <ChartRadarSeries>[];
    if (chart == null || plot == null || line == null) return;
    final grouping = line.firstChild('grouping')?.getAttribute('val');
    final stacking = switch (grouping) {
      'stacked' => ChartStacking.stacked,
      'percentStacked' => ChartStacking.percent,
      null || 'standard' => ChartStacking.none,
      _ => null,
    };
    // Stacked lines with nothing below them are read as the columns are.
    if (stacking == null ||
        stacking != ChartStacking.none && visual.importedBarChart == null) {
      return;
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
      final valueCache = _seriesCache(item.firstChild('val'));
      final categories = _categoryTexts(item.firstChild('cat'), plot);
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
      final place =
          int.tryParse(item.firstChild('idx')?.getAttribute('val') ?? '') ??
          series.length;
      final color =
          _fillColor(stroke, themeColors) ??
          (themeColors.length >= 10
              ? themeColors[4 + place.abs() % 6]
              : VisualPalette.fills[series.length %
                    VisualPalette.fills.length]);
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
      // Its cells can still get numbers.
      if (samples.isEmpty &&
          seriesRange(
                item
                    .firstChild('val')
                    ?.firstChild('numRef')
                    ?.firstChild('f')
                    ?.text,
              ) ==
              null) {
        continue;
      }
      nativeSeriesIndices.add(nativeIndex);
      looks.add(_priceLook(item));
      smoothSeries.add(_smooth(item));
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
    final own = [
      for (final node in line.childrenNamed('axId')) node.getAttribute('val'),
    ];
    final axis =
        plot
            .childrenNamed('valAx')
            .where((node) => own.contains(_axisId(node)))
            .firstOrNull ??
        plot.firstChild('valAx');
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

    final title = _titleText(chart.firstChild('title'));
    visual.title = title.isEmpty ? name : title;
    visual.chart
      ..showTitle = chart.firstChild('title') != null
      ..categoryTitle = _titleText(categoryAxis?.firstChild('title'))
      ..categoryTitleOverlay = _titleOverlay(categoryAxis?.firstChild('title'))
      ..valueTitle = _titleText(axis?.firstChild('title'))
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
        stacking: stacking,
        stock: line.localName == 'stockChart'
            ? _stock(line, looks, themeColors)
            : null,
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
    _KeptAnchors? groups,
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
      OfficeVisualKind.chartPie when visual.chart.ring => DrawingmlCharts.donut(
        title: title,
        series: points,
        rtl: rtl,
        holeSize: visual.chart.holeSize,
        display: visual.chart,
      ),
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
  static SmlChartCells? seriesRange(String? formula) {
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
      // Whole columns or rows.
      if (RegExp(r'^([A-Z]{1,3}):([A-Z]{1,3})$').firstMatch(a1)
          case final all?) {
        return (
          sheet: sheet,
          range: SmlRange.parse(
            '${all[1]}1:${all[2]}${SmlWorksheet.excelRowCount}',
          ),
        );
      }
      if (RegExp(r'^([0-9]{1,7}):([0-9]{1,7})$').firstMatch(a1)
          case final all?) {
        return (sheet: sheet, range: SmlRange.parse('A${all[1]}:XFD${all[2]}'));
      }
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
  static String mimeOf(Uint8List bytes) =>
      OfficeMedia.of(bytes)?.mime ?? 'image/png';

  /// extensionOf API.
  static String extensionOf(String mime) => OfficeMedia.partExtension(mime);
}
