import 'dart:io';

import 'package:crisp_cloud/services/native_windows_path.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('resolves ordinary Windows drive paths before extending them', () {
    expect(
      windowsFilesystemPath(r'C:\selected files\report.txt'),
      r'\\?\C:\selected files\report.txt',
    );
    expect(
      windowsFilesystemPath(r'C:/selected files\draft/.././report.txt'),
      r'\\?\C:\selected files\report.txt',
    );
  }, skip: !Platform.isWindows);

  test('resolves UNC paths within the original share', () {
    expect(
      windowsFilesystemPath(r'\\server\share/a\b/../report.txt'),
      r'\\?\UNC\server\share\a\report.txt',
    );
  }, skip: !Platform.isWindows);

  test('preserves explicit extended disk paths verbatim', () {
    for (final path in [
      r'\\?\C:\selected files\report.txt.',
      r'\\?\UNC\server\share\selected files\report.txt',
      r'\\?\Volume{12345678-1234-1234-1234-123456789abc}\report.txt',
    ]) {
      expect(windowsFilesystemPath(path), path);
    }
  });

  test('rejects device paths and malformed extended paths', () {
    for (final path in [
      r'\\.\PhysicalDrive0',
      r'\\?\GLOBALROOT\Device\HarddiskVolume1\report.txt',
      r'//?/C:/selected files/report.txt',
      r'\\?\C:\selected files\..\report.txt',
      r'\\?\UNC\server',
    ]) {
      expect(() => windowsFilesystemPath(path), throwsArgumentError);
    }
  });
}
