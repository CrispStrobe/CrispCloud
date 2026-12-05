import 'dart:io';
import 'dart:math' as math;

import 'package:quds_office_engine/src/fonts/sfnt_parser.dart';
import 'package:quds_office_engine/src/pdf/file/io/pdf_ocr_text_layer.dart';
import 'package:quds_office_engine/src/pdf/file/model/pdf_file.dart';
import 'package:quds_office_engine/src/pdf/file/text/pdf_extract.dart';

const probeText = 'CrispOffice archival OCR from Zürich 東京 𐐷';
const probeInput =
    'CrispOffice archival OCR \u0000from Zü\uFEFFrich 東\uFFFE京 𐐷';

void main(List<String> args) {
  final [archive, plain, outputDir, fontPath, profile] = args;
  final font = SfntFont.parse(File(fontPath).readAsBytesSync());
  for (final (source, name, declaredProfile) in [
    (archive, 'archival-searchable.pdf', 'PDF/A-${profile.toUpperCase()}'),
    (plain, 'ordinary-searchable.pdf', null),
  ]) {
    final bytes = File(source).readAsBytesSync();
    final original = PdfFile.open(bytes);
    if (original.pdfAProfile != declaredProfile ||
        PdfExtract.documentText(original).trim().isNotEmpty) {
      throw StateError(
        '$source must be an image-only scan with the expected profile',
      );
    }
    final box = original.pageAt(0).cropBox;
    final output = PdfOcrTextLayer.write(bytes, {
      0: [
        (
          text: probeInput,
          x: box.llx + box.width * .1,
          y: box.lly + box.height * .45,
          dx: box.width * .75,
          dy: 0.0,
          height: math.min(14.0, box.height / 10),
          words: null,
        ),
      ],
    }, font: font);
    final reopened = PdfFile.open(output);
    if (reopened.pdfAProfile != declaredProfile ||
        reopened.info.xmp != original.info.xmp ||
        !PdfExtract.documentText(reopened).contains(probeText)) {
      throw StateError(
        'OCR changed the declaration or lost the probe text in $name',
      );
    }
    File('$outputDir/$name').writeAsBytesSync(output);
  }
}
