# Provider acceptance

## Local checks

Run `python3 tool/run_provider_acceptance.py` from the repository root with
Flutter and rclone on PATH. CI uses rclone 1.72.0. All credentials, ports and
data are temporary. The runner ignores inherited `CC_ACCEPTANCE_*` settings.

- Two authenticated WebDAV servers use the Nextcloud DAV path layout.
- An in-process S3 mock handles prefixes and multipart writes for the queue
  tests. These cover recursive transfers, interruption, recovery, account
  changes and a copy from S3 to WebDAV.
- A separate authenticated rclone S3 server accepts presigned GET and PUT
  requests from a plain HTTP client. The tests verify the bytes and the listed
  name, including a literal `%2F`, and check that unsigned reads are rejected.
  A signed listing test traverses two levels with spaces, a plus sign,
  accented text and a literal `%2F` in the folder name. It verifies the
  returned paths and downloads the nested file.

Run `python3 tool/run_provider_acceptance.py --parallel-uploads` for the
twelve upload checks alone. Use `--parallel-downloads` for the two download
checks, or pass both flags to run all fourteen. Each download check holds
three real response streams at their local staging files and verifies all
four files after releasing the streams. One check reserves disk space first.
Windows packaging and the standalone
[Windows live tests](../.github/workflows/windows-live.yml) workflow both
run these checks. A missing, skipped or duplicate case fails the job.
The job summary lists each verified case.

On Windows a separate native test passes an OLE file list to the drop
receiver. It checks long paths and Unicode names, and requires rejection
of the entire selection if a path has invalid UTF-16.

A loopback HTTP probe holds the first chunk of each staged upload until the
expected number of streams are sending data. Each case uses files larger
than 1 MiB, downloads and compares every file, and checks for leftover
staging files. Native drops use the review dialog's read-only guard.

The first four checks require three concurrent streams for four files. They
cover a pane selection, a native drop, raising the limit from one to three
during an upload, and four separate drops into the same folder. The separate
drops must complete as four jobs without prompts under the default **Ask**
policy. The fifth drops four folders containing identically named files
and checks that three uploads overlap without mixing their contents.
The sixth drops the same four folders together and requires three concurrent
uploads within that single job. The seventh merges four existing folders,
checks for three concurrent uploads and verifies that the original files
remain intact. The eighth check starts two batches of three files with two slots.
It raises the limit to four while both uploads are streaming and requires
two concurrent streams per batch. The ninth uploads five selected files
with **Skip** enabled. The second and fourth names already exist. The test
requires three overlapping uploads and verifies both original files.
The tenth uses **Keep both** with four occupied names. Another writer takes
the last numbered name after preview. Three streams must overlap, and
the download checks cover all four originals, the late file and all copies.
The eleventh uploads four files to a destination two levels below the
fixture root. Neither directory exists at preview. The check requires three
simultaneous uploads and verifies the resulting directory tree and contents.
The twelfth requires three overlapping uploads with a shared 4 MiB/s client
streaming limit. It checks the minimum duration for the combined payload.
Manual clock tests verify the byte budget independently of network delays.

The local suite runs 21 checks. Twelve hosted scenarios report as skipped.
The ordinary Flutter test suite also runs offline adapter tests that check
upload headers, pagination, account probes, token refresh and error handling.

## Remote transfer checks

For remote acceptance, use dedicated test accounts and a disposable S3 bucket.
An empty configuration, partial required credentials, or a secondary account
without a primary account fails the run before any fixture is created.
Omit all variables for an unused provider. Export only the providers you intend to exercise. Supply credentials through the process environment and use HTTPS for hosted endpoints. The adapters use in-memory credential stores for the test session.

| Provider | Required variables | Optional variables |
| --- | --- | --- |
| Nextcloud | `CC_ACCEPTANCE_NEXTCLOUD_URL`, `CC_ACCEPTANCE_NEXTCLOUD_USER`, `CC_ACCEPTANCE_NEXTCLOUD_PASSWORD` | Use an app password if needed. |
| S3 | `CC_ACCEPTANCE_S3_URL`, `CC_ACCEPTANCE_S3_BUCKET`, `CC_ACCEPTANCE_S3_KEY`, `CC_ACCEPTANCE_S3_SECRET` | `CC_ACCEPTANCE_S3_REGION` defaults to `us-east-1`. The endpoint URL has no bucket or trailing slash. |
| Google Drive | `CC_ACCEPTANCE_GDRIVE_CLIENT_ID`, `CC_ACCEPTANCE_GDRIVE_REFRESH_TOKEN`, `CC_ACCEPTANCE_GDRIVE_EMAIL` | `CC_ACCEPTANCE_GDRIVE_CLIENT_SECRET` for OAuth clients that require it. Use a refresh token with read and write Drive access. The suite verifies the token’s account against the supplied email before creating any files. |
| Internxt | `CC_ACCEPTANCE_INTERNXT_EMAIL`, `CC_ACCEPTANCE_INTERNXT_PASSWORD` | Use a disposable account that can sign in without an interactive second factor. |

