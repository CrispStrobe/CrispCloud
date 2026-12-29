# iOS shell and staged workspaces

The iPhone and iPad terminal opens the **Built-in shell** in the app sandbox.
Use `help` to see the available commands. For example, `ls`, `cat`, `grep`,
`cp` and `mv` work in accessible directories. Pipes and redirection also work.
A downloaded script can be viewed as data. The local shell cannot execute
script files, install programs or start an operating-system process.

Use SSH for a full remote shell, including remote tmux and Screen. Commands
in those sessions run on the connected server.

## Runtime and ownership

The Dart shell connects to the existing `xterm2` viewport through
`SandboxShellConnection`. Hiding the terminal keeps the session alive.
Disconnecting closes the connection after any accepted command settles.
Staged workspace files persist independently of the session.

The standalone `packages/crisp_ios_shell` project retains its Dash and
`ios_system` experiments. App builds exclude the native runtime. Mocked
channel tests use an adapter under `test/support` to exercise cleanup
and access-lease behavior independently of the shipping terminal.

## iOS folder access

`packages/crisp_ios_files` replaces the iOS calls to the macOS-only bookmark
plugin. The native directory picker returns a user-granted folder. Native code
persists and restores bookmarks, renews stale bookmarks when possible, and
rejects revoked or unrelated paths. App-owned Documents remains the safe
fallback.

Each operation receives its own access lease. A terminal keeps its grant until
the engine exits; a concurrent transfer, preview or second reader cannot release
the terminal's access. File-browser reads and mutations
use native coordination for document-provider URLs. A long-running terminal
grant does not hold a provider-wide coordination lock. Symlinks and path ancestry
are checked at the grant boundary; a textual path prefix is not proof of access.

The terminal chooses a verified local source, starting with the active pane.
Either pane can display remote storage, so neither the pane label nor a remote
path such as `/project` authorizes a local shell directory. Without a verified
local source it uses the local file service's initial directory.

## Working on cloud files

1. Select cloud files or folders in a verified file-panel listing.
2. Open **Terminal actions → Stage selected files**. CrispCloud downloads a
   persistent local workspace bound to that storage account and namespace.
3. The terminal opens in the workspace's files directory. Edit files and run
   supported shell commands against those local copies.
4. Choose **Review uploads** to inspect additions, modifications, local
   deletions and blocked paths. Select the files to send back.
5. Upload results show which files were uploaded and which remain local,
   including conflicts and provider capability failures.

**Staged workspaces** lists saved workspaces, opens their local files in a shell,
reviews changes and resumes interrupted downloads. Local copies survive closing
the terminal and restarting the app. Reconnecting the exact original account is
required for remote reads or uploads; merely selecting another account with the
same provider name is insufficient.

The workspace manifest records the storage identity, remote paths, original
revision metadata and content hashes. It contains no authentication credentials.
Inspection yields immutable review tokens. Before upload, the service rechecks
the manifest and copies reviewed content to private upload snapshots, so a later
shell edit cannot silently change the bytes approved in the review.

Remote mutations use the existing cloud operation backend and its provider
capabilities. A remote conflict or an unsupported safe replacement keeps the
local version and reports a failure. There is no fallback to an unchecked
overwrite. Not every provider supports the same conditional commit operations.
Local deletion is never propagated as remote deletion. Newly created directories
and unsafe/symlink paths are not silently uploaded.

Staging, inspection, snapshots and manifests validate containment and reject
ambiguous paths. Cancellation and interrupted operations retain recovery state;
they never treat an unfinished download as an original baseline or blindly
replay an uncertain remote commit.

## Build and tests

Use the Flutter version pinned in `.fvmrc`. The iOS app requires iOS 15 or newer.
The standalone shell package has its own
[provenance and test instructions](../packages/crisp_ios_shell/UPSTREAM.md).

```sh
flutter pub get

(cd packages/crisp_ios_files && flutter pub get && flutter test --coverage)

flutter test test/ios_terminal_connection_test.dart \
  test/terminal_backend_metadata_test.dart \
  test/terminal_directory_test.dart \
  test/terminal_workspace_dialog_test.dart \
  test/terminal_workspace_panel_test.dart \
  test/terminal_workspace_model_test.dart \
  test/terminal_workspace_service_test.dart \
  test/terminal_workspace_integration_review_test.dart \
  test/ios_local_file_service_test.dart \
  test/terminal_session_test.dart \
  test/terminal_scoped_access_test.dart \
  test/file_operation_backend_test.dart \
  test/file_operation_phase_guard_test.dart \
  test/transfer_recovery_test.dart

flutter test --platform chrome test/terminal_workspace_web_test.dart

swift test --package-path packages/crisp_ios_files/ios/ScopeCore
flutter build ios --release --no-codesign
```

Workspace tests use real temporary files and
fake cloud backends to exercise recovery, identity, containment, reviewed content
and remote conflicts. Folder tests cover bookmark/lease ownership and coordinated
operations. Check the packaged app for accidental Dash frameworks and confirm
that the terminal shows **Sandbox shell** before distributing a device build.

Before release, exercise the signed app on a physical iPhone or iPad: choose an
external provider folder, relaunch with its grant, revoke access, open a staged
workspace, use non-ASCII filenames, interrupt a command, hide/show the terminal,
background/foreground the app, and upload after both a local and remote edit.
Simulator and Linux unit results do not replace this device check.
