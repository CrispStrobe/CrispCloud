# CrispCloud

**A cross-platform, dual-panel cloud file manager built with Flutter.**

Open-source and privacy-first. Runs on macOS, Windows, Linux, Android, iOS and
the web/PWA, with local, cloud, network and archive sources in one workspace.

## CrispCloud 1.3.16 · build 67

[Release notes](docs/releases/1.3.16.md) · [Published downloads](https://github.com/CrispStrobe/CrispCloud/releases)

For **Windows x64**, run `crispcloud-windows-x64-setup.exe` to install for your
account, or extract the entire `crispcloud-windows-x64.zip` and open
`crisp_cloud.exe` alongside its DLLs and data. Both packages include the x64
Visual C++ runtime. Windows may warn if the package is unsigned.

If you still use 1.3.13 and see a missing `MSVCP140.dll`, `VCRUNTIME140.dll`
or `VCRUNTIME140_1.dll` error, install the
[x64 Visual C++ Redistributable from Microsoft](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist?view=msvc-170)
and reopen CrispCloud.

### What's new in 1.3.16

On macOS 13 or later, choose the **direct download** for a local host
terminal, external tools and optional FUSE mounts. **TestFlight** uses
built-in terminal commands for local files. Both editions support SSH,
SFTP, remote tmux and read-only VeraCrypt browsing.

Press **F3** to view a file, then use the pin button beside **Close**. Pin a
second file from the opposite folder to compare both. The pin menu can swap
the viewers, focus one, restore the split, or reopen a recent file. Use the
**View mode** menu in the same toolbar for text, hex, PDF pages and other
available views. HEIC previews use the platform image decoder where available.

In **About**, the CrispOffice link points to the exact source revision bundled
with CrispCloud. This release also includes the transfer and ZIP changes
documented in the [1.3.14 notes](docs/releases/1.3.14.md).

### Parallel transfers and large ZIPs

In **Operations**, set **Parallel transfers** to control how many files can run
at once. The default is three. A multi-file upload stays in one job, which
shows how many slots it uses. Raising the limit takes effect during an upload.
Running batches share spare slots, and paused jobs show how many they still
reserve. After **Start Copy** accepts a drop from Windows Explorer, the pane
is ready for another drop. New folders can upload together to the same
existing cloud folder, whether you drop them together or separately.
With **Merge**, new files in existing folders can also transfer in parallel.
Choose **Skip** to leave existing files alone or **Keep both** to copy
under numbered names. Both options support parallel transfers.
Local copies can use several slots even when CrispCloud needs to create
the destination first. With **Reserve destination disk space before copying**,
each active file reserves its own space. Choose **Job actions → Show files**
to follow each file. Set **Client streaming rate (KiB/s)** to share one limit across
the files in a job. Leave it blank for unlimited streaming.
See [queue limits](docs/transfer-queue.md#scheduling-and-parallelism).

**Create archive** now accepts ordinary files selected in a native pane when
the pane omits the symbolic-link flag. For a large local ZIP, the dialog
estimates space for the temporary and destination copies, shows free space
where available and explains the lower limits for password-protected ZIPs.
During packing, verification and saving you can see progress and estimated
time remaining for each step. See
[large ZIP limits and Windows tests](docs/archive-operation-queue.md#large-local-zip-files).

## Highlights

- **Two independent panes** with tabs, history, favourites, filtering,
  commander-style selection and synchronised browsing.
- **15 storage integrations**, including SMB, SFTP, WebDAV, S3, Google Drive,
  OneDrive/SharePoint, Dropbox, Nextcloud, pCloud, Azure Blob, B2 and Hetzner.
- **Office and ODF** viewing/editing with the integrated CrispOffice editors.
- **Encryption** with AES-256-GCM, Filen/Internxt E2EE, Cryptomator helpers and
  read-only VeraCrypt/TrueCrypt browsing.
- **Files, archives and disk images**: ZIP, 7z, TAR, RAR, ISO, DMG, FAT, ext,
  NTFS and more, with reviewed publication and recovery paths.
- **Built-in tools**: PDF editor, e-book reader/editor, image gallery, terminal,
  storage analyser, archive manager and catalogue/CLI companion.
- **Customisable shortcuts** with conflict checks in **Settings → Customize
  shortcuts** and the command palette.
- **9 UI languages** and platform-native menus, dialogs and drag-out.

## Edit several files and use cloud drives from the CLI

Open a text or hex editor, then choose **File manager** to browse and open
another file. Each editor tab keeps its own buffer, undo history and save
target, even when two accounts contain files with the same name.
See [multi-file editing](docs/multi-file-editor.md).

The `crispcloud` CLI can connect to Google Drive and OneDrive through your
browser using a registered desktop OAuth client. After connecting, use the
profile name with file commands. CLI tokens are stored separately from app
credentials. See [CLI setup for Google Drive and OneDrive](docs/cli-oauth.md).

## Office and OpenDocument support

| Format | Open | Edit / save |
| --- | --- | --- |
| DOCX, DOCM, DOTX, DOTM | Word editor | Edit; macros/templates preserved, never executed |
| DOC, DOT | Structured preview | Reviewed DOCX/DOCM copy; original unchanged |
| XLSX, XLSM, XLTX | Sheet editor | Edit; macros/templates preserved |
| XLS, XLT | BIFF8 import | Edit and save a new XLSX copy |
| XLSB | Grid preview | Read-only |
| ODS | Typed grid, formats, pictures, validation | Save new XLSX or export modelled ODS |
| PPTX | Slide editor | Edit |
| PPT, PPS, POT, ODP | Positioned preview | Read-only; modelled ODP export |
| ODT | Formatted read-only view | Modelled ODT export; ordinary save stays DOCX |

Macros and ActiveX are never executed. Signed OOXML packages are refused by the
existing guard. See [format coverage](docs/file-format-viewers.md) and
[remaining Office/ODF gaps](docs/office-remaining-gaps-20261115.md).

## Providers

| Provider | Notes |
| --- | --- |
| Filen.io | E2E encrypted; WebCrypto on web |
| Internxt | Encrypted storage |
| SMB / NAS | Native SMB2/3, signed connections, encryption required by default |
| SFTP | Native streaming and key authentication |
| WebDAV | Standard operations |
| S3 | Presigned URLs, SSE variants, storage classes |
| FTP / FTPS | Standard and TLS |
| Google Drive | OAuth2, shared drives, versions, Google Docs export |
| OneDrive / SharePoint | Graph API, delta, sites and drives |
| Dropbox | Shared folders, content hash, Paper export |
| Nextcloud | Chunked upload v2, ETag tracking |
| pCloud | Standard transfers and random-access helpers |
| Azure Blob | SAS tokens and blob operations |
| Backblaze B2 | S3-compatible and native API |
| Hetzner Storage Box | SFTP/WebDAV/FTP |

Additional accounts are currently session-only. Provider-specific setup and
limits are in [provider setup](docs/PROVIDER_SETUP.md).

## More tools

- **Archives:** browse, create, edit, extract; queue with pause/resume and
  recovery; supported disk images and filesystem readers.
- **PDF:** annotate, fill forms, organise pages and save copies.
- **E-books:** EPUB editing and Kindle/FictionBook/comic reading.
- **Images:** gallery, ratings, tags, comparison, contact sheets and editor hand-off.
  Select images, right-click **Convert / resize copies**, choose JPEG or PNG,
  then **Convert to folder…** for individual copies or **Save ZIP…** for one
  desktop archive. Choose a destination folder. Both process one image at a
  time, have no fixed image count and leave existing files intact. ZIPs
  include a per-file report. Cancelling discards the unfinished ZIP and
  leaves any completed individual copies in place.
  On Mac and Windows, edit HEIC, HEIF, JPEG and PNG photos at up to 64 MP
  with a 64 MiB input and 256 MiB output limit per photo. CrispCloud applies
  camera orientation, rotates clockwise, then flips along the displayed axes.
  **Resize to fit** uses those final dimensions. Enlargement is optional.
  **Preview first image** shows the effect and the output dimensions. Use
  **Export presets** for common sizes or to save your own settings.
  **Reset edits** clears resizing, rotation, flips and color adjustments while
  keeping the output format and JPEG quality.
  Other desktop conversions support up to 40 MP. On mobile and web, **Create ZIP** supports up
  to 100 files, 40 MP input, 16 MP output and 32 MiB per file, with additional
  limits on the combined size.
  HEIC and HEIF use Apple Image I/O or Windows Imaging Component. Windows
  may require the HEIF and HEVC extensions. Other platforms depend on the
  available system decoder.
- **Local drives:** Refresh and Refresh All update the Local menu. If a Mac
  volume is disconnected, reconnect it and retry or choose **Open Local Folder**.
- **Terminal:** local PTY/ConPTY, sandboxed macOS shell and SSH sessions.
- **Storage analyser:** treemap/sunburst and saved scans.
- **Catalogues and CLI:** `crispcloud` (`crisp` alias) for headless operations,
  scans and CAF/Cathy/Catfish interchange.

## Apple editions in development

Both Mac editions require macOS 13 Ventura or later.
The Mac App Store and TestFlight builds use a sandboxed terminal, system
folder grants and Finder locations. The direct Mac download adds a native
shell, external tools and optional filesystem mounts. Both editions keep
SSH, encrypted archives, KeePass and the built-in read-only VeraCrypt reader.
The iOS build uses the built-in terminal for local commands and SSH for a
remote shell. See [distribution profiles](docs/distribution-profiles.md).

## Build and run

Prerequisites: Flutter **3.47.8** (see `.fvmrc`) and the platform toolchain.

```bash
git clone https://github.com/CrispStrobe/CrispCloud.git
cd CrispCloud
flutter pub get
flutter run -d chrome                         # Web
flutter run -d windows                        # Windows
flutter run -d linux                          # Linux
bash tool/build_macos_local.sh --debug --launch
```

For a macOS release build with version and git revision embedded:

```bash
bash tool/build_macos_local.sh --release
```

## Nightly builds

Find the newest [nightly downloads](https://github.com/CrispStrobe/CrispCloud/releases?q=nightly-&expanded=true)
in GitHub Releases. Each snapshot lists the full source revision and links to
the last verified download for each platform. A link marked **previous revision**
keeps an older working package available while its replacement is being fixed.

The [nightly workflow](.github/workflows/nightly.yml) checks main at 02:17 and
09:37 UTC. A new revision needs verified Windows and web packages before it
can be published. Windows must pass startup, parallel transfer and two 7 GiB
ZIP checks. A repair can publish just the missing platforms for the same
revision. Each snapshot has a unique tag, checksums and a build manifest.
The previous rolling release remains available in the release history.

[Build and recovery instructions](docs/nightly-operations.md) cover sibling
updates, manual rebuilds, monitoring and independent TestFlight promotion.

## Tests

Run [Windows live tests](.github/workflows/windows-live.yml) from GitHub
Actions to check three 7 GiB ZIP cases (including photo export), twelve parallel upload scenarios,
parallel downloads with and without disk reservation, and local copies. The job summaries list the verified live tests.

Run `python3 tool/run_provider_acceptance.py` for loopback DAV and S3
adapter checks, including presigned links, interrupted transfers and account changes. See
[provider acceptance](docs/provider-acceptance.md) for the opt-in Nextcloud,
S3, Google Drive, OneDrive, Dropbox and Internxt test setup.

Before analyzing a fresh checkout, follow the
[vendored package dependency steps in CI](.github/workflows/ci.yml).
The proofing tests use their own development dependencies. If the analyzer
cannot resolve `package:test/test.dart` there, run
`(cd packages/quds_proofing_spacy && dart pub get)` from the repository root.

```bash
flutter test                                  # unit and widget tests
flutter test --tags live --run-skipped        # credentialed provider tests
flutter test --tags benchmark --run-skipped   # load-sensitive benchmarks
flutter analyze
bash tool/check_office_fidelity.sh            # after shared Office changes
```

### Focused checks

```bash
python3 tool/run_transfer_live_smoke.py
flutter test --no-pub --platform chrome test/transfer_journal_storage_browser_test.dart
flutter test --no-pub -j 1 --tags benchmark --run-skipped test/workspace_performance_benchmark_test.dart
```

The Python runner starts loopback OpenSSH and rclone WebDAV servers with
disposable credentials and temporary files. It requires `sshd`, `ssh-keygen`
and `rclone` on PATH. It exercises recursive transfers, empty directories,
content verification, cancellation during replacement and recovery from an
on-disk journal after reopening the queue. It verifies that a background
download can be imported once after an interrupted journal write and a failed
foreground import. On each server it rebinds a sync pair during replacement
and checks that the original file is restored. It creates a file in a watched
subfolder and verifies that the uploaded bytes reach each server without a
manual sync. It also interrupts the SQLite
update after an offline download and verifies that replay after reopening the
database and journal avoids a second write. The runner copies a
directory from SFTP to WebDAV and back. It checks that switching the WebDAV
root during an upload leaves both roots untouched. The SFTP session runs as
your local user. Use a test account when that boundary matters.

The browser test uses Flutter's configured Chromium executable. The benchmark
prints JSON for thumbnail initialization and maintenance, first and final rows
of a 100,000-entry directory, and a 256 MiB staged write. RSS deltas are process
samples. Compare repeated runs on the same machine with similar load.

## Architecture

```text
Flutter UI (panes, dialogs, settings)
        │
providers / transfer queue / sync / backup / archives
        │
native Rust & Dart storage engines
        │
local filesystem, cloud APIs, SMB/SFTP/WebDAV/S3
```

Key boundaries:

- `CloudStorageClient` — provider interface
- `TransferNotifier` and `TransferQueue` — journaled copy/move jobs and scheduling
- `SyncEngine` — background synchronisation and conflicts
- `PanelNotifier` — per-pane state and verified file origins
- CrispOffice (Quds packages) — shared Word/sheet/slide/PDF surfaces

See [architecture](docs/ARCHITECTURE.md),
[security architecture](docs/SECURITY_ARCHITECTURE.md) and
[storage engines](docs/STORAGE_ENGINE_ARCHITECTURE.md).

## Shortcuts

The defaults follow a Commander layout: `F3` view, `F4` edit, `F5` copy,
`F6` move, `F7` new folder, `F8`/`Delete` delete, `F9` terminal, `Tab` switch
panes, `Ctrl/Cmd+F` filter and `Ctrl/Cmd+Shift+P` command palette.

Every binding is configurable in **Settings → Customize shortcuts**. Changes are
saved with the app settings and used by menus, the command palette and help.

## Documentation

- [Workspace controls](docs/workspace-ux.md)
- [Transfer queue](docs/transfer-queue.md)
- [Delta sync](docs/storage-delta-profile.md)
- [Archive formats](docs/archive-format-coverage.md)
- [Credential storage](docs/credential-storage.md)
- [PDF editor](docs/pdf-editor.md)
- [E-books](docs/ebooks.md)
- [Command-line interface](cli/README.md)

## Licence

**AGPL-3.0.** See [LICENSE.txt](LICENSE.txt).

CrispCloud is not affiliated with any cloud provider. All trademarks belong to
their respective owners.
