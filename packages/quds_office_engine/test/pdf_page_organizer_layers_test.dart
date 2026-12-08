import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

void main() {
  test(
    'viewer honors base state, layer policies, nested expressions and annotations',
    () {
      final source = PdfFile.open(layerFixture());
      final [base, detail, fixed] = source.layers;
      expect(source.layers.map((layer) => layer.visible), [true, false, false]);
      expect(fixed.locked, isTrue);
      expect(base.radioGroups, {0});
      expect(detail.radioGroups, {0});
      final initial = _text(source, 0);
      expect(initial, contains('Base first'));
      expect(initial, contains('Expression first'));
      expect(initial, contains('No detail first'));
      expect(initial, isNot(contains('Detail first')));
      expect(initial, isNot(contains('Form first')));
      expect(initial, isNot(contains('Nested first')));
      expect(initial, isNot(contains('Annotation first')));
      expect(source.annotsOn(0), hasLength(1));
      expect(source.displayList(0).hotspots, hasLength(1));
      expect(source.setLayerVisible(fixed.objectId!, true), isFalse);

      expect(source.setLayerVisible(detail.objectId!, true), isTrue);
      final after = _text(source, 0);
      expect(after, contains('Detail first'));
      expect(after, contains('Form first'));
      expect(after, contains('Annotation first'));
      expect(after, isNot(contains('Base first')));
      expect(after, isNot(contains('Expression first')));
      expect(after, isNot(contains('No detail first')));
      expect(after, isNot(contains('Nested first')));
      expect(source.annotsOn(0), hasLength(2));
      expect(source.displayList(0).hotspots, hasLength(2));
      expect(source.resetLayers(), isTrue);
      expect(source.resetLayers(), isFalse);
      expect(_text(source, 0), initial);

      final action = source.displayList(0).hotspots.single.action;
      expect(action.kind, PdfLinkKind.layer);
      expect(action.layerAction!.preserveRadioGroups, isFalse);
      expect(source.applyLayerAction(action.layerAction!), isTrue);
      expect(source.layers.map((layer) => layer.visible), [true, true, true]);
      expect(_text(source, 0), contains('Nested first'));
      expect(source.resetLayers(), isTrue);
      expect(source.layers.map((layer) => layer.visible), [true, false, false]);
      expect(source.isDirty, isFalse);
    },
  );

  test('selects an authored configuration without changing the saved PDF', () {
    final bytes = layerFixture();
    final source = PdfFile.open(bytes);
    expect(source.layerConfigurations.map((item) => item.name), [
      '',
      'Details view',
    ]);
    expect(source.selectLayerConfiguration(-1), isFalse);
    expect(source.selectLayerConfiguration(4), isFalse);
    expect(source.selectLayerConfiguration(0), isFalse);
    expect(source.selectLayerConfiguration(1), isTrue);
    expect(source.activeLayerConfiguration, 1);
    expect(source.layers.map((item) => item.visible), [false, true, false]);
    expect(_text(source, 0), contains('Detail first'));
    expect(_text(source, 0), isNot(contains('Base first')));
    expect(source.displayList(0).hotspots, hasLength(2));
    expect(source.isDirty, isFalse);
    expect(PdfIncrementalSave.write(originalBytes: bytes, file: source), bytes);
    expect(source.selectLayerConfiguration(0), isTrue);
    expect(source.layers.map((item) => item.visible), [true, false, false]);
    expect(source.layers.last.locked, isTrue);
  });

  test(
    'unchanged base keeps prior states and reset restores active defaults',
    () {
      final source = PdfFile.open(
        layerFixture(
          alternates:
              '<< /Name (Keep current) /BaseState /Unchanged /ON [9 0 R] >>',
        ),
      );
      expect(source.setLayerVisible(8, true), isTrue);
      expect(source.selectLayerConfiguration(1), isTrue);
      expect(source.layers.map((item) => item.visible), [false, true, true]);
      expect(source.layers[1].radioGroups, {0});
      expect(source.layers[2].locked, isFalse);
      expect(source.setLayerVisible(7, true), isTrue);
      expect(source.layers.map((item) => item.visible), [true, false, true]);
      expect(source.resetLayers(), isTrue);
      expect(source.layers.map((item) => item.visible), [false, true, true]);
      expect(source.resetLayers(), isFalse);
      expect(source.activeLayerConfiguration, 1);
    },
  );

  test('uses active locks and respects an explicit empty radio group list', () {
    final source = PdfFile.open(
      layerFixture(
        alternates: '''
      << /BaseState /OFF /ON [8 0 R] /Locked [8 0 R] >>
      << /BaseState /OFF /ON [8 0 R] /RBGroups [] >>
    ''',
      ),
    );
    expect(source.selectLayerConfiguration(1), isTrue);
    expect(source.canSetLayerVisible(7, true), isFalse);
    expect(source.setLayerVisible(7, true), isFalse);
    expect(source.canSetLayerVisible(8, false), isFalse);
    expect(source.setLayerVisible(9, true), isTrue);
    expect(source.selectLayerConfiguration(2), isTrue);
    expect(source.layers[1].radioGroups, isEmpty);
    expect(source.setLayerVisible(7, true), isTrue);
    expect(source.layers.map((item) => item.visible), [true, true, false]);
  });

  test(
    'display order retains headings and child layers and omits unlisted groups',
    () {
      final source = PdfFile.open(
        layerFixture(
          orderOverride: '[7 0 R [7 0 R [8 0 R]] [(Options) 9 0 R] 8 0 R]',
          alternates: '''
        << /Name (Partial) /Order [9 0 R] >>
        << /Name (Empty) /Order [] >>
        << /Name (Inherited) >>
      ''',
        ),
      );
      final [root, heading] = source.layerOrder;
      expect(root.objectId, 7);
      expect(root.children.single.objectId, 8);
      expect(heading.label, 'Options');
      expect(heading.children.single.objectId, 9);
      expect(source.selectLayerConfiguration(1), isTrue);
      expect(source.layerOrder.single.objectId, 9);
      expect(source.layers, hasLength(3));
      expect(source.selectLayerConfiguration(2), isTrue);
      expect(source.layerOrder, isEmpty);
      expect(source.selectLayerConfiguration(3), isTrue);
      expect(source.layerOrder.map((item) => item.objectId), [7, null]);
    },
  );

  test('broken and cyclic layer order never recurses indefinitely', () {
    final source = PdfFile.open(layerFixture(cyclicOrder: true));
    expect(source.layerOrder, isEmpty);
    expect(_text(source, 0), contains('Base first'));
    final malformed = PdfFile.open(
      layerFixture(groupRefs: '7 0 R 8 0 R 8 0 R'),
    );
    expect(malformed.layers.map((item) => item.objectId), [7, 8]);
  });

  test(
    'view rules affect opening and reset while print uses its own active rule',
    () {
      final source = PdfFile.open(
        layerFixture(
          extraDefault:
              '/AS [<< /Event /View /Category [/View] /OCGs [8 0 R] >>]',
          detailUsage:
              '/View << /ViewState /ON >> /Print << /PrintState /ON >>',
          alternates: '''
        << /BaseState /OFF /AS [<< /Event /Print /Category [/Print] /OCGs [8 0 R] >>] >>
        << /BaseState /OFF >>
      ''',
        ),
      );
      expect(source.layers[1].visible, isTrue);
      expect(source.setLayerVisible(8, false), isTrue);
      expect(source.resetLayers(), isTrue);
      expect(source.layers[1].visible, isTrue);
      expect(source.selectLayerConfiguration(1), isTrue);
      expect(_text(source, 0), isNot(contains('Detail first')));
      expect(source.printDisplayList(0).plainText, contains('Detail first'));
      expect(_text(source, 0), isNot(contains('Detail first')));
      expect(source.selectLayerConfiguration(2), isTrue);
      expect(
        source.printDisplayList(0).plainText,
        isNot(contains('Detail first')),
      );
    },
  );

  test('intent controls optional page content and matching annotations', () {
    final source = PdfFile.open(
      layerFixture(
        detailIntent: '/Intent /Design',
        alternates:
            '<< /BaseState /OFF /Intent [/Design] >> << /BaseState /OFF /Intent [] >>',
      ),
    );
    expect(source.layers[1].matchesIntent, isFalse);
    expect(source.canSetLayerVisible(8, true), isFalse);
    expect(_text(source, 0), contains('Detail first'));
    expect(source.displayList(0).hotspots, hasLength(2));
    expect(source.selectLayerConfiguration(1), isTrue);
    expect(source.layers[1].matchesIntent, isTrue);
    expect(_text(source, 0), isNot(contains('Detail first')));
    expect(source.displayList(0).hotspots, hasLength(1));
    expect(source.selectLayerConfiguration(2), isTrue);
    expect(_text(source, 0), contains('Detail first'));
    expect(_text(source, 0), contains('Base first'));
  });

  test('organizer retains policies and declared groups across copies', () {
    final input = layerFixture();
    final source = PdfFile.open(input);
    final target = PdfFile.open(
      PdfToolbox.organize([
        PdfOrganizedPage(source, 1),
        PdfOrganizedPage(source, 0, rotation: 90),
        PdfOrganizedPage(source, 0),
      ]),
    );
    expect(target.pageCount, 3);
    expect(target.pageAt(1).rotate, 90);
    expect(_text(target, 0), contains('Second page first'));
    expect(_text(target, 1), _text(source, 0));
    expect(_text(target, 2), _text(source, 0));
    final groups = _groupRefs(target);
    expect(groups, hasLength(3));
    expect(groups.map((group) => group.id), isNot([7, 8, 9]));
    final root = _optional(target);
    final defaults = target.store.asDict(root['D'])!;
    expect(pdfCosName(defaults['BaseState']), 'ON');
    expect(_array(target, defaults['OFF']), [groups[1], groups[2]]);
    expect(_array(target, defaults['Locked']), [groups[2]]);
    expect(
      _array(target, _array(target, defaults['RBGroups']).single),
      groups.take(2),
    );
    final order = _array(target, _array(target, defaults['Order']).single);
    expect(pdfCosText(order.first), 'Layer controls');
    expect(order.skip(1), groups);
    final usage = target.store.asDict(_array(target, defaults['AS']).single)!;
    expect(pdfCosName(usage['Event']), 'Print');
    expect(_array(target, usage['OCGs']), [groups[1]]);
    final detail = target.store.asDict(groups[1])!;
    final detailUsage = target.store.asDict(detail['Usage'])!;
    expect(
      pdfCosName(target.store.asDict(detailUsage['Print'])!['PrintState']),
      'ON',
    );
    final alternate = target.store.asDict(
      _array(target, root['Configs']).single,
    )!;
    expect(pdfCosName(alternate['BaseState']), 'OFF');
    expect(_array(target, alternate['ON']), [groups[1]]);
    final pageResources = target.store.asDict(target.pageDict(1)['Resources'])!;
    final props = target.store.asDict(pageResources['Properties'])!;
    final policy = target.store.asDict(props['NotDetail'])!;
    expect(pdfCosName(policy['P']), 'AllOff');
    expect(policy['OCGs'], groups[1]);
    final link = target.store.asDict(
      _array(target, target.pageDict(1)['Annots']).first,
    )!;
    final action = target.store.asDict(link['A'])!;
    final state = _array(target, action['State']);
    expect(state.whereType<PdfCosRef>(), [groups[1], groups[2]]);
    expect(action['Next'], isNull);
    expect(
      target.applyLayerAction(
        target.displayList(1).hotspots.single.action.layerAction!,
      ),
      isTrue,
    );
    expect(_text(target, 1), contains('Nested first'));
    expect(_text(target, 2), contains('Nested first'));
    expect(source.layers.map((layer) => layer.visible), [true, false, false]);

    final output = Platform.environment['CRISP_PDF_LAYERS_OUTPUT'];
    if (output != null) {
      final folder = Directory(output)..createSync(recursive: true);
      File('${folder.path}/layers-source.pdf').writeAsBytesSync(input);
      File(
        '${folder.path}/layers-organized.pdf',
      ).writeAsBytesSync(target.originalBytes);
    }
  });

  test('mixing duplicate names keeps each source layer graph independent', () {
    final first = PdfFile.open(layerFixture());
    final second = PdfFile.open(layerFixture(label: 'second'));
    final output = PdfFile.open(
      PdfToolbox.organize([
        PdfOrganizedPage(second, 0),
        PdfOrganizedPage(first, 0),
        PdfOrganizedPage(second, 1),
      ]),
    );
    final layers = output.layers;
    expect(layers.map((layer) => layer.name), [
      'Base',
      'Details',
      'Fixed',
      'Base',
      'Details',
      'Fixed',
    ]);
    expect(layers.map((layer) => layer.objectId).toSet(), hasLength(6));
    expect(output.setLayerVisible(layers[1].objectId!, true), isTrue);
    expect(output.layers.map((layer) => layer.visible), [
      false,
      true,
      false,
      true,
      false,
      false,
    ]);
    expect(_text(output, 0), contains('Detail second'));
    expect(_text(output, 1), isNot(contains('Detail first')));
    expect(_text(output, 1), contains('Base first'));

    final root = _optional(output);
    final groups = _groupRefs(output);
    final alternates = _array(
      output,
      root['Configs'],
    ).map((item) => output.store.asDict(item)!).toList();
    expect(alternates, hasLength(2));
    expect(alternates.map((item) => pdfCosName(item['BaseState'])), [
      'Unchanged',
      'Unchanged',
    ]);
    expect(_array(output, alternates[0]['ON']), [groups[1]]);
    expect(_array(output, alternates[0]['OFF']), [groups[0], groups[2]]);
    expect(_array(output, alternates[1]['ON']), [groups[4]]);
    expect(_array(output, alternates[1]['OFF']), [groups[3], groups[5]]);
    expect(_array(output, alternates[0]['Locked']), [groups[5]]);
    expect(_array(output, alternates[1]['Locked']), [groups[2]]);
  });

  test(
    'rejects undeclared groups, duplicate declarations, and incompatible list modes',
    () {
      final invalid = PdfFile.open(
        layerFixture(groupRefs: '7 0 R 8 0 R 8 0 R'),
      );
      expect(
        () => PdfToolbox.checkOrganizable(invalid),
        throwsUnsupportedError,
      );
      final first = PdfFile.open(layerFixture());
      final undeclared = PdfFile.open(
        layerFixture(
          groupRefs: '7 0 R 8 0 R',
          extraDefault: '',
          thirdInPage: true,
        ),
      );
      expect(
        () => PdfToolbox.organize([PdfOrganizedPage(undeclared, 0)]),
        throwsUnsupportedError,
      );
      final different = PdfFile.open(
        layerFixture(extraDefault: '/ListMode /VisiblePages'),
      );
      expect(
        () => PdfToolbox.organize([
          PdfOrganizedPage(first, 0),
          PdfOrganizedPage(different, 0),
        ]),
        throwsUnsupportedError,
      );
    },
  );

  test('bounds a recursive optional-content order tree', () {
    final source = PdfFile.open(layerFixture(cyclicOrder: true));
    expect(() => PdfToolbox.checkOrganizable(source), throwsUnsupportedError);
  });
}

