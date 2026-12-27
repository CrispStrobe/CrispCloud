import 'dart:io';

/// Only trust a host configured by the desktop process, never by a document.
Future<String> Function(List<String>)? get zoteroHost {
  final binary = Platform.environment['CRISPZOT_DART_BIN'];
  if (!Platform.isLinux ||
      binary == null ||
      !binary.startsWith('/') ||
      !File(binary).existsSync()) {
    return null;
  }
  return (arguments) async {
    final result = await Process.run(binary, arguments);
    if (result.exitCode != 0) {
      throw const FormatException(
        'Operation failed. Check the ZIP, library path and Zotero installation. New destinations must not exist.',
      );
    }
    return result.stdout as String;
  };
}
