import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  test('capital letters', () {
    for (final (text, upper) in [
      ('Straße, z. B. für Öl', 'STRAẞE, Z. B. FÜR ÖL'),
      ('ὁ λόγος ἐν ἀρχῇ', 'Ο ΛΟΓΟΣ ΕΝ ΑΡΧῌ'),
      ('ᾠδή, τῷ', 'ῼΔΗ, Τῼ'),
      ('προϊόν, Μάιος, ταΰγετος', 'ΠΡΟΪΟΝ, ΜΑΪΟΣ, ΤΑΫΓΕΤΟΣ'),
      ('αυτή ή εκείνη', 'ΑΥΤΗ Ή ΕΚΕΙΝΗ'),
      ('שָׁלוֹם كِتَاب 😀', 'שָׁלוֹם كِتَاب 😀'),
      // One that would become two letters stays.
      ('ﬁn', 'ﬁN'),
    ]) {
      expect(officeTextCase(text, OfficeTextCase.upper), upper);
    }
  });

  test('small letters', () {
    for (final (text, lower) in [
      ('STRAẞE', 'straße'),
      ('ΛΟΓΟΣ, ΣΟΦΟΣ. Σ', 'λογος, σοφος. σ'),
      ('Ο\u0301Σ', 'ο\u0301ς'),
      ('ΟΔΥΣΣΕΥΣ', 'οδυσσευς'),
    ]) {
      expect(officeTextCase(text, OfficeTextCase.lower), lower);
    }
  });

  test('a capital at the beginning of words', () {
    for (final (text, words) in [
      ("(haus) don't „baum“ SCHWARZ-weiß", "(Haus) Don't „Baum“ Schwarz-Weiß"),
      ('ἐν ἀρχῇ ᾠδή ᾳ', 'Ἐν Ἀρχῇ ᾨδή ᾼ'),
      ('z.b. 2te al-fārābī', 'Z.b. 2te Al-Fārābī'),
    ]) {
      expect(officeTextCase(text, OfficeTextCase.words), words);
    }
  });

  test('a capital at the beginning of sentences', () {
    expect(
      officeTextCase(
        '„DAS HAUS.“ ein Baum? ja; 3.5 kg',
        OfficeTextCase.sentence,
      ),
      '„Das haus.“ Ein baum? Ja; 3.5 kg',
    );
  });

  test('a range is changed by the text around it', () {
    const text = 'ein haus. ein λόγος';
    String part(String word, OfficeTextCase to) {
      final start = text.lastIndexOf(word);
      return officeTextCase(text, to, start: start, end: start + word.length);
    }

    expect(part('haus', OfficeTextCase.sentence), 'haus');
    expect(part('ein', OfficeTextCase.sentence), 'Ein');
    expect(part('aus', OfficeTextCase.words), 'aus');
    expect(officeTextCase('ΟΣΑ', OfficeTextCase.lower, end: 2), 'οσ');
  });

  test('every character keeps its length', () {
    for (var unit = 0; unit < 0x10000; unit++) {
      if (unit >= 0xD800 && unit < 0xE000) continue;
      final text = 'α${String.fromCharCode(unit)}ι';
      for (final to in OfficeTextCase.values) {
        expect(officeTextCase(text, to), hasLength(3));
      }
    }
  });

  test('PROPER begins a word after every sign that is no letter', () {
    final book = SmlWorkbook();
    final context = FormulaContext(
      workbook: book,
      sheet: book.firstSheet,
      origin: SmlCellRef.parse('B1'),
    );
    for (final (text, proper) in [
      ('SCHWARZ-weiß (haus)', 'Schwarz-Weiß (Haus)'),
      ('2-way 76budGet', '2-Way 76Budget'),
      ('ἐν ἀρχῇ', 'Ἐν Ἀρχῇ'),
    ]) {
      expect(evaluateFormula('=PROPER("$text")', context), proper);
    }
  });

  test('a marked word is one word', () {
    final issues = OfficeSpell.check('שָׁלוֹם עולם', known: {'שָׁלוֹם'});
    expect([for (final issue in issues) issue.word], ['עולם']);
  });
}
