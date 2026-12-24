import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../utils/native_home_directory.dart';

enum WindowsFolderProblem {
  invalidPath,
  inaccessible,
  missing,
  unreadable,
  dialog,
}

class WindowsFolderFailure implements Exception {
  const WindowsFolderFailure(this.problem, {this.path, this.cause});

  factory WindowsFolderFailure.read(String path, FileSystemException error) {
    final problem = switch (error.osError?.errorCode) {
      5 => WindowsFolderProblem.inaccessible,
      123 => WindowsFolderProblem.invalidPath,
      2 || 3 || 15 || 53 || 67 || 267 => WindowsFolderProblem.missing,
      _ =>
        error is PathAccessException
            ? WindowsFolderProblem.inaccessible
            : WindowsFolderProblem.unreadable,
    };
    return WindowsFolderFailure(problem, path: path, cause: error);
  }

  final WindowsFolderProblem problem;
  final String? path;
  final Object? cause;

  String message(String language) => switch ((language, problem)) {
    ('de', WindowsFolderProblem.invalidPath) =>
      '„$path“ ist kein vollständiger Windows-Ordnerpfad. Wählen Sie Ihren persönlichen Ordner oder geben Sie einen Pfad wie C:\\Users ein.',
    ('de', WindowsFolderProblem.inaccessible) =>
      'Windows verweigert den Zugriff auf „$path“. Wählen Sie einen Ordner, den Sie im Datei-Explorer öffnen können, etwa Ihren persönlichen Ordner oder „Dokumente“.',
    ('de', WindowsFolderProblem.missing) =>
      '„$path“ ist nicht mehr als Ordner erreichbar. Wählen Sie einen vorhandenen Ordner oder verbinden Sie das Laufwerk erneut.',
    ('de', WindowsFolderProblem.unreadable) =>
      'Windows konnte „$path“ nicht lesen. Prüfen Sie den Ordner im Datei-Explorer oder wählen Sie Ihren persönlichen Ordner.',
    ('de', WindowsFolderProblem.dialog) => 'Windows konnte die Ordnerauswahl nicht öffnen. Öffnen Sie Ihren persönlichen Ordner über das Quellenmenü oder starten Sie CrispCloud neu.',
    (_, WindowsFolderProblem.invalidPath) =>
      '"$path" is not a full Windows folder path. Choose your Home folder or enter a path such as C:\\Users.',
    (_, WindowsFolderProblem.inaccessible) =>
      'Windows denied access to "$path". Choose a folder you can open in File Explorer, such as Home or Documents.',
    (_, WindowsFolderProblem.missing) =>
      '"$path" is no longer available as a folder. Choose an existing folder or reconnect the drive.',
    (_, WindowsFolderProblem.unreadable) =>
      'Windows could not read "$path". Check the folder in File Explorer or choose your Home folder.',
    (_, WindowsFolderProblem.dialog) => 'Windows could not open the folder picker. Open Home from the pane’s source menu or restart CrispCloud.',
  };

  @override
  String toString() => message('en');
}

bool isFullyQualifiedWindowsFolder(String path) =>
    path.isNotEmpty &&
    !path.contains('\u0000') &&
    p.windows.isAbsolute(path) &&
    !p.windows.isRootRelative(path);

Future<void> verifyWindowsFolderAccess(String path) async {
  if (!isFullyQualifiedWindowsFolder(path)) {
    throw WindowsFolderFailure(WindowsFolderProblem.invalidPath, path: path);
  }
  try {
    await Directory(path).list(followLinks: false).take(1).drain<void>();
  } on FileSystemException catch (error, stack) {
    Error.throwWithStackTrace(WindowsFolderFailure.read(path, error), stack);
  }
}

Future<String?> pickWindowsFolder({
  String? initialDirectory,
  required Map<String, String> environment,
  required Future<bool> Function(String) exists,
  required Future<String?> Function({String? initialDirectory}) showDialog,
  required Future<void> Function(String) verifySelection,
}) async {
  final home = nativeHomeDirectory(environment, windows: true);
  String? initial;
  for (final path in {initialDirectory, home}) {
    if (path == null || !isFullyQualifiedWindowsFolder(path)) continue;
    final normalized = p.windows.normalize(path);
    try {
      if (await exists(normalized)) {
        initial = normalized;
        break;
      }
    } on FileSystemException {
      // An unavailable saved folder is only a starting hint.
    }
  }

  Future<String?> show(String? initial) async {
    try {
      return await showDialog(initialDirectory: initial);
    } on PlatformException catch (error) {
      final details = error.details;
      final hresult = details is int ? details & 0xffffffff : null;
      if (initial != null &&
          (hresult == 0x80070057 ||
              hresult == 0x80070002 ||
              hresult == 0x80070003)) {
        return show(null);
      }
      throw WindowsFolderFailure(WindowsFolderProblem.dialog, cause: error);
    }
  }

  final chosen = await show(initial);
  if (chosen == null) return null;
  await verifySelection(chosen);
  return chosen;
}
