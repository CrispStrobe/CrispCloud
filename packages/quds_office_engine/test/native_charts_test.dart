import 'dart:convert';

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

final _xml =
    '<c:chartSpace xmlns:c="${OfficeNamespaces.c}" '
    'xmlns:a="${OfficeNamespaces.a}" xmlns:r="${OfficeNamespaces.r}"><c:chart>'
    '<c:autoTitleDeleted val="1"/><c:plotArea><c:barChart>'
    '<c:barDir val="col"/><c:grouping val="clustered"/>'
    '${_series(0, 'Old', [1, 2])}${_series(1, 'New', [3, 4])}'
    '<c:axId val="1"/><c:axId val="2"/></c:barChart>'
    '<c:catAx><c:axId val="1"/></c:catAx><c:valAx><c:axId val="2"/></c:valAx>'
    '</c:plotArea><c:legend><c:legendPos val="b"/></c:legend></c:chart>'
    '<c:externalData r:id="rId7"/></c:chartSpace>';

/// A document with [_xml] as its chart, and a workbook behind that.
WmlDocument _document() {
  final package = OpcPackage.openBytes(
    WordSerializer().writeBytes(
      WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlVisual(
                visual: OfficeVisual(
                  kind: OfficeVisualKind.chartColumn,
                  points: [const ChartPoint(label: 'A', value: 1)],
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  package.getPart('/word/charts/chart1.xml')!.writeText(_xml);
  package.createPart(
    '/word/embeddings/book.xlsx',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    utf8.encode('numbers'),
  );
  package
      .relationshipsFor('/word/charts/chart1.xml')
      .add(
        id: 'rId7',
        type:
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships/package',
        target: '../embeddings/book.xlsx',
      );
  const names = [
    ...['dk1', 'lt1', 'dk2', 'lt2', 'accent1', 'accent2', 'accent3'],
    ...['accent4', 'accent5', 'accent6'],
  ];
  final theme =
      '<a:theme xmlns:a="${OfficeNamespaces.a}"><a:themeElements><a:clrScheme>'
      '${[for (final (index, name) in names.indexed) '<a:$name><a:srgbClr val="1234A$index"/></a:$name>'].join()}'
      '</a:clrScheme></a:themeElements></a:theme>';
  final part = package.getPart('/word/theme/theme1.xml');
  if (part != null) {
    part.writeText(theme);
  } else {
    package.createPart(
      '/word/theme/theme1.xml',
      'application/vnd.openxmlformats-officedocument.theme+xml',
      utf8.encode(theme),
    );
  }
  return WordDeserializer().readBytes(package.save());
}

/// The chart that the saved [document] shows, and its part.
(String, OpcPackage, String) _saved(WmlDocument document) {
  final package = OpcPackage.openBytes(WordSerializer().writeBytes(document));
  final body = package.getPart('/word/document.xml')!.readText();
  final id = RegExp('<c:chart [^>]*r:id="(.*?)"').firstMatch(body)![1]!;
  final links = package.relationshipsFor('/word/document.xml');
  final uri = links.resolve(links.byId(id)!);
  return (package.getPart(uri)!.readText(), package, uri);
}

OfficeVisual _visual(WmlDocument document) => document.visuals.single.visual;

List<String> _names(OfficeVisual visual) => [
  for (final series in visual.importedBarChart?.series ?? const <ChartSeries>[])
    series.name,
];

void main() {
  test('a chart of a document stays as it is when the file is saved', () {
    final document = _document();
    expect(_names(_visual(document)), ['Old', 'New']);
    final (xml, _, uri) = _saved(document);
    expect(xml, _xml);
    expect(uri, '/word/charts/chart1.xml');
  });

  test('a changed chart keeps its other series and its workbook', () {
    final document = _document();
    final visual = _visual(document);
    visual
      ..title = 'Sales'
      ..chart.showTitle = true
      ..chart.legendPos = ChartLegendPos.top
      ..chart.gapWidth = 40;
    visual.points[1] = visual.points[1].copyWith(value: 9, color: 'FF0000');
    NativeCharts.refresh(visual);
    expect(_names(visual), ['Old', 'New']);
    expect(visual.importedBarChart!.series.first.points[1].value, 9);
    expect(visual.importedBarChart!.gapWidth, .4);

    final (xml, package, uri) = _saved(document);
    expect(xml, contains('Sales'));
    expect(xml, contains('<c:legendPos val="t"/>'));
    expect(xml, contains('<c:gapWidth val="40"/>'));
    expect(xml, contains('<c:v>New</c:v>'));
    expect(xml, contains('<c:externalData r:id="rId7"/>'));
    final links = package.relationshipsFor(uri);
    expect(links.resolve(links.byId('rId7')!), '/word/embeddings/book.xlsx');

    final again = _visual(WordDeserializer().readBytes(package.save()));
    expect(again.title, 'Sales');
    expect(_names(again), ['Old', 'New']);
    expect(again.importedBarChart!.series.first.points[1].color, 'FF0000');
  });

  test('a chart of another kind has the same series, and can go back', () {
    final visual = _visual(_document())..kind = OfficeVisualKind.chartLine;
    NativeCharts.refresh(visual);
    expect(NativeCharts.xmlOf(visual), contains('<c:lineChart>'));
    expect(_names(visual), ['Old', 'New']);
    visual.kind = OfficeVisualKind.chartColumn;
    NativeCharts.refresh(visual);
    expect(NativeCharts.xmlOf(visual), _xml);
  });

  test('a new point is one more category', () {
    final visual = _visual(_document());
    visual.points.add(const ChartPoint(label: 'East', value: 5));
    NativeCharts.refresh(visual);
    expect(visual.importedBarChart!.categories, ['North', 'South', 'East']);
    expect(visual.importedBarChart!.series.map((item) => item.points.length), [
      3,
      2,
    ]);
  });

  test('a chart that comes into another document has all but the workbook', () {
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [WmlVisual(visual: _visual(_document()).copy())]),
      ],
    );
    final (xml, package, uri) = _saved(document);
    expect(xml, contains('<c:v>New</c:v>'));
    expect(xml, isNot(contains('externalData')));
    // The other document can have another theme.
    expect(xml, contains('<a:srgbClr val="1234A4"/>'));
    expect(xml, contains('<a:srgbClr val="1234A5"/>'));
    expect(package.relationshipsFor(uri).items, isEmpty);
  });

  test('a chart comes back from an OpenDocument text', () async {
    final document = _document();
    _visual(document).title = 'Sales & more';
    _visual(document).chart.showTitle = true;
    _visual(document).chart.legendPos = ChartLegendPos.top;
    final bytes = OdtDocumentWriter.writeBytes(document);
    final zip = ZipReader.fromBytes(bytes);
    final content = utf8.decode(zip.read('content.xml'));
    expect(content, contains('xlink:href="./Object 1"'));
    expect(
      utf8.decode(zip.read('META-INF/manifest.xml')),
      contains('manifest:full-path="Object 1/"'),
    );
    final opened = await OdtDocumentReader.readBytes(bytes);
    final visual = opened.visuals.single.visual;
    expect(visual.title, 'Sales & more');
    expect(visual.width, closeTo(_visual(document).width, .01));
    expect(_names(visual), ['Old', 'New']);
    expect(visual.importedBarChart!.categories, ['North', 'South']);
    expect(
      visual.importedBarChart!.series.last.points.map((point) => point.value),
      [3, 4],
    );
    expect(visual.chart.legendPos, ChartLegendPos.top);
    // From there, it goes into a Word file.
    final (xml, _, _) = _saved(opened);
    expect(xml, contains('New'));
  });

  test('a chart among words stays there in a Word file', () {
    final document = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlParagraph(
              properties: WmlParagraphProps(
                justification: WmlJustification.center,
              ),
              inlines: [
                WmlRun(text: 'See '),
                WmlRun(
                  text: '\uFFFC',
                  inlineVisual: WmlVisual(visual: _visual(_document()).copy()),
                ),
                WmlRun(text: ' here'),
              ],
            ),
          ],
        ),
      ],
    );
    final (_, package, _) = _saved(document);
    final opened = WordDeserializer().readBytes(package.save());
    final paragraph = opened.sections.single.blocks.single as WmlParagraph;
    expect(paragraph.text, 'See \uFFFC here');
    expect(paragraph.properties.justification, WmlJustification.center);
    expect(_names(_visual(opened)), ['Old', 'New']);
  });

  test('a changed chart of a slide keeps its other series', () {
    final deck = OpcPackage.openBytes(
      SlideSerializer().writeBytes(
        PmlPresentation(
          slides: [
            PmlSlide(
              id: 256,
              shapes: [
                PmlShape(
                  id: 2,
                  name: 'Chart',
                  transform: const PmlTransform(cx: 3810000, cy: 2540000),
                  visual: _visual(_document()).copy(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final opened = SlideDeserializer().readBytes(deck.save());
    final visual = opened.slides.single.shapes.single.visual!;
    expect(_names(visual), ['Old', 'New']);
    visual.chart.showLegend = false;
    NativeCharts.refresh(visual);
    final again = SlideDeserializer()
        .readBytes(SlideSerializer().writeBytes(opened))
        .slides
        .single
        .shapes
        .single
        .visual!;
    expect(again.chart.showLegend, isFalse);
    expect(_names(again), ['Old', 'New']);
  });
}
