import 'package:quds_office_engine/src/proofing/arabic_morphology.dart';
import 'package:quds_office_engine/src/proofing/arabic_vowel_readings.dart';
import 'package:test/test.dart';

const _analyses = [
  {'diac': 'النُّبُوَّةُ', 'lex': 'نُبُوَّة_1', 'root': 'ن.ب.و'},
  {'diac': 'النُّبُوَّةِ', 'lex': 'نُبُوَّة_1', 'root': 'ن.ب.و'},
  {'diac': 'النُّبُوَّةِ', 'lex': 'نُبُوَّة_1', 'root': 'ن.ب.و'},
  {'diac': 'ألنُّبُوَّةِ'},
  {'diac': 'النَّبُوَّةِ'},
  {'diac': 'النبوة'},
];

class _Morph implements ArabicContextMorphology {
  @override
  bool isAvailable = true;
  @override
  bool canDisambiguate = true;
  final queries = <String>[];
  final contexts = <List<String>>[];
  bool fail = false;

  @override
  Future<Map<String, List<ArabicAnalysis>>> analyzeWords(
    Iterable<String> words,
  ) async {
    queries.addAll(words);
    return {words.single: _analyses};
  }

  @override
  Future<List<List<ArabicContextReading>>> disambiguate(
    List<List<String>> sentences,
  ) async {
    contexts.addAll(sentences);
    if (fail) return [];
    return [
      [
        ArabicContextReading.none,
        ArabicContextReading(
          _analyses,
          [.3, .1, .6, 0, 0, 0],
          [1, 2, 0, 3, 4, 5],
        ),
        ArabicContextReading.none,
      ],
    ];
  }
}

void main() {
  const word = 'النُّبوة';
  test(
    'preserves letters and marks per position, deduplicates, shows dictionary lemma and root',
    () async {
      final morph = _Morph();
      final items = await arabicVowelReadings(morph, word, 0, word.length);
      expect(items.map((e) => e.text), ['النُّبُوَّةُ', 'النُّبُوَّةِ']);
      expect(items.first.lemma, 'نُبُوَّة');
      expect(items.first.root, 'ن ب و');
      expect(items.first.rank, isNull);
      expect(morph.contexts, isEmpty);
      expect(morph.queries, [word]);
    },
  );
  test(
    'ranks the selected occurrence in its own sentence, keeps the best duplicate',
    () async {
      final morph = _Morph();
      const text = '📖. في $word. بعد';
      final start = text.indexOf(word);
      final items = await arabicVowelReadings(
        morph,
        text,
        start,
        start + word.length,
        contextual: true,
      );
      expect(morph.contexts, [
        ['في', word, '.'],
      ]);
      expect(morph.queries, isEmpty);
      expect(items.map((e) => e.rank), [0, 1]);
      expect(items.first.text, 'النُّبُوَّةِ');
    },
  );
  test(
    'failed or oversized context falls back to one dictionary query',
    () async {
      final morph = _Morph()..fail = true;
      for (final text in [word, word + ' ' * 2048]) {
        final items = await arabicVowelReadings(
          morph,
          text,
          0,
          word.length,
          contextual: true,
        );
        expect(items.first.rank, isNull);
      }
      expect(morph.contexts, hasLength(1));
      expect(morph.queries, [word, word]);
    },
  );
  test('uninstalled analyzer makes no requests', () async {
    final morph = _Morph()..isAvailable = false;
    expect(
      await arabicVowelReadings(morph, word, 0, word.length, contextual: true),
      isEmpty,
    );
    expect(morph.queries, isEmpty);
    expect(morph.contexts, isEmpty);
  });
}
