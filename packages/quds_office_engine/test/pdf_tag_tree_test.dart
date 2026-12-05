import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

void main() {
  test(
    'preserves tag roles and the ordered, scoped references of mixed /K',
    () {
      final file = PdfFile.open(_write(_objects()));
      final root = file.structTree!;
      final document = root.kids.single;
      expect(root.role, 'StructTreeRoot');
      expect(root.language, 'en-GB');
      expect(root.truncated, isFalse);
      expect(document.role, 'Document');
      expect(document.pageIndex, 0);
      expect(document.language, 'de-DE');
      expect(document.kids.map((node) => node.sourceRole), [
        'Intro',
        'ArticleHead',
        'CycleA',
        'Clip',
      ]);

      final paragraph = document.kids.first;
      expect(paragraph.role, 'P');
      expect(paragraph.title, 'Aurelia 名');
      expect(paragraph.alt, 'An introduction');
      expect(paragraph.hasAlt, isTrue);
      expect(paragraph.expansion, 'Long form');
      expect(paragraph.kids.single.mcid, 1);
      expect(paragraph.kids.single.pageIndex, 0);
      expect(paragraph.kids.single.language, 'de-DE');

      final heading = document.kids[1];
      expect(heading.role, 'H2');
      expect(heading.namespaceUri, 'urn:examples:structure');
      expect(heading.language, 'ar');
      expect(heading.hasActualText, isTrue);
      expect(heading.actualText, isEmpty);
      expect(heading.kids.map((node) => node.role), ['MCR', 'MCR', 'OBJR']);
      expect(heading.kids.map((node) => node.pageIndex), [1, 1, 0]);
      expect(heading.kids.map((node) => node.language), ['ar', 'ar', 'ar']);
      expect(heading.kids.map((node) => node.mcid), [2, 3, null]);
      expect(heading.kids[1].streamObjectId, 17);
      expect(heading.kids[1].streamGeneration, 1);
      expect(heading.kids[2].objectId, 11);
      expect(heading.kids[2].objectGeneration, 2);
      expect(heading.kids[2].objectText, 'Work email');

      final unknown = document.kids[2];
      expect(unknown.role, 'CycleA');
      expect(unknown.hasUnresolvedPage, isTrue);
      expect(unknown.hasActualText, isFalse);
      expect(unknown.kids.single.hasUnresolvedPage, isTrue);
      expect(unknown.kids.single.pageIndex, isNull);

      final clip = document.kids.last;
      expect(clip.role, 'Span');
      expect(clip.hasAlt, isTrue);
      expect(clip.alt, isEmpty);
      expect(clip.hasActualText, isFalse);
      expect(clip.language, isEmpty);
    },
  );

  test('cuts cyclic or shared structure elements and keeps later siblings', () {
    final objects = _objects()
      ..[6] = '<< /S /Document /K [6 0 R 7 0 R 7 0 R 8 0 R] >>'
      ..[7] = '<< /S /Intro /K [6 0 R 0] >>';
    final document = PdfFile.open(_write(objects)).structTree!.kids.single;
    expect(document.kids.map((node) => node.sourceRole), [
      'Intro',
      'ArticleHead',
    ]);
    expect(document.kids.first.kids.single.mcid, 0);
  });

  test('bounds depth while still reading adjacent well-formed branches', () {
    final objects = _objects()..[6] = '<< /S /Document /K [30 0 R 7 0 R] >>';
    for (var index = 30; index < 106; index++) {
      objects[index] = '<< /S /Div /K ${index + 1} 0 R >>';
    }
    objects[106] = '<< /S /P /ActualText (too deep) >>';
    final root = PdfFile.open(_write(objects)).structTree!;
    expect(root.truncated, isTrue);
    final document = root.kids.single;
    expect(document.kids.last.role, 'P');
    var step = document.kids.first;
    var depth = 1;
    while (step.kids.isNotEmpty) {
      step = step.kids.single;
      depth++;
    }
    expect(depth, 63);
    expect(step.actualText, isEmpty);
  });

  test('updates effective page and language after edits', () {
    final file = PdfFile.open(_write(_objects()));
    file.insertBlankPage(0);
    var root = file.structTree!;
    expect(root.kids.single.kids[1].kids.map((node) => node.pageIndex), [
      2,
      2,
      1,
    ]);

    file.deletePage(1);
    root = file.structTree!;
    final document = root.kids.single;
    final heading = document.kids[1];
    expect(document.hasUnresolvedPage, isTrue);
    expect(document.kids.first.hasUnresolvedPage, isTrue);
    expect(document.kids.first.alt, isEmpty);
    expect(heading.pageIndex, 1);
    expect(heading.kids.last.pageIndex, isNull);
    expect(heading.kids.last.hasUnresolvedPage, isTrue);
    expect(heading.kids.last.objectText, isEmpty);

    expect(file.setInfo(language: 'fr-FR'), isTrue);
    root = file.structTree!;
    expect(root.language, 'fr-FR');
    expect(root.kids.single.language, 'de-DE');

    final reloaded = PdfFile.open(
      PdfIncrementalSave.write(originalBytes: file.originalBytes, file: file),
    );
    expect(reloaded.structTree!.language, 'fr-FR');
    expect(reloaded.structTree!.kids.single.kids[1].pageIndex, 1);
  });

  test('uses the root tag even when its optional /Type is absent', () {
    final objects = _objects()..[5] = '<< /K 6 0 R >>';
    expect(PdfFile.open(_write(objects)).structTree!.role, 'StructTreeRoot');
    objects[1] = '<< /Type /Catalog /Pages 2 0 R >>';
    expect(PdfFile.open(_write(objects)).structTree, isNull);
  });
}

