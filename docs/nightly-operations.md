# Nightly builds and recovery

All schedules use UTC. Scheduled workflows run from the default branch. A
change on an integration branch needs to reach main before its schedule runs.

## Updating dependencies

At 05:15, [Refresh sibling repositories](../.github/workflows/sibling-refresh.yml)
checks each source independently. A failed component leaves other checks
running. The updater compares Git ancestry before preparing a change. A commit
already ahead of upstream retains its features. Divergence requires review.
An unchanged Git pin never proves a separately vendored archive is current.

For this checkpoint, the CrispOffice source is
`300b9577322be8593208eac6dce2bde45f568d20`. Its previous integration pin was
`e38b91a5e7f12456e02feacf2feb80863e0cffd5`. The update retained 14 host patch
records, including the watermark regression in `office_features_test.dart`.
The engine, editor and host resolve the source in the
[Office manifest](../tool/office_fidelity_manifest.json).
The standalone parser has a separate source boundary.

The Internxt Dart pin `5b4d47e258f8847458926416869ab63bd7b39a8c` was six
commits ahead of main at review time. The Rust cloud pin
`c9feb6d22722bb0796987e07c705893ef0e514af` was three ahead. Moving the Rust
pin to main would remove a required folder-move API.

The preparation job has read access. A separate publisher validates the
patch against the original base and the approved component paths. With a
dedicated `SIBLING_UPDATE_TOKEN` scoped to repository contents and pull
requests, it can open an update PR. Without the token it pushes a review
branch and prints a comparison link. Open that comparison to review and
create the PR. GitHub's built-in token may suppress downstream workflows.
Keep the ordinary PR checks enabled. Review changes to tracked source and
export evidence before merging. The updater cannot approve its own changes.

## Publishing and retrying

[Nightly](../.github/workflows/nightly.yml) checks main at 02:17 and 09:37.
Both checks compare the main SHA with actual release tag targets, source
markers, manifests, binaries and checksum sidecars. Android also requires
certificate evidence. The first run after migration qualifies all six targets.
Old rolling releases remain accessible. Manual dispatch from main uses
the same repair decision unless **Rebuild all** is enabled.

- A failed source check, test gate, Windows qualification or required web
  package blocks a new revision. The prior release stays public. Fix a
  deterministic failure in a reviewed commit. For transient failures use
  **Re-run failed jobs** on the same run to reuse its successful jobs.
- A failed optional target leaves its prior download linked with the actual
  revision. A partial release reports failure so the missing platform stays
  visible. Subsequent checks rebuild only missing targets after a successful
  promotion for the same revision. If the required packages never published,
  a fresh run requalifies all unpublished targets.
- A failed Mac hardware check blocks the two Apple packages. Windows and
  web can still advance. Each successful Windows ZIP is tested after
  extraction on the runner before checksumming.
- Each publish creates a fresh draft, validates staged files, checks main
  again and publishes a unique tag. No earlier release or tag is deleted.
  A late failure may leave a draft or an unindexed snapshot. Inspect the
  failed run and verify the tag and assets before retrying. Unique tags
  provide append-only behavior in this workflow. Repository-enforced
  immutability is a separate GitHub setting.
- The release body links to the latest usable artifact per platform.
  `nightly-manifest.json` records source pins, lockfile hashes, job results,
  artifact hashes and the run identity. The binaries receive GitHub build
  provenance attestations. Verify a downloaded ZIP with
  `gh attestation verify crispcloud-nightly-windows-x64.zip --repo CrispStrobe/CrispCloud`
  and compare its SHA-256 with the published sidecar.

The [health workflow](../.github/workflows/nightly-health.yml) checks at
14:49 for a main-branch decision within 30 hours and missing packages.
A failure appears in the Actions summary. Check whether main changed after
the last build before treating a pending package as broken. Configure GitHub
Actions failure notifications for the maintainers who handle releases.
An external monitor is necessary to detect a total GitHub scheduling outage.

## Apple distribution

Run [Promote to TestFlight](../.github/workflows/testflight-promotion.yml)
from main and select one platform. Verify the marketing and build numbers are
available in App Store Connect. The `testflight` environment restricts this
entry point to main and requires approval. The selected workflow verifies
the source, builds and signs from the approved SHA, checks the artifact
and runs the existing export and group safeguards before uploading.
It targets the reviewed internal group and submits for external beta review.
Apple controls processing time and external review. Neither nightly success
nor a workflow dispatch alone confirms tester availability.
