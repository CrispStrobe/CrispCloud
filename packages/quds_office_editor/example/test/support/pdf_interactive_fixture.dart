import 'dart:convert';
import 'dart:typed_data';

/// Two pages share a passive form field and the same optional-content groups.
Uint8List interactivePdfFixture() {
  const page =
      '/Type/Page /Parent 2 0 R /MediaBox[0 0 300 400] '
      '/Resources<</Font<</F1 6 0 R>> /Properties<</Detail 10 0 R /Fixed 11 0 R>>>>';
  const contents =
      'BT /F1 12 Tf 25 340 Td (BASE MARK) Tj ET\n'
      '/OC /Detail BDC BT /F1 12 Tf 25 310 Td (DETAIL MARK) Tj ET EMC\n'
      '/OC /Fixed BDC BT /F1 12 Tf 25 280 Td (FIXED MARK) Tj ET EMC\n';
  final objects = [
    '<</Type/Catalog /Pages 2 0 R /AcroForm 5 0 R '
        '/OCProperties<</OCGs[10 0 R 11 0 R] /D<</BaseState/OFF /ON[11 0 R] '
        '/Order[10 0 R 11 0 R] /Locked[11 0 R]>>>>>>',
    '<</Type/Pages /Kids [3 0 R 4 0 R] /Count 2>>',
    '<<$page /Contents 12 0 R /Annots [8 0 R 13 0 R]>>',
    '<<$page /Contents 12 0 R /Annots [9 0 R]>>',
    '<</Fields [7 0 R] /DA(/F1 12 Tf 0 g) /DR<</Font<</F1 6 0 R>>>>>>',
    '<</Type/Font /Subtype/Type1 /BaseFont/Helvetica>>',
    '<</FT/Tx /T (Recipient) /V (Initial) /Kids [8 0 R 9 0 R]>>',
    '<</Type/Annot /Subtype/Widget /Rect [25 200 200 234] /F 4 /P 3 0 R /Parent 7 0 R>>',
    '<</Type/Annot /Subtype/Widget /Rect [25 200 200 234] /F 4 /P 4 0 R /Parent 7 0 R>>',
    '<</Type/OCG /Name (Details)>>',
    '<</Type/OCG /Name (Fixed layer)>>',
    '<</Length ${contents.length}>>\nstream\n${contents}endstream',
    '<</Type/Annot /Subtype/Link /Rect[20 250 140 270] '
        '/A<</S/SetOCGState /State[/Toggle 10 0 R]>>>>',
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