Map<int, String> _objects() => {
  1: '<< /Type /Catalog /Pages 2 0 R /StructTreeRoot 5 0 R /Lang (en-GB) >>',
  2: '<< /Type /Pages /Kids [3 0 R 4 2 R] /Count 2 >>',
  3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources <<>> >>',
  4: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources <<>> >>',
  5:
      '<< /Type /StructTreeRoot /K 6 0 R /Namespaces [14 0 R 15 0 R] '
      '/RoleMap << /Intro /Intermediate /Intermediate /P '
      '/CycleA /CycleB /CycleB /CycleA >> >>',
  6:
      '<< /Type /StructElem /S /Document /Pg 3 0 R /Lang 16 0 R '
      '/K [7 0 R 8 0 R 12 0 R 13 0 R] >>',
  7:
      '<< /S /Intro /T <FEFF0041007500720065006C006900610020540D> '
      '/Alt (An introduction) /E (Long form) /K 1 >>',
  8:
      '<< /Type /StructElem /S /ArticleHead /NS 14 0 R /Pg 4 2 R /Lang (ar) '
      '/ActualText () /K [2 9 0 R << /Type /OBJR /Pg 3 0 R /Obj 11 2 R >>] >>',
  9: '<< /Type /MCR /MCID 3 /Stm 17 1 R >>',
  10: '<< /FT /Tx /T (email) /TU (Work email) >>',
  11: '<< /Type /Annot /Subtype /Widget /Parent 10 0 R >>',
  12: '<< /S /CycleA /Pg 4 0 R /ActualText (Wrong generation) /K 0 >>',
  13: '<< /S /Clip /NS 14 0 R /Alt () /Lang () >>',
  14:
      '<< /Type /Namespace /NS (urn:examples:structure) '
      '/RoleMapNS << /ArticleHead [ /H2 15 0 R ] /Clip /Span >> >>',
  15: '<< /Type /Namespace /NS (http://iso.org/pdf2/ssn) >>',
  16: '(de-DE)',
  17: '<< /Type /XObject /Subtype /Form /Length 0 >>\nstream\n\nendstream',
};

Uint8List _write(Map<int, String> objects) {
  const versions = {4: 2, 11: 2, 17: 1};
  final out = StringBuffer('%PDF-2.0\n');
  final offsets = <int, int>{};
  for (final entry in objects.entries) {
    offsets[entry.key] = out.length;
    out.writeln('${entry.key} ${versions[entry.key] ?? 0} obj');
    out.writeln(entry.value);
    out.writeln('endobj');
  }
  final xref = out.length;
  final size = objects.keys.reduce((a, b) => a > b ? a : b) + 1;
  out.writeln('xref\n0 $size');
  out.writeln('0000000000 65535 f ');
  for (var id = 1; id < size; id++) {
    final offset = offsets[id];
    if (offset == null) {
      out.writeln('0000000000 00000 f ');
    } else {
      final gen = (versions[id] ?? 0).toString().padLeft(5, '0');
      out.writeln('${offset.toString().padLeft(10, '0')} $gen n ');
    }
  }
  out.writeln('trailer\n<< /Size $size /Root 1 0 R >>');
  out.writeln('startxref\n$xref\n%%EOF');
  return Uint8List.fromList(ascii.encode(out.toString()));
}
