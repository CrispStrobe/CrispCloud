import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

const _rdf = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
const _dc = 'http://purl.org/dc/elements/1.1/';
const _pdfa = 'http://www.aiim.org/pdfa/ns/id/';
const _pdfua = 'http://www.aiim.org/pdfua/ns/id/';
const _flags =
    '/Lang (de-DE) /MarkInfo <</Marked true /Suspects false>> '
    '/ViewerPreferences <</DisplayDocTitle true>>';
const _title =
    '<d:title><r:Alt><r:li xml:lang="fr">Titre</r:li>'
    '<r:li xml:lang="x-default">Main title</r:li></r:Alt></d:title>';

void main() {
  test('ordinary PDF reports facts without implying a failed profile', () {
    final report = PdfConformanceInspection.inspect(_file());
    expect(report.metadataStatus, PdfConformanceMetadataStatus.absent);
    expect(report.effectivePdfVersion, '1.7');
    expect(report.pdfA, isNull);
    expect(report.pdfUa, isNull);
    expect(report.hasStructureTree, isFalse);
    expect(report.marked, isNull);
    expect(report.suspects, isNull);
    expect(report.documentLanguage, isEmpty);
    expect(report.xmpTitle, isEmpty);
    expect(report.displayDocTitle, isFalse);
    expect(report.issues, isEmpty);
  });

  test('reports namespaced PDF/UA-1 and PDF/A-2u declarations together', () {
    final file = _file(
      catalog: _flags,
      structure: _Structure.tree,
      packet: _document(
        attributes: 'arch:part=" 2 " arch:conformance="U"',
        content: '<ua:part>1</ua:part>$_title',
      ),
    );
    final report = PdfConformanceInspection.inspect(file);
    expect(report.metadataStatus, PdfConformanceMetadataStatus.parsed);
    expect(report.pdfA?.label, 'PDF/A-2U');
    expect(report.pdfA?.family, PdfProfileFamily.archival);
    expect(report.pdfUa?.label, 'PDF/UA-1');
    expect(report.pdfUa?.family, PdfProfileFamily.accessibility);
    expect(report.hasPdfAIdentification, isTrue);
    expect(report.hasPdfUaIdentification, isTrue);
    expect(report.hasStructureTree, isTrue);
    expect(report.marked, isTrue);
    expect(report.suspects, isFalse);
    expect(report.displayDocTitle, isTrue);
    expect(report.documentLanguage, 'de-DE');
    expect(report.xmpTitle, 'Main title');
    expect(report.issues, isEmpty);
  });

  test('PDF/UA-2 honors catalog upgrade but PDF/A-4 checks the header', () {
    final packet = _document(
      attributes: 'ua:part="2" ua:rev="2024" arch:part="4" arch:rev="2020"',
      content: _title,
    );
    final upgraded = PdfConformanceInspection.inspect(
      _file(
        catalog: '$_flags /Version /2.0',
        structure: _Structure.tree,
        packet: packet,
      ),
    );
    expect(upgraded.effectivePdfVersion, '2.0');
    expect(upgraded.pdfUa?.revision, 2024);
    expect(upgraded.pdfA?.revision, 2020);
    expect(upgraded.pdfA?.label, 'PDF/A-4');
    expect(upgraded.issues, [PdfConformanceIssue.pdfAVersionMismatch]);

    final original = PdfConformanceInspection.inspect(
      _file(
        version: '2.0',
        catalog:
            '/Version /1.7 /Lang (en) /ViewerPreferences <</DisplayDocTitle true>>',
        structure: _Structure.tree,
        packet: packet,
      ),
    );
    expect(original.marked, isNull);
    expect(original.effectivePdfVersion, '2.0');
    expect(original.issues, isEmpty);

    final otherMinor = PdfConformanceInspection.inspect(
      _file(version: '2.9', packet: packet),
    );
    expect(
      otherMinor.issues,
      contains(PdfConformanceIssue.pdfUaVersionMismatch),
    );
    expect(
      otherMinor.issues,
      isNot(contains(PdfConformanceIssue.pdfAVersionMismatch)),
    );
  });

  test(
    'separates revision and amendment awareness from malformed edition IDs',
    () {
      final report = PdfConformanceInspection.inspect(
        _file(
          version: '2.0',
          catalog: _flags,
          structure: _Structure.tree,
          packet: _document(
            attributes:
                'ua:part="2" ua:rev="2099" ua:amd="1:2100" '
                'arch:part="4" arch:conformance="F"',
            content: _title,
          ),
        ),
      );
      expect(report.pdfUa?.label, 'PDF/UA-2');
      expect(report.pdfUa?.revision, 2099);
      expect(report.pdfUa?.amendment, '1:2100');
      expect(report.pdfA?.label, 'PDF/A-4F');
      expect(report.pdfA?.revision, isNull);
      expect(report.issues, [
        PdfConformanceIssue.pdfAIdentificationMalformed,
        PdfConformanceIssue.pdfUaUnsupportedEdition,
      ]);

      final future = PdfConformanceInspection.inspect(
        _file(packet: _document(attributes: 'ua:part="9"')),
      );
      expect(future.pdfUa?.label, 'PDF/UA-9');
      expect(future.issues, [PdfConformanceIssue.pdfUaUnsupportedEdition]);
    },
  );

  test(
    'ignores profiles attached to another RDF subject or wrong namespace',
    () {
      const packet =
          '<r:RDF xmlns:r="$_rdf" xmlns:ua="$_pdfua">'
          '<r:Description r:about="other" ua:part="2" />'
          '<r:Description r:nodeID="other" ua:part="2" />'
          '<r:Description r:ID="other" ua:part="2" />'
          '<r:Description r:about="" xmlns:ua="urn:not-pdfua" ua:part="2" />'
          '</r:RDF>';
      final report = PdfConformanceInspection.inspect(_file(packet: packet));
      expect(report.metadataStatus, PdfConformanceMetadataStatus.parsed);
      expect(report.hasPdfUaIdentification, isFalse);
      expect(report.pdfUa, isNull);
      expect(report.issues, isEmpty);
    },
  );

  test('reports conflicting or non-scalar identification without guessing', () {
    final report = PdfConformanceInspection.inspect(
      _file(
        packet: _document(
          attributes: 'ua:part="1"',
          content: '<ua:part>2</ua:part><arch:part><r:Seq /></arch:part>',
        ),
      ),
    );
    expect(report.hasPdfUaIdentification, isTrue);
    expect(report.hasPdfAIdentification, isTrue);
    expect(report.pdfUa, isNull);
    expect(report.pdfA, isNull);
    expect(report.issues, [
      PdfConformanceIssue.pdfAIdentificationMalformed,
      PdfConformanceIssue.pdfUaIdentificationMalformed,
    ]);
  });

  test('distinguishes malformed XML and missing metadata objects', () {
    for (final invalid in [
      '<r:RDF xmlns:r="$_rdf"><r:Description></r:RDF>',
      '<!DOCTYPE r:RDF SYSTEM "file:///tmp/no-reader">'
          '${_document(attributes: 'ua:part="1"')}',
      _document(content: '<xa:part>1</xa:part>'),
      '<r:RDF xmlns:r="$_rdf">${'<foo>' * 129}${'</foo>' * 129}</r:RDF>',
    ]) {
      final report = PdfConformanceInspection.inspect(_file(packet: invalid));
      expect(report.metadataStatus, PdfConformanceMetadataStatus.malformed);
      expect(report.hasPdfUaIdentification, isFalse);
      expect(report.issues, [PdfConformanceIssue.metadataMalformed]);
    }
    final unresolved = PdfConformanceInspection.inspect(
      _file(catalog: '/Metadata 99 0 R'),
    );
    expect(unresolved.metadataStatus, PdfConformanceMetadataStatus.unreadable);
    expect(unresolved.issues, [PdfConformanceIssue.metadataUnreadable]);
  });

  test('UTF-16 XMP preserves actual title and pending title edits', () {
    final file = _file(
      packet: _document(content: '<d:title>عنوان</d:title>'),
      utf16: true,
    );
    final loaded = file.parsedDocumentXmp;
    expect(loaded, isNotNull);
    expect(PdfConformanceInspection.inspect(file).xmpTitle, 'عنوان');
    expect(file.parsedDocumentXmp, same(loaded));
    expect(file.setInfo(title: 'New title'), isTrue);
    expect(PdfConformanceInspection.inspect(file).xmpTitle, 'New title');
  });

  test('an out-of-bounds tag tree is reported without a profile claim', () {
    final file = _file(structure: _Structure.deep);
    final report = PdfConformanceInspection.inspect(file);
    expect(report.hasStructureTree, isTrue);
    expect(report.issues, [PdfConformanceIssue.structureTreeTruncated]);
  });

  test(
    'reports practical filing contradictions without using legacy Info title',
    () {
      final report = PdfConformanceInspection.inspect(
        _file(
          catalog: '/MarkInfo <</Marked false /Suspects true>>',
          packet: _document(attributes: 'ua:part="1"'),
        ),
      );
      expect(report.marked, isFalse);
      expect(report.suspects, isTrue);
      expect(report.xmpTitle, isEmpty);
      expect(report.issues, [
        PdfConformanceIssue.structureTreeMissing,
        PdfConformanceIssue.markedFlagMissing,
        PdfConformanceIssue.suspectsFlagSet,
        PdfConformanceIssue.xmpTitleMissing,
        PdfConformanceIssue.displayDocTitleDisabled,
      ]);

      final emptyTree = PdfConformanceInspection.inspect(
        _file(
          packet: _document(
            attributes: 'ua:part="2" ua:rev="2024"',
            content: _title,
          ),
          structure: _Structure.empty,
        ),
      );
      expect(emptyTree.hasStructureTree, isTrue);
      expect(emptyTree.issues, [
        PdfConformanceIssue.pdfUaVersionMismatch,
        PdfConformanceIssue.structureTreeEmpty,
        PdfConformanceIssue.displayDocTitleDisabled,
        PdfConformanceIssue.documentLanguageMissing,
      ]);
    },
  );
}

