# CrispCloud development notes

These changes are unreleased. For current downloads, see the
[1.3.13 release notes](1.3.13.md).

## Nightly builds and CrispOffice

- CrispOffice advances to `300b9577322be8593208eac6dce2bde45f568d20`.
  This includes changes to spreadsheet tables, validation and sheet
  protection, presentation charts and Word document editing.
- Windows packages must launch from the extracted ZIP and pass parallel
  transfer and large archive checks before promotion.
- Each nightly lists verified downloads by platform and labels any earlier
  revision. Missing targets are checked twice daily. The in-app updater
  recognizes versioned nightlies and can find stable releases on later pages.
- Daily sibling checks prepare independent review branches. TestFlight
  promotion has its own approval step for iOS and macOS.

## ZIP creation on Windows

Creating an archive from a file pane could stop before packing because
CrispCloud mistakenly reported that an unchanged file had changed. The fix
also applies to native panes on other platforms. Source checks still run
before publication.

The creation dialog shows why a job is waiting, lets you resume a paused
queue and shows progress during packing, verification and saving. Each
step has its own percentage, speed and estimated time remaining. New local
archives can run together in the same folder when their output paths are
independent.

Before you start, the dialog estimates how much temporary and destination
space a large ZIP may need. It shows available space on each drive when
the system can report it and flags size limits for password protection.
If a drive fills up or rejects the file size, the dialog suggests how to
retry and shows the affected path when available. See
[large ZIP limits](../archive-operation-queue.md#large-local-zip-files).

Windows and macOS can now use native SHA-256 to check file contents during
archive creation and transfers. Source, staged output and recovery checks
continue to use the same digest format.

The [Windows live tests](../../.github/workflows/windows-live.yml) workflow
checks a single compressed 7 GiB file and a three-file 7 GiB selection
without compression. It reads back both archives and compares every byte
with the originals. Separate jobs check twelve parallel upload scenarios,
parallel downloads with and without disk reservation, concurrent local
copies and Windows file paths.

## Parallel uploads and local copies

Setting a client streaming rate now allows parallel file transfers. Files in
the same job share the limit, even when you change the number of slots.
Verification and native or server-side copies are exempt. Buffered uploads
can briefly exceed the selected rate.

Local copies now run in parallel even when the destination does not exist
yet. Jobs that need to create the same parent folder wait their turn.
On supported local drives, copies can also run together with disk space
reservation enabled. Each active file reserves space before its data is
written. Cancelling removes unfinished reservations.

Select several new folders in one copy or drop them separately.
Files in different folders can transfer at the same time. Each new folder
remains reserved until its job finishes. A single copy can also transfer
new files in parallel when merging existing folders or selecting both files
and folders. Choosing **Skip** or applying a skip decision to all remaining
conflicts lets new files continue transferring in parallel. CrispCloud
checks the destination again before skipping each file.

Choose **Keep both** before starting to copy files under numbered names
in parallel. If a number becomes unavailable after preview, CrispCloud
checks for the next free number and preserves the file that arrived.

Windows now resolves mixed path separators before renaming, preallocating
or cloning files.

Select several files or drop them from Windows Explorer into a supported
cloud pane. One job can now use all available transfer slots, including for
files over 1 MiB with the default **Ask** conflict policy. Open **Operations**
to see slots in use and change **Parallel transfers**. Choose 1 for serial
transfers. The default is 3. Raising the limit can start more files while a
large upload is still running. Once a native drop enters the queue, the pane
is available again. Keep CrispCloud open until the transfer finishes.

Ready queued jobs get the first available slots. Running batches share the
rest. For example, if two batches are uploading one file each and you raise
the limit from two to four, each can start one more file. Paused jobs now
show how many slots they still reserve.

The Windows drop handler reads each Explorer path at its full length and
preserves Unicode names. If a path cannot be read, it rejects the selection
so you can review it again. The receiving file system and provider may still
limit path lengths.

Separate Explorer drops can upload different new files to the same existing
cloud folder with **Ask** enabled. A conflicting path waits. **Keep both**
skips names already reserved by another upload. Choose **Job actions → Show
files** to see which files are running and how many bytes each has transferred.
See the
[transfer guide](../transfer-queue.md#scheduling-and-parallelism) for limits.

## Find your files after connecting

A new SFTP connection starts in the server’s login directory. Once a remote
folder is open, use **More commands → Start folder** to choose the storage
root, an absolute folder path or the last folder visited on that account.
SFTP also offers the server home folder. A missing folder falls back to the
same account’s root. Explicit bookmarks and restored tabs keep their own paths.

CrispCloud stores the selected path in this device’s preferences. Choose the
root or server home to clear the path from this preference. Other workspace
history and saved tabs have their own settings.

## Edit, copy and move

- **F4** uses the built-in editor by default. An explicit system-editor preference
  still applies. **Edit with…** groups the alternatives in a single chooser.
- The active pane has a colored edge. **F5** copies and **F6** moves. Review
  the source pane, destination pane and editable target before pressing Enter.
  **F2** opens the full options from the quick dialog.
- Review a saved tab group before appending or replacing tabs. Reconnect any
  missing accounts or import missing collections before restoring the group.
- Open a sync pair to compare the two sides or review unresolved items before
  retrying. Changing the account requires a fresh check.

## Cloud providers

- Nextcloud browser login tries the shorter login route if the initial
  request returns HTTP 404. If both routes are missing, check the server
  address for a required subfolder or use an app password.
- S3 uploads, copies and sharing links preserve filenames with literal percent
  sequences such as `%2F`. These names now stay distinct from folder paths.
- Google Drive includes shared-drive items when listing stars and reports a
  failed star update to the caller.
- Dropbox handles successful empty and JSON `null` replies after refreshing a
  token, including when unmounting a shared folder.

The [provider checks](../provider-acceptance.md) now cover presigned S3 links,
Drive stars and shared drives, OneDrive changes and deletions, and Dropbox
content hashes and shared folders. Hosted checks require dedicated fixtures.

## Windows and release builds

The release workflow prepares a per-user Windows x64 installer alongside the
portable ZIP. Both packages include the x64 Visual C++ runtime. A disposable
Windows runner checks installation, startup, exit, upgrade, removal and the
portable launch. The standalone Windows build runs these same checks and
keeps the unsigned ZIP and installer together. Signing depends on the configured certificate. See
[Windows signing](../public-signing.md) for the setup and verification limits.

A draft release now requires verified downloads and a matching `SHA256SUMS`
file for the mandatory assets. The manual **CrispCloud binaries** workflow can
build one platform at a time without publishing a release. iOS builds cache
pinned source archives and retry transient download failures.

## What informed the changes

The [SFTP report](https://github.com/CrispStrobe/CrispCloud/issues/305) concerns
the folder users see immediately after login. The [editor menu report](https://github.com/CrispStrobe/CrispCloud/issues/306)
and [cross-provider transfer discussion](https://github.com/CrispStrobe/CrispCloud/issues/272)
point to the difficulty of finding a command and predicting which pane it affects.

Double Commander’s [keyboard shortcuts](https://doublecmd.github.io/doc/en/shortcuts.html)
and [copy and move dialog](https://doublecmd.github.io/doc/en/copymove.html)
give keyboard users a direct edit command and an editable destination. CrispCloud
keeps those familiar F4–F6 defaults and labels the panes because either pane can
hold a cloud account. The same editor chooser works from a menu or keyboard.
