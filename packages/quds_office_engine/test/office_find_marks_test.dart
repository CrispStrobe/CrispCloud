import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/src/office/office_mark_folding.dart';
import 'package:test/test.dart';

List<String> _found(String text, OfficeFindOptions options) {
  final document = WmlDocument.empty(text: text);
  return [
    for (final hit in OfficeFind.inWord(document, options))
      text.substring(hit.start, hit.end),
  ];
}

void main() {
  test('letters without marks find those with marks', () {
    for (final (query, text, found) in [
      ('שלום', 'שלום, שָׁלוֹם וְשָׁלֽוֹם', ['שלום', 'שָׁלוֹם', 'שָׁלֽוֹם']),
      // One character for a letter and its point
      ('שלום', '\uFB2Aלום', ['\uFB2Aלום']),
      ('λογος', 'λόγος, ΛΌΓΟΣ, λο\u0301γος', ['λόγος', 'ΛΌΓΟΣ', 'λο\u0301γος']),
      ('ανθρωπω', 'ἐν ἀνθρώπῳ', ['ἀνθρώπῳ']),
      ('كتاب', 'كِتَابٌ وكتـاب', ['كِتَابٌ', 'كتـاب']),
      ('الاسلام', 'الإِسْلَامُ', ['الإِسْلَامُ']),
      ('كتابی', 'کتابي', ['کتابي']),
      ('ܫܠܡܐ', 'ܫܠܳܡܳܐ', ['ܫܠܳܡܳܐ']),
    ]) {
      expect(_found(text, OfficeFindOptions(query: query)), found);
    }
  });

  test('marks of the query must be there', () {
    expect(
      _found('שָׁלוֹם שלום שִׁלּוּם', const OfficeFindOptions(query: 'שָלום')),
      ['שָׁלוֹם'],
    );
    expect(_found('ἤ, ἢ, ἡ', const OfficeFindOptions(query: 'ἤ')), ['ἤ', 'ἢ']);
    expect(_found('كَتَبَ كُتِبَ', const OfficeFindOptions(query: 'كُتب')), [
      'كُتِبَ',
    ]);
    // The first place has the letters, but not the marks.
    expect(_found('ααά', const OfficeFindOptions(query: 'αά')), ['αά']);
  });

  test('marks can be matched exactly', () {
    const exact = OfficeFindOptions(query: 'שלום', matchMarks: true);
    expect(_found('שָׁלוֹם שלום', exact), ['שלום']);
    expect(exact.copyWith(query: 'x').matchMarks, isTrue);
    expect(exact.hasOptionalMarks, isTrue);
    expect(const OfficeFindOptions(query: 'schön').hasOptionalMarks, isFalse);
  });

  test('accents on Latin letters count', () {
    expect(_found('schön schon', const OfficeFindOptions(query: 'schon')), [
      'schon',
    ]);
    expect(
      _found(
        'café λόγος cafe λόγος',
        const OfficeFindOptions(query: 'cafe λογος'),
      ),
      ['cafe λόγος'],
    );
  });

  test('whole words and wildcards know the letters of all scripts', () {
    const whole = OfficeFindOptions(query: 'של', wholeWord: true);
    expect(_found('שֶׁל שֶׁלִּי, שֶׁל', whole), ['שֶׁל', 'שֶׁל']);
    expect(
      _found('für r, är', const OfficeFindOptions(query: 'r', wholeWord: true)),
      ['r'],
    );
    expect(
      _found(
        'كتاب، كتابي',
        const OfficeFindOptions(query: 'كتاب', wholeWord: true),
      ),
      ['كتاب'],
    );
    expect(
      _found(
        'ὁ ἄνθρωπος καὶ ἀνθρώπου',
        const OfficeFindOptions(query: 'ανθρ*', wildcards: true),
      ),
      ['ἄνθρωπος', 'ἀνθρώπου'],
    );
    expect(
      _found(
        'שָׁלוֹם שִׁלּוּם',
        const OfficeFindOptions(query: 'שָׁ*', wildcards: true),
      ),
      ['שָׁלוֹם'],
    );
  });

  test('a list can be searched the same way', () {
    expect(OfficeFind.contains('مُحَمَّد عَلي', 'محمد'), isTrue);
    expect(OfficeFind.contains('Max MÜLLER', 'müller'), isTrue);
    expect(OfficeFind.contains('Max Müller', 'muller'), isFalse);
    expect(OfficeFind.contains('', 'محمد'), isFalse);
  });

  test('replacing takes the marks along', () {
    final document = WmlDocument.empty(text: 'אמר שָׁלוֹם לו');
    expect(
      OfficeFind.replaceWord(
        document,
        const OfficeFindOptions(query: 'שלום', replaceWith: 'כן'),
      ),
      1,
    );
    expect(document.paragraphs.first.text, 'אמר כן לו');

    final workbook = SmlWorkbook();
    workbook.firstSheet.cellA1('A1').value = 'λόγος καὶ λόγου';
    const query = OfficeFindOptions(query: 'λογ', replaceWith: 'νομ');
    expect(OfficeFind.inWorkbook(workbook, query), hasLength(1));
    OfficeFind.replaceWorkbook(workbook, query);
    expect(workbook.firstSheet.cellA1('A1').asString, 'νομος καὶ νομου');
  });

  test('marks are taken off in the same way with and without places', () {
    for (final (text, letters) in [
      ('schön, über', 'schön, über'),
      ('Über מֹשֶׁה 𝔊 und Λόγος: كَتَبَ', 'Über משה 𝔊 und Λογος: كتب'),
      ('a\u0301 και\u0301', 'a\u0301 και'),
      ('محـــمد', 'محمد'),
    ]) {
      expect(withoutOptionalMarks(text), letters);
    }
    // Every character after nothing, a Latin and a Hebrew letter
    for (var unit = 0; unit < 0x10000; unit++) {
      if (unit >= 0xD800 && unit < 0xE000) continue;
      final sign = String.fromCharCode(unit);
      final text = '$sign a$sign ש$sign\u05B8ς';
      expect(
        withoutOptionalMarks(text),
        FoldedText(text, ignoreCase: false).letters,
        reason: unit.toRadixString(16),
      );
    }
  });

  test('typographic signs are found with those of a keyboard', () {
    bool finds(
      String query,
      String text, {
      bool exact = false,
      bool wild = false,
    }) => OfficeFind.inWord(
      WmlDocument.empty(text: text),
      OfficeFindOptions(query: query, matchMarks: exact, wildcards: wild),
    ).isNotEmpty;
    expect(finds("don't", 'I DON’T'), isTrue);
    expect(finds('don’t', "I don't"), isTrue);
    expect(finds("don't", 'I don’t', exact: true), isFalse);
    expect(finds('"Haus"', 'das „Haus“'), isTrue);
    expect(finds('"H*"', 'das „Haus“', wild: true), isTrue);
    expect(finds('z. B.', 'z.\u00A0B.'), isTrue);
    expect(finds('צה"ל', 'צַהַ״ל'), isTrue);
    expect(finds('כל-', 'כָּל־הָעָם'), isTrue);
    expect(finds("ἀλλ'", 'ἀλλ᾽ ἐγώ'), isTrue);
    // Signs alone can be told apart, to replace one kind with another.
    expect(finds('"', '„Haus“'), isFalse);
    expect(finds('“', '„Haus“'), isTrue);
  });

  test('İ does not move the places of what follows', () {
    final document = WmlDocument.empty(text: 'İİ geht’s gut');
    final hits = OfficeFind.inWord(
      document,
      const OfficeFindOptions(query: "Geht's"),
    );
    expect([for (final hit in hits) (hit.start, hit.end)], [(3, 9)]);
    OfficeFind.replaceWord(
      document,
      const OfficeFindOptions(query: 'GUT', replaceWith: 'schlecht'),
    );
    expect(document.paragraphs.single.text, 'İİ geht’s schlecht');
  });
}
