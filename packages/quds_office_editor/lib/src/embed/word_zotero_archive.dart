import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import 'word_zotero_strings.dart';

/// Use the host picker so a library can also be opened without a local path.
Future<PortableZoteroLibrary?> pickZoteroArchive() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['zip'],
    withData: false,
    withReadStream: true,
  );
  if (result == null) return null;
  final file = result.files.single;
  final stream = file.readStream;
  if (stream == null) {
    throw const FormatException('The file provider could not read this ZIP.');
  }
  final bytes = await PortableZoteroLibrary.readArchive(
    stream,
    size: file.size,
    maxBytes: 64 * 1024 * 1024,
  );
  try {
    return await compute(PortableZoteroLibrary.openReferences, bytes);
  } on ZipException {
    throw const FormatException('The selected ZIP is damaged or incomplete.');
  } on FormatException catch (error) {
    // The checks of the archive name fields and keys of its manifest.
    if (zoteroTranslations.containsKey(error.message)) rethrow;
    throw const FormatException('The selected ZIP is damaged or incomplete.');
  }
}

Future<String?> browseZoteroPath(bool directory) async {
  if (directory) return FilePicker.platform.getDirectoryPath();
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['zip'],
    withData: false,
  );
  return result?.files.single.path;
}
