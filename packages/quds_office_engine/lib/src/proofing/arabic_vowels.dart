import 'arabic_morphology.dart';

/// Vowel signs to put into a text, at a UTF-16 offset of it.
typedef ArabicVowelInsertion = ({int offset, String signs});

/// Vowel signs for the Arabic words of [text], from [morphology].
///
/// With a context model, the best reading of each word in its sentence counts;
/// without one, all readings do. Where the readings that count differ in the
/// signs of a letter (often the case ending), that letter stays bare, so that
/// nothing is written that the analyzer does not know. Letters never change,
/// and a letter that has signs keeps them; the readings must agree with them.
Future<List<ArabicVowelInsertion>> arabicVowelSigns(
  String text,
  ArabicMorphology morphology,
) async {
  if (!morphology.isAvailable) return const <ArabicVowelInsertion>[];
  final List<List<ArabicContextToken>> sentences = arabicContextSentences(text);
  final List<ArabicVowelInsertion> result = <ArabicVowelInsertion>[];
  if (morphology is ArabicContextMorphology && morphology.canDisambiguate) {
    final List<List<ArabicContextReading>> readings = await morphology
        .disambiguate(<List<String>>[
          for (final List<ArabicContextToken> sentence in sentences)
            <String>[
              for (final ArabicContextToken token in sentence) token.text,
            ],
        ]);
    // An empty result means that the model failed.
    if (readings.length == sentences.length) {
      for (int s = 0; s < sentences.length; s++) {
        for (int t = 0; t < sentences[s].length; t++) {
          if (t < readings[s].length) {
            _vocalize(sentences[s][t], readings[s][t].best, result);
          }
        }
      }
      return result;
    }
  }
  final List<ArabicContextToken> words = <ArabicContextToken>[
    for (final List<ArabicContextToken> sentence in sentences)
      for (final ArabicContextToken token in sentence)
        if (_isLetter(token.text.codeUnitAt(0))) token,
  ];
  final Map<String, List<ArabicAnalysis>> analyses = await morphology
      .analyzeWords(<String>{
        for (final ArabicContextToken word in words) word.text,
      });
  for (final ArabicContextToken word in words) {
    _vocalize(word, analyses[word.text] ?? const <ArabicAnalysis>[], result);
  }
  return result;
}

void _vocalize(
  ArabicContextToken word,
  List<ArabicAnalysis> analyses,
  List<ArabicVowelInsertion> result,
) {
  final List<_Letter> letters = _letters(word.text);
  final List<Set<String>> signs = <Set<String>>[
    for (final _ in letters) <String>{},
  ];
  bool found = false;
  for (final ArabicAnalysis analysis in analyses) {
    final String? form = analysis['diac'];
    if (form == null) continue;
    final List<_Letter> reading = _letters(form);
    if (reading.length != letters.length) continue;
    bool fits = true;
    for (int i = 0; i < letters.length && fits; i++) {
      fits =
          _plain(letters[i].letter) == _plain(reading[i].letter) &&
          (letters[i].signs.isEmpty || letters[i].signs == reading[i].signs);
    }
    if (!fits) continue;
    found = true;
    for (int i = 0; i < letters.length; i++) {
      signs[i].add(reading[i].signs);
    }
  }
  if (!found) return;
  for (int i = 0; i < letters.length; i++) {
    if (letters[i].signs.isEmpty &&
        signs[i].length == 1 &&
        signs[i].single.isNotEmpty) {
      result.add((offset: word.start + letters[i].end, signs: signs[i].single));
    }
  }
}

typedef _Letter = ({int letter, String signs, int end});

/// The letters of [word] with their signs in one order; tatweel is no letter.
List<_Letter> _letters(String word) {
  final List<_Letter> letters = <_Letter>[];
  int index = 0;
  while (index < word.length) {
    final int letter = word.codeUnitAt(index);
    index++;
    final int end = index;
    final List<int> signs = <int>[];
    while (index < word.length && _isSign(word.codeUnitAt(index))) {
      signs.add(word.codeUnitAt(index));
      index++;
    }
    if (letter == 0x640) continue;
    // Shadda precedes its vowel, whatever order they were typed in.
    signs.sort((int a, int b) => _signRank(a).compareTo(_signRank(b)));
    letters.add((letter: letter, signs: String.fromCharCodes(signs), end: end));
  }
  return letters;
}

int _signRank(int sign) => sign == 0x651 ? 0 : sign;

bool _isSign(int unit) => unit >= 0x64B && unit <= 0x652 || unit == 0x670;

bool _isLetter(int unit) => unit >= 0x621 && unit <= 0x6D3 && !_isSign(unit);

/// Forms of a letter that the analyzer treats as spellings of one another.
int _plain(int letter) => switch (letter) {
  0x622 || 0x623 || 0x625 || 0x671 => 0x627, // آ أ إ ٱ as ا
  0x649 => 0x64A, // ى as ي
  0x629 => 0x647, // ة as ه
  _ => letter,
};
