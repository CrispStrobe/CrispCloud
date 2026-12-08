import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

PdfOcrLine _line(
  String text, {
  double x = 20,
  double y = 110,
  double dx = 100,
  double dy = 0,
  double height = 10,
  List<PdfOcrWordRange>? words,
}) => (text: text, x: x, y: y, dx: dx, dy: dy, height: height, words: words);

Uint8List _source({
  bool signingField = false,
  bool signed = false,
  bool certified = false,
}) {
  final objects = [
    '<</Type/Catalog /Pages 2 0 R '
        '${signingField ? '/AcroForm <</Fields[5 0 R]>> ' : ''}'
        '${certified ? '/Perms <</DocMDP 6 0 R>>' : ''}>>',
    '<</Type/Pages /Kids[3 0 R] /Count 1>>',
    '<</Type/Page /Parent 2 0 R /MediaBox[0 0 300 400] /Contents 4 0 R>>',
    'null',
    if (signingField) '<</FT/Sig /T (Approval) ${signed ? '/V 6 0 R' : ''}>>',
    if (signed || certified) '<</Type/Sig /Contents <AABB>>>',
  ];
  final writer = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[0];
  for (final (index, object) in objects.indexed) {
    offsets.add(writer.length);
    writer.write('${index + 1} 0 obj\n$object\nendobj\n');
  }
  final xref = writer.length;
  writer.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    writer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  writer.write(
    'trailer\n<</Size ${offsets.length} /Root 1 0 R>>\nstartxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(writer.toString()));
}

void main() {
  final font = SfntFont.parse(
    File(
      '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
    ).readAsBytesSync(),
  );

  test('malformed OCR lines do not prevent valid text from being saved', () {
    final bytes = _source();
    final output = PdfOcrTextLayer.write(bytes, {
      0: [
        _line('Bad start', x: double.nan),
        _line('Bad length', dx: double.maxFinite),
        _line('Too tiny', dy: 1e-12, dx: 0),
        _line('Bad endpoint', x: 8e20, dx: 5e20),
        _line('Bad height', height: 1e-10),
        _line('Retained', y: 120),
      ],
    }, font: font);
    final list = PdfFile.open(output).displayList(0);
    expect(list.issues, isEmpty);
    expect(list.plainText, 'Retained');
    expect(output.sublist(0, bytes.length), bytes);
  });

  test(
    'duplicate OCR geometry collapses while distinct occurrences survive',
    () {
      final bytes = _source();
      final output = PdfOcrTextLayer.write(bytes, {
        0: [_line('Total'), _line('Total'), _line('Total', y: 80)],
      }, font: font);
      final runs = PdfFile.open(output).displayList(0).runs;
      expect(runs.map((run) => run.text), ['Total', 'Total']);
      expect(runs[0].y, isNot(runs[1].y));
    },
  );

  test('touching word boxes and whitespace preserve OCR positions', () {
    final bytes = _source();
    final output = PdfOcrTextLayer.write(bytes, {
      0: [
        _line(
          '  first\r\nsecond\t\u0003third ',
          words: [
            (start: .1, end: .35),
            (start: .35, end: .65),
            (start: .75, end: .95),
          ],
        ),
      ],
    }, font: font);
    final page = PdfFile.open(output).displayList(0);
    expect(page.plainText, 'first second third');
    final second = page.runs.singleWhere((run) => run.text == 'second');
    expect(second.x, closeTo(55, .01));
    expect(second.width, closeTo(30, .01));
  });

  test('all unusable lines return the unchanged source bytes', () {
    final bytes = _source();
    expect(
      PdfOcrTextLayer.write(bytes, {
        0: [_line(' \u0000\t\r\f ')],
      }, font: font),
      same(bytes),
    );
  });

  test(
    'signed revisions are refused and empty signature fields permit OCR',
    () {
      final unsigned = _source(signingField: true);
      expect(PdfFile.open(unsigned).form.fields.single.type, 'Sig');
      expect(PdfOcrTextLayer.canWrite(PdfFile.open(unsigned)), isTrue);
      final signed = _source(signingField: true, signed: true);
      expect(PdfOcrTextLayer.canWrite(PdfFile.open(signed)), isFalse);
      expect(
        () => PdfOcrTextLayer.write(signed, {
          0: [_line('Visible')],
        }, font: font),
        throwsStateError,
      );
      final certified = _source(signingField: true, certified: true);
      expect(PdfOcrTextLayer.canWrite(PdfFile.open(certified)), isFalse);
    },
  );
}
