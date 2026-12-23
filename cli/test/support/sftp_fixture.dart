import 'dart:convert';
import 'dart:io';

import 'package:crisp/adapters/sftp_adapter.dart';

/// A disposable SFTP server shared with the app's transport regression tests.
/// Its host key comes from the child process, never from an external host.
class SftpFixture {
  SftpFixture._(
    this.root,
    this.process,
    this.errors,
    this.client,
    this.auditLog,
  );

  final Directory root;
  final Process process;
  final Future<void> errors;
  final SftpCliAdapter client;
  final File? auditLog;

  static Future<SftpFixture> start(
    String python, {
    bool allowRemove = false,
    bool allowWrite = false,
    bool audit = false,
    bool trustHostKey = true,
    Map<String, Object?> faults = const {},
  }) async {
    final root = await Directory.systemTemp.createTemp('crisp_cli_sftp_');
    final auditLog = audit ? File('${root.path}.audit.jsonl') : null;
    Process? process;
    Future<void>? errors;
    try {
      // Resolve this source file so the same tests work in a focused harness
      // whose lib/ and test/ directories link to the production CLI sources.
      final support = await File(
        'test/support/sftp_fixture.dart',
      ).resolveSymbolicLinks();
      final script = Uri.file(
        support,
      ).resolve('../../../test/support/sftp_fixture.py').toFilePath();
      process = await Process.start(python, [
        script,
        root.path,
        'password',
        if (allowRemove) '--allow-remove',
        if (allowWrite) '--allow-write',
        if (auditLog != null) ...['--audit-jsonl', auditLog.path],
        if (faults.isNotEmpty) ...['--faults-json', jsonEncode(faults)],
      ]);
      errors = process.stderr.drain<void>();
      final info =
          jsonDecode(
                await process.stdout
                    .transform(utf8.decoder)
                    .transform(const LineSplitter())
                    .first
                    .timeout(const Duration(seconds: 15)),
              )
              as Map<String, dynamic>;
      return SftpFixture._(
        root,
        process,
        errors,
        SftpCliAdapter(
          username: 'reader',
          password: 'fixture-password',
          host: '127.0.0.1',
          port: info['port'] as int,
          hostKey: trustHostKey ? info['hostKey'] as String : null,
        ),
        auditLog,
      );
    } catch (_) {
      if (process != null) {
        process.kill();
        await process.exitCode;
      }
      await errors;
      await root.delete(recursive: true);
      if (auditLog != null && await auditLog.exists()) await auditLog.delete();
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> readEvents() async {
    final log = auditLog;
    if (log == null) throw StateError('Start the fixture with audit: true');
    if (!await log.exists()) return [];
    return (await log.readAsLines())
        .where((line) => line.isNotEmpty)
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList();
  }

  Future<void> close() async {
    try {
      await client.dispose();
    } finally {
      process.kill();
      await process.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return process.exitCode;
        },
      );
      await errors;
      await root.delete(recursive: true);
      if (auditLog != null && await auditLog!.exists()) {
        await auditLog!.delete();
      }
    }
  }
}
