# Apple distribution review

This checklist covers the source after 1.3.14. Use the actual signed submission
when preparing App Review. A passing source check cannot certify Apple's decision,
the application's export classification or third-party distribution rights.

## Review notes for the submitted build

- **File access.** Open a folder with the system picker, copy a file, relaunch
  and check the saved grant. Revoke access and verify that the app asks the
  user to select the folder again. On macOS, the host uses App Sandbox,
  user-selected read/write access, app-scoped bookmarks, printing, client and
  server networking and an App Group shared with File Provider. Inspect
  [Release.entitlements](../macos/Runner/Release.entitlements) and the signed
  host and extensions. The Finder Sync extension and File Provider serve
  different roles. Finder locations use the shared group while the app runs.
- **Network access.** Explain cloud accounts, SSH and SFTP, forwarding and the
  optional local WebDAV server. Provide disposable review credentials through
  App Store Connect where needed. Verify disconnect and server shutdown.
- **Terminal.** Open a local session and run `pwd`, `ls` and `echo hello`.
  The built-in interpreter uses a fixed command set. Check that a local shell,
  host agent socket, external terminal and downloaded programs are unavailable.
  Connect to a disposable SSH host with a key or password. Commands, including
  remote tmux, run on that host. Verify host-key confirmation and reconnect.
  The iOS app no longer embeds Dash or ios_system.
- **Encrypted data.** Open a disposable KeePass database, edit and reopen it.
  Open a supported VeraCrypt container, preview a file and extract it to a
  chosen directory. The built-in container reader is read-only. System mounts,
  FUSE drivers and external VeraCrypt tools are excluded from Store builds.
  Include cloud encryption, encrypted archives, backups and SSH in the review.
- **Saved configuration.** Import a layout with a custom command and a profile
  with external tools configured. Check menus, shortcuts, automation and
  restored sessions. Executable actions must stay unavailable. Built-in
  workflows and File Provider should remain usable.
- **Updates.** TestFlight or the App Store delivers updates. A remembered
  nightly channel must cause no GitHub update requests or download prompts.
  No shell installer or CLI installation instructions should be offered.

Review [Apple's App Sandbox documentation](https://developer.apple.com/documentation/security/app-sandbox)
and [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/#performance),
especially 2.4.5 and 2.5.2. Repeat this review when adding command interpreters,
downloadable functionality, system integrations or persistent processes.

## Evidence before submission

1. Record the source commit, version, build number, sibling pins, dependency
   locks and signed artifact hashes. Use the [profile matrix](distribution-profiles.md)
   to check that both Mac builds start and that the Store package contains no
   external mount helper, CLI installer, native PTY or embedded shell frameworks.
2. Inspect the signed entitlements, app groups, provisioning profiles and
   extension identities. Verify that debug entitlements are absent. Review the
   merged privacy report and each app and extension manifest for current data
   access and required-reason APIs. Check App Store privacy answers against
   actual network flows, including credential handling and diagnostic logs.
3. Run `python3 tool/crypto_release_evidence.py --check`. Retain the completed
   [export assessment](export-compliance.md) and signed-artifact preflight
   evidence. Recheck territories and TestFlight group membership before
   distribution. A restricted beta does not establish public-release clearance.
4. Review the application's [AGPL licensing](../LICENSE.txt), contributions,
   third-party notices and redistribution terms against the proposed channel.
   Run `python3 tool/verify_bundled_notices.py` and
   `python3 tool/check_distribution_components.py`. Confirm the actual binary
   matches the inventory, publish corresponding source and document any
   additional permissions needed. Escalate unresolved rights to the release
   owner before public distribution. See the [dependency review](distribution-license-cleanup-20261115.md).
5. Preserve reviewer notes and results separately for iOS and macOS. For GitHub
   releases, verify the Developer ID signature and notarization following
   [public signing](public-signing.md). Keep the existing identity and team
   requirements when rebuilding locally.
