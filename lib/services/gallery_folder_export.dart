import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;

import 'local_file_service.dart';

/// Each completed image is an independent, non-overwriting file. Do not retain
/// a batch of full-resolution pixels while waiting for the next image.
class GalleryFolderExport {
  GalleryFolderExport(this.directory, this.files);

  final String directory;
  final LocalFileService files;

  static bool get supported =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  static Future<GalleryFolderExport?> choose() async {
    final files = LocalFileService();
    final directory = Platform.isMacOS
        ? await files.requestDirectoryAccess()
        : await FilePicker.platform.getDirectoryPath(lockParentWindow: true);
    if (directory == null || directory.isEmpty) return null;
    return GalleryFolderExport(directory, files);
  }

  Future<String> save(String name, Uint8List bytes) =>
      allocateGalleryCopy(name, (candidate) async {
        await files.saveFileReportingResult(
          p.join(directory, candidate),
          bytes,
          overwrite: false,
        );
      });
}

Future<String> allocateGalleryCopy(
  String name,
  Future<void> Function(String) create,
) async {
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      name.contains('/') ||
      name.contains('\\') ||
      name.contains(':')) {
    throw ArgumentError.value(name);
  }
  final base = p.basenameWithoutExtension(name);
  final extension = p.extension(name);
  for (var n = 1; n <= 1000; n++) {
    final candidate = n == 1 ? name : '$base ($n)$extension';
    try {
      await create(candidate);
      return candidate;
    } on FileSystemException catch (error) {
      // EEXIST, ERROR_FILE_EXISTS and ERROR_ALREADY_EXISTS.
      if (error is! PathExistsException &&
          !const {17, 80, 183}.contains(error.osError?.errorCode)) {
        rethrow;
      }
    }
  }
  throw FileSystemException('No unused copy name available', name);
}