String _text(PdfFile pdf, int page) => pdf.displayList(page).plainText;

PdfCosDict _optional(PdfFile pdf) => pdf.store.asDict(
  pdf.store.asDict(pdf.store.xref.trailer['Root'])!['OCProperties'],
)!;

List<PdfCosRef> _groupRefs(PdfFile pdf) =>
    _array(pdf, _optional(pdf)['OCGs']).cast<PdfCosRef>();

List<PdfCos> _array(PdfFile pdf, PdfCos? value) =>
    pdf.store.asArray(value)?.items ?? const [];

Uint8List layerFixture({
  String label = 'first',
  String groupRefs = '7 0 R 8 0 R 9 0 R',
  String? extraDefault,
  bool thirdInPage = false,
  bool cyclicOrder = false,
  String? orderOverride,
  String alternates = '<< /Name (Details view) /BaseState /OFF /ON [8 0 R] >>',
  String detailUsage = '/Print << /PrintState /ON >>',
  String detailIntent = '',
}) {
  final regular = extraDefault != '';
  String line(String name, int y) =>
      'BT /F1 10 Tf 20 $y Td ($name $label) Tj ET';
  final page = [
    line('Always', 190),
    '/OC /Base BDC ${line('Base', 173)}',
    '/OC /Detail BDC ${line('Nested', 156)} EMC EMC',
    '/OC /Detail BDC ${line('Detail', 139)} EMC',
    '/OC /Logic BDC ${line('Expression', 122)} EMC',
    '/OC /NotDetail BDC ${line('No detail', 105)} EMC',
    if (thirdInPage) '/OC /Fixed BDC ${line('Undeclared', 88)} EMC',
    'q 1 0 0 1 0 64 cm /DoDetail Do Q',
  ].join('\n');
  final bodies = [
    '<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [$groupRefs] /D << '
        '/BaseState /OFF /ON [7 0 R] /RBGroups [[7 0 R 8 0 R]] '
        '${orderOverride != null
            ? '/Order $orderOverride'
            : cyclicOrder
            ? '/Order [17 0 R]'
            : regular
            ? '/Order [[(Layer controls) 7 0 R 8 0 R 9 0 R]] /Locked [9 0 R]'
            : ''} '
        '/AS [<< /Event /Print /Category [/Print] /OCGs [8 0 R] >>] '
        '${extraDefault ?? ""} >> /Configs [$alternates] >> >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 220] /Contents 5 0 R '
        '/Annots [13 0 R 14 0 R] /Resources << /Font << /F1 6 0 R >> '
        '/Properties << /Base 7 0 R /Detail 8 0 R /Fixed 9 0 R /Logic 10 0 R /NotDetail 11 0 R >> '
        '/XObject << /DoDetail 12 0 R >> >> >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 220] /Contents 15 0 R '
        '/Resources << /Font << /F1 6 0 R >> >> >>',
    _stream('', page),
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Type /OCG /Name (Base) >>',
    '<< /Type /OCG /Name (Details) $detailIntent /Usage << $detailUsage >> >>',
    '<< /Type /OCG /Name (Fixed) >>',
    '<< /Type /OCMD /VE [/And 7 0 R [/Not 8 0 R]] /OCGs [7 0 R 8 0 R] /P /AllOn >>',
    '<< /Type /OCMD /OCGs 8 0 R /P /AllOff >>',
    _stream(
      '/Type /XObject /Subtype /Form /BBox [0 0 200 16] /OC 8 0 R /Resources << /Font << /F1 6 0 R >> >>',
      line('Form', 3),
    ),
    '<< /Type /Annot /Subtype /Link /Rect [20 35 65 50] /Border [0 0 0] '
        '/A << /S /SetOCGState /State [/Toggle 8 0 R /ON 9 0 R] /PreserveRB false '
        '/Next << /S /Named /N /LastPage >> >> >>',
    '<< /Type /Annot /Subtype /Link /Rect [20 15 155 32] /OC 8 0 R '
        '/A << /S /URI /URI (https://example.test/) >> /AP << /N 16 0 R >> >>',
    _stream('', line('Second page', 190)),
    _stream(
      '/Type /XObject /Subtype /Form /BBox [0 0 130 16] /Resources << /Font << /F1 6 0 R >> >>',
      line('Annotation', 3),
    ),
    if (cyclicOrder) '[17 0 R]',
  ];
  final writer = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[0];
  for (final (index, body) in bodies.indexed) {
    offsets.add(writer.length);
    writer.write('${index + 1} 0 obj\n$body\nendobj\n');
  }
  final xref = writer.length;
  writer.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    writer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  writer.write(
    'trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(latin1.encode(writer.toString()));
}

String _stream(String entries, String contents) =>
    '<< $entries /Length ${contents.length} >>\nstream\n$contents\nendstream';
