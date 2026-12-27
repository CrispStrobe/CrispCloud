import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(OfficeHostFonts.ensureRegistered);

  test('unloaded document fonts use explicit bundled paint fallbacks', () {
    for (final family in ['Calibri', 'Carlito', 'Roboto', 'Missing Face']) {
      expect(OfficeHostFonts.registeredFamily(family), isNull);
      expect(
        PaintRunText.familyFor(text: 'Example', runFamily: family),
        'Liberation Sans',
      );
    }
    expect(
      PaintRunText.familyFor(text: 'مرحبا', runFamily: 'Missing Face'),
      'Noto Naskh Arabic',
    );
  });

  test('registered document faces keep their requested names', () {
    expect(
      OfficeHostFonts.registeredFamily(PaintRunText.latinFallbacks.first),
      'Liberation Sans',
      reason:
          'List labels must start with a loaded face, not test/system fonts',
    );
    expect(
      PaintRunText.familyFor(text: 'Example', runFamily: 'Times New Roman'),
      'Times New Roman',
    );
    expect(
      PaintRunText.familyFor(text: 'Example', runFamily: 'Arial'),
      'Arial',
    );
  });

  test('each right-to-left script gets a face that has its letters', () {
    const hebrew = 'בְּרֵאשִׁ֖ית';
    const syriac = 'ܫܠܡܐ';
    String family(String text, [String? run, String? theme]) =>
        PaintRunText.familyFor(text: text, runFamily: run, themeFamily: theme);
    // The placeholder for complex scripts and the Arabic theme face.
    expect(family(hebrew, 'Arial'), 'Liberation Sans');
    expect(family(hebrew, 'Arial', 'Noto Naskh Arabic'), 'Liberation Sans');
    expect(family(hebrew, 'Noto Naskh Arabic'), 'Liberation Sans');
    expect(family(hebrew, 'Times New Roman'), 'Times New Roman');
    expect(family(hebrew, 'Garamond'), 'Noto Serif Hebrew');
    expect(family(hebrew, 'Noto Serif Hebrew'), 'Noto Serif Hebrew');
    expect(family(syriac, 'Times New Roman'), 'Noto Sans Syriac');
    expect(family('سلام', 'Noto Serif Hebrew'), 'Noto Naskh Arabic');
    expect(family('سلام', 'Arial'), 'Noto Naskh Arabic');
    for (final text in [hebrew, syriac]) {
      for (final rune in text.runes) {
        expect(OfficeHostFonts.covers(family(text), rune), isTrue);
      }
    }
  });

  test('line metrics come from the face that paints the letter', () {
    final props = WmlRunProps()..csFont = 'Noto Naskh Arabic';
    final hebrew = OfficeHostFonts.wordMetrics(0x5D0, 12, props)!;
    final expected = OfficeHostFonts.paintMetrics(
      'Liberation Sans',
      12,
      codePoint: 0x5D0,
      weight: 400,
      italic: false,
    )!;
    expect(hebrew.font.familyName, expected.font.familyName);
  });

  test('polytonic Greek and Coptic have a bundled face', () {
    for (final rune in 'ἐν ἀρχῇ ἦν ᾧ ῥ'.runes) {
      expect(OfficeHostFonts.covers('Liberation Sans', rune), isTrue);
      expect(OfficeHostFonts.covers('Liberation Serif', rune), isTrue);
    }
    for (final rune in 'ⲁⲛⲟⲕϣϫ'.runes) {
      expect(OfficeHostFonts.covers('Noto Sans Coptic', rune), isTrue);
    }
    expect(PaintRunText.latinFallbacks, contains('Noto Sans Coptic'));
  });
}
