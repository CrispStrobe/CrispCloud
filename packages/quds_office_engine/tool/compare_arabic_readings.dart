import 'dart:convert';
import 'dart:io';

import 'package:quds_office_engine/src/proofing/arabic_classical_rank.dart';

/// Compare first readings on CrispFolio's full, native-order research export.
/// Emit one JSON line per token so the scorer can verify alignment.
void main(List<String> args) {
  final passages =
      jsonDecode(File(args.single).readAsStringSync()) as List<Object?>;
  final stop = RegExp(r'[.!?؟؛۔]');
  for (final passage in passages.cast<Map<String, Object?>>()) {
    final tokens = (passage['tokens']! as List<Object?>)
        .cast<Map<String, Object?>>();
    String? previous;
    var old = <Map<String, String>>[];
    var ranks = <int>[];
    for (final (i, token) in tokens.indexed) {
      final word = token['word']! as String;
      final candidates = (token['candidates']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final analyses = [
        for (final c in candidates)
          <String, String>{
            for (final entry in c.entries)
              if (entry.value case final String value) entry.key: value,
          },
      ];
      final native = [for (final c in candidates) c['nativeRank']! as int];
      if (candidates.any(
        (c) => c.containsKey('modernOrder') || !c.containsKey('contextScore'),
      )) {
        throw const FormatException('Use --all-candidates without --classical');
      }
      final order = rankClassicalArabic(
        word,
        analyses,
        nativeRanks: native,
        previousWord: previous,
        previousAnalyses: old,
        previousNativeRanks: ranks,
      );
      stdout.writeln(
        jsonEncode([
          passage['ref'],
          i,
          word,
          if (order.isEmpty) ...[
            '',
            '',
          ] else ...[
            candidates.first['diac'],
            candidates[order.first]['diac'],
          ],
        ]),
      );
      old = analyses;
      ranks = native;
      previous = stop.hasMatch(token['after'] as String? ?? '') ? null : word;
    }
  }
}
