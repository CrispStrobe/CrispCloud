import 'package:crisp_cloud/services/macos_volume_access.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a leftover mount directory cannot stand in for an attached disk', () {
    const root = '/Volumes/NO NAME';
    const mounts = ['/', '/Volumes/PortableSSD'];
    expect(missingMountRoot(root, root, mounts), root);
    expect(missingMountRoot(root, root, [...mounts, root]), isNull);
    expect(missingMountRoot(root, '/', mounts), isNull);
    expect(missingMountRoot(root, mounts.last, mounts), isNull);
    expect(missingMountRoot(root, root, null), isNull);
  });
}
