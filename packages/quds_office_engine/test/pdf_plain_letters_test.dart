import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/src/pdf/file/io/pdf_appearance.dart';
import 'package:test/test.dart';

String _look(String text) => PdfAppearance.text(
  startId: 1,
  width: 200,
  height: 30,
  text: text,
  colorArgb: 0xFFFFFF00,
).objects.map((object) => latin1.decode(object.body)).join('\n');

void main() {
  test('notes have accents, dashes and signs without a font', () {
    final look = _look('Größe (5 €) – •');
    expect(look, contains('/Encoding /WinAnsiEncoding'));
    expect(look, contains(r'(Gr\366\337e \(5 \200\) \226 \225) Tj'));
  });

  test('pages have them, too', () {
    final bytes = OfficePdfExport.word(WmlDocument.empty(text: 'Größe –'));
    expect(
      latin1.decode(bytes),
      contains('/BaseFont /Helvetica/Encoding /WinAnsiEncoding'),
    );
  });
}
