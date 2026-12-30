import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';

/// Compare two independent save/reopen cycles with the same renderer. The
/// existing schema and LibreOffice oracles check interoperability separately.
void main() {
  final dir = Directory('build/release-roundtrip')..createSync(recursive: true);
  final font = SfntFont.parse(
    File(
      '../quds_office_editor/example/fonts/Tajawal-Regular.ttf',
    ).readAsBytesSync(),
  );
  Uint8List fixture(String name) =>
      File('test/fixtures/fidelity/$name').readAsBytesSync();
  final pages = <String, int>{};
  void require(bool valid, String message) {
    if (!valid) throw StateError(message);
  }

  void compare(String name, Uint8List first, Uint8List second) {
    final work = dir.createTempSync('$name-');
    List<File> render(String label, Uint8List data) {
      final pdf = OfficePdfExport.fromBytes(data, font: font);
      final file = File('${work.path}/$label.pdf')..writeAsBytesSync(pdf);
      final count = PdfFile.open(pdf).pageCount;
      final prefix = '${work.path}/$label';
      final run = Process.runSync('pdftoppm', ['-r', '72', file.path, prefix]);
      require(run.exitCode == 0, 'pdftoppm: ${run.stderr}');
      final images =
          work
              .listSync()
              .whereType<File>()
              .where(
                (f) => f.path.startsWith('$prefix-') && f.path.endsWith('.ppm'),
              )
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      require(
        count > 0 && images.length == count,
        '$name missing rendered pages',
      );
      return images;
    }

    final before = render('first', first);
    final after = render('second', second);
    require(before.length == after.length, '$name changed page count');
    for (var i = 0; i < before.length; i++) {
      final a = before[i].readAsBytesSync();
      final b = after[i].readAsBytesSync();
      require(a.length == b.length, '$name page ${i + 1} size changed');
      for (var j = 0; j < a.length; j++) {
        if (a[j] != b[j]) {
          throw StateError('$name page ${i + 1} changed, see ${work.path}');
        }
      }
    }
    pages[name] = before.length;
    work.deleteSync(recursive: true);
  }

  final doc = WordDeserializer().readBytes(fixture('word.docx'));
  const heading = 'مُراجعة 123 — Review';
  final first = doc.paragraphs.first;
  WmlRunEdit.replaceRange(first, 0, first.text.length, heading);
  final docx = WordSerializer().writeBytes(doc);
  final reopened = WordDeserializer().readBytes(docx);
  require(
    reopened.paragraphs.first.text == heading &&
        reopened.footnotes.length == doc.footnotes.length,
    'DOCX text or footnotes lost',
  );
  compare('docx', docx, WordSerializer().writeBytes(reopened));

  final book = SheetDeserializer().readBytes(fixture('native.xlsx'));
  book.sheets.first.cellA1('B2').value = 7;
  final xlsx = SheetSerializer().writeBytes(book);
  final loaded = SheetDeserializer().readBytes(xlsx);
  require(
    loaded.sheets.first.cellA1('B2').value == 7 &&
        loaded.sheets.last.pivots.single.name == 'NativePivot',
    'XLSX edit or pivot lost',
  );
  compare('xlsx', xlsx, SheetSerializer().writeBytes(loaded));

  final deck = SlideDeserializer().readBytes(fixture('native.pptx'));
  deck.slides.first.notes = 'Edited speaker notes';
  final pptx = SlideSerializer().writeBytes(deck);
  final changed = SlideDeserializer().readBytes(pptx);
  require(
    changed.slides.first.notes.contains('Edited speaker notes') &&
        changed.slides.length == deck.slides.length,
    'PPTX notes or slides lost',
  );
  compare('pptx', pptx, SlideSerializer().writeBytes(changed));

  final timer = Stopwatch()..start();
  final large = WmlDocument(
    sections: [
      WmlSection(
        blocks: [
          for (var i = 0; i < 1200; i++)
            WmlParagraph(
              inlines: [
                WmlRun(
                  text: 'Paragraph $i — ${"مراجعة النص example text " * 4}',
                ),
              ],
            ),
        ],
      ),
    ],
  );
  final bytes = WordSerializer().writeBytes(large);
  final restored = WordDeserializer().readBytes(bytes);
  require(restored.paragraphs.length == 1200, 'Paragraph loss');
  final pdf = OfficePdfExport.word(restored, font: font);
  final count = PdfFile.open(pdf).pageCount;
  timer.stop();
  final metrics = <String, Object>{
    'roundTripPages': pages,
    'paragraphs': 1200,
    'pages': count,
    'elapsedMs': timer.elapsedMilliseconds,
    'peakRssMiB': ProcessInfo.maxRss ~/ (1024 * 1024),
  };
  final json = jsonEncode(metrics);
  File('${dir.path}/report.json').writeAsStringSync(json);
  stdout.writeln(json);
  require(count > 1, 'Large document did not paginate');
}
