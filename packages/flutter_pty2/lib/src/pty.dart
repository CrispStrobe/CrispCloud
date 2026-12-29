import 'dart:io';

import 'package:flutter_pty2/src/internal/ffi_driver.dart';
import 'package:flutter_pty2/src/pty_exception.dart';
import 'package:flutter_pty2/src/pty_session.dart';
import 'package:flutter_pty2/src/pty_spawn_options.dart';

/// Entry point for the clean-slate PTY session API.
abstract final class Pty {
  /// Spawns a process in a PTY and returns once the native session is ready.
  static Future<PtySession> spawn(PtySpawnOptions options) {
    // Check before resolving FFI bindings. Apple Store builds have no PTY.
    const profile = String.fromEnvironment('CRISP_DISTRIBUTION');
    if (!(Platform.isLinux ||
        Platform.isWindows ||
        (Platform.isMacOS && profile == 'github'))) {
      return Future.error(
        const PtyUnsupportedException(
          'Local PTY shells require a direct desktop build. Use SSH instead.',
        ),
      );
    }
    return FfiPtyDriver.instance.spawn(options);
  }
}
