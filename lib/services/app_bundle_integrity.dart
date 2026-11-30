// services/app_bundle_integrity.dart
//
// Detect that the running executable was deleted, moved or replaced on disk.
//
// macOS identifies a sandboxed process by its executable on disk. When the
// app bundle is moved to the Trash (and the Trash emptied) or overwritten by a
// newer build while the app keeps running, `tccd` can no longer build the
// process's attribution chain ("proc_pidpath_audittoken() failed ... No such
// file or directory") and the Powerbox folder picker refuses to appear
// ("SecCodeCopyGuestWithAttributes failed"). Every protected folder such as
// ~/Downloads then reads as permission denied and "Grant Access" silently does
// nothing. No in-process retry can repair this; only a relaunch can.

import 'dart:io';

import 'package:flutter/foundation.dart';

typedef ExecutableModified = DateTime? Function(String path);

class AppBundleIntegrity {
  AppBundleIntegrity({
    required this.executable,
    required this.launchedAt,
    ExecutableModified? modified,
    this.enabled = true,
  }) : _modified = modified ?? _defaultModified;

  /// Integrity of the current process. Only macOS ties folder access to the
  /// on-disk code identity, so other platforms never report a problem.
  factory AppBundleIntegrity.current() {
    final supported = !kIsWeb && Platform.isMacOS;
    return AppBundleIntegrity(
      executable: supported ? Platform.resolvedExecutable : '',
      launchedAt: _launchedAt ?? DateTime.now(),
      enabled: supported,
    );
  }

  /// Record the launch time as early as possible so a build installed over
  /// the running app later is recognized as a replacement.
  static void recordLaunch([DateTime? at]) {
    _launchedAt ??= at ?? DateTime.now();
  }

  static DateTime? _launchedAt;

  final String executable;
  final DateTime launchedAt;
  final bool enabled;
  final ExecutableModified _modified;

  /// Builds finish writing their executable shortly before the app starts;
  /// only a change clearly after launch counts as a replacement.
  static const replacementTolerance = Duration(seconds: 5);

  /// True when macOS can no longer verify this process, so folder grants and
  /// the folder picker fail until the app is relaunched.
  bool get relaunchRequired {
    if (!enabled || executable.isEmpty) return false;
    final modified = _modified(executable);
    if (modified == null) return true; // deleted, or moved away
    return modified.isAfter(launchedAt.add(replacementTolerance));
  }

  static DateTime? _defaultModified(String path) {
    try {
      final stat = FileStat.statSync(path);
      if (stat.type == FileSystemEntityType.notFound) return null;
      return stat.modified;
    } catch (_) {
      return null;
    }
  }
}
