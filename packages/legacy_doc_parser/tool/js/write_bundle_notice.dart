// SPDX-License-Identifier: MPL-2.0

/// Writes the third-party notice that ships with the JavaScript bundle: the
/// package NOTICE, the licenses of third-party source adapted in `lib/`, of
/// every pub package the compiler read (from the `.deps` file written next
/// to the bundle), and of the Dart SDK libraries compiled into it.
///
/// Usage: dart run tool/js/write_bundle_notice.dart <bundle.js.deps> <out>
library;

import 'dart:convert';
import 'dart:io';

void main(List<String> arguments) {
  if (arguments.length != 2) {
    stderr.writeln('usage: write_bundle_notice.dart <bundle.js.deps> <out>');
    exitCode = 64;
    return;
  }
  final repository = File.fromUri(Platform.script).parent.parent.parent;
  final config =
      jsonDecode(
            File(
              '${repository.path}/.dart_tool/package_config.json',
            ).readAsStringSync(),
          )
          as Map<String, Object?>;
  final configUri = Uri.file('${repository.path}/.dart_tool/');
  final roots = <String, Uri>{
    for (final package in (config['packages'] as List).cast<Map>())
      package['name'] as String: configUri.resolve(
        (package['rootUri'] as String).endsWith('/')
            ? package['rootUri'] as String
            : '${package['rootUri']}/',
      ),
  };
  final inputs = File(arguments[0]).readAsLinesSync();
  final used = <String>{
    for (final input in inputs)
      for (final MapEntry(:key, :value) in roots.entries)
        if (key != 'legacy_doc_parser' &&
            input.startsWith(value.toString()) &&
            input.contains('/lib/'))
          key,
  }.toList()..sort();

  final out = StringBuffer()
    ..writeln('legacy-doc-parser.js — third-party notices')
    ..writeln('=' * 44)
    ..writeln()
    ..writeln(
      'legacy-doc-parser.js is compiled from the legacy_doc_parser Dart '
      'package\n(https://github.com/CrispStrobe/legacy-doc-parser) and is '
      'distributed under\nthe Mozilla Public License 2.0 (see LICENSE). Its '
      'source code is available\nfrom that repository at the commit named in '
      'BUNDLE-INFO.json.',
    )
    ..writeln();
  void section(String title, String text) {
    out
      ..writeln('-' * 72)
      ..writeln(title)
      ..writeln('-' * 72)
      ..writeln(text.trimRight())
      ..writeln();
  }

  section(
    'legacy_doc_parser NOTICE',
    File('${repository.path}/NOTICE').readAsStringSync(),
  );
  for (final (title, path) in [
    ('quds_office_engine (MIT)', 'third_party/quds_office_engine-MIT.txt'),
    ('JSDoc docToText.js (0BSD)', 'third_party/JSDoc-0BSD.txt'),
    ('.NET WPF ink (MIT)', 'third_party/wpf-isf/LICENSE.txt'),
  ]) {
    section(title, File('${repository.path}/$path').readAsStringSync());
  }
  for (final name in used) {
    final root = Directory.fromUri(roots[name]!);
    final license = root
        .listSync()
        .whereType<File>()
        .where(
          (file) => RegExp(
            r'[\\/](LICENSE|COPYING)(\.\w+)?$',
            caseSensitive: false,
          ).hasMatch(file.path),
        )
        .firstOrNull;
    if (license == null) {
      stderr.writeln('No license file found for package:$name');
      exitCode = 1;
      return;
    }
    final version = RegExp(
      r'-(\d[^/\\]*)[/\\]?$',
    ).firstMatch(root.path)?.group(1);
    section(
      'Dart package $name${version == null ? '' : ' $version'}',
      license.readAsStringSync(),
    );
  }
  final sdk = File(Platform.resolvedExecutable).parent.parent;
  final sdkVersion = File('${sdk.path}/version').readAsStringSync().trim();
  section(
    'Dart SDK $sdkVersion runtime libraries (BSD-3-Clause)',
    File('${sdk.path}/LICENSE').readAsStringSync(),
  );
  File(arguments[1]).writeAsStringSync(out.toString());
  stdout.writeln(
    'Wrote ${arguments[1]} (packages: ${used.isEmpty ? 'none' : used.join(', ')})',
  );
}
