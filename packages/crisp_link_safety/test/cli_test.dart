@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('crisp-link-check-'));
  tearDown(() => temp.deleteSync(recursive: true));
  Future<ProcessResult> run(List<String> args) async {
    final lib = await Isolate.resolvePackageUri(
      Uri.parse('package:crisp_link_safety/crisp_link_safety.dart'),
    );
    final cli = File.fromUri(lib!.resolve('../bin/crisp_link_safety.dart'));
    return Process.run(Platform.resolvedExecutable, [
      cli.path,
      ...args,
    ], workingDirectory: cli.parent.parent.path);
  }

  test(
    'CLI reads a local list, emits JSON and meaningful exit codes',
    () async {
      final file = File('${temp.path}/list.json');
      await file.writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'type': 'domains',
          'source': 'Test',
          'entries': ['listed.example'],
        }),
      );
      final hit = await run([
        '--json',
        '--dataset',
        file.path,
        'https://listed.example?token=123',
      ]);
      expect(hit.exitCode, 2);
      final result = jsonDecode(hit.stdout as String) as Map<String, dynamic>;
      expect(result['verdict'], 'knownThreat');
      expect(hit.stdout, isNot(contains('token=')));
      expect(
        (await run([
          '--displayed',
          'different.example',
          'https://ok.example',
        ])).exitCode,
        1,
      );
      expect((await run(['https://ok.example'])).exitCode, 0);
      expect((await run(['data:text/plain,navigation'])).exitCode, 3);
      await file.writeAsString('{broken');
      expect(
        (await run(['--dataset', file.path, 'https://ok.example'])).exitCode,
        64,
      );
    },
  );
}
