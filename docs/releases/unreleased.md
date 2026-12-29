# CrispCloud development notes

## Apple distribution profiles

- Both Mac editions now require macOS 13 Ventura or later. This matches the
  minimum required by the bundled native libraries. macOS 12 is no longer supported.
- Mac builds check the Rust objects in the native extensions library before
  linking to catch dependencies that require a newer macOS release.
- Both Mac editions drop developer toolchain paths from the app and its
  extensions and bundle the cryptography plugin's privacy manifest.
- Store builds use the built-in local terminal, including on iOS. Use SSH
  for a full remote shell. Local Dash scripts on iOS are no longer supported.
- The direct Mac edition retains the host terminal, external tools, CLI
  installation guidance and optional mounts. A saved command or update
  preference cannot enable those features in a Store build.
- The sandboxed Mac edition opens Finder locations without showing FUSE
  controls. Both editions retain built-in encrypted container browsing.
- CI tests both Mac profiles and checks Apple packages for prohibited helpers.

See [distribution profiles](../distribution-profiles.md) and the
[1.3.14 release notes](1.3.14.md).
