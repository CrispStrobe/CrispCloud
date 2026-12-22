// SPDX-License-Identifier: MPL-2.0

/// Platform-independent core of the JavaScript bundle: lenient text
/// extraction with a JSON result, so hosts without Dart objects (QuickJS,
/// Node, browsers) receive plain data. Kept free of `dart:js_interop` so the
/// VM tests can exercise it directly.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:legacy_doc_parser/legacy_doc_parser.dart';

/// Version of the JSON contract below. Raised on incompatible changes.
const legacyDocJsApiVersion = 1;

/// Runs [extractLegacyWordDocumentText] on [bytes] and returns JSON:
///
/// ```json
/// {"ok": true, "kind": "compound", "source": "structured",
///  "text": "…", "warnings": ["imagesOmitted"], "limitations": []}
/// {"ok": false, "error": {"type": "encrypted", "message": "…",
///  "kind": "compound"}}
/// ```
///
/// [optionsJson] is `null` or an object with the optional boolean
/// `includeHiddenText` (default `true`). Error types: `encrypted`,
/// `unsupported` (a recognised legacy variant that cannot be read),
/// `notLegacyWord` (another format, see `kind`), `invalid` (no text could be
/// read), `internal` (any other failure, including resource exhaustion).
/// The function never throws.
String legacyDocExtractTextJson(Uint8List bytes, String? optionsJson) {
  try {
    var includeHiddenText = true;
    if (optionsJson != null && optionsJson.isNotEmpty) {
      final options = jsonDecode(optionsJson);
      if (options is! Map<String, Object?>) {
        throw const FormatException('options must be a JSON object');
      }
      final hidden = options['includeHiddenText'];
      if (hidden is bool) includeHiddenText = hidden;
    }
    final result = extractLegacyWordDocumentText(
      bytes,
      includeHiddenText: includeHiddenText,
    );
    return jsonEncode({
      'ok': true,
      'kind': result.kind.name,
      'source': result.source.name,
      'text': result.text,
      'warnings': [for (final warning in result.warnings) warning.name],
      'limitations': [for (final item in result.limitations) item.name],
    });
  } on LegacyWordEncryptedException catch (error) {
    return _error('encrypted', error.message);
  } on LegacyWordUnsupportedFormatException catch (error) {
    return _error('unsupported', error.message, error.kind);
  } on LegacyWordNotCompoundException catch (error) {
    return _error('notLegacyWord', error.message, error.kind);
  } on FormatException catch (error) {
    return _error('invalid', error.message);
  } catch (error) {
    // Includes host errors surfaced as Dart objects (out of memory, stack
    // overflow); the host's own interrupt is not catchable here.
    return _error('internal', '$error');
  }
}

String _error(String type, String message, [LegacyWordFileKind? kind]) =>
    jsonEncode({
      'ok': false,
      'error': {
        'type': type,
        'message': message,
        if (kind != null) 'kind': kind.name,
      },
    });
