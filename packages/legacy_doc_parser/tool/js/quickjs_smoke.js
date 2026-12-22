// SPDX-License-Identifier: MPL-2.0
//
// QuickJS (quickjs-ng) smoke test for the JavaScript bundle.
//
//   qjs tool/js/quickjs_smoke.js <prelude.js> <bundle.js> <fixture dir>
//     Checks every fixture against manifest.json (the Dart VM's result) and
//     exits non-zero on any difference.
//   qjs tool/js/quickjs_smoke.js <prelude.js> <bundle.js> --measure <file>...
//     Prints one tab-separated line per file: status, kind, characters,
//     milliseconds, path. Never prints document text.
import * as std from 'qjs:std';

function readBytes(path) {
  const file = std.open(path, 'rb');
  if (!file) throw new Error(`cannot open ${path}`);
  file.seek(0, std.SEEK_END);
  const size = Number(file.tell());
  file.seek(0, std.SEEK_SET);
  const buffer = new ArrayBuffer(size);
  if (size > 0 && file.read(buffer, 0, size) !== size) {
    throw new Error(`short read: ${path}`);
  }
  file.close();
  return new Uint8Array(buffer);
}

const [, prelude, bundle, ...rest] = scriptArgs;
if (!prelude || !bundle || rest.length === 0) {
  std.err.puts('usage: quickjs_smoke.js <prelude.js> <bundle.js> (<fixture dir> | --measure <file>...)\n');
  std.exit(64);
}

let started = Date.now();
std.evalScript(std.loadFile(prelude));
std.evalScript(std.loadFile(bundle));
print(`bundle loaded in ${Date.now() - started} ms`);
if (typeof globalThis.legacyDocExtractText !== 'function') {
  throw new Error('legacyDocExtractText was not installed');
}
if (globalThis.legacyDocParserApiVersion !== 1) {
  throw new Error(`unexpected API version ${globalThis.legacyDocParserApiVersion}`);
}

if (rest[0] === '--measure') {
  for (const path of rest.slice(1)) {
    const bytes = readBytes(path);
    started = Date.now();
    const result = JSON.parse(globalThis.legacyDocExtractText(bytes));
    const elapsed = Date.now() - started;
    const status = result.ok ? 'ok' : result.error.type;
    const kind = result.ok ? result.kind : (result.error.kind ?? '');
    const chars = result.ok ? result.text.length : 0;
    print(`${status}\t${kind}\t${chars}\t${elapsed}\t${path}`);
  }
} else {
  const directory = rest[0];
  const manifest = JSON.parse(std.loadFile(`${directory}/manifest.json`));
  let failures = 0;
  for (const [name, expected] of Object.entries(manifest)) {
    const bytes = readBytes(`${directory}/${name}`);
    started = Date.now();
    const actual = JSON.parse(globalThis.legacyDocExtractText(bytes));
    const elapsed = Date.now() - started;
    const same = JSON.stringify(actual) === JSON.stringify(expected);
    if (!same) failures++;
    const status = actual.ok ? `ok ${actual.kind} ${actual.text.length} chars` : `error ${actual.error.type}`;
    print(`${same ? 'PASS' : 'FAIL'} ${name}: ${status} (${elapsed} ms)`);
    if (!same) {
      print(`  expected ${JSON.stringify(expected)}`);
      print(`  actual   ${JSON.stringify(actual)}`);
    }
  }
  // Options are honoured and malformed options are reported, not thrown.
  const word = readBytes(`${directory}/word97.doc`);
  const hidden = JSON.parse(globalThis.legacyDocExtractText(word, '{"includeHiddenText":false}'));
  if (!hidden.ok) { failures++; print('FAIL options object'); }
  const malformed = JSON.parse(globalThis.legacyDocExtractText(word, '[1]'));
  if (malformed.ok || malformed.error.type !== 'invalid') { failures++; print('FAIL malformed options'); }
  if (failures > 0) {
    print(`${failures} failure(s)`);
    std.exit(1);
  }
  print(`all ${Object.keys(manifest).length} fixtures match the Dart VM`);
}
