import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crisp_oauth/crisp_oauth.dart';
import 'package:path/path.dart' as p;

/// Separate token files avoid rewriting provider settings on token rotation.
/// File locks serialize refresh-token rotation across processes. The private
/// parent and staging directories protect new files before any bytes are written.
class FileOAuthTokenStore implements OAuthTokenStore {
  final File file;
  static final _pending = <String, Future<void>>{};
  FileOAuthTokenStore(String path)
    : file = File(p.normalize(p.absolute(path))) {
    // Don't tighten permissions on a home or config directory by mistake.
    if (!p.isAbsolute(path) ||
        p.basename(file.parent.path) != 'oauth' ||
        !RegExp(r'^[A-Za-z0-9_-]+[.]json$').hasMatch(p.basename(file.path))) {
      throw const DriveException(
        'Expected an absolute OAuth token path under oauth/. Reconnect this provider.',
      );
    }
  }

  static Future<void> _restrict(String path, {required bool directory}) async {
    ProcessResult result;
    if (Platform.isWindows) {
      final acl = directory
          ? r'$acl = New-Object System.Security.AccessControl.DirectorySecurity; '
                r'$rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow"); '
          : r'$acl = New-Object System.Security.AccessControl.FileSecurity; '
                r'$rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, "FullControl", "Allow"); ';
      result = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r"$ErrorActionPreference = 'Stop'; "
              r'$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User; '
              '$acl'
              r'$acl.SetOwner($sid); $acl.SetAccessRuleProtection($true, $false); '
              r'$acl.AddAccessRule($rule); Set-Acl -LiteralPath $env:CRISP_OAUTH_PATH -AclObject $acl',
        ],
        environment: {'CRISP_OAUTH_PATH': path},
      );
    } else {
      result = await Process.run('chmod', [directory ? '700' : '600', path]);
    }
    if (result.exitCode != 0) {
      throw const DriveException(
        'Cannot restrict OAuth credential permissions.',
      );
    }
  }

  Future<void> _regular(String path, {bool directory = false}) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type !=
            (directory
                ? FileSystemEntityType.directory
                : FileSystemEntityType.file)) {
      throw const DriveException(
        'OAuth credential path must not be a link or special file.',
      );
    }
  }

  Future<void> _prepare() async {
    // Reject symlinked ancestors before creating or tightening permissions.
    var parent = file.parent;
    while (parent.path != parent.parent.path) {
      await _regular(parent.path, directory: true);
      parent = parent.parent;
    }
    await file.parent.create(recursive: true);
    await _restrict(file.parent.path, directory: true);
    await _regular(file.path);
  }

  @override
  Future<T> locked<T>(Future<T> Function() action) async {
    final previous = _pending[file.path] ?? Future<void>.value();
    final done = Completer<void>();
    _pending[file.path] = done.future;
    await previous;
    try {
      await _prepare();
      final lockFile = File('${file.path}.lock');
      await _regular(lockFile.path);
      final handle = await lockFile.open(mode: FileMode.append);
      try {
        await _restrict(lockFile.path, directory: false);
        await handle.lock(FileLock.blockingExclusive);
        return await action();
      } finally {
        await handle.close();
      }
    } finally {
      done.complete();
      if (identical(_pending[file.path], done.future)) {
        _pending.remove(file.path);
      }
    }
  }

  @override
  Future<Map<String, dynamic>?> read() async {
    await _regular(file.path);
    if (!await file.exists()) return null;
    await _restrict(file.path, directory: false);
    try {
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      throw const DriveException(
        'Cannot read OAuth token file. Reconnect this provider.',
      );
    }
  }

  @override
  Future<void> write(Map<String, dynamic> value) async {
    await _prepare();
    final staging = await file.parent.createTemp('.oauth-');
    try {
      await _restrict(staging.path, directory: true);
      final temporary = File(p.join(staging.path, 'tokens'));
      await temporary.create();
      await _restrict(temporary.path, directory: false);
      await temporary.writeAsString(jsonEncode(value), flush: true);
      await _regular(file.path);
      await temporary.rename(file.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }
}
