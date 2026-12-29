import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

String _series(int index, String name, List<num> values) =>
    '<c:ser><c:idx val="$index"/><c:order val="$index"/>'
    '<c:tx><c:v>$name</c:v></c:tx><c:val><c:numLit>'
    '<c:ptCount val="${values.length}"/>'
    '${[for (final (i, value) in values.indexed) '<c:pt idx="$i"><c:v>$value</c:v></c:pt>'].join()}'
    '</c:numLit></c:val></c:ser>';

/// A chart as it is after a file with two series was opened.
OfficeVisual _chart() {
  final package = OpcPackage.empty()
    ..createPart(
      '/chart.xml',
      'application/vnd.openxmlformats-officedocument.drawingml.chart+xml',
      ('<c:chartSpace xmlns:c="${OfficeNamespaces.c}"><c:chart><c:plotArea>'
              '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>'
              '${_series(0, 'Old', [1, 2])}${_series(1, 'New', [3, 4])}'
              '<c:axId val="1"/><c:axId val="2"/></c:barChart>'
              '<c:catAx><c:axId val="1"/></c:catAx>'
              '<c:valAx><c:axId val="2"/></c:valAx>'
              '</c:plotArea></c:chart></c:chartSpace>')
          .codeUnits,
    );
  return NativeCharts.read(
    package,
    '/chart.xml',
    name: '',
    width: 300,
    height: 200,
  );
}

void _expectSeries(OfficeVisual visual, List<double> first) {
  final series = visual.importedBarChart!.series;
  expect(series.map((item) => item.name), ['Old', 'New']);
  expect(series.first.points.map((point) => point.value), first);
  expect(series.last.points.map((point) => point.value), [3, 4]);
}

void main() {
  test('charts of slides show a change with all of their series', () {
    final chart = _chart();
    final shape = PmlShape(id: 2, name: 'Chart', visual: chart);
    final controller = SlideEditorController(
      presentation: PmlPresentation(
        slides: [
          PmlSlide(id: 256, shapes: [shape]),
        ],
      ),
    );
    addTearDown(controller.dispose);
    controller
      ..selectShape(shape)
      ..mutateSelectedShapeVisual(
        (visual) =>
            visual.points.first = visual.points.first.copyWith(value: 7),
      );
    _expectSeries(chart, [7, 2]);
    controller.undo();
    _expectSeries(chart, [1, 2]);
    controller.redo();
    _expectSeries(chart, [7, 2]);
  });

  test('charts of documents do, too', () {
    final chart = _chart();
    final block = WmlVisual(visual: chart);
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlParagraph(inlines: [WmlRun(text: 'Text')]),
              block,
            ],
          ),
        ],
      ),
    );
    addTearDown(controller.dispose);
    controller
      ..selectVisual(block)
      ..updateSelectedVisual(kind: OfficeVisualKind.chartBar, title: 'Sales');
    expect(chart.kind, OfficeVisualKind.chartBar);
    _expectSeries(chart, [1, 2]);
    expect(NativeCharts.xmlOf(chart), contains('Sales'));
    controller.undo();
    expect(chart.kind, OfficeVisualKind.chartColumn);
    expect(chart.title, isNot('Sales'));
    _expectSeries(chart, [1, 2]);
  });
}
