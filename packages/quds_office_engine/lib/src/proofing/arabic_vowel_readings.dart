import 'arabic_morphology.dart';

/// One selectable vocalization. A null rank means no context model was used.
typedef ArabicVowelReading = ({
  String text,
  String lemma,
  String root,
  int? rank,
});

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
  if (!morphology.isAvailable || end <= start || end - start > 128) return [];
  final word = text.substring(start, end);
  ArabicContextReading? ranked;
  if (contextual &&
      text.length <= 2048 &&
      morphology is ArabicContextMorphology &&
      morphology.canDisambiguate) {
    for (final sentence in arabicContextSentences(text)) {
      final i = sentence.indexWhere((t) => t.start == start && t.end == end);
      if (i < 0 || sentence.length > 64) continue;
      try {
        final rows = await morphology.disambiguate([
          [for (final t in sentence) t.text],
        ]);
        if (rows.length == 1 &&
            rows.single.length == sentence.length &&
            rows.single[i].analyses.isNotEmpty) {
          ranked = rows.single[i];
        }
      } on Exception {
        // Model unavailable. The underlying dictionary can still be used.
      }
      break;
    }
  }
  final analyses =
      ranked?.analyses ??
      (await morphology.analyzeWords([word]))[word] ??
      const <ArabicAnalysis>[];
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
