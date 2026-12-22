import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  test('slides are extracted in presentation order, not by part name', () {
    final builder = PptxDeckBuilder();
    for (var i = 1; i <= 12; i++) {
      builder.addTitleBodySlide(title: 'Slide $i', bullets: ['Point $i']);
    }
    final extract = OfficeTextExtractor.extract(
      builder.build(),
      name: 'deck.pptx',
    );
    expect(
      [for (final slide in extract.slides) slide.title],
      [for (var i = 1; i <= 12; i++) 'Slide $i'],
    );
  });
}
