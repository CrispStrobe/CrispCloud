import 'arabic_morphology.dart';

/// One selectable vocalization. A null rank means no context model was used.
typedef ArabicVowelReading = ({
  String text,
  String lemma,
  String root,
  int? rank,
});

/// The dictionary result and optional contextual evidence for both editor views.
typedef ArabicWordEvidence = ({
  List<ArabicAnalysis> analyses,
  ArabicContextReading? ranked,
  ArabicContextReading? previous,
});

Future<ArabicWordEvidence> lookupArabicWord(
  ArabicMorphology morphology,
  String word, {
  List<String> sentence = const [],
  int index = -1,
}) async {
  if (!morphology.isAvailable || word.isEmpty || word.length > 128) {
    return (analyses: const <ArabicAnalysis>[], ranked: null, previous: null);
  }
  if (index >= 0 &&
      index < sentence.length &&
      sentence[index] == word &&
      sentence.length <= 64 &&
      sentence.fold<int>(0, (n, t) => n + t.length) <= 2048 &&
      morphology is ArabicContextMorphology &&
      morphology.canDisambiguate) {
    try {
      final result = await morphology.disambiguate([sentence]);
      if (result.length == 1 && result.single.length == sentence.length) {
        final row = result.single[index];
        if (row.analyses.isNotEmpty &&
            row.analyses.length == row.ranks.length) {
          return (
            analyses: row.analyses,
            ranked: row,
            previous: index > 0 ? result.single[index - 1] : null,
          );
        }
      }
    } on Exception {
      // A context model can fail independently of the dictionary.
    }
  }
  final raw = await morphology.analyzeWords([word]);
  return (
    analyses: raw[word] ?? const <ArabicAnalysis>[],
    ranked: null,
    previous: null,
  );
}

/// Query only the requested word, optionally ranking its sentence locally.
/// Long selections, tokenization mismatches and model failures still allow
/// dictionary lookup. No ranking is inferred from database order.
Future<List<ArabicVowelReading>> arabicVowelReadings(
  ArabicMorphology morphology,
  String text,
  int start,
  int end, {
  bool contextual = false,
}) async {
  if (start < 0 || end > text.length || end <= start || end - start > 128) {
    return [];
  }
  final word = text.substring(start, end);
  List<String> tokens = const [];
  var index = -1;
  if (contextual && text.length <= 2048) {
    for (final sentence in arabicContextSentences(text)) {
      index = sentence.indexWhere((t) => t.start == start && t.end == end);
      if (index < 0) continue;
      tokens = [for (final token in sentence) token.text];
      break;
    }
  }
  final evidence = await lookupArabicWord(
    morphology,
    word,
    sentence: tokens,
    index: index,
  );
  final ranked = evidence.ranked;
  final analyses = evidence.analyses;
  final readings = <(String, String, String), ArabicVowelReading>{};
  for (final (i, analysis) in analyses.indexed) {
    final form = analysis['diac'] ?? '';
    if (!_compatible(word, form)) continue;
    final lemma = (analysis['lex'] ?? '').replaceFirst(_sense, '');
    final root = (analysis['root'] ?? '').replaceAll('.', ' ');
    final key = (form, lemma, root);
    final rank = ranked?.ranks[i];
    if (!readings.containsKey(key) ||
        rank != null && rank < readings[key]!.rank!) {
      readings[key] = (text: form, lemma: lemma, root: root, rank: rank);
    }
  }
  final result = readings.values.toList();
  if (ranked != null) result.sort((a, b) => a.rank!.compareTo(b.rank!));
  return result;
}

final _letters = RegExp(r'[^\u064b-\u0652\u0670]');
final _sense = RegExp(r'_\d+$');
final _marks = RegExp(r'[\u064b-\u0652\u0670]');

/// The analyzer normalizes letters and strips vowels. Only let it add
/// marks, keeping each original mark on its letter even if reordered.
bool _compatible(String original, String form) {
  if (form.length > 512 ||
      !_marks.hasMatch(form) ||
      form.replaceAll(_marks, '') != original.replaceAll(_marks, '')) {
    return false;
  }
  final source = original.split(_letters);
  final target = form.split(_letters);
  if (target.first.isNotEmpty) return false;
  for (var i = 0; i < source.length; i++) {
    if (!source[i].split('').every(target[i].contains)) return false;
  }
  return true;
}
