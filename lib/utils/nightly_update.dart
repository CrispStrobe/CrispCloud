// Rolling nightlies reuse one tag, so identify a build by its source commit.
// Keep this independent of Flutter so the release contract can be tested on
// any host.
final _fullMarker = RegExp(
  r'^<!-- nightly-build-sha: ([a-f0-9]{40}) -->\r?$',
  multiLine: true,
);
final _legacyCommit = RegExp(
  r'^Commit: `([a-f0-9]{7,40})` on `main`\r?$',
  multiLine: true,
);
final _commitHash = RegExp(r'^[a-f0-9]{7,40}$');

bool isKnownNightlyCommit(String commit) =>
    _commitHash.hasMatch(commit.trim().toLowerCase());

/// Source commit written to a rolling nightly's release notes by CI.
/// Never substitute a branch name, tag name, or malformed/ambiguous marker.
String? nightlySourceCommit(String releaseNotes) {
  const markerPrefix = '<!-- nightly-build-sha:';
  if (releaseNotes.contains(markerPrefix)) {
    final matches = _fullMarker.allMatches(releaseNotes).toList();
    if (releaseNotes.split(markerPrefix).length != 2 || matches.length != 1) {
      return null;
    }
    return matches.single.group(1);
  }
  // The old publisher's release notes used an abbreviated Git SHA.
  final matches = _legacyCommit.allMatches(releaseNotes).toList();
  return matches.length == 1 ? matches.single.group(1) : null;
}

/// Returns true only for known, differing source commits. The checkout stamp
/// may be abbreviated (`git rev-parse --short HEAD`), while newly published
/// notes use an exact SHA. A prefix match denotes the same build.
bool hasNightlyUpdate(String currentCommit, String releaseNotes) {
  final current = currentCommit.trim().toLowerCase();
  final published = nightlySourceCommit(releaseNotes);
  if (!isKnownNightlyCommit(current) || published == null) return false;
  return !current.startsWith(published) && !published.startsWith(current);
}

/// Accept only the rolling publisher's exact asset names. Never select a
/// different platform's archive just because the suffix is the same.
String? nightlyDownloadUrl(List<dynamic> assets, String platform) {
  const filenames = {
    'linux': ['crispcloud-nightly-linux-x64.tar.gz'],
    'macos': ['crispcloud-nightly-macos.zip', 'crispcloud-nightly-macos.dmg'],
    'windows': ['crispcloud-nightly-windows-x64.zip'],
    'android': ['crispcloud-nightly-android.apk'],
    'ios': ['crispcloud-nightly-ios-nosign.zip'],
  };

  for (final name in filenames[platform] ?? const <String>[]) {
    final matches = assets.where(
      (asset) => asset is Map && asset['name'] == name,
    );
    if (matches.length != 1) continue;
    final asset = matches.single as Map;
    final size = asset['size'];
    final url = asset['browser_download_url'];
    if (asset['state'] != 'uploaded' ||
        size is! int ||
        size <= 0 ||
        url is! String) {
      continue;
    }
    final uri = Uri.tryParse(url);
    if (uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.last == name) {
      return url;
    }
  }
  return null;
}
