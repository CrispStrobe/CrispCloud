import 'dart:convert';

import '../../builders/drawingml_charts.dart';
import '../../builders/office_markup.dart';
import '../../opc/content_types.dart';
import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../slide/shapes/drawingml.dart' show resolveDrawingmlColor;
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import 'sheet_charts.dart';
import 'sheet_drawing_io.dart';

/// The charts of documents and slides, which have their numbers in themselves.
/// They keep all that is in the file, also when they are changed here.
abstract final class NativeCharts {
  /// The chart in the part [uri] of [package].
  static OfficeVisual read(
    OpcPackage package,
    String uri, {
    required String name,
    required double width,
    required double height,
    List<String> themeColors = const [],
    String? themeTextFamily,
  }) => fromXml(
    package.getPart(uri)!.readText(),
    uri: uri,
    name: name,
    width: width,
    height: height,
    themeColors: themeColors,
    themeTextFamily: themeTextFamily,
  );

  /// The chart [xml], which is in the part [uri] if it has one.
  static OfficeVisual fromXml(
    String xml, {
    required String name,
    required double width,
    required double height,
    String uri = '',
    List<String> themeColors = const [],
    String? themeTextFamily,
  }) {
    final visual = _project(
      xml,
      name: name,
      width: width,
      height: height,
      colors: themeColors,
      family: themeTextFamily,
    );
    if (!visual.isChart) return visual;
    return visual
      ..source = OfficeChartSource(
        uri: uri,
        xml: xml,
        look: visual.copy(),
        colors: themeColors,
        family: themeTextFamily,
      );
  }

  static OfficeVisual _project(
    String xml, {
    required String name,
    required double width,
    required double height,
    required List<String> colors,
    required String? family,
  }) => SheetDrawingIo.projectSlideChart(
    SheetDrawingIo.withInheritedLooks(xml),
    name: name,
    width: width,
    height: height,
    themeColors: colors,
    themeTextFamily: family,
  );

  /// The accents of the [theme] part and the ground colors before them.
  static List<String> themeColors(String? theme) {
    final scheme = theme == null
        ? null
        : XmlDocument.parse(
            theme,
          ).root?.firstChild('themeElements')?.firstChild('clrScheme');
    final colors = [
      for (final name in const [
        ...['lt1', 'dk1', 'lt2', 'dk2', 'accent1', 'accent2'],
        ...['accent3', 'accent4', 'accent5', 'accent6'],
      ])
        if (scheme?.firstChild(name)?.childElements.firstOrNull
            case final color?)
          (color.getAttribute('lastClr') ?? color.getAttribute('val') ?? '')
              .toUpperCase(),
    ];
    return colors.length == 10 ? colors : const [];
  }

  /// Whether the file says that the chart of [visual] has no line around it.
  static bool isFrameless(OfficeVisual visual) =>
      visual.source != null &&
      XmlDocument.parse(
            visual.source!.xml,
          ).root?.firstChild('spPr')?.firstChild('ln')?.firstChild('noFill') !=
          null;

  /// Whether the chart explicitly leaves its background transparent.
  static bool hasTransparentBackground(OfficeVisual visual) {
    final source = visual.source;
    if (source == null) return false;
    return XmlDocument.parse(
          source.xml,
        ).root?.firstChild('spPr')?.firstChild('noFill') !=
        null;
  }

  /// Whether dark letters can be read on [color].
  static bool isLight(String color) {
    final rgb = int.tryParse(color, radix: 16);
    if (rgb == null) return false;
    return (rgb >> 16 & 255) * .3 + (rgb >> 8 & 255) * .59 + (rgb & 255) * .11 >
        150;
  }

  static Map<String, String> _schemeOf(List<String> colors) => {
    if (colors.length == 10)
      for (final (index, names) in [
        ['bg1', 'lt1'],
        ['tx1', 'dk1'],
        ['bg2', 'lt2'],
        ['tx2', 'dk2'],
        for (var i = 1; i <= 6; i++) ['accent\$i'],
      ].indexed)
        for (final name in names) name: colors[index],
  };

  static String? _colorOf(XmlElement color, Map<String, String> scheme) {
    final node = color.copy()
      ..setAttribute('a', OfficeNamespaces.a, prefix: 'xmlns');
    final reader = XmlPullReader(
      (XmlDocument()..root = node).toXmlString(declaration: false),
    );
    while (reader.next()) {
      if (reader.eventType == XmlEventType.startElement) {
        return resolveDrawingmlColor(reader, scheme);
      }
    }
    return null;
  }

