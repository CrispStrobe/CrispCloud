# dart_pdf_printing: Windows close fix

CrispCloud uses `dart_pdf_printing` **0.11.0** from pub.dev with one small fix
for Windows.

- Package: <https://pub.dev/packages/dart_pdf_printing/versions/0.11.0>
- Source: <https://github.com/ben-milanko/dart-pdf/tree/main/packages/dart_pdf_printing>
- Archive SHA-256:
  `b401c3f7651ff3d5315dc8f64556fb5550e0a75b65bbf4ffe6a29aabcb8309f4`
- License: Apache-2.0, see `LICENSE`.
- Retained from the archive: the platform directories, `lib/`, `l10n.yaml`,
  `pubspec.yaml` and `LICENSE`. The example, tests, README and changelog are not
  included.

## Local changes

- `patches/0001-windows-close-crash.patch`: the plugin's destructor no longer
  unregisters its channel handler. The Flutter engine detaches its messenger
  before it destroys plugins, so that call read a null engine and crashed every
  time the window closed.
- `pubspec.yaml`: removed `resolution: workspace` and the development
  dependencies that only the omitted tests need.

Return to the hosted package once an upstream version contains the fix.
