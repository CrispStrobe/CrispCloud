# Distribution profiles

The macOS build and signing policy has two explicit profiles. This separates
filesystem permissions from dependency licensing; changing one does not settle
the other. The project's own AGPL-3.0 licence remains unchanged.

| Profile | Host access | Optional FUSE integration |
| --- | --- | --- |
| `appstore` (default) | App Sandbox, user-selected files and bookmarks | Refused; no helper compiled or bundled |
| `github` | Host runs without App Sandbox, with hardened runtime | Only with explicit compile-time `--fuse` opt-in |

## What changes by edition

The [Dart capability policy](../lib/services/distribution_capabilities.dart)
uses the real operating system and `CRISP_DISTRIBUTION`. Only `github`
grants host access on macOS. Missing and unknown values keep Store restrictions.
iOS always uses the restricted policy. Receipts, saved preferences, menu
imports and UI platform overrides cannot grant access.

| Capability | Store and TestFlight | Direct Mac |
| --- | --- | --- |
| Local terminal | Built-in commands | Host PTY with built-in fallback |
| Remote SSH, SFTP and remote tmux | Yes | Yes |
| Local SSH agent | No | When available |
| Encrypted archives, KeePass and supported VeraCrypt reads | Yes | Yes |
| External converters, packers and configured executables | No | Subject to tool checks |
| Finder locations through File Provider | macOS | When available |
| System mounts and external VeraCrypt | No | Requires installed tools |
| CLI installation and GitHub update checks | Disabled | Available to the direct build |

Both editions retain the CrispCloud name. Linux and Windows retain their
desktop tools. Browser and mobile builds have no general host command runner.

## Build and verification

Both editions require macOS 13 Ventura or later. Flutter 3.47.8 targets
macOS 13 for native assets. The release verifier checks the app's declared
minimum and reads every architecture of bundled Mach-O files with vtool.
A new framework requiring a later system will fail verification. Review
the dependency before changing the supported minimum.

The `super_native_extensions` CocoaPods phase uses the compiler from
`rustup which --toolchain stable rustc` to match CargoKit's stable Cargo.
Install the stable Rust toolchain with rustup. The phase checks deployment
targets in the static archive before linking because the final app can
advertise macOS 13 even when a linked object requires a newer release.

Local Mac development uses `bash tool/build_macos_local.sh --debug` or
`bash tool/build_macos_local.sh --release`. These sign and verify the
sandboxed app with the installed development identity. For a locally signed
direct edition use `bash tool/build_macos_local.sh --release --distribution=github`.
Add `--fuse` to include the optional bridge. Use an isolated output
if the existing app is running. See [local signing](local-macos-keychain-signing.md).

The release workflows use `tool/macos_distribution.py` to coordinate Dart
defines and Runner entitlements. CI builds each profile independently.
The GitHub release, standalone binary and nightly jobs select `github` with
FUSE enabled. The Mac App Store workflow selects `appstore`. iOS builds
select `appstore` and exclude the standalone native shell test package.
The direct app can include a FUSE bridge without bundling the drivers.

Check both policies on macOS. The PTY fixtures write input before the first
prompt, so CI selects the system POSIX shell for these tests. The app
continues to use the configured login shell.

```sh
for profile in appstore github; do
  SHELL=/bin/sh flutter test --no-pub --dart-define="CRISP_DISTRIBUTION=$profile" \
    test/distribution_capabilities_test.dart test/distribution_host_access_test.dart \
    test/terminal_native_assets_test.dart test/terminal_fallback_test.dart \
    test/terminal_process_test.dart || exit 1
done
```

The native build stage rejects incompatible defines. Packaging verifies the
signed app against the expected profile, entitlements, component restrictions
and `CrispDistribution.json`. Check the [App Review list](app-store-readiness.md)
against the final binary. The existing AGPL licence and third-party rights
review apply separately in each channel. See [dependency boundaries](distribution-license-cleanup-20261115.md).

## Access, signing and data

Unsandboxed does not mean administrator access. macOS privacy permissions,
Full Disk Access approval, Unix permissions and SIP still apply. iOS and browser
builds keep their platform sandbox; Linux/Windows keep normal account and OS
access controls. See [Apple's sandbox requirement](https://developer.apple.com/documentation/security/app-sandbox)
and [file access controls](https://support.apple.com/guide/mac-help/mchld5a35146/mac).

GitHub macOS app/DMG and CLI releases now use the retained Developer ID identity
and shared notarization key, with mandatory signature checks. The app and Finder
extension have their own Developer ID profiles, preserving the signed application
identifiers needed for Keychain access. See [public signing](public-signing.md)
for the configured secret names, live acceptance and CLI runtime exception.
The registered-Mac development signing script remains for local testing.

Sandboxed and unsandboxed processes can resolve different settings/support
directories. Switching editions is not an automatic settings/vault migration.
Keep the original profile and export/import supported configuration deliberately;
never infer that an absent vault authorizes silently replacing an existing one.
Existing credential setup, vault creation and App Lock checks remain in force.
A whole-app cross-edition migration has not been certified by the native profile
fixture tests.

Neither macFUSE nor FUSE-T is bundled. Their separate runtime/commercial terms
still apply; enabling GPL/LGPL code for GitHub does not waive those terms.
See [the FUSE audit](fuse_and_license_audit.md) and
[dependency boundaries](distribution-license-cleanup-20261115.md).
