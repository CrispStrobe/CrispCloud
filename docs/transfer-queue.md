# File and archive job management

CrispCloud owns the plan, queue, progress and recovery history. Its existing
provider adapters execute the work. The rclone and Robocopy comparisons below
inform the behavior; this feature does not install or invoke either executable.

## Working with the queue

1. Select files and use Copy or Move. Choose conflict handling, filters,
   preservation, verification and performance options, then **Preview**.
2. **Start** keeps the operation dialog open. **Queue in background** closes it
   after the complete plan has been saved. **Schedule** records an earliest
   start date and time and queues the reviewed plan.
3. The operations panel shows running, queued, scheduled, paused, waiting,
   completed, cancelled and review states. Search matches names and paths;
   filters and selection provide bulk pause, resume and cancel controls.
4. A queued job's menu changes priority, moves it to the front/end, or changes
   its start time. Run now clears the start-time restriction; queue pause,
   individual pause, capacity and conflicting paths still apply.
5. **History and recovery** reviews stopped work, resolves deferred conflicts,
   and resumes remaining entries using the existing reconciliation service.
6. **Empty queue** permanently removes all settled rows — completed, failed,
   cancelled and interrupted — together with their saved recovery history.
   Active transfers must be stopped first. Files, staging files and backup
   copies are not deleted. A stopped row's menu offers the same durable
   removal for one job.

### Two different pause controls

**Pause queue** stops admission of new work. It preserves the configured
parallelism and lets already-running jobs finish. It also applies to jobs added
while the queue is paused. Resuming the queue preserves individually paused
jobs. Queue pause is saved separately from concurrency.

**Pause selected** cooperatively pauses those operations at their existing
transfer checkpoints. A provider-native operation may reach a checkpoint only
after its current request completes. A paused job can still own staging files
or have writes in progress. It retains its path reservations, and the panel
shows how many slots it still holds. A job paused before it starts holds no
slots. Cancelling leaves completed copies and moves in place.

### Scheduling and parallelism

Start times are selected in the device's local time and persisted as UTC
instants. They are earliest eligibility times, not deadlines. Delayed jobs do
not occupy transfer slots, and ready unrelated work can pass them. One wake
timer services scheduled starts and provider pacing.

Scheduled starts run while CrispCloud and its foreground queue are alive.
After process termination, active and queued plans become interrupted records
requiring review and account rebinding. A saved date does not authorize
automatic destructive recovery. Mobile background execution and browser tab
suspension retain their platform restrictions. This is a one-time start, not a
cron rule, operating-system wake alarm or recurring synchronization policy.

Open **Operations → Parallel transfers** to set a shared limit for jobs and
individual files. The default is 3. Choose 1 to run transfers in sequence.
A selection stays in one job. The panel shows slots in use, including extra
slots used by that job. Choose **Job actions → Show files** to see which
files are running or paused and the byte counts each stream reports.

With four files and three free slots, the fourth can start as soon as any
of the first three finishes. Ready queued jobs get first use of free slots.
Among running batches with another eligible file ready, the batch using the
fewest slots goes next. Ties favor the batch that has waited longest since
receiving an extra slot.

For example, if two batches are uploading one file each, raising the limit
from two to four lets each start a second file. With three slots, the batches
take turns using the extra slot. Lowering the limit leaves current transfers
running until enough slots become free.

On native platforms, consecutive independent files with known sizes going
to the same parent can overlap across storage accounts when both adapters
support it. This includes Windows pane uploads and files dropped from
Explorer, even above 1 MiB. A single file still takes one slot. Provider
limits or request pacing can reduce parallelism.

When copying between local panes, new files can use several slots even if
the destination does not exist yet. The files share the work of creating
missing directories. A job reserves the first missing directory and its
subtree until it finishes. If `Trips` is missing, a job creating `Trips/May`
waits for one already creating `Trips/April`. Copies outside `Trips` can
continue.

Separate uploads of new folders
can also run together under the same existing parent. For example, drops of
`Photos` and `Music` can proceed together, even if both contain `cover.jpg`.
Another job targeting `Photos/cover.jpg` waits for the `Photos` job to finish.
Mixed file and folder selections, existing targets and recovery plans keep
the broader reservation on the destination.

Within a single job, new files can transfer together even when the selection
mixes loose files and folders. A spare slot can create a directory or merge
one reviewed during preview while earlier files are still transferring.
When you choose **Skip** or apply a skip decision to all remaining conflicts,
existing files no longer hold up unrelated copies. The queue checks each
destination again. If a file disappeared since preview, it can be copied.
Filtered entries also allow later files to start. Prompts and replacements
still wait for active transfers to finish.
Each child waits for its own directory. Skipping a directory skips all its
children.

