import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

String _series(int index, String name, List<num> values) =>
    '<c:ser><c:idx val="$index"/><c:order val="$index"/>'
    '<c:tx><c:v>$name</c:v></c:tx>'
    '<c:cat><c:strLit><c:ptCount val="2"/><c:pt idx="0"><c:v>North</c:v></c:pt>'
    '<c:pt idx="1"><c:v>South</c:v></c:pt></c:strLit></c:cat>'
    '<c:val><c:numLit><c:ptCount val="${values.length}"/>'
    '${[for (final (i, value) in values.indexed) '<c:pt idx="$i"><c:v>$value</c:v></c:pt>'].join()}'
    '</c:numLit></c:val></c:ser>';

String _chart(String kind, List<String> series, {String more = ''}) =>
    '<c:chartSpace xmlns:c="${OfficeNamespaces.c}" '
    'xmlns:a="${OfficeNamespaces.a}"><c:chart>'
    '<c:autoTitleDeleted val="0"/><c:plotArea><c:$kind>$more'
    '${series.join()}<c:axId val="1"/><c:axId val="2"/></c:$kind>'
    '${kind == 'pieChart' ? '' : '<c:catAx><c:axId val="1"/></c:catAx><c:valAx><c:axId val="2"/></c:valAx>'}'
    '</c:plotArea><c:legend/></c:chart>'
    '<c:txPr><a:bodyPr/><a:p><a:pPr><a:defRPr sz="1800"/></a:pPr></a:p></c:txPr>'
    '</c:chartSpace>';

