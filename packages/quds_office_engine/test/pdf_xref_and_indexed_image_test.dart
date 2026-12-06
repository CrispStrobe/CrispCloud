import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

String _buildPdf({
  bool emptyRevision = false,
  bool shortPalette = false,
}) {
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[0];
  void object(int id, String body) {
    offsets.add(out.length);
    out.write('$id 0 obj\n$body\nendobj\n');
  }

  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] '
        '/Resources << /XObject << /Im0 5 0 R >> >> /Contents 4 0 R >>',
  );
  const content = 'q 100 0 0 100 0 0 cm /Im0 Do Q';
  object(
    4,
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
  );
  final palette = shortPalette ? '<0000>' : '<000000>';
  object(
    5,
    '<< /Type /XObject /Subtype /Image /Width 1 /Height 1 '
        '/ColorSpace [/Indexed /DeviceRGB 1 $palette] '
        '/BitsPerComponent 8 /Length 1 >>\nstream\n\u0000\nendstream',
  );

  final xref = out.length;
  out.write('xref\n0 ${offsets.length}\n');
  out.write('0000000000 65535 f \n');
  for (var i = 1; i < offsets.length; i++) {
    out.write('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
  }
  out
    ..write('trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\n')
    ..write('startxref\n$xref\n%%EOF\n');

  if (emptyRevision) {
    final next = out.length;
    out
      ..write('xref\n0 0\ntrailer\n')
      ..write('<< /Size ${offsets.length} /Root 1 0 R /Prev $xref >>\n')
      ..write('startxref\n$next\n%%EOF\n');
  }
  return out.toString();
}

void main() {
  test('a small producer preamble before %PDF is ignored', () {
    final pdf = PdfFile.open(
      Uint8List.fromList(utf8.encode('\n\n${_buildPdf()}')),
    );
    expect(pdf.pageCount, 1);
  });

  test('an empty incremental xref subsection keeps the previous revision', () {
    final pdf = PdfFile.open(
      Uint8List.fromList(utf8.encode(_buildPdf(emptyRevision: true))),
    );
    expect(pdf.pageCount, 1);
    expect(pdf.displayList(0).ops, isNotEmpty);
  });

  test('a short Indexed palette cannot crash page interpretation', () {
    final pdf = PdfFile.open(
      Uint8List.fromList(utf8.encode(_buildPdf(shortPalette: true))),
    );
    final list = pdf.displayList(0);
    expect(list.error, isNull);
    expect(list.ops, isNotEmpty);
  });
}
