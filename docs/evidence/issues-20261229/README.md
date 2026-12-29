# CrispCloud issue review, 29 December 2026

This review covers all 18 GitHub issues and 30 comments available at review
time. GitHub has eight open issues and ten closed issues. The review compares
main at `549caec4`, the Windows integration branch at `51f9722b` and the local
working tree. Local changes below have not shipped. No issue state was changed.

## Open reports

| Issue | Finding | What would resolve the remaining question |
| --- | --- | --- |
| [#1 Authentication][1] | The reporter confirmed Nextcloud, Google, WebDAV, SFTP, Internxt and S3 in 1.3.13. OneDrive still requires an application ID in the connection dialog. | Verify onboarding with a Microsoft account that cannot register an application. Track client registration separately from the browser login UI. |
| [#2 Fuse-T][2] | The previous [mount checks](../open-issues-20261119/README.md) covered the socket path and Fuse-T SMB. The reporter used Google Drive. | Retest the Google Drive mount with explicit Fuse-T selection in a GitHub build. TestFlight excludes this backend. |
| [#96 Nextcloud][96] | One account worked with browser login. A second installation returned HTTP 404 at login startup. A new local regression test reproduced the error on a server with only the shorter login route. | Check the affected institution’s installation URL and support for Login Flow v2. The loopback server tests one possible explanation. |
| [#272 Drive to Internxt][272] | The reporter confirmed cross-cloud copying in 1.3.9. [Drive name mapping](../open-issues-20261119/README.md) handles separators and native document exports. The remaining complaint concerns finding the right command. | Test the local quick copy dialog with a mixed folder, a name collision and exported documents. |
| [#305 SFTP starting folder][305] | Local changes add server home, account-specific last folder and explicit path options. | Exercise reconnect against two real SFTP accounts with distinct home folders and a deleted last folder. |
| [#306 Editor menu][306] | The local context menu puts built-in editing first and groups alternatives under Edit with. | Check the released menu and F4 together, including an explicit external-editor preference. |
| [#307 Multiple editors][307] | The reporter needs to return to the file panes while edits remain open. No multi-document workspace was found in the built-in text editor. | Keep independent drafts per account and file, preserve cursor and undo history, and test conflicts and closing with unsaved edits. |
| [#308 Cloud CLI][308] | The standalone CLI lacks Google Drive and OneDrive. Installing the CLI as described in #99 does not add either provider. | Add browser authorization and test listing, transfers, token refresh and sign-out for each provider with disposable accounts. |

## Closed reports

| Issue | Evidence and remaining limits |
| --- | --- |
| [#3 macOS startup][3] | Maintainer reported a native crypto regression check after removing the macOS libcrypto load. No new signed app launch in this review. |
| [#4 Language fallback][4] | Reporter confirmed the fix on macOS and web. See `test/locale_fallback_test.dart`. |
| [#44 S3-compatible storage][44] | The original connection error improved. The last comment reports a separate nested-list signature failure. A local fixture cannot certify iDrive e2. Keep nested paths in endpoint acceptance. |
| [#46 SFTP port][46] | Reporter confirmed the non-default port worked in 1.2.8. |
| [#48 Google Drive][48] | Reporter confirmed desktop sign-in worked in 1.2.8. No hosted account was used here. |
| [#98 Two cloud panes][98] | [Connection retention](../../cloud-issues-96-98-verification.md) keeps the first client alive. See `test/cloud_connection_retention_test.dart`. |
| [#99 CLI distribution][99] | The separate CLI bundle includes both command names. See [installation](../../../cli/README.md). |
| [#273 Metadata][273] | [Optional sidecars](../../metadata-sidecars.md) store metadata unsupported by providers. Restoration is explicit. |
| [#294 SFTP links][294] | The service has symlink and backend tests. Confirmation on the original SFTP host remains separate. |
| [#295 Workspace regressions][295] | The named cases are in `commander_file_list_test.dart` and `widget/file_operation_dialog_test.dart`. They cover a newly opened local tab and saved-list identity after a move. |

## Local verification

The first run passed 367 cases including both tests in #295. Eight SFTP
tests skipped for a missing fixture setting. Seven native mount cases failed
because the default Mac configuration excludes FUSE. The following results
include reruns and overlapping coverage, so counts should not be added.

- With the local Paramiko fixture, 11 SFTP link and subsystem tests passed.
- The revised mount suite passed 67 tests with native FUSE enabled. With
  native FUSE disabled, 60 passed and seven native-only scenarios skipped.
  These tests use probes and helper fixtures. They do not mount Google Drive.
- All 24 local provider scenarios passed, including signed nested S3 listings
  for #44. Twelve hosted or capability-specific tests skipped.
- The additional adapter and workspace suite passed 73 tests. The native
  FFI capability case and the opt-in connection dialog suite skipped.
- The CLI installer test and 34 nightly publication tests passed.
  See the [nightly and sibling review](nightly.md) for the observed release.

## Reproducing the login check

Run `flutter test --no-pub test/nextcloud_login_flow_test.dart test/nextcloud_login_loopback_test.dart`.
The local HTTP fixture returns 404 for the first start request, accepts the
second under the same installation, and returns a synthetic approval. No
hosted login is required. The unit tests cover server errors, rejected
credentials, throttling, cross-origin poll URLs and pending approval.

[1]: https://github.com/CrispStrobe/CrispCloud/issues/1
[2]: https://github.com/CrispStrobe/CrispCloud/issues/2
[3]: https://github.com/CrispStrobe/CrispCloud/issues/3
[4]: https://github.com/CrispStrobe/CrispCloud/issues/4
[44]: https://github.com/CrispStrobe/CrispCloud/issues/44
[46]: https://github.com/CrispStrobe/CrispCloud/issues/46
[48]: https://github.com/CrispStrobe/CrispCloud/issues/48
[96]: https://github.com/CrispStrobe/CrispCloud/issues/96
[98]: https://github.com/CrispStrobe/CrispCloud/issues/98
[99]: https://github.com/CrispStrobe/CrispCloud/issues/99
[272]: https://github.com/CrispStrobe/CrispCloud/issues/272
[273]: https://github.com/CrispStrobe/CrispCloud/issues/273
[294]: https://github.com/CrispStrobe/CrispCloud/issues/294
[295]: https://github.com/CrispStrobe/CrispCloud/issues/295
[305]: https://github.com/CrispStrobe/CrispCloud/issues/305
[306]: https://github.com/CrispStrobe/CrispCloud/issues/306
[307]: https://github.com/CrispStrobe/CrispCloud/issues/307
[308]: https://github.com/CrispStrobe/CrispCloud/issues/308