PmlShape _opened(
  String xml, {
  String background = 'E6F0FF',
  bool pictureBackground = false,
}) {
  final package = OpcPackage.openBytes(
    SlideSerializer().writeBytes(
      PmlPresentation(
        slides: [
          PmlSlide(
            id: 256,
            background: background,
            shapes: [
              PmlShape(
                id: 2,
                name: 'Chart',
                transform: const PmlTransform(cx: 3810000, cy: 2540000),
                visual: OfficeVisual(
                  kind: OfficeVisualKind.chartColumn,
                  points: [ChartPoint(label: 'A', value: 1)],
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  final part = package.parts.firstWhere(
    (part) => part.uri.startsWith('/ppt/charts/'),
  );
  package.getPart(part.uri)!.writeText(xml);
  if (pictureBackground) {
    const slideUri = '/ppt/slides/slide1.xml';
    package.createPart(
      '/ppt/media/background.png',
      'image/png',
      PngBytes.rgb(width: 1, height: 1, plot: (_, _, rgb) => rgb[1] = 220),
    );
    package
        .relationshipsFor(slideUri)
        .add(
          id: 'rId99',
          type: RelationshipTypes.image,
          target: '../media/background.png',
        );
    final slide = package.getPart(slideUri)!;
    slide.writeText(
      slide.readText().replaceFirst(
        RegExp(r'<p:bg>.*?</p:bg>', dotAll: true),
        '<p:bg><p:bgPr><a:blipFill><a:blip r:embed="rId99"/>'
        '<a:stretch><a:fillRect/></a:stretch></a:blipFill></p:bgPr></p:bg>',
      ),
    );
  }
  final slide = SlideDeserializer().readBytes(package.save()).slides.single;
  if (pictureBackground) expect(slide.backgroundPicture, isNotNull);
  return slide.shapes.single;
}

void main() {
  test('charts of slides have all series and the letters of the chart', () {
    for (final kind in ['barChart', 'lineChart']) {
      final visual = _opened(
        _chart(kind, [
          _series(0, 'Old', [1, 2]),
          _series(1, 'New', [3, 4]),
        ], more: '<c:grouping val="standard"/>'),
      ).visual!;
      final chart = visual.importedBarChart!;
      expect(chart.series.map((series) => series.name), ['Old', 'New']);
      expect(chart.categories, ['North', 'South']);
      expect(chart.valueLabelSize, 18);
      expect(visual.chart.legendSize, 18);
      expect(visual.chart.legendPos, ChartLegendPos.right);
      expect(visual.chart.showTitle, isFalse, reason: kind);
      // Charts lie on the slide, without a frame.
      expect(visual.chart.ground, 'E6F0FF');
    }
  });

  test('a chart of one series has its name as the title', () {
    final visual = _opened(
      _chart('pieChart', [
        _series(0, 'Share', [1, 2]),
      ]),
    ).visual!;
    expect(visual.title, 'Share');
    expect(visual.chart.showTitle, isTrue);
    expect(visual.chart.titleSize, closeTo(21.6, .01));
  });

  test('letters of charts can be read on dark and on light slides', () {
    final xml = _chart('barChart', [
      _series(0, 'Share', [1, 2]),
    ]);
    ({String? ground, String? ink}) look(String xml, String background) {
      final chart = _opened(xml, background: background).visual!.chart;
      return (ground: chart.ground, ink: chart.ink);
    }

    // The theme has dark letters, which are for light slides.
    expect(look(xml, '102030'), (ground: '102030', ink: 'FFFFFF'));
    expect(look(xml, 'E6F0FF').ground, 'E6F0FF');
    String colored(String color) => xml.replaceFirst(
      '<a:defRPr sz="1800"/>',
      '<a:defRPr sz="1800"><a:solidFill>$color</a:solidFill></a:defRPr>',
    );
    expect(look(colored('<a:srgbClr val="FFEE99"/>'), '102030').ink, 'FFEE99');
    expect(
      look(
        colored('<a:schemeClr val="bg1"><a:lumMod val="85000"/></a:schemeClr>'),
        '102030',
      ).ink,
      'D9D9D9',
    );
    expect(look(colored('<a:srgbClr val="800000"/>'), 'E6F0FF').ink, '800000');
  });

  test('PDF and ODP files have the light letters of dark slides', () {
    final shape = _opened(
      _chart('barChart', [
        _series(0, 'Share', [1, 2]),
      ]),
      background: '102030',
    );
    final colors = <String>{};
    OfficePdfVisuals.paint(
      PdfCanvas(400, 400),
      0,
      0,
      300,
      200,
      shape.visual!,
      [],
      drawText: (_, _, _, _, color) => colors.add(color),
    );
    expect(colors, {'FFFFFF'});
    final zip = ZipReader.fromBytes(
      OdpPresentationWriter.writeBytes(
        PmlPresentation(
          slides: [
            PmlSlide(id: 256, background: '102030', shapes: [shape]),
          ],
        ),
      ),
    );
    final chart = String.fromCharCodes(zip.read('Object 1/content.xml'));
    expect(chart, contains('fo:color="#ffffff"'));
    expect(chart, isNot(contains('#d9d9d9')));
  });

  test('an explicit no-fill chart leaves the slide picture visible', () {
    final xml = _chart('barChart', [
      _series(0, 'Share', [1, 2]),
    ]);
    final transparent = xml.replaceFirst(
      '</c:chartSpace>',
      '<c:spPr><a:noFill/></c:spPr></c:chartSpace>',
    );
    final visual = _opened(transparent, pictureBackground: true).visual!;
    final fills = <String>{};
    final canvas = PdfCanvas(400, 400);
    OfficePdfVisuals.paint(
      canvas,
      0,
      0,
      300,
      200,
      visual,
      [],
      drawText: (_, _, _, _, color) => fills.add(color),
    );
    expect(visual.chart.ground, isNotNull);
    expect(fills, {'000000'});
    expect(
      String.fromCharCodes(canvas.toStream()),
      isNot(contains('0 0 300 200 re\nf')),
    );
    expect(_opened(xml, pictureBackground: true).visual!.chart.ground, isNull);
  });

  test('a frameless doughnut clips its slices around the transparent hole', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.chartPie,
      chart: ChartDisplay(ring: true, ground: 'E6F0FF', showLegend: false),
      points: [ChartPoint(label: 'Share', value: 1)],
    );
    String paint() {
      final canvas = PdfCanvas(400, 400);
      OfficePdfVisuals.paint(
        canvas,
        0,
        0,
        300,
        200,
        visual,
        [],
        drawText: (_, _, _, _, _) {},
      );
      return String.fromCharCodes(canvas.toStream());
    }

    expect(paint(), contains('W* n\n'));
    visual.chart.ground = null;
    expect(paint(), isNot(contains('W* n\n')));
  });

  test('a chart with one series looks like those with more', () {
    final plain = _opened(
      _chart('barChart', [
        _series(0, 'Share', [1, 2]),
      ]),
    ).visual!;
    final series = plain.importedBarChart!.series.single;
    expect(series.points.map((point) => point.color).toSet(), {series.color});
    final varied = _opened(
      _chart('barChart', [
        _series(0, 'Share', [1, 2]),
      ], more: '<c:varyColors/>'),
    ).visual!;
    final colors = varied.importedBarChart!.series.single.points;
    expect(colors.first.color, isNot(colors.last.color));
  });

  test('lines are curves if the file wants that', () {
    int corners(String smooth) {
      final series = _series(0, 'Share', [1, 3, 2]);
      final visual = _opened(
        _chart('lineChart', [
          series.replaceFirst('</c:ser>', '$smooth</c:ser>'),
        ], more: '<c:grouping val="standard"/>'),
      ).visual!;
      return OfficeBarLayout(visual, 400, 300).lines.single.points.length;
    }

    expect(corners('<c:smooth val="0"/>'), 3);
    expect(corners('<c:smooth val="1"/>'), greaterThan(20));
    // As in PowerPoint.
    expect(corners(''), greaterThan(20));
  });

  test('a file that is saved again keeps its native chart', () {
    final xml = _chart('barChart', [
      _series(0, 'Old', [1, 2]),
      _series(1, 'New', [3, 4]),
    ]);
    final shape = _opened(xml);
    expect(shape.visual!.source!.xml, xml);
    expect(NativeCharts.chartXml(shape.copy().visual!), (
      xml: xml,
      native: true,
    ));
  });
}
