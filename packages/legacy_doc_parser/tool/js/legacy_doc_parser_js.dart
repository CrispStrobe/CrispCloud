// SPDX-License-Identifier: MPL-2.0

/// Entry point of the JavaScript bundle (`dart compile js`). Installs two
/// globals and returns; nothing is asynchronous and no DOM, timer or I/O API
/// is used, so the bundle runs in embedded engines such as QuickJS:
///
/// * `legacyDocExtractText(bytes: Uint8Array, options?: string): string`,
///   the JSON result of [legacyDocExtractTextJson].
/// * `legacyDocParserApiVersion: number`.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'legacy_doc_text_json.dart';

JSString _extract(JSUint8Array bytes, [JSString? options]) =>
    legacyDocExtractTextJson(bytes.toDart, options?.toDart).toJS;

void main() {
  globalContext['legacyDocExtractText'] = _extract.toJS;
  globalContext['legacyDocParserApiVersion'] = legacyDocJsApiVersion.toJS;
}
