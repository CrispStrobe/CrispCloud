import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/src/pdf/file/text/pdf_tounicode.dart';
import 'package:test/test.dart';

PdfToUnicode _parse(String body) =>
    PdfToUnicode.parse(Uint8List.fromList(utf8.encode(body)));

void main() {
  test('bfrange keeps multi-code-unit destinations intact', () {
    final cmap = _parse('''
/CIDInit /ProcSet findresource begin
begincmap
1 begincodespacerange <0000><ffff> endcodespacerange
3 beginbfrange
<00c4><00c4><00690304>
<0010><0012><00690304>
<0020><0020><00000041>
endbfrange
endcmap
''');
    expect(cmap.mapCid(0x00c4), 'i\u0304');
    expect(cmap.mapCid(0x0010), 'i\u0304');
    expect(cmap.mapCid(0x0011), 'i\u0305');
    expect(cmap.mapCid(0x0012), 'i\u0306');
    expect(cmap.mapCid(0x0020), 'A');
  });

  test('bfrange still increments single-code-unit destinations', () {
    final cmap = _parse('''
begincmap
1 begincodespacerange <0000><ffff> endcodespacerange
1 beginbfrange
<0041><0043><0041>
endbfrange
endcmap
''');
    expect(cmap.mapCid(0x41), 'A');
    expect(cmap.mapCid(0x42), 'B');
    expect(cmap.mapCid(0x43), 'C');
  });

  test('supplementary destination strings do not become scalar overflow', () {
    final cmap = _parse('''
begincmap
1 begincodespacerange <0000><ffff> endcodespacerange
1 beginbfrange
<0001><0001><d835dc00>
endbfrange
endcmap
''');
    expect(cmap.mapCid(1), String.fromCharCode(0x1d400));
  });
}
