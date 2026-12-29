import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';
import 'package:quds_office_editor/src/embed/word_autocorrect.dart';

void main() {
  group('Word autocorrect', () {
    test('German and English double quotes are context aware', () {
      final deOpen = wordAutocorrectInsertion(
        text: '"',
        offset: 0,
        inserted: '"',
        language: 'de-DE',
      );
      expect(deOpen.text, '„');

      final deClose = wordAutocorrectInsertion(
        text: 'Wort"',
        offset: 4,
        inserted: '"',
        language: 'de-DE',
      );
      expect(deClose.text, 'Wort“');

      final enOpen = wordAutocorrectInsertion(
        text: '"',
        offset: 0,
        inserted: '"',
        language: 'en-US',
      );
      expect(enOpen.text, '“');
      final enClose = wordAutocorrectInsertion(
        text: 'word"',
        offset: 4,
        inserted: '"',
        language: 'en-US',
      );
      expect(enClose.text, 'word”');
    });

    test('apostrophes and single quotes are context aware', () {
      expect(
        wordAutocorrectInsertion(
          text: "don'",
          offset: 3,
          inserted: "'",
          language: 'en-US',
        ).text,
        'don’',
      );
      expect(
        wordAutocorrectInsertion(
          text: "'word",
          offset: 0,
          inserted: "'",
          language: 'en-US',
        ).text,
        '‘word',
      );
      expect(
        wordAutocorrectInsertion(
          text: "‚word'",
          offset: 5,
          inserted: "'",
          language: 'de-DE',
        ).text,
        '‚word‘',
      );
    });

    test('typed texts of many languages', () {
      for (final (language, typed, text) in [
        (
          'de-DE',
          "Wie geht's? 'Gut', Hans' Rad",
          'Wie geht’s? ‚Gut‘, Hans’ Rad',
        ),
        ('de-DE', "'Wie geht's dir?' (\"Gut\")", '‚Wie geht’s dir?‘ („Gut“)'),
        ('de-CH', '"Haus"', '«Haus»'),
        ('en-US', "'I don't' \"yes\"", '‘I don’t’ “yes”'),
        ('fr-FR', "L'eau \"pure\".", 'L’eau «\u00A0pure\u00A0».'),
        ('ru-RU', '"да"', '«да»'),
        ('pl-PL', '"tak"', '„tak”'),
        ('el-GR', "\"ἀλλ' ἐγώ\"", '«ἀλλ’ ἐγώ»'),
        ('fa-IR', '"بله"', '«بله»'),
        ('ar', '"نعم"', '“نعم”'),
        // Hebrew signs do not depend on the language of the document.
        ('he-IL', 'צה"ל, רש"י ג\'ורג\' "כן"', 'צה״ל, רש״י ג׳ורג׳ ”כן”'),
        ('de-DE', 'Der תנ"ך und "mehr"', 'Der תנ״ך und „mehr“'),
        // Here the sign begins a quotation.
        ('he-IL', 'ה"ארץ" ', 'ה”ארץ” '),
      ]) {
        final word = WordEditorController();
        addTearDown(word.dispose);
        word.document.proofingLanguage = language;
        for (final char in typed.split('')) {
          final next = '${word.input.value.text}$char';
          word.input.updateEditingValue(
            TextEditingValue(
              text: next,
              selection: TextSelection.collapsed(offset: next.length),
            ),
          );
          expect(word.caret.logicalIndex, word.input.value.text.length);
        }
        expect(word.document.paragraphs.first.text, text);
      }
    });

    test('spaced dash becomes an en dash and longer runs an em dash', () {
      expect(
        wordAutocorrectInsertion(
          text: 'asdf - ',
          offset: 6,
          inserted: ' ',
          language: 'de-DE',
        ).text,
        'asdf – ',
      );
      expect(
        wordAutocorrectInsertion(
          text: 'asdf -- ',
          offset: 7,
          inserted: ' ',
          language: 'de-DE',
        ).text,
        'asdf – ',
      );
      expect(
        wordAutocorrectInsertion(
          text: 'asdf --- ',
          offset: 8,
          inserted: ' ',
          language: 'de-DE',
        ).text,
        'asdf — ',
      );
      expect(
        wordAutocorrectInsertion(
          text: 'asdf - x ',
          offset: 7,
          inserted: ' ',
          language: 'de-DE',
        ).text,
        'asdf - x ',
      );
    });

    test('controller applies corrections through the IME path', () {
      final word = WordEditorController();
      word.document.proofingLanguage = 'de-DE';
      const typed = 'Hallo "Welt" - ';
      for (final char in typed.split('')) {
        word.applyImeText('${word.document.paragraphs.first.text}$char');
      }
      expect(word.document.paragraphs.first.text, 'Hallo „Welt“ – ');
    });

    test('committed corrections are synchronized with the input bridge', () {
      final word = WordEditorController();
      addTearDown(word.dispose);
      word.document.proofingLanguage = 'de-DE';
      for (final char in 'Hallo "Welt" -- '.split('')) {
        final next = '${word.input.value.text}$char';
        word.input.updateEditingValue(
          TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          ),
        );
        expect(word.input.value.text, word.document.paragraphs.first.text);
        expect(
          word.input.value.selection.extentOffset,
          word.caret.logicalIndex,
        );
      }
      expect(word.document.paragraphs.first.text, 'Hallo „Welt“ – ');
    });

    test('IME bridge keeps autocorrection on the following keystroke', () {
      final word = WordEditorController();
      addTearDown(word.dispose);
      word.document.proofingLanguage = 'de-DE';
      word.input.updateEditingValue(
        const TextEditingValue(
          text: '"',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      final correctedParagraph = word.document.paragraphs.first.text;
      final correctedInput = word.input.value;

      // The next platform value extends the bridge's editing state, which
      // must already contain the correction sent back to the IME.
      final nextText = '${word.input.value.text}a';
      word.input.updateEditingValue(
        TextEditingValue(
          text: nextText,
          selection: TextSelection.collapsed(offset: nextText.length),
        ),
      );

      expect(
        [
          correctedParagraph,
          correctedInput.text,
          word.document.paragraphs.first.text,
          word.input.value.text,
        ],
        ['„', '„', '„a', '„a'],
      );
      expect(
        correctedInput.selection,
        const TextSelection.collapsed(offset: 1),
      );
      expect(
        word.input.value.selection,
        const TextSelection.collapsed(offset: 2),
      );
      expect(word.caret.logicalIndex, 2);
    });
  });
}