For a different-account recovery check, provide a second account using the same suffixes with the prefixes `CC_ACCEPTANCE_NEXTCLOUD_SECOND_`, `CC_ACCEPTANCE_S3_SECOND_`, `CC_ACCEPTANCE_GDRIVE_SECOND_`, or `CC_ACCEPTANCE_INTERNXT_SECOND_`. Use a second bucket or account for S3.

```sh
CC_ACCEPTANCE_MODE=remote flutter test --no-pub -j 1 --tags live --run-skipped \
  -r expanded test/provider_acceptance_live_test.dart
```

Each configured provider receives a recursive transfer with byte comparisons and an empty-directory check. The queue handles uploads and downloads. For S3 endpoints without exact conditional copy and deletion, the suite verifies queue publication refusal, seeds the unique fixture through the adapter’s multipart upload, and then exercises queue downloads. Configured provider pairs also get a recursive copy through both production adapters, with S3 used as the source when present. The interruption case starts streaming file data, drops journal writes before the stop can be recorded, then reopens the durable journal in a fresh queue and explicitly resumes against a newly connected adapter. With a second account configured, the same saved job must reject recovery against that connection before resuming against the original account.

Every case creates a new UUID-named remote directory or S3 prefix. Fixture teardown deletes only that subtree and checks its removal from the active listing. Provider trash and S3 version history can retain fixture data under their normal retention policies. If an S3 upload fails before completion, an incomplete multipart upload can also remain. Use a disposable bucket with an incomplete-multipart-upload expiration policy. Remote failure output identifies the provider or cleanup stage, includes the generated fixture path for cleanup failures, and suppresses raw provider error bodies. Google Drive credentials remain usable for subsequent runs.

## Remote provider features

Use a dedicated account for each selected provider. Run this file separately
from the transfer checks. It rejects missing or partial account settings before
creating objects. Cases without the relevant provider or optional fixture skip
even under `--run-skipped`.

```sh
CC_ACCEPTANCE_MODE=remote flutter test --no-pub -j 1 --tags live --run-skipped \
  -r expanded test/provider_enhancements_live_test.dart
```

Prefix each variable below with the string in the first column.

| Prefix | Required settings | Optional settings |
| --- | --- | --- |
| `CC_ACCEPTANCE_S3_` | `URL`, `BUCKET`, `KEY`, `SECRET` | `REGION`, `METADATA=1` |
| `CC_ACCEPTANCE_GDRIVE_` | `CLIENT_ID`, `REFRESH_TOKEN`, `EMAIL` | `CLIENT_SECRET`, `SHARED_DRIVE_ID`, `SHARED_ROOT_FILE_ID` |
| `CC_ACCEPTANCE_ONEDRIVE_` | `CLIENT_ID`, `REFRESH_TOKEN`, `EMAIL` | `CLIENT_SECRET` |
| `CC_ACCEPTANCE_DROPBOX_` | `APP_KEY`, `REFRESH_TOKEN`, `ACCOUNT_ID`, `DISPOSABLE=1`, plus `HASH_FILE` or `SHARED_FOLDER_ID` | `APP_SECRET`, `MOUNT_FIXTURE=1` |

- **S3** uses a private disposable bucket with listing, upload, read and delete
  access. Each test deletes its own generated object. Enable `METADATA=1` only
  for a bucket supporting SSE-S3 and STANDARD_IA. Storage and retrieval fees
  may apply, even when a test object is promptly deleted.
- **Google Drive** verifies the token's email before creating and starring
  temporary files in My Drive. It trashes the generated folders. Shared-drive
  checks are read-only and use the ID of a known file directly in the specified
  drive root.
- **OneDrive** checks the account's email or user principal name. Use a
  delegated Graph refresh token for a small test drive with read and write
  access. The suite enumerates the drive, creates temporary folders and
  files, checks incremental changes and deletions, and removes its folders.
- **Dropbox** checks the token's account ID. Use a Full Dropbox test app.
  `HASH_FILE` is an absolute path to a nonempty test file up to 16 MiB.
  `SHARED_FOLDER_ID` enables a read-only metadata check. Mount testing
  additionally requires `MOUNT_FIXTURE=1`, permission to manage sharing,
  exclusive use of the test account and a dedicated unmounted share named
  `crispcloud-acceptance-*`. The test unmounts that share and checks the result.
