# Nightly build and sibling review, 29 December 2026

This review records the baseline before the nightly workflow changes. See [development notes](../../releases/unreleased.md) for the new behavior.

## What the published release contains

The [nightly release](https://github.com/CrispStrobe/CrispCloud/releases/tag/nightly)
published at 2026-12-28 12:33 UTC pointed to
`549caec462d2d0261c2d2c929c2102b86340858a`, the same commit as main at review
time. Windows, Linux, Android and web downloads were listed. The release
notes reported missing macOS and unsigned iOS packages. The release listing
does not establish why they were absent. This review used Git refs, source
and release metadata. It did not inspect Actions job or status endpoints.

The [workflow](../../../.github/workflows/nightly.yml) runs at 02:00 UTC
or by manual dispatch on main. Both use the same guard. Applying
[should_build](../../../tool/nightly_release.py) to the observed tag and
release returned `False`. That means no repair on the same input even
after manual dispatch. The Windows transfer branch at `51f9722b` and
local working changes are outside that source revision.

## Which revisions are built

The workflow checks out a specific CrispCloud revision, resolves the root
lockfile and uses local package copies. Resolving development dependencies
inside Office packages does not update their source. A sibling change by
itself neither refreshes the pin nor schedules a new build.

| Source | CrispCloud input | Remote observed |
| --- | --- | --- |
| CrispOffice | `e38b91a5e7f12456e02feacf2feb80863e0cffd5` | `300b9577322be8593208eac6dce2bde45f568d20` |
| Internxt Dart | `5b4d47e258f8847458926416869ab63bd7b39a8c` | `4d08a50283ed381c713aa24fa0236bab61ef76bc` |
| Rust cloud package | `c9feb6d22722bb0796987e07c705893ef0e514af` | `dc357e0c04b26959c5996cf655656283e1df308a` |
| Legacy document parser | `c4113363c0a37c168aabc23155eec0af8cf2e04e` | Matches default branch |
| Crisperbooks | `f2521b05b53e0b6581f550ab67cd4761fb6543be` | Matches default branch |
| libdbm | `1d2b0a9e25e0890fc113dd6f533309275dc66830` | Matches default branch |
| MadEdit2 hex component | `912b1f7527e5f48793a8e0834cc7c7ab8dbb7f5f` | Matches review branch. Default branch differs. |

These comparisons cover selected sources. Filen uses a published archive
with local changes. Comparing its Git default branch alone cannot establish
equivalence. The repository also contains supporting tools and reference
material such as crisp-docx oracles. No claim is made that every sibling
is a binary dependency or that every target enables every component.

The [Office manifest](../../../tool/office_fidelity_manifest.json) records
the integrated revision and 14 local patch bases. The standalone checkout
was at `6433c79a5b5357a39d1151dab858346316152061`, 340 commits behind
its refreshed remote. The integrated Office pin is 119 commits behind.
The diff spans 290 files in the four Office package directories.
The [sync tool](../../../tool/sync_office_fidelity.py) stopped in dry-run
mode on `packages/quds_office_engine/test/office_features_test.dart`.
A temporary three-way merge preserved the local watermark test without a
text conflict. Compilation and fidelity tests on the merged sources remain
necessary. No new binary was produced.

## Failure behavior and recommended changes

| Event | Current outcome | Recommended policy |
| --- | --- | --- |
| Sibling breaks upstream | No automatic import. Breakage can stay undiscovered. | Run a separate scheduled and manually triggered update workflow. Capture each upstream SHA once. Open a focused update PR with the lockfile, manifests, local patch review and targeted tests. Keep the last working pin until it passes. |
| Main analysis or deterministic tests fail | Platform builds and publication are blocked. | Preserve this gate. Also require Office fidelity and Windows package smoke checks for dependency updates. |
| Web fails or its artifact fails validation | No new nightly. | Preserve the previous working downloads. Report the failing stage. |
| Windows, Linux or Android fails | A partial nightly can still replace the previous one. The run can be red. | Require Windows for promotion. Retry only failed targets from the same commit and dependency set. |
| macOS or iOS fails | Both jobs tolerate errors. Missing assets are reported but may never be retried. | Track each target explicitly, retry bounded transient failures, and alert on stale or missing targets. |
| Independent macOS hardware test fails | It is outside the publication dependencies. | Make its result an explicit release policy decision. |
| Publishing fails | Staging and checksums protect early failures. The old release is deleted before the replacement draft becomes public, so later failures can leave a gap. | Publish a unique, verified release for each build. Update a separate download index only after successful validation. Retain the previous index and known-good assets. |

Use an off-hour minute for scheduled builds. GitHub documents possible
[delays and dropped scheduled jobs](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule).
Record last successful publication per platform and alert when a scheduled
run never arrives. Pin third-party actions to [full commit SHAs](https://docs.github.com/en/actions/reference/security/secure-use).
Attach [artifact attestations](https://docs.github.com/en/actions/concepts/security/artifact-attestations)
and a machine-readable list of component revisions, checksums and test
results. Use [immutable releases](https://docs.github.com/en/code-security/concepts/supply-chain-security/immutable-releases)
only with unique tags. A rolling tag cannot also be immutable.
