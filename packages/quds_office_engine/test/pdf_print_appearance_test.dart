import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

Uint8List _printAppearancePdf({
  bool automaticUsage = true,
  String printCategories = '/Print',
}) {
  const resources = '/Resources<</Font<</F1 6 0 R>>>>';
  const form = '/Type/XObject /Subtype/Form /BBox[0 0 135 20] $resources';
  String stream(String operators, [String dictionary = '']) =>
      '<<$dictionary /Length ${operators.length}>>\nstream\n$operators\nendstream';
  String annotation(int y, int flags, int appearance) =>
      '<</Type/Annot /Subtype/FreeText /Rect[20 $y 155 ${y + 20}] '
      '/F $flags /AP<</N $appearance 0 R>>>>';
  String text(String value, int y) => 'BT /F1 12 Tf 0 $y Td ($value) Tj ET';
  final usage = automaticUsage
      ? '/AS[<</Event/View /Category[/Print] /OCGs[7 0 R]>>'
            '<</Event/Print /Category[$printCategories]>>]'
      : '';
  final objects = [
    '<</Type/Catalog /Pages 2 0 R /OCProperties<</OCGs[7 0 R 8 0 R 9 0 R] '
        '/D<</BaseState/ON /OFF[8 0 R] $usage>>>>>>',
    '<</Type/Pages /Kids[3 0 R] /Count 1>>',
    '<</Type/Page /Parent 2 0 R /MediaBox[0 0 320 400] /Contents 5 0 R '
        '/Resources<</Font<</F1 6 0 R>> /Properties<</View 7 0 R /Print 8 0 R /Manual 9 0 R>>>> '
        '/Annots[10 0 R 11 0 R 12 0 R 16 0 R]>>',
    '<</Producer(Fixture)>>',
    stream(
      '${text('Core content', 340)}\n'
      '/OC /View BDC ${text('Screen layer', 320)} EMC\n'
      '/OC /Print BDC ${text('Print layer', 300)} EMC\n'
      '/OC /Manual BDC ${text('Manual layer', 280)} EMC',
    ),
    '<</Type/Font /Subtype/Type1 /BaseFont/Helvetica>>',
    '<</Type/OCG /Name(View) /Usage<</Print<</PrintState/OFF>>>>>>',
    '<</Type/OCG /Name(Print) /Usage<</Print<</PrintState/ON>>>>>>',
    '<</Type/OCG /Name(Manual)>>',
    annotation(220, 4 | 32, 13),
    annotation(196, 0, 14),
    annotation(172, 4 | 2, 15),
    stream(text('Print annotation', 5), form),
    stream(text('Screen annotation', 5), form),
    stream(text('Hidden annotation', 5), form),
    '<</Type/Annot /Subtype/Link /Rect[5 320 80 350] '
        '/A<</S/URI /URI(https://example.test/)>>>>',
  ];
  final pdf = StringBuffer('%PDF-1.7\n');
  final offsets = [0];
  for (final (index, object) in objects.indexed) {
    offsets.add(pdf.length);
    pdf.write('${index + 1} 0 obj\n$object\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<</Size ${offsets.length} /Root 1 0 R /Info 4 0 R>>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}

void main() {
  test('print intent uses print layers and only printable appearances', () {
    final file = PdfFile.open(_printAppearancePdf());
    final screen = file.displayList(0);
    expect(screen.plainText, contains('Screen layer'));
    expect(screen.plainText, isNot(contains('Print layer')));
    expect(screen.hotspots, hasLength(1));
    final print = file.printDisplayList(0);
    expect(print.failed, isFalse);
    expect(print.plainText, contains('Core content'));
    expect(print.plainText, contains('Manual layer'));
    expect(print.plainText, contains('Print layer'));
    expect(print.plainText, contains('Print annotation'));
    expect(print.plainText, isNot(contains('Screen layer')));
    expect(print.plainText, isNot(contains('Screen annotation')));
    expect(print.plainText, isNot(contains('Hidden annotation')));
    expect(print.hotspots, isEmpty);
    expect(file.displayList(0).plainText, screen.plainText);
    expect(file.setLayerVisible(9, false), isTrue);
    expect(file.printDisplayList(0).plainText, isNot(contains('Manual layer')));
    expect(() => file.printDisplayList(1), throwsRangeError);
  });

  test('print state remains usable in a combined usage category list', () {
    final file = PdfFile.open(
      _printAppearancePdf(printCategories: '/Print /Zoom'),
    );
    expect(file.printDisplayList(0).plainText, contains('Print layer'));
    expect(file.printDisplayList(0).plainText, isNot(contains('Screen layer')));
  });

  test('without an automatic print rule current layer visibility is used', () {
    final file = PdfFile.open(_printAppearancePdf(automaticUsage: false));
    expect(file.printDisplayList(0).plainText, contains('Screen layer'));
    expect(file.printDisplayList(0).plainText, isNot(contains('Print layer')));
    expect(file.setLayerVisible(7, false), isTrue);
    expect(file.printDisplayList(0).plainText, isNot(contains('Screen layer')));
    expect(file.setLayerVisible(8, true), isTrue);
    expect(file.printDisplayList(0).plainText, contains('Print layer'));
  });
}
