# Application architecture

## Direction

Riverpod owns application state. UI components and test harnesses use the same
providers. Keep long-lived state in the owning notifier and group related
implementation details in private Dart library parts.

## Main boundaries

- `CloudStorageClient` is the provider-neutral storage API.
- `CloudCapabilities` is the provider feature contract. UI and orchestration
  code should use it instead of checking concrete adapter types.
- `AuthNotifier`, `PanelNotifier`, and `TransferNotifier` own authentication,
  browsing, and transfers respectively.
- `PanelNotifier` tracks listing generations and exact row origins. The local
  and remote listing parts publish rows, and collection paging manages saved
  searches. Remote readers share at most 4,096 rows or 128 pages of replay
  history. Later subscribers start a fresh read. Existing readers still
  receive every page and respond to invalidation.
- `LocalDirectoryWatch` batches filesystem events while a pane is open. It
  checks once more after a burst during an active scan. If the event stream
  fails or closes, it checks immediately and switches to polling. Background
  checks use noninteractive snapshots and discard results after navigation
  or a change of access grant.
- `FileOperationService` prepares file plans. `TransferNotifier` journals
  admitted jobs and exposes progress. `TransferQueue` owns concurrency,
  retry, provider limits and cancellation. See [transfer jobs](transfer-queue.md).
- Sync plans capture the account binding, roots, provider, direction, conflict
  policy, filters, enabled state and placeholder settings. Sync checks these
  again before publishing files. Each sync history update checks the same
  settings inside its SQLite transaction. Renaming a pair leaves a reviewed
  plan valid. Rebinding it requires a fresh comparison, even on the same account.
- Automatic sync waits for five quiet seconds after a local change, with a
  30-second limit on batching continuous edits. Each pair gets one pending
  turn while sync is busy or outside its allowed hours. The watcher processes
  pairs in order and rechecks the saved settings and connected account before
  starting each run. A failed notification stream falls back to five-minute
  polling until the watch is replaced or stopped.
- Offline replay takes a snapshot per pair and orders ties by queue ID.
  Completion checks both the saved pair and the pending row in one transaction.
  If a copy finished before SQLite recorded it, replay verifies both files by
  content and skips a duplicate write. A failure holds later operations on the
  affected paths, their parents and their descendants until the next replay.
- `FileCacheService` serializes changes to its disk payloads and index.
  Membership changes flush immediately. Recency updates flush after 32 hits,
  on membership changes or when the app is hidden or paused. A crash may
  lose recent access times. Thumbnail maintenance starts after the first frame.
- Platform integrations live behind services and must have headless tests or a
  release smoke check.
- Crash diagnostics are injected through Riverpod so the same initialized,
  opt-in service is used by the bootstrap code and settings UI.

## Development rules

1. Exercise state changes through real providers with service overrides for
   external dependencies.
2. Keep provider-specific behavior in adapters and describe differences through
   capabilities.
3. Do not create private `ProviderContainer` instances inside application
   providers; dependencies must be injected by Riverpod.
4. Keep live-provider, benchmark, deployment, and golden tests tagged so the
   deterministic suite never depends on credentials, network, timing, or a GUI.
5. Treat analyzer warnings as tracked debt; new and changed files should be
   warning-free.

## Terminal

The terminal backend is platform- and distribution-aware: a real PTY-backed
shell on desktop, a sandboxed shell with security-scoped folder grants on the
macOS App Store build, an unsandboxed shell for Developer ID builds, and a
built-in command layer on iOS. See [terminal.md](terminal.md).

## Storage engines across apps

Flutter/Dart owns application state, account settings, queues and UI. SMB uses
`packages/crisp_storage`: the default Dart wrapper calls C libsmb2, while the
optional Rust path uses the shared `crisp_smb` core through FFI. Filen/Internxt
currently use Dart clients in the GUI and have no standalone CLI adapters.

The next design reuses Sorter's existing Rust Filen/Internxt clients through a
common contract and bridge, retaining Dart during qualification. Source reuse,
credential ownership, worker/stream boundaries, fallback rules, browser limits,
MPL/LGPL evidence and the test/rollout sequence are recorded in
[STORAGE_ENGINE_ARCHITECTURE.md](STORAGE_ENGINE_ARCHITECTURE.md). Its proposed
provider settings must not be presented as already implemented.
