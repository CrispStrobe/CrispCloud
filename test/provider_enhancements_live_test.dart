@Tags(['live'])
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/dropbox_enhancements.dart';
import 'support/gdrive_enhancements.dart';
import 'support/onedrive_enhancements.dart';
import 'support/provider_acceptance_config.dart';
import 'support/s3_enhancements.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final original = HttpOverrides.current;
  setUpAll(() {
    if (Platform.environment['CC_ACCEPTANCE_MODE'] == 'remote') {
      checkEnhancementAccounts(
        (name) => Platform.environment['CC_ACCEPTANCE_$name'] ?? '',
      );
    }
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
  });
  tearDownAll(() => HttpOverrides.global = original);
  registerS3Enhancements();
  registerDriveEnhancements();
  registerOneDriveEnhancements();
  registerDropboxEnhancements();
}
