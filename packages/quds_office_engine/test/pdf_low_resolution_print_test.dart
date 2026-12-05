import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

PdfFile _open(String fixture, {String? password}) => PdfFile.open(
  File('test/fixtures/pdf_security/$fixture.pdf').readAsBytesSync(),
  password: password,
);

void main() {
  test('distinguishes denied, restricted, and full-quality printing', () {
    final clear = _open('source');
    final revision2 = _open('r2', password: 'legacy');
    final restricted = [
      _open('r3', password: 'legacy'),
      _open('r4', password: 'legacy'),
      _open('r6-empty'),
      _open('r6-empty', password: 'owner password'),
    ];
    final denied = _open('r6-unicode', password: 'Rätsel-北');
    final full = _open('r6-normalized', password: 'pass café IX');
    expect(clear.printQuality, PdfPrintQuality.full);
    expect(revision2.printQuality, PdfPrintQuality.full);
    expect(denied.printQuality, PdfPrintQuality.denied);
    expect(full.printQuality, PdfPrintQuality.full);
    for (final file in restricted) {
      expect(file.printQuality, PdfPrintQuality.lowResolution);
      expect(() => file.printPages([0]), throwsUnsupportedError);
      expect(() => file.extractPages([0]), throwsUnsupportedError);
      expect(PdfLowResolutionPrint.plan(file, [0]), hasLength(1));
    }
    for (final file in [clear, revision2, denied, full]) {
      expect(
        () => PdfLowResolutionPrint.plan(file, [0]),
        throwsUnsupportedError,
      );
    }
    expect(() => denied.printPages([0]), throwsUnsupportedError);
    expect(PdfFile.open(full.printPages([0])).displayList(0).runs, isNotEmpty);
    full.permissions = null;
    expect(full.printQuality, PdfPrintQuality.denied);
    expect(() => full.printPages([0]), throwsUnsupportedError);
  });

  test('plans exact cropped and rotated page geometry in requested order', () {
    final file = _open('r6-low-geometry');
    final plans = PdfLowResolutionPrint.plan(file, [1, 0, 1]);
    expect(plans.map((page) => page.pageIndex), [1, 0, 1]);
    expect(plans.first, same(plans.last));
    expect((plans.first.width, plans.first.height), (240, 160));
    expect((plans.first.pixelWidth, plans.first.pixelHeight), (500, 333));
    final rotated = plans[1];
    expect(
      (rotated.sourcePage.cropBox.llx, rotated.sourcePage.cropBox.lly),
      (10.5, 20.25),
    );
    expect(rotated.sourcePage.rotate, 90);
    expect((rotated.width, rotated.height), (74.844, 26.5));
    expect((rotated.pixelWidth, rotated.pixelHeight), (155, 55));
    for (final page in plans) {
      expect(page.pixelWidth * 72 / page.width, lessThanOrEqualTo(150));
      expect(page.pixelHeight * 72 / page.height, lessThanOrEqualTo(150));
    }
    expect(() => plans.clear(), throwsUnsupportedError);
  });

  test('bounds dimensions and rejects invalid jobs before rendering', () {
    final file = _open('r6-low-geometry');
    expect(() => PdfLowResolutionPrint.plan(file, []), throwsArgumentError);
    expect(() => PdfLowResolutionPrint.plan(file, [0, -1]), throwsRangeError);
    expect(() => PdfLowResolutionPrint.plan(file, [2]), throwsRangeError);
    expect(
      () => PdfLowResolutionPrint.plan(
        file,
        List.filled(PdfLowResolutionPrint.maxPageCount + 1, 0),
      ),
      throwsArgumentError,
    );
    file.pageDict(1)['UserUnit'] = const PdfCosInt(80);
    final large = PdfLowResolutionPrint.plan(file, [1]).single;
    expect((large.width, large.height), (9600, 6400));
    expect(large.pixelWidth, PdfLowResolutionPrint.maxRasterEdge);
    expect(large.pixelHeight, 2730);
    for (final unit in [
      const PdfCosInt(0),
      const PdfCosInt(-1),
      const PdfCosInt(1000),
      const PdfCosReal(double.infinity),
      const PdfCosName('Invalid'),
    ]) {
      file.pageDict(1)['UserUnit'] = unit;
      expect(
        () => PdfLowResolutionPrint.plan(file, [1]),
        throwsFormatException,
      );
    }
    file.redactions.add(
      const PdfRedactRect(
        pageIndex: 0,
        rect: PdfRect(x: 0, y: 0, width: 10, height: 10),
      ),
    );
    expect(() => PdfLowResolutionPrint.plan(file, [0]), throwsUnsupportedError);
  });

  test('writes only opaque supplied pixels and generic print metadata', () {
    final original = _open('r6-low-geometry');
    expect(original.info.title, 'Private fixture title');
    expect(original.embeddedFiles, hasLength(1));
    expect(original.pageLabelRanges, hasLength(1));
    expect(original.displayList(0).plainText, 'Private print fixture');
    final specs = PdfLowResolutionPrint.plan(original, [1, 0]);
    final encoded = <PdfLowResolutionPrintPage>[];
    expect(
      () => PdfLowResolutionPrint.encodePage(specs.first, rgba: Uint8List(4)),
      throwsFormatException,
    );
    expect(() => PdfLowResolutionPrint.writePages([]), throwsArgumentError);
    for (final spec in specs) {
      final rgba = Uint8List(spec.pixelWidth * spec.pixelHeight * 4)
        ..setAll(0, [0, 128, 255, 255, 7, 17, 137, 0, 0, 0, 0, 128]);
      final page = PdfLowResolutionPrint.encodePage(spec, rgba: rgba);
      expect(page.encodedByteLength, greaterThan(0));
      encoded.add(page);
    }
    final bytes = PdfLowResolutionPrint.writePages(encoded);
    final output = PdfFile.open(bytes);
    expect(output.pageCount, 2);
    expect(output.encrypted, isFalse);
    expect(output.pdfAProfile, isNull);
    expect(output.pageLabelRanges, isEmpty);
    expect(output.form.fields, isEmpty);
    expect(output.embeddedFiles, isEmpty);
    expect(output.info.title, 'Print job');
    expect(output.info.author, isEmpty);
    expect(latin1.decode(bytes), isNot(contains('Private')));
    for (final (index, spec) in specs.indexed) {
      final list = output.displayList(index);
      final image = list.ops.whereType<PdfDrawImage>().single;
      expect(list.page.rotate, 0);
      expect((list.page.width, list.page.height), (spec.width, spec.height));
      expect(list.runs, isEmpty);
      expect(list.hotspots, isEmpty);
      expect(output.annotsOn(index), isEmpty);
      expect(
        (image.pixelWidth, image.pixelHeight),
        (spec.pixelWidth, spec.pixelHeight),
      );
      expect(image.width, closeTo(spec.width, 0.001));
      expect(image.height, closeTo(spec.height, 0.001));
      expect(image.hasAlpha, isFalse);
      expect(image.bytes.take(9), [0, 128, 255, 255, 255, 255, 127, 127, 127]);
    }
  });
}
