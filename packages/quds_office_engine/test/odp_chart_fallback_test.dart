import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _officeNs = 'urn:oasis:names:tc:opendocument:xmlns:office:1.0';
const _drawNs = 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0';
const _chartNs = 'urn:oasis:names:tc:opendocument:xmlns:chart:1.0';
const _tableNs = 'urn:oasis:names:tc:opendocument:xmlns:table:1.0';
const _textNs = 'urn:oasis:names:tc:opendocument:xmlns:text:1.0';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
);

OpcPackage _package(PmlShape shape) => OpcPackage.openBytes(
  OdpPresentationWriter.writeBytes(
    PmlPresentation(
      slides: [
        PmlSlide(id: 1, shapes: [shape]),
      ],
    ),
  ),
);

XmlElement _page(PmlShape shape) =>
    XmlDocument.parse(_package(shape).getPart('/content.xml')!.readText()).root!
        .firstChild('body', namespaceUri: _officeNs)!
        .firstChild('presentation', namespaceUri: _officeNs)!
        .firstChild('page', namespaceUri: _drawNs)!;

Iterable<XmlElement> _elements(
  XmlElement root,
  String name,
  String namespace,
) sync* {
  if (root.localName == name && root.namespaceUri == namespace) yield root;
  for (final child in root.childElements) {
    yield* _elements(child, name, namespace);
  }
}

PmlShape _chart({
  OfficeVisualKind kind = OfficeVisualKind.chartColumn,
  int rotation = 0,
}) => PmlShape(
  id: 1,
  name: 'Chart fallback',
  transform: PmlTransform(
    x: 762000,
    y: 1016000,
    cx: 1524000,
    cy: 762000,
    rot: rotation,
  ),
  visual: OfficeVisual(
    kind: kind,
    title: 'Data',
    points: [
      ChartPoint(label: 'Q<&1', value: 10.5),
      ChartPoint(label: 'Q2', value: -20.25),
    ],
  ),
);

List<List<String>> _cells(XmlElement table) => [
  for (final row in table.childrenNamed('table-row', namespaceUri: _tableNs))
    [
      for (final cell in row.childrenNamed(
        'table-cell',
        namespaceUri: _tableNs,
      ))
        cell.text,
    ],
];

