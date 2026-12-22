import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/services/office_source_revision.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the About dialog names the vendored CrispOffice commit', () {
    final manifest = jsonDecode(
      File('tool/office_fidelity_manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(officeSourceRevision, manifest['source_commit']);
  });
}
