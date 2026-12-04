import 'dart:convert';
import 'dart:io';

import 'package:crisp_link_safety/crisp_link_safety.dart';
import 'package:crisp_link_safety/crisp_link_safety_starter.dart';

const _usage = '''
Usage: crisp-link-check [--json] [--displayed TEXT] [--dataset FILE]... URL
       crisp-link-check [options] -       Read one URL from standard input.

Checks an absolute HTTP(S) URL locally. --dataset accepts a version 1 JSON
list. Results omit credentials, path, query and fragment.

Exit status: 0 no known indicators, 1 suspicious, 2 known threat, 3 blocked,
64 invalid command or dataset.''';

Future<ThreatDataset> _readDataset(String path) async {
  final bytes = <int>[];
  await for (final chunk in File(path).openRead()) {
    if (bytes.length + chunk.length > 32 * 1024 * 1024) {
      throw const FormatException('Dataset exceeds 32 MiB');
    }
    bytes.addAll(chunk);
  }
  final data = jsonDecode(utf8.decode(bytes));
  if (data is! Map<String, dynamic>) {
    throw const FormatException('Expected a dataset object');
  }
  return ThreatDataset.fromJson(data);
}

Future<void> main(List<String> args) async {
  if (args.length == 1 && (args.single == '--help' || args.single == '-h')) {
    stdout.writeln(_usage);
    return;
  }
  var asJson = false;
  String? displayed;
  String? href;
  final files = <String>[];
  try {
    for (var i = 0; i < args.length; i++) {
      switch (args[i]) {
        case '--json':
          asJson = true;
        case '--displayed':
          if (++i == args.length || displayed != null) {
            throw const FormatException('Expected one --displayed value');
          }
          displayed = args[i];
        case '--dataset':
          if (++i == args.length) {
            throw const FormatException('Expected a dataset file');
          }
          files.add(args[i]);
        default:
          if (args[i].startsWith('--') || href != null) {
            throw const FormatException('Expected one URL');
          }
          href = args[i];
      }
    }
    if (href == '-') href = stdin.readLineSync(encoding: utf8);
    if (href == null || href.isEmpty) {
      throw const FormatException('Expected a URL');
    }

    final datasets = <ThreatDataset>[];
    for (final file in files) {
      datasets.add(await _readDataset(file));
    }
    if (files.isEmpty) {
      final starter = bundledLinkSafetyDataset(DateTime.now());
      if (starter != null) datasets.add(starter);
    }
    final assessment = LinkSafetyChecker(
      datasets: datasets,
    ).check(href, displayedText: displayed);
    if (asJson) {
      stdout.writeln(jsonEncode(assessment.toJson()));
    } else {
      stdout.writeln(assessment.verdict.name);
      if (assessment.uri != null) {
        stdout.writeln('Host: ${assessment.uri!.host}');
      }
      for (final reason in assessment.reasons) {
        final source = reason.source == null ? '' : ' (${reason.source})';
        stdout.writeln('  ${reason.message}$source');
      }
    }
    exitCode = switch (assessment.verdict) {
      LinkVerdict.noKnownIndicators => 0,
      LinkVerdict.suspicious => 1,
      LinkVerdict.knownThreat => 2,
      LinkVerdict.blocked => 3,
    };
  } on FormatException {
    // JSON and Uri parser exceptions can contain the original input.
    stderr.writeln(
      'Invalid command arguments or dataset. Use --help for usage.',
    );
    exitCode = 64;
  } on FileSystemException {
    stderr.writeln('Could not read the supplied dataset file.');
    exitCode = 64;
  }
}
