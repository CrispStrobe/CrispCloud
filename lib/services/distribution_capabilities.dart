import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

/// Build policy is independent of receipts, UI platform overrides, saved
/// preferences and account state. The signed native profile must agree with
/// CRISP_DISTRIBUTION (checked by tool/macos_distribution.py).
final currentDistribution = DistributionCapabilities(
  kIsWeb ? 'web' : Platform.operatingSystem,
  const String.fromEnvironment('CRISP_DISTRIBUTION'),
);

/// Capabilities granted by the distribution. Individual tools must also
/// check their own build flags, availability, permissions and user consent.
final class DistributionCapabilities {
  const DistributionCapabilities(this.platform, this.profile);

  final String platform;
  final String profile;

  // Unknown and absent Apple profiles inherit the sandbox restrictions.
  bool get isMacAppStore => platform == 'macos' && profile != 'github';
  bool get isAppleStore => platform == 'ios' || isMacAppStore;

  bool get canSpawnHostProcesses =>
      platform == 'linux' ||
      platform == 'windows' ||
      (platform == 'macos' && profile == 'github');

  bool get canUseExternalTools => canSpawnHostProcesses;
  bool get canMountExternalFilesystems => canSpawnHostProcesses;
  bool get canInstallCli => canSpawnHostProcesses;
  bool get canUseExternalUpdater =>
      canSpawnHostProcesses || platform == 'android';
}