With **Keep both** selected before preview, independent numbered copies
can share the available slots. If another writer takes a previewed name,
the queue waits for active files to finish before choosing a new number.
It skips numbers already reserved for other files in the selection.

The **Client streaming rate (KiB/s)** field sets a shared limit for one job.
For example, with 1,024 KiB/s and three active files, the three copy streams
share 1 MiB/s. Ready streams take turns. A file waiting on a slow destination
gives other files a chance to use the available rate. Pausing does not build
up credit. Separate jobs have independent limits. Verification reads and
native or server-side copies are exempt. Providers that buffer data can
upload it in bursts.

With **Reserve destination disk space before copying**, each active file
reserves its own temporary file on a supported local drive before writing
any data. With three slots, up to three files can reserve space at once.
The queue checks the actual bytes received before publishing a file.
A short read cannot leave a zero-filled tail in a published copy. Cancelling
discards unfinished preallocated files. Already completed copies remain.

Moves, metadata preservation, verified delta copies and entries with
recovery state stay sequential.
Stopping after an error prevents new starts.
Files already in flight may finish.

### Selection bar and multi-cloud transfers

Upload and Download follow the storage currently displayed in each pane, even
after a pane swap. They use the saved Copy defaults. Searches and flat views
open the full review dialog. Missing source paths block admission of the plan.
If a transfer stops during a staged download, the previous destination remains
intact. Files already published before cancellation stay in place.

A multi-cloud copy captures the two registered connections and paths before
listing. It recursively plans directory contents, including empty folders.
Replacing either connection invalidates its captured session. An individual
file failure is recorded while independent entries can continue. The job still
reports failure, with the reason available on each affected row.

## Archive jobs

Native archive creation and edited-archive publication use this same queue.
**Queue in background** saves a credential-free creation recipe before admission;
**Run in background** detaches an already-running progress view. A workspace’s
**Save in background** confirms its current changes and transfers draft ownership
to the job. Compression runs in a native isolate with bounded streams.

