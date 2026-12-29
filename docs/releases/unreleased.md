# CrispCloud development notes

These changes are on the Windows test branch. For current downloads, see the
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
