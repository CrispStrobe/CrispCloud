import 'dart:io';

import 'package:crisp_cloud/services/fuse_mount_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final backend in MacFuseBackend.values) {
    if (backend == MacFuseBackend.rcloneNfs) continue;
    test(
      '${backend.name} checks the build policy before probing the filesystem',
      () async {
        final service = FuseMountService();
        final path = '${Directory.systemTemp.path}/crisp-opt-in-probe-$pid';
        expect(await Directory(path).exists(), isFalse);
        await expectLater(
          service.mount(
            client: null,
            remotePath: '/',
            mountPoint: path,
            macBackend: backend,
            fuseTNonCommercialAcknowledged: true,
          ),
          // Opted-in builds reach normal client validation.
          nativeMacFuseEnabled ? throwsArgumentError : throwsUnsupportedError,
        );
        expect(await Directory(path).exists(), isFalse);
        expect(service.getMounts(), isEmpty);
        expect(
          availableMacMountBackends.contains(backend),
          nativeMacFuseEnabled,
        );
        expect(availableMacMountBackends, contains(MacFuseBackend.rcloneNfs));
      },
      skip: !Platform.isMacOS,
    );
  }
}