  /// The color that the file gives the letters of the chart of [visual]: of
  /// all, or else of its axes or its legend.
  static String? inkOf(OfficeVisual visual) {
    final source = visual.source;
    final root = source == null ? null : XmlDocument.parse(source.xml).root;
    final chart = root?.firstChild('chart');
    if (source == null || root == null || chart == null) return null;
    final scheme = _schemeOf(source.colors);
    for (final node in [
      root,
      for (final axis
          in chart.firstChild('plotArea')?.childElements ??
              const <XmlElement>[])
        if (axis.localName.endsWith('Ax')) axis,
      ?chart.firstChild('legend'),
    ]) {
      final color = node
          .firstChild('txPr')
          ?.firstChild('p')
          ?.firstChild('pPr')
          ?.firstChild('defRPr')
          ?.firstChild('solidFill')
          ?.childElements
          .firstOrNull;
      if (color == null) continue;
      if (_colorOf(color, scheme) case final ink?) return ink;
    }
    return null;
  }

  /// The chart of [visual] for files without the theme of this one.
  static ({String xml, bool native}) portable(
    OfficeVisual visual, {
    bool? rtl,
  }) {
    final chart = chartXml(visual, rtl: rtl);
    if (!chart.native) return chart;
    final document = XmlDocument.parse(chart.xml);
    if (document.root case final root?) _fixColors(root, visual.source!.colors);
    return (xml: document.toXmlString(), native: true);
  }

  /// Writes the colors out that the chart [root] has from a theme with
  /// [colors], as the file that it goes to can have another theme or none.
  static void _fixColors(XmlElement root, List<String> colors) {
    if (colors.length != 10) return;
    const a = OfficeNamespaces.a;
    final scheme = _schemeOf(colors);
    void fix(XmlElement node) {
      if (node.localName == 'schemeClr') {
        final color = _colorOf(node, scheme);
        if (color != null) {
          node
            ..localName = 'srgbClr'
            ..setAttribute('val', color)
            ..children.removeWhere(
              (child) =>
                  child is XmlElement &&
                  const {
                    ...{'lumMod', 'lumOff', 'shade', 'tint'},
                  }.contains(child.localName),
            );
        }
      }
      node.childElements.forEach(fix);
    }

    fix(root);
    root.setAttribute('a', a, prefix: 'xmlns');
    XmlElement fill(XmlElement near, int index, {double? line}) {
      final color = colors[4 + index % 6];
      final solid = '<a:solidFill><a:srgbClr val="$color"/></a:solidFill>';
      return XmlDocument.parse(
        '<spPr xmlns:a="$a">'
        '${line == null ? solid : '<a:ln w="${(line * 12700).round()}">$solid</a:ln>'}'
        '</spPr>',
      ).root!.copy()..prefix = near.prefix;
    }

    final plot = root.firstChild('chart')?.firstChild('plotArea');
    var place = 0;
    for (final group in plot?.childElements ?? const <XmlElement>[]) {
      final all = group.childrenNamed('ser');
      final round =
          group.localName.startsWith(RegExp('pie|dough|ofPie')) ||
          group.localName == 'barChart' &&
              all.length == 1 &&
              all.first.firstChild('spPr') == null &&
              SheetDrawingIo.variesColors(group);
      final lines = group.localName.startsWith(RegExp('line|scatter|radar'));
      for (final series in all) {
        final index =
            int.tryParse(series.firstChild('idx')?.getAttribute('val') ?? '') ??
            place;
        place++;
        if (round) {
          // Points with a look of their own stay as they are.
          if (series.firstChild('dPt') != null) continue;
          final values = series.firstChild('val')?.childElements.firstOrNull;
          final cache = values?.firstChild('numCache') ?? values;
          final points = [
            for (final point
                in cache?.childrenNamed('pt') ?? const <XmlElement>[])
              int.tryParse(point.getAttribute('idx') ?? '') ?? 0,
          ];
          for (final point in points.reversed) {
            final node = _element(series, 'dPt')
              ..addChild(_element(series, 'idx', '$point'))
              ..addChild(fill(series, point));
            final before = series.children.lastIndexWhere(
              (child) =>
                  child is XmlElement &&
                  const {
                    ...{'idx', 'order', 'tx', 'spPr', 'explosion'},
                    'invertIfNegative',
                  }.contains(child.localName),
            );
            series.children.insert(before + 1, node..parent = series);
          }
        } else if (series.firstChild('spPr') == null) {
          _put(series, fill(series, index, line: lines ? 2.25 : null), const {
            ...{'idx', 'order', 'tx'},
          });
        }
      }
    }
  }

