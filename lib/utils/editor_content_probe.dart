import 'dart:typed_data';

import '../services/file_content_detector.dart';
import 'file_editability.dart';

/// Bytes read from the start of an unknown file before choosing an editor.
const int editorHeaderProbeBytes = 16 * 1024;

/// Decides whether F4 should open [name] as text instead of the hex editor.
///
/// Known text extensions and extension-less names keep their existing text
/// behavior. For any other name the header is the authority, matching what F3
/// already does when it renders the same file as text/code with highlighting.
/// A null [header] means the probe failed, so the safe default stays Hex.
bool shouldEditAsText(String name, Uint8List? header) {
  if (isTextEditableName(name)) return true;
  if (header == null) return false;
  // An empty unknown file holds no binary evidence; a text editor can save it.
  if (header.isEmpty) return true;
  final detection = FileContentDetector.detect(filename: name, header: header);
  if (!detection.isTextual) return false;
  // Office suffixes are overridden by text content. Explicit binary/container
  // suffixes keep the hex editor even when the prefix happens to be ASCII.
  return detection.hasOfficeExtension || !detection.hasBinaryExtension;
}

/// Decides whether an Office-looking name is actually plain text.
///
/// Extensions such as `.doc`, `.docx`, `.xls` or `.ppt` are only hints. When
/// the bounded header resolves to a text format, the caller must use the text
/// viewer/editor instead of a binary Office parser. RTF, OLE compound
/// documents and ZIP-based OOXML containers keep their Office route.
bool shouldOpenOfficeAsText(String name, Uint8List? header) {
  if (header == null || header.isEmpty) return false;
  return FileContentDetector.detect(filename: name, header: header).isTextual;
}
