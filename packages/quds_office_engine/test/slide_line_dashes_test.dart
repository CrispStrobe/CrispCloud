import 'dart:convert';
import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

PmlShape _line(String dashes) => parseSlideShapes(
  '<p:sld xmlns:p="${OfficeNamespaces.p}" xmlns:a="${OfficeNamespaces.a}">'
  '<p:cSld><p:spTree><p:sp><p:nvSpPr><p:cNvPr id="2" name="Box"/><p:cNvSpPr/>'
  '<p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="127000" y="127000"/>'
  '<a:ext cx="1270000" cy="635000"/></a:xfrm>'
  '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
  '<a:ln w="25400"><a:solidFill><a:srgbClr val="C00000"/></a:solidFill>'
  '$dashes</a:ln></p:spPr></p:sp></p:spTree></p:cSld></p:sld>',
).single;

void main() {
  test('dashes of lines are read, copied and written', () {
    for (final (xml, lengths) in [
      ('', <double>[]),
      ('<a:prstDash val="solid"/>', <double>[]),
      ('<a:prstDash val="somethingNew"/>', <double>[]),
      ('<a:prstDash val="lgDashDot"/>', [8.0, 3.0, 1.0, 3.0]),
      ('<a:custDash><a:ds d="250000" sp="150000"/></a:custDash>', [2.5, 1.5]),
      (
        '<a:custDash><a:ds d="0" sp="0"/><a:ds d="x"/></a:custDash>',
        <double>[],
      ),
    ]) {
      final shape = _line(xml);
      expect(shape.strokeDashes, lengths, reason: xml);
      final again = slideToXml(PmlSlide(id: 256, shapes: [shape.copy()]));
      if (lengths.isNotEmpty) expect(again, contains(xml));
      expect(
        parseSlideShapes(again).single.strokeDashes,
        lengths,
        reason: again,
      );
    }
  });

  test('PDF files have the dashes, and only for this line', () {
    final pdf = OfficePdfExport.presentation(
      PmlPresentation(
        slides: [
          PmlSlide(id: 256, shapes: [_line('<a:prstDash val="dash"/>')]),
        ],
      ),
    );
    final text = latin1.decode(pdf);
    final pages = [
      for (final match in RegExp('stream\n').allMatches(text))
        if (text[match.start - 1] != 'd')
          () {
            final end = text.indexOf('endstream', match.end);
            try {
              return latin1.decode(zlib.decode(pdf.sublist(match.end, end)));
            } on FormatException {
              return '';
            }
          }(),
    ].join('\n');
    final begin = pages.indexOf(RegExp(r'\[8(\.0+)? 6(\.0+)?\] 0(\.0+)? d'));
    expect(begin, greaterThan(0));
    expect(pages.indexOf('[] 0 d', begin), greaterThan(begin));
  });
}