  /// What can be changed in a chart, as one text.
  static String signatureOf(OfficeVisual visual) {
    final look = visual.chart;
    return [
      visual.kind.name,
      jsonEncode(visual.title),
      for (final point in visual.points)
        '${jsonEncode(point.label)} ${point.value} ${point.color}',
      look.showTitle,
      look.showLegend,
      look.legendPos.name,
      look.showAxes,
      look.showGridlines,
      look.showDataLabels,
      look.showPercent,
      look.ring,
      look.gapWidth,
      look.firstSliceAng,
      look.holeSize,
    ].join('|');
  }

  /// The native chart of [visual] as it is now, or null if it has none or was
  /// changed to something that cannot be done in it.
  static String? xmlOf(OfficeVisual visual) {
    final source = visual.source;
    if (source == null || !visual.isChart) return null;
    if (signatureOf(source.look) == signatureOf(visual)) return source.xml;
    final document = XmlDocument.parse(source.xml);
    final plot = document.root?.firstChild('chart')?.firstChild('plotArea');
    final groups = [
      for (final node in plot?.childElements ?? const <XmlElement>[])
        if (node.childrenNamed('ser').isNotEmpty) node,
    ];
    if (groups.isEmpty) return null;
    final before = source.look.copy();
    _changePoints(groups.first.firstChild('ser')!, before.points, visual);
    before.points = visual.points;
    void set(String name, int old, int value) {
      if (old == value) return;
      for (final group in groups) {
        final suits = switch (name) {
          'gapWidth' => group.localName.startsWith('bar'),
          'holeSize' => group.localName == 'doughnutChart',
          _ => group.localName.startsWith(RegExp('pie|dough')),
        };
        if (suits) {
          _put(group, _element(group, name, '$value'), const {
            ...{'barDir', 'grouping', 'varyColors', 'ser', 'dLbls'},
            'firstSliceAng',
          });
        }
      }
    }

    set('gapWidth', before.chart.gapWidth, visual.chart.gapWidth);
    set(
      'firstSliceAng',
      before.chart.firstSliceAng,
      visual.chart.firstSliceAng,
    );
    set('holeSize', before.chart.holeSize, visual.chart.holeSize);
    return SheetCharts.changed(document.toXmlString(), before, visual);
  }

  /// The chart of [visual] as it is saved: the native one with all of its
  /// series, or one of its own points.
  static ({String xml, bool native}) chartXml(
    OfficeVisual visual, {
    bool? rtl,
  }) => switch (xmlOf(visual)) {
    final xml? => (xml: xml, native: true),
    _ => (xml: _simple(visual, rtl: rtl ?? visual.chart.rtl), native: false),
  };