String _document({String attributes = '', String content = ''}) =>
    '<r:RDF xmlns:r="$_rdf" xmlns:d="$_dc" '
    'xmlns:arch="$_pdfa" xmlns:ua="$_pdfua">'
    '<r:Description r:about="" $attributes>$content</r:Description></r:RDF>';

enum _Structure { absent, empty, tree, deep }

PdfFile _file({
  String version = '1.7',
  String catalog = '',
  _Structure structure = _Structure.absent,
  String? packet,
  bool utf16 = false,
}) {
  final metadata = switch (packet) {
    null => null,
    _ when utf16 => [
      0xfe,
      0xff,
      for (final unit in packet.codeUnits) ...[unit >> 8, unit & 0xff],
    ],
    _ => utf8.encode(packet),
  };
  final engine = BytesBuilder(copy: false);
  void write(String value) => engine.add(ascii.encode(value));
  write('%PDF-$version\n');
  final offsets = [0];
  void object(String value, {List<int>? stream}) {
    final id = offsets.length;
    offsets.add(engine.length);
    write('$id 0 obj\n$value\n');
    if (stream != null) {
      write('stream\n');
      engine.add(stream);
      write('\nendstream\n');
    }
    write('endobj\n');
  }

  object(
    '<</Type /Catalog /Pages 2 0 R $catalog '
    '${metadata == null ? '' : '/Metadata 5 0 R'} '
    '${structure == _Structure.absent ? '' : '/StructTreeRoot 6 0 R'}>>',
  );
  object('<</Type /Pages /Kids [3 0 R] /Count 1>>');
  object(
    '<</Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources <<>>>>',
  );
  object('<</Title (Legacy Info title)>>');
  if (metadata != null) {
    object(
      '<</Type /Metadata /Subtype /XML /Length ${metadata.length}>>',
      stream: metadata,
    );
  } else {
    object('null');
  }
  switch (structure) {
    case _Structure.absent:
      break;
    case _Structure.empty:
      object('<</Type /StructTreeRoot /K []>>');
    case _Structure.tree:
      object('<</Type /StructTreeRoot /K [7 0 R]>>');
      object('<</Type /StructElem /S /Document /P 6 0 R /Pg 3 0 R /K 0>>');
    case _Structure.deep:
      object('<</Type /StructTreeRoot /K [7 0 R]>>');
      for (int id = 7; id < 75; id++) {
        object(
          '<</Type /StructElem /S /Div /P ${id - 1} 0 R /K ${id + 1} 0 R>>',
        );
      }
      object('<</Type /StructElem /S /P /P 74 0 R /Pg 3 0 R /K 0>>');
  }
  final xref = engine.length;
  write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  write(
    'trailer\n<</Size ${offsets.length} /Root 1 0 R /Info 4 0 R>>'
    '\nstartxref\n$xref\n%%EOF\n',
  );
  return PdfFile.open(engine.takeBytes());
}
