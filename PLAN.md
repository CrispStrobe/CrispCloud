# CrispCloud plan

Current priorities for the cross-platform file manager. This page is deliberately
short; the detailed 2026-11 implementation log is preserved in the
[plan archive](PLAN-details-2026-11.md).

## Product direction

CrispCloud is a dual-pane file manager for local, network and cloud storage:
one workspace, explicit operation review, recoverable transfers and no hidden
conversion or background mutation.

Non-negotiables:

- source-account identity is captured before every operation;
- destructive work is reviewed and journaled;
- unsupported capabilities are disabled with a reason, not emulated silently;
- credentials stay in the selected store and never enter logs or paths;
- native platform builds remain the acceptance gate for native claims.

## Now

The [1.3.15 candidate notes](docs/releases/1.3.15.md) cover the Apple
editions and Windows qualification fixes. Before the next release, validate the
installer on Windows, compare startup and memory measurements against the prior
installer when one is available, and run the [provider checks](docs/provider-acceptance.md)
against disposable remote accounts.

Release repair (2026-12-29): keep the three failing gates isolated before
rebuilding packages: portable loopback rclone config and redacted startup
diagnostics (Windows upload/download qualification), exact-account selector
with a real synthetic authentication fixture, and generated Office About pin
in the guarded sibling refresh. Re-run the affected checks on the corrected
candidate; do not promote the failed 1.3.14 tag or bypass qualification.

RC1 installed startup gate (2026-12-29): setup and payload matching succeeded,
but the first process exited with 0xC0000409 under file-redirection (only the
irondash process-attach marker was emitted). The pinned Flutter engine's
console resync reopens CONOUT$ and can call _dup2 on a failed stream. Preserve
inherited stdout/stderr instead; collect module/exception information on failure.
Qualify using the existing package/installer gate on a Windows-only branch.
Do not move RC1 or publish unverified binaries; actual Windows execution remains
the acceptance gate.

Windows journal gate (2026-12-29): after a released run was imported the other
still-leased run was not counted in the same scan (CI expected one active,
observed zero). Snapshot candidate directories before cleanup can mutate the
parent enumeration; retain regular-file, native-lease, and receipt checks.
Exercise mixed active/closed runs and repeat only the affected Windows tests.

macOS distribution gate (2026-12-30): both signed Release profiles compiled but
verification rejected the injected debugger entitlement. Explicitly disable
Xcode base-entitlement injection in Release for Runner and all three embedded
extensions; keep Debug/Profile unchanged. Verify effective settings, actual
signed app/extension capabilities and launch for both profiles on a focused
Mac-only workflow, without publishing new artifacts or moving release tags.

RC2 WebDAV acceptance (2026-12-30): one of fourteen upload/download cases
failed verifying a committed Nextcloud destination beneath two newly created
directory levels; an independent same-revision live run passed. Treat transient
absence from a fresh directory listing as a hypothesis, not a proven diagnosis.
For DAV only, re-observe known stages and acknowledged relocations within a
bounded read-only interval; never retry mismatches, errors, or mutations.
Keep destination collision and account checks on every observation. Exercise
synthetic missing, collision, permanent absence and mismatched metadata and
repeat the existing Windows live acceptance in a single focused job.

CLI OAuth providers (#308, 2026-12-30): add Google Drive and OneDrive through
`packages/crisp_oauth`, sharing Flutter-independent provider helpers with the GUI.
Browser login uses PKCE/state and loopback callbacks; refresh rotation uses a
private, atomic token store. Cover file operations and authentication with HTTP
fixtures in one focused Dart job. The OneDrive client-ID onboarding limitation
from #1 remains explicit; no bundled app identity is assumed. See
[CLI OAuth setup and boundaries](docs/cli-oauth.md). Disposable-account checks,
Windows credential ACLs and signed CLI qualification remain release gates.

Multi-file editing / #307 (2026-12-30): independent text/hex tabs above the
file manager, with a File manager control that preserves all open buffers.
Deduplicate by captured storage namespace + path, never pane side, basename,
or replaceable remote object IDs. Keep controllers, undo, selection, scroll,
save coordination and close prompts per session. Scope menu/print/close commands
to the active editor; background saves retain their captured account. Follow
CrispOffice's document ownership model at
`300b9577322be8593208eac6dce2bde45f568d20` without importing its application shell.
See [design and acceptance](docs/multi-file-editor.md). Add overlapping
same-path/two-account saves, disconnect, duplicate-open, menu, undo and close
cancellation regressions to the existing text/hex suite. No new CI workflow or
platform matrix. Local review passed 39 distinct Dart/widget tests with fake
accounts and native build hooks omitted; the normal native run requires Cargo.
Native desktop and disposable-account acceptance remain release gates. Detached windows and other editor families are separate follow-ups.

| Area | Priority |
| --- | --- |
| **Release** | Keep macOS/iOS TestFlight and desktop builds reproducible; verify signed bundles and vendor pins |
| **Reliability** | Close the remaining workspace, PDF, image and archive test-contract failures without weakening assertions |
| **Mail** | Live-account acceptance for saved accounts, restore state and provider sync |
| **Office** | Sync the CrispCloud vendor pin to the reviewed Quds source; keep format limits explicit |
| **Credentials** | System-keychain, vault and session-store recovery paths on clean installs |
| **Security** | Close the parser/archive gaps in the [security register](docs/security-gaps-2026-11.md); keep decompression, extraction and preview bounds load-bearing |
| **Accessibility** | Larger text, narrow windows and keyboard-only operation for new dialogs |

## Next

- Finish the Office/ODF viewer boundary: clear read-only reasons, no false edit
  affordances, reviewed export copies.
- Make transfer review consistent for drops, restored tabs and saved
  collections.
- Complete native archive/filesystem acceptance for the shipped reader profiles.
- Expand provider interoperability tests for SMB, SFTP, WebDAV, S3 and OAuth
  providers.
- Reduce startup work and keep large-directory navigation bounded.
- Finish localization coverage for controls added after 1.3.

## Later

- Additional account persistence beyond the current session-only providers.
- Richer two-way sync conflict presentation and recovery.
- More archive writer profiles where metadata can be preserved honestly.
- Expanded CLI/catalogue interchange with stable file formats.
- Mobile-specific file-provider and share-sheet polish.

## Acceptance rules

A feature is not “done” because it compiles or has a unit test. Depending on the
claim, require:

1. focused unit/widget tests;
2. exact-head hosted tests where the repository expects CI evidence;
3. a native build on the target platform;
4. a live account or real external fixture;
5. signed release verification for distribution.

Local test results must not be described as hosted, installed, live-provider or
App Store acceptance.

## Current boundaries

- macOS App Store builds cannot launch arbitrary host shells or external editors.
- Browser builds cannot open raw SSH, SMB or local filesystem transports.
- Read-only archive/filesystem profiles do not become writers.
- Office macros and ActiveX are never executed.
- Experimental mounts stay read-only and capability-gated.
- ODF and legacy formats have documented subsets; no silent round-trip claim.

## Tracking

- [Security and parser-robustness gaps](docs/security-gaps-2026-11.md)
- [User guide](docs/USER_GUIDE.md)
- [Workspace controls](docs/workspace-ux.md)
- [Transfer queue](docs/transfer-queue.md)
- [Archive coverage](docs/archive-format-coverage.md)
- [Provider setup](docs/PROVIDER_SETUP.md)
- [Terminal](docs/terminal.md)
- [History](HISTORY.md)