  static String _simple(OfficeVisual visual, {required bool rtl}) {
    final String title = visual.title.isEmpty ? 'Chart' : visual.title;
    final List<ChartPoint> points = visual.points.isEmpty
        ? OfficeVisual.sampleSeries()
        : visual.points;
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

  static XmlElement _element(XmlElement near, String name, [String? value]) {
    final node = XmlElement(
      localName: name,
      prefix: near.prefix,
      namespaceUri: near.namespaceUri,
    );
    if (value != null) node.setAttribute('val', value);
    return node;
  }

  /// Puts [node] after the last of the children named in [after], in place of
  /// one of its name.
  static void _put(XmlElement parent, XmlElement node, Set<String> after) {
    parent.children.removeWhere(
      (child) => child is XmlElement && child.localName == node.localName,
    );
    final place = parent.children.lastIndexWhere(
      (child) => child is XmlElement && after.contains(child.localName),
    );
    parent.children.insert(place + 1, node..parent = parent);
  }

  /// Gives [series] the points of [visual] where these differ from [before].
  static void _changePoints(
    XmlElement series,
    List<ChartPoint> before,
    OfficeVisual visual,
  ) {
    final points = visual.points;
    final longer = points.length != before.length;
    bool differ(Object? Function(ChartPoint point) of) =>
        longer ||
        points.indexed.any((point) => of(point.$2) != of(before[point.$1]));

    void cache(XmlElement? region, List<String> texts) {
      final source = region?.childElements.firstOrNull;
      if (region == null || source == null) return;
      final cache =
          source.firstChild('numCache') ??
          source.firstChild('strCache') ??
          (const {'numLit', 'strLit'}.contains(source.localName)
              ? source
              : null);
      if (cache == null) return;
      // Words among numbers need a cache of texts.
      if (cache.localName.startsWith('num') &&
          texts.any((text) => double.tryParse(text) == null)) {
        source.localName = source.localName.replaceFirst('num', 'str');
        cache.localName = cache.localName.replaceFirst('num', 'str');
        cache.children.removeWhere(
          (node) => node is XmlElement && node.localName == 'formatCode',
        );
      }
      cache.children.removeWhere(
        (node) =>
            node is XmlElement &&
            const {'pt', 'ptCount'}.contains(node.localName),
      );
      cache.addChild(_element(cache, 'ptCount', '${texts.length}'));
      for (final (index, text) in texts.indexed) {
        cache.addChild(
          _element(cache, 'pt')
            ..setAttribute('idx', '$index')
            ..addChild(_element(cache, 'v')..addText(text)),
        );
      }
    }

    if (differ((point) => point.label)) {
      cache(series.firstChild('cat'), [
        for (final point in points) point.label,
      ]);
    }
    if (differ((point) => point.value)) {
      cache(series.firstChild('val'), [
        for (final point in points) '${point.value}',
      ]);
    }
    if (!differ((point) => point.color)) return;
    for (final (index, point) in points.indexed) {
      if (before.elementAtOrNull(index)?.color == point.color) continue;
      XmlElement? own;
      for (final node in series.childrenNamed('dPt')) {
        if (node.firstChild('idx')?.getAttribute('val') == '$index') own = node;
      }
      if (own == null) {
        own = _element(series, 'dPt')
          ..addChild(_element(series, 'idx', '$index'));
        final place = series.children.lastIndexWhere(
          (node) =>
              node is XmlElement &&
              const {
                ...{'idx', 'order', 'tx', 'spPr', 'invertIfNegative'},
                ...{'marker', 'pictureOptions', 'explosion'},
              }.contains(node.localName),
        );
        // Those that are there come in the order of their numbers.
        final last = series.children.lastIndexWhere(
          (node) =>
              node is XmlElement &&
              node.localName == 'dPt' &&
              (int.tryParse(
                        node.firstChild('idx')?.getAttribute('val') ?? '',
                      ) ??
                      0) <
                  index,
        );
        series.children.insert(
          (last < 0 ? place : last) + 1,
          own..parent = series,
        );
      }
      final document = XmlDocument.parse(
        '<spPr xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
        '<a:solidFill><a:srgbClr val="${point.color}"/></a:solidFill></spPr>',
      );
      _put(own, document.root!.copy()..prefix = series.prefix, const {
        ...{'idx', 'invertIfNegative', 'marker', 'bubble3D', 'explosion'},
      });
    }
  }

  /// Shows [visual] after a change as its native chart is then, or as the
  /// simple chart that will be saved if it cannot follow.
  static void refresh(OfficeVisual visual) {
    final source = visual.source;
    if (source == null) return;
    final xml = xmlOf(visual);
    if (xml == null) {
      visual
        ..importedBarChart = null
        ..importedLineChart = null
        ..importedRings = null;
      return;
    }
    final shown = _project(
      xml,
      name: visual.title,
      width: visual.width,
      height: visual.height,
      colors: source.colors,
      family: source.family,
    );
    visual
      ..importedBarChart = shown.importedBarChart
      ..importedLineChart = shown.importedLineChart
      ..importedRings = shown.importedRings;
  }

  /// Puts the native chart [xml] of [visual] into [package] and tells its
  /// part. Parts that are there are left alone, as others can show them, too.
  static String store(
    OpcPackage package,
    OfficeVisual visual,
    String xml, {
    required String folder,
  }) {
    final source = visual.source!;
    final old = source.uri.isEmpty ? null : package.getPart(source.uri);
    final here = old != null && old.readText() == source.xml;
    if (here && xml == source.xml) return source.uri;
    var text = xml;
    if (!here) {
      // The workbook with the numbers stays in the other file.
      final document = XmlDocument.parse(xml);
      document.root?.children.removeWhere(
        (node) =>
            node is XmlElement &&
            const {'externalData', 'userShapes'}.contains(node.localName),
      );
      if (document.root case final root?) _fixColors(root, source.colors);
      text = document.toXmlString();
    }
    for (var number = 1; ; number++) {
      final uri = '$folder/chart$number.xml';
      final part = package.getPart(uri);
      if (part != null) {
        if (part.readText() == text) return uri;
        continue;
      }
      package.createPart(
        uri,
        OfficeContentTypes.drawingChart,
        utf8.encode(text),
      );
      if (here) {
        final from = package.relationshipsFor(source.uri);
        final to = package.relationshipsFor(uri);
        for (final link in from.items) {
          to.add(
            id: link.id,
            type: link.type,
            target: link.targetMode == RelationshipTargetMode.internal
                ? OpcUris.relativize(uri, from.resolve(link))
                : link.target,
            targetMode: link.targetMode,
          );
        }
      }
      return uri;
    }
  }
}