void main() {
  for (final (kind, name) in [
    (OfficeVisualKind.chartColumn, 'chart:bar'),
    (OfficeVisualKind.chartBar, 'chart:bar'),
    (OfficeVisualKind.chartPie, 'chart:circle'),
    (OfficeVisualKind.chartLine, 'chart:line'),
  ]) {
    test('$kind stays a chart with its labels and values in order', () {
      final shape = _chart(kind: kind);
      final points = shape.visual!.points;
      final frame = _page(
        shape,
      ).childrenNamed('frame', namespaceUri: _drawNs).single;
      final object = frame
          .childrenNamed('object', namespaceUri: _drawNs)
          .single;
      final path = object.getAttribute('href')!;
      final package = _package(shape);
      final chart = XmlDocument.parse(
        package.getPart('/${path.substring(2)}/content.xml')!.readText(),
      ).root!;
      expect(
        _elements(chart, 'chart', _chartNs).single.getAttribute('class'),
        name,
      );
      final cells = _elements(chart, 'table-cell', _tableNs).toList();
      expect(
        [
          for (final cell in cells)
            if (cell.text.startsWith('Q')) cell.text,
        ],
        ['Q<&1', 'Q2'],
      );
      expect(
        [
          for (final cell in cells)
            if (cell.getAttribute('value', namespaceUri: _officeNs)
                case final value?)
              double.parse(value),
        ],
        [10.5, -20.25],
      );
      expect(shape.table, isNull);
      expect(shape.visual!.points, same(points));
      expect(points.map((point) => (point.label, point.value)), [
        ('Q<&1', 10.5),
        ('Q2', -20.25),
      ]);
      expect(shape.transform.rot, 0);
    });
  }

  test('a chart of an opened file keeps all of its series', () {
    final deck = PmlPresentation(
      slides: [
        PmlSlide(id: 1, shapes: [_chart()]),
      ],
    );
    final package = OpcPackage.openBytes(SlideSerializer().writeBytes(deck));
    final part = package.parts.firstWhere(
      (part) => part.uri.startsWith('/ppt/charts/'),
    );
    final xml = package.getPart(part.uri)!.readText();
    final series = RegExp(
      '<c:ser>.*?</c:ser>',
      dotAll: true,
    ).firstMatch(xml)![0]!;
    package
        .getPart(part.uri)!
        .writeText(
          xml.replaceFirst(
            series,
            '$series${series.replaceAll('10.5', '77').replaceFirst('<c:idx val="0"/><c:order val="0"/>', '<c:idx val="1"/><c:order val="1"/>')}',
          ),
        );
    String saved(PmlPresentation deck) => OpcPackage.openBytes(
      OdpPresentationWriter.writeBytes(deck),
    ).getPart('/Object 1/content.xml')!.readText();

    final opened = SlideDeserializer().readBytes(package.save());
    expect(saved(opened), contains('office:value="77'));
    // One that was changed is written as it is now, with the others.
    final points = opened.slides.single.shapes.single.visual!.points;
    points.first = points.first.copyWith(value: 5);
    expect(saved(opened), contains('office:value="77'));
    expect(saved(opened), contains('office:value="5'));
    expect(saved(opened), isNot(contains('office:value="10.5')));
  });

  test('an existing image stays preferred over chart fallback data', () {
    final shape = _chart(rotation: 90 * 60000);
    shape.visual!.imageBytes = _png;
    final page = _page(shape);
    expect(_elements(page, 'table', _tableNs), isEmpty);
    expect(_elements(page, 'g', _drawNs), isEmpty);
    expect(_elements(page, 'image', _drawNs), hasLength(1));
    expect(shape.visual!.imageBytes, same(_png));
    expect(shape.table, isNull);
  });

  test(
    'an explicit modeled table stays preferred over chart fallback data',
    () {
      final shape = _chart();
      final table = PmlTable(
        rows: [
          [PmlTableCell(text: 'Authored table')],
        ],
      );
      shape.table = table;
      final page = _page(shape);
      expect(_cells(_elements(page, 'table', _tableNs).single), [
        ['Authored table'],
      ]);
      expect(shape.table, same(table));
      expect(shape.visual!.points, hasLength(2));
    },
  );

  test('a chart without points retains the existing text fallback', () {
    final shape = _chart();
    shape.visual!.points.clear();
    shape.text = 'Visible fallback text';
    final page = _page(shape);
    expect(_elements(page, 'table', _tableNs), isEmpty);
    expect(
      _elements(page, 'text-box', _drawNs).single.text,
      'Visible fallback text',
    );
    expect(shape.text, 'Visible fallback text');
    expect(shape.table, isNull);
  });

  for (final rotation in [90 * 60000, -30 * 60000]) {
    test(
      'rotated chart $rotation retains data in rotated table fallback frames',
      () {
        final shape = _chart(rotation: rotation);
        final transform = shape.transform;
        final points = shape.visual!.points;
        final page = _page(shape);
        // Native ODP table rotation is ignored by the target consumer. The
        // existing rotated-table path preserves the cell geometry in text frames.
        expect(_elements(page, 'table', _tableNs), isEmpty);
        final group = page.childrenNamed('g', namespaceUri: _drawNs).single;
        expect(group.getAttribute('name', namespaceUri: _drawNs), shape.name);
        final cells = group
            .childrenNamed('frame', namespaceUri: _drawNs)
            .where(
              (frame) => frame
                  .getAttribute('name', namespaceUri: _drawNs)!
                  .contains(' cell '),
            )
            .toList();
        expect(cells, hasLength(6));
        expect(
          cells.map(
            (frame) => frame
                .firstChild('text-box', namespaceUri: _drawNs)!
                .firstChild('p', namespaceUri: _textNs)!
                .text,
          ),
          ['Label', 'Value', 'Q<&1', '10.5', 'Q2', '-20.25'],
        );
        for (final frame in cells) {
          expect(
            frame.getAttribute('transform', namespaceUri: _drawNs),
            startsWith('matrix('),
          );
        }
        expect(shape.table, isNull);
        expect(shape.transform, same(transform));
        expect(shape.transform.rot, rotation);
        expect(shape.visual!.points, same(points));
      },
    );
  }
}
