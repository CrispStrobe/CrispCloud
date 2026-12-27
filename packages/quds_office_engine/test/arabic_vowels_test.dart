import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

class _Morphology implements ArabicMorphology {
  _Morphology(this.forms);
  final Map<String, List<String>> forms;

  @override
  bool get isAvailable => true;

  @override
  Future<Map<String, List<ArabicAnalysis>>> analyzeWords(
    Iterable<String> words,
  ) async => {
    for (final word in words)
      word: [
        for (final form in forms[word] ?? const <String>[]) {'diac': form},
      ],
  };
}

class _Context extends _Morphology implements ArabicContextMorphology {
  _Context(super.forms);

  @override
  bool get canDisambiguate => true;

  /// The first form is the best reading.
  @override
  Future<List<List<ArabicContextReading>>> disambiguate(
    List<List<String>> sentences,
  ) async => [
    for (final sentence in sentences)
      [
        for (final word in sentence)
          switch (forms[word]) {
            null => ArabicContextReading.none,
            final list => ArabicContextReading(
              [
                for (final form in list) {'diac': form},
              ],
              [for (final (index, _) in list.indexed) index == 0 ? 0.9 : 0.1],
              [for (final (index, _) in list.indexed) index],
            ),
          },
      ],
  ];
}

Future<String> _vowels(String text, ArabicMorphology morphology) async {
  var result = text;
  for (final sign in (await arabicVowelSigns(text, morphology)).reversed) {
    result = result.replaceRange(sign.offset, sign.offset, sign.signs);
  }
  return result;
}

void main() {
  test('writes only the signs that all readings share', () async {
    final morphology = _Morphology({
      'كتب': ['كَتَبَ', 'كُتِبَ', 'كُتُبٌ'],
      'مدرسة': ['مَدْرَسَةٌ', 'مَدْرَسَةٍ'],
    });
    expect(await _vowels('كتب', morphology), 'كتب');
    expect(await _vowels('في مدرسة.', morphology), 'في مَدْرَسَة.');
  });

  test('takes the best reading in its sentence', () async {
    final morphology = _Context({
      'كتب': ['كَتَبَ', 'كُتِبَ'],
      'محمد': ['مُحَمَّدٌ'],
    });
    // Shadda comes before its vowel, as it is typed.
    expect(
      await _vowels('كتب محمد؟', morphology),
      'كَتَبَ مُحَم\u0651\u064eدٌ؟',
    );
  });

  test('keeps letters, signs and tatweel, and follows given signs', () async {
    final morphology = _Morphology({
      'كُتب': ['كَتَبَ', 'كُتِبَ'],
      'احمد': ['أَحْمَدُ'],
      'كـتب': ['كَتَبَ'],
    });
    expect(await _vowels('كُتب', morphology), 'كُتِبَ');
    expect(await _vowels('احمد', morphology), 'اَحْمَدُ');
    expect(await _vowels('كـتب', morphology), 'كَـتَبَ');
  });

  test('does nothing without an analyzer', () async {
    expect(
      await arabicVowelSigns('كتب', const UnavailableArabicMorphology()),
      isEmpty,
    );
  });
}