While a job waits, the creation dialog shows the queue blocker. **Resume
queue** reopens the whole queue. Individually paused jobs stay paused.
Each phase reports its own byte count, including repeated reads for
verification. See [large local ZIP files](archive-operation-queue.md#large-local-zip-files)
for disk requirements.

Per-job Pause/Resume/Stop, bulk controls, priority, reorder and scheduling apply.
Queue pause holds new work; selected-row pause controls cooperatively pause eligible live jobs.
Stop wakes paused workers. The original-to-backup/install-or-restore
transaction is not suspended with the original absent. Verified publication
remains completed when a late Stop or completion observer fails.

History routes archive jobs to archive recovery. A saved creation recipe binds
its original storage, selection and output, and restarts into a fresh private
candidate after review. Passwords must be entered again. Once recorded, the
source manifest digest also detects changed bytes with restored size/time.
An occupied output is reconciled only by a complete matching hash/length check.
In-session stopped workspace drafts remain available for reviewed retry;
arbitrary draft reconstruction after process exit is not implemented. Existing
archive publication recovery still owns any recorded candidate and backup.

See [archive operation queue](archive-operation-queue.md) for the implementation
and exact acceptance evidence.

## Admission and path reservations

The journal admits one owner for each stable job ID before any asynchronous
job mutation. Ownership remains live through execution and completion
persistence. A second recovery, history removal or backup restore cannot take
over that job during admission or finalization.

Cloud operations capture the provider, account, bucket, namespace and root
when the backend is created. The queue checks both endpoints before admission.
If a client switches accounts while a job waits, the job fails on execution
and its saved plan keeps the original account references. Uploads recheck the
destination after journal writes, before sending even an empty file.

Each copy/move job declares reservations before execution:

| Resource | Copy | Move |
| --- | --- | --- |
| Selected source paths | Shared read | Exclusive write |
| Planned outputs | Exclusive write | Exclusive write |
| Destination directory | Exclusive except for eligible fixed names | Exclusive write |
| Saved staging and backup locations used by recovery | Covered by destination reservations | Covered by destination reservations |

Claims use the backend/account identity and its normalized collision path
segments. Parent/child paths overlap; similarly named siblings do not. Read
claims can coexist. Write/write and read/write overlap waits. Separate jobs
can share an existing directory when copying new, distinct, fixed-name files
with **Skip** or **Ask** on a destination supporting concurrent writes.
Moves, plans creating folders and policies that generate names reserve the
directory from the outset.

If a target appears after review, a recoverable foreground **Ask** job
reserves the directory before offering new names. If another job holds a
conflicting reservation, the affected job waits for a decision in history.
Native drops use temporary access and must resolve conflicts in the current
session. For uploads to another storage account, each new name chosen during
the operation is reserved individually. **Keep both** skips occupied names,
including those held by unfinished jobs. A manual rename to an occupied name
fails before either file changes.

Claims are indexed by storage namespace and path segments. Large flat selections
do not compare every selected file with every file in another job, and changing
priority or start time reuses the existing index.

Both source and destination identities participate in configured provider
capacity and rate limits. Existing single-provider scheduler callers remain
compatible. Provider pacing waits outside active slots where possible.

Reservations stay in place until execution **and the asynchronous completion
callback** have settled. Cancelling a running job never releases reservations
while its executor can still mutate storage. Pending cancellation, reordering
and priority changes retain exactly one completion callback. A finalization
callback error is recorded/reported, releases resources, and never causes
execution replay.

These are in-process queue reservations, not filesystem locks or distributed
transactions. Other applications, independently configured aliases for the
same remote storage, and other CrispCloud processes can still change files.
Existing execution-time source and destination checks remain necessary.
Editor and sync paths share these reservations only when they declare the
same claims.

## Progress that reflects current work

The queue summary groups underlying tasks by operation ID and separates
running, queued, scheduled, paused and attention states. Completed historical
bytes do not inflate the progress of current work. Only running, unpaused jobs
contribute to the displayed throughput. Unknown byte totals stay indeterminate.

Per-batch counters distinguish successfully copied/moved items from processed
items. Skipped and filtered rows are processed, but are not reported as copies.
Pause/resume and a restarted stream reset the speed-sampling window, preventing
negative throughput and stale estimates. Displayed bytes describe logical
transfer progress; they are not a measurement of all network traffic, including
verification, metadata and server-side work.

## Recovery and move safety

The existing journal is the authoritative record. It persists the complete
reviewed plan before storage mutation and checkpoints individual entries.
Recovery validates captured storage identity, source changes, existing outputs,
partial copies and committed destinations before choosing remaining actions.

The journal validates changes before appending them. Replay publishes jobs
only after checking the entire log. On native storage, a malformed final JSON
record without a line ending can indicate an interrupted write. Recovery saves
the original bytes in `journal.jsonl.previous` before installing the verified
prefix. It keeps a valid final record even if the line ending is missing.
Complete records with a checksum error, sequence gap or unsupported version
block recovery and leave the log intact. IndexedDB records are transactional,
so replay never trims a malformed browser record.

Each native background run keeps a private journal and holds an OS lease until
its writes finish. On import, CrispCloud checks any previously saved rows against
the stopped run before appending the remaining rows. A mismatch stops the import
and preserves both copies. The import receipt survives compaction and dismissal.

Before repairing a torn background checkpoint, CrispCloud creates
`needs-review.txt` in the run directory. The marker keeps the original log
available across failed imports and subsequent retries. Cleanup removes only
the known journal files and lease from a successfully imported run. If it finds
unexpected files, it leaves the directory intact and reports the path.

The browser journal uses IndexedDB. Each append writes one event and advances
a generation counter in the same transaction. The first open imports the
previous preferences log and removes it only after the commit. Unreadable
legacy data stops the initial migration and remains available for repair.
After migration the browser reads history directly from IndexedDB even if
obsolete preferences are unreadable. Compaction
retains a generation marker even for empty history. A tab with an outdated
generation must reload before writing, which prevents it from overwriting
newer history. This does not coordinate remote operations between tabs.

Journaled copy/move tasks explicitly disable the scheduler's whole-task retry
loop. Retrying a partially executed destructive plan without reconciliation
could repeat publication or source deletion. Request-level adapter behavior and
the existing bounded retries for ordinary transfer tasks are separate concerns.

Keep the existing staged publication, requested verification, metadata handling,
source revalidation and empty-directory cleanup. When a move has copied content
but still needs metadata or source cleanup, review uses that checkpoint rather
than blindly copying everything again. Content verification remains an explicit
operation option; a size check is not presented as a cryptographic verification.

Restoring a saved backup requires running transfers to finish first. Restoration
holds new queue dispatch until verification, rename and completion persistence
settle, then restores the user's dispatch policy.
Queued and scheduled plans can remain in the queue during restoration.

## Reference feature mapping

The comparison is based on the official documentation accessed on 2026-11-06.

| Requirement | rclone / Robocopy reference | CrispCloud behavior |
| --- | --- | --- |
| Preview | `--dry-run`; `/L` | Existing reviewed path and conflict plan |
| Bounded concurrency | `--transfers`, `--checkers`; `/MT` | Shared task budget, endpoint accounting, path-aware admission |
| Start control | Bandwidth timetables; `/RH`, `/PF` | Earliest start, independent queue pause, individual pause |
| Retry | CLI retries and low-level retries; `/R`, `/W` | Bounded ordinary task retries; reviewed recovery for partial copy/move jobs |
| Selection | Include/exclude, age and size; `/XF`, `/XD`, `/MIN`, `/MAX` | Existing file/directory filters and shared search criteria |
| Existing destinations | `--update`, `--ignore-existing`, `--immutable`; `/XO`, `/XN` | Existing ask, skip, replace, conditional replace, keep-both, append and verified-prefix resume policies |
| Metadata | `--metadata`; `/COPY`, `/DCOPY`, `/SEC` | Existing backend-capability-controlled preservation options |
| Verification | `check`, `--download`, available hashes | Existing explicit content verification and recovery evidence |
| Efficient transfer | Server-side copy/move; restartable `/Z` | Existing native/server-side operations, clones, provider multipart and verified-prefix recovery where supported |
| History | RC job status/stats and logs; `/LOG`, `/UNILOG` | App-owned journal, per-entry results, history and reviewed recovery |
| Destination purge | `sync`; `/MIR`, `/PURGE` | Outside ordinary copy/move queue semantics; never inferred from a copy request |

Important differences from blindly exposing command-line flags:

- rclone RC job IDs are scoped to a process execution, finished jobs expire,
  and the transferred-item statistics are bounded. They cannot replace a
  durable app journal. An external rclone adapter would need versioned identity
  and reconciliation, not polling alone. [Remote Control API][rclone-rc]
- rclone's checksum comparison may fall back to size when a usable checksum
  is absent. Backend capability and actual verification evidence determine
  what the UI can promise. [Global flags][rclone-flags]
- Robocopy defaults to a very large retry count; its return codes below 8 do
  not mean copy failure. A future Windows execution adapter would need explicit
  retry settings and status decoding. `/MOV` and `/MOVE` would bypass an
  application-controlled verification-before-deletion gate. [Robocopy][robocopy]
- Queue restart recovery is different from resuming the current file at an
  arbitrary byte. Capability checks remain necessary for provider resumable
  uploads, range reads, server-side operations and metadata.

## Validation

Focused deterministic regressions cover dispatch pause and its persistence,
scheduled wake/reschedule/cancel, resource hierarchy and endpoint boundaries,
asynchronous finalization, duplicate recovery admission, operation-level
summaries, skipped-item counts, throughput resets, schedule journal replay and
compaction, responsive filters/selection and deferred conflict review.

Run the focused suite with the pinned SDK:

```sh
flutter test test/transfer_job_scheduler_test.dart \
  test/transfer_job_management_test.dart test/transfer_job_schedule_test.dart \
  test/transfer_queue_controls_test.dart test/transfer_queue_reorder_test.dart \
  test/transfer_queue_test.dart test/transfer_recovery_test.dart \
  test/operation_progress_test.dart test/widget/operations_panel_test.dart \
  test/widget/file_operation_dialog_test.dart \
  test/widget/transfer_history_dialog_test.dart test/commander_strings_test.dart \
  test/file_operation_phase_guard_test.dart test/file_operation_service_test.dart \
  test/file_operation_backend_test.dart test/file_operation_metadata_test.dart \
  test/cloud_transfer_identity_test.dart test/multi_cloud_transfer_regression_test.dart \
  test/ftp_resume_test.dart test/transfer_journal_integrity_test.dart \
  test/transfer_stream_control_test.dart test/background_transfer_journal_test.dart \
  test/background_sync_journal_test.dart test/transfer_journal_storage_io_test.dart
```

Provider-specific resumability, native Windows/macOS metadata, disk-full behavior
and mobile background lifecycle continue to require their existing platform and
live-provider tests. The deterministic queue suite does not establish those
external guarantees.

[rclone-rc]: https://rclone.org/rc/
[rclone-flags]: https://rclone.org/flags/
[robocopy]: https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/robocopy
