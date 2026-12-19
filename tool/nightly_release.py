#!/usr/bin/env python3
"""Guard and publish changed-only rolling CrispCloud nightlies.

Only the `nightly` release/tag is replaced. A private draft stages the current
run's verified assets before the old release is removed. No platform's stale
assets are carried over, and incomplete uploads never mark a commit published.
"""

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import uuid
from dataclasses import dataclass
from pathlib import Path

from release_publication import release_info


NIGHTLY = "nightly"
SHA_RE = re.compile(r"[0-9a-f]{40}")
RELEASE_MARKER = "<!-- nightly-build-sha: {} -->"
PLATFORMS = {
    "web": "crispcloud-nightly-web.tar.gz",
    "linux-x64": "crispcloud-nightly-linux-x64.tar.gz",
    "windows-x64": "crispcloud-nightly-windows-x64.zip",
    "macos": "crispcloud-nightly-macos.zip",
    "android": "crispcloud-nightly-android.apk",
    "ios-nosign": "crispcloud-nightly-ios-nosign.zip",
}
MACOS_DMG = "crispcloud-nightly-macos.dmg"
ANDROID_CERT = "crispcloud-nightly-android-signing-cert.sha256.txt"
ANDROID_CERT_PIN = Path(__file__).resolve().parents[1] / "android/release-signing-cert.sha256"
LEGACY_SOURCE_RE = re.compile(r"^Commit: `([a-f0-9]{7,40})` on `main`$", re.M)


class NightlyError(RuntimeError):
    pass


def run(*args, check=True, input_text=None):
    result = subprocess.run(
        args, text=True, capture_output=True, input=input_text, check=False
    )
    if check and result.returncode:
        raise NightlyError(f"{args[0]} {args[1]} failed: {result.stderr.strip()}")
    return result


def validate_sha(sha):
    if not SHA_RE.fullmatch(sha):
        raise NightlyError("Expected an exact 40-character lowercase commit SHA")
    return sha


def verify_checkout(sha):
    actual = run("git", "rev-parse", "HEAD").stdout.strip()
    if actual != sha:
        raise NightlyError(f"Checkout {actual} does not match scheduled source {sha}")


def gh_api(endpoint, *, method="GET", data=None, allow_missing=False):
    args = ["gh", "api", "--include", "--method", method, endpoint]
    if data is not None:
        args.extend(["--input", "-"])
    result = run(*args, check=False, input_text=json.dumps(data) if data is not None else None)
    headers, _, body = result.stdout.partition("\n\n")
    match = re.match(r"HTTP/\S+ (\d{3})(?:\s|$)", headers)
    status = int(match.group(1)) if match else None
    if allow_missing and status == 404:
        return None
    if result.returncode or status is None or not 200 <= status < 300:
        raise NightlyError(f"GitHub API {method} {endpoint} failed (HTTP {status}): {result.stderr.strip()}")
    if status == 204:
        return None
    try:
        return json.loads(body)
    except json.JSONDecodeError as exc:
        raise NightlyError(f"GitHub API returned invalid JSON for {endpoint}") from exc


@dataclass(frozen=True)
class TagState:
    # The unpeeled object id is required for a compare-and-swap git push.
    oid: str
    commit: str


def tag_state(tag=NIGHTLY):
    ref = f"refs/tags/{tag}"
    result = run("git", "ls-remote", "--tags", "origin", ref, ref + "^{}")
    refs = {}
    for line in result.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) != 2 or fields[1] not in (ref, ref + "^{}") or fields[1] in refs:
            raise NightlyError(f"Unexpected remote response for {ref}")
        sha, name = fields
        refs[name] = validate_sha(sha)
    if ref not in refs:
        if refs:
            raise NightlyError(f"Peeled remote tag without {ref}")
        return None
    return TagState(refs[ref], refs.get(ref + "^{}", refs[ref]))


def release_path(repository, release_id):
    return f"repos/{repository}/releases/{release_id}"


def nightly_release(repository):
    # Use the same authenticated draft lookup as the stable release publisher:
    # a by-tag 404 can hide an existing draft, and auth/transport failures must
    # not be mistaken for an absent release.
    try:
        release = release_info(repository, NIGHTLY)
    except (RuntimeError, ValueError) as exc:
        raise NightlyError(str(exc)) from exc
    if release is not None:
        if not isinstance(release, dict) or release.get("tag_name") != NIGHTLY:
            raise NightlyError("Unexpected release tag in GitHub API response")
        if release.get("prerelease") is not True:
            raise NightlyError("Refusing to overwrite an existing non-prerelease named nightly")
    return release


def live_asset(release, name):
    assets = [asset for asset in release.get("assets", []) if asset.get("name") == name]
    return (len(assets) == 1 and assets[0].get("state") == "uploaded"
            and type(assets[0].get("size")) is int and assets[0]["size"] > 0)


def should_build(sha, tag, release):
    if not (tag is not None and tag.commit == sha and release is not None
            and release.get("draft") is False and release.get("prerelease") is True
            and live_asset(release, PLATFORMS["web"])):
        return True
    body = release.get("body") or ""
    if "<!-- nightly-build-sha:" in body:
        # A unique matching marker identifies publications from this uploader.
        # If a required asset was removed after publication or a competing
        # marker is present, schedule a repair build rather than trust it.
        return not (body.count("<!-- nightly-build-sha:") == 1
                    and RELEASE_MARKER.format(sha) in body
                    and live_asset(release, PLATFORMS["web"] + ".sha256"))
    # The old workflow wrote the checkout SHA independently of the Git tag.
    # Leave existing nightlies alone only when that note corroborates the
    # peeled tag. An old tag could already have advanced on a failed publish.
    legacy = LEGACY_SOURCE_RE.findall(body)
    return not (len(legacy) == 1 and sha.startswith(legacy[0]))


def check_changes(repository, sha, output):
    # Read the actual tag, including annotated tag peeling, rather than a
    # release's target_commitish (often simply "main" on GitHub).
    release = nightly_release(repository)
    tag = tag_state()
    change = should_build(sha, tag, release)
    print(f"Nightly source: {sha}; published tag: {tag.commit if tag else 'none'}; build: {change}")
    with Path(output).open("a", encoding="utf-8") as handle:
        handle.write(f"has_changes={str(change).lower()}\nsha={sha}\n")
    return change


def read_regular_file(path, *, max_size=None):
    if path.is_symlink() or not path.is_file() or path.stat().st_size == 0:
        raise NightlyError(f"missing or empty {path.name}")
    if max_size is not None and path.stat().st_size > max_size:
        raise NightlyError(f"oversized {path.name}")
    return path


def file_sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def write_checksums(paths):
    for path in paths:
        asset = read_regular_file(Path(path))
        sidecar = asset.with_name(asset.name + ".sha256")
        if sidecar.is_symlink():
            raise NightlyError(f"refusing symlink checksum {sidecar.name}")
        sidecar.write_text(f"{file_sha256(asset)}  {asset.name}\n", encoding="ascii")
        print(f"Wrote {sidecar}")


def android_cert_pin():
    pin = ANDROID_CERT_PIN.read_text(encoding="utf-8-sig").strip().lower()
    if not re.fullmatch(r"[0-9a-f]{64}", pin):
        raise NightlyError("invalid Android release certificate pin")
    return pin


def expected_file(directory, name, *, max_size=None):
    # upload-artifact can preserve paths relative to a common ancestor. Search
    # only within this platform artifact, rejecting ambiguity and symlinks.
    candidates = list(directory.rglob(name)) if directory.is_dir() else []
    if len(candidates) != 1:
        reason = "missing" if not candidates else "duplicate"
        raise NightlyError(f"{reason} {name}")
    path = candidates[0]
    if any(parent.is_symlink() for parent in path.parents if parent != directory.parent):
        raise NightlyError(f"symlink in path for {name}")
    return read_regular_file(path, max_size=max_size)


def checksum_pair(directory, asset_name):
    asset = expected_file(directory, asset_name)
    checksum = expected_file(directory, asset_name + ".sha256", max_size=4096)
    # Accept both the standard sha256sum format and a raw digest (e.g.
    # Windows Get-FileHash), with or without a UTF-8 BOM.
    try:
        content = checksum.read_text(encoding="utf-8-sig").strip()
    except UnicodeError as exc:
        raise NightlyError(f"invalid encoding in {checksum.name}") from exc
    match = re.fullmatch(r"([0-9a-fA-F]{64})(?:[ \t]+\*?([^\r\n]+))?", content)
    if not match or (match.group(2) is not None and match.group(2) != asset.name):
        raise NightlyError(f"invalid checksum format for {asset.name}")
    if file_sha256(asset) != match.group(1).lower():
        raise NightlyError(f"checksum mismatch for {asset.name}")
    return [asset, checksum]


@dataclass
class Artifacts:
    files: list
    built: list
    unavailable: dict
    warnings: list


def collect_artifacts(root):
    result = Artifacts([], [], {}, [])
    for platform, name in PLATFORMS.items():
        directory = root / f"nightly-{platform}"
        try:
            if directory.is_symlink():
                raise NightlyError("unexpected symlink artifact directory")
            files = checksum_pair(directory, name)
            if platform == "android":
                cert = expected_file(directory, ANDROID_CERT, max_size=4096)
                if cert.read_text(encoding="utf-8-sig").strip().lower() != android_cert_pin():
                    raise NightlyError("Android signing certificate does not match the retained release key")
                files.append(cert)
            elif platform == "macos":
                # Keep the downloadable ZIP if the DMG was unavailable, but
                # never upload an unverified DMG or take it from an old run.
                try:
                    files.extend(checksum_pair(directory, MACOS_DMG))
                except (NightlyError, OSError) as exc:
                    result.warnings.append(f"macOS DMG omitted: {exc}")
            result.files.extend(files)
            result.built.append(platform)
        except (NightlyError, OSError, UnicodeError) as exc:
            result.unavailable[platform] = str(exc)
    # Preserve the workflow's existing guarantee: the Web build is mandatory
    # for publishing a new nightly; other platforms can be reported missing.
    if "web" not in result.built:
        raise NightlyError(f"No usable Web artifact; previous nightly retained: {result.unavailable.get('web')}")
    return result


def release_notes(repository, sha, artifacts, *, completed):
    date = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    lines = [
        f"Automated nightly build from `main` ({date}).",
        f"Source commit: [`{sha}`](https://github.com/{repository}/commit/{sha}).",
        "",
        "### Available platforms",
        *[f"- {platform}" for platform in artifacts.built],
    ]
    if artifacts.unavailable:
        lines += ["", "### Missing or invalid platforms (not included)"]
        lines += [f"- {platform}: {reason}" for platform, reason in artifacts.unavailable.items()]
    if artifacts.warnings:
        lines += ["", "### Additional omitted assets", *[f"- {warning}" for warning in artifacts.warnings]]
    lines += [
        "",
        "All included binaries have matching SHA-256 files. Missing platforms contain no stale assets from a prior build.",
        "",
        f"This rolling prerelease may be unstable. For production use, see the [latest stable release](https://github.com/{repository}/releases/latest).",
    ]
    if completed:
        lines += ["", RELEASE_MARKER.format(sha)]
    return "\n".join(lines) + "\n"


def assert_uploaded(stage, artifacts):
    actual = {asset["name"]: asset for asset in stage.get("assets", [])}
    expected = {path.name: path for path in artifacts.files}
    if (len(actual) != len(stage.get("assets", [])) or len(expected) != len(artifacts.files)
            or set(actual) != set(expected)):
        raise NightlyError("Staged draft assets do not match the current run's verified artifacts")
    for name, path in expected.items():
        asset = actual[name]
        if (asset.get("state") != "uploaded" or type(asset.get("size")) is not int
                or asset["size"] != path.stat().st_size):
            raise NightlyError(f"Staged upload incomplete: {name}")
        # GitHub can report the upload digest; check it when available.
        digest = asset.get("digest")
        if digest and digest.lower() != "sha256:" + file_sha256(path):
            raise NightlyError(f"Staged upload digest mismatch: {name}")


def release_identity(release):
    if release is None:
        return None
    # Ignore counters, but don't discard an older release if its assets or
    # release metadata changed during our staged upload.
    assets = sorted(((asset.get("name"), asset.get("id"), asset.get("size"),
                      asset.get("state"), asset.get("digest"))
                     for asset in release.get("assets", [])), key=lambda a: str(a[0]))
    return (tuple(release.get(k) for k in ("id", "tag_name", "draft", "prerelease", "body")), assets)


def clean_private_draft(repository, stage_id, stage_tag):
    # Never remove a release just because it has a staging-looking name. Only
    # clean the exact draft we created and only while it is still private.
    try:
        failed_stage = gh_api(release_path(repository, stage_id), allow_missing=True)
        if (failed_stage is not None and failed_stage.get("draft") is True
                and failed_stage.get("prerelease") is True
                and failed_stage.get("tag_name") == stage_tag
                and failed_stage.get("id") == stage_id):
            gh_api(release_path(repository, stage_id), method="DELETE")
    except (NightlyError, OSError) as exc:
        print(f"Could not clean failed draft {stage_tag}: {exc}", file=sys.stderr)


def publish(repository, sha, root):
    old = nightly_release(repository)
    old_tag = tag_state()
    if not should_build(sha, old_tag, old):
        print(f"Nightly {sha} is already published; no update needed")
        return
    artifacts = collect_artifacts(root)
    now = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")
    title = f"CrispCloud Nightly ({now})"
    stage_tag = f"nightly-stage-{sha[:12]}-{uuid.uuid4().hex[:12]}"
    stage = gh_api(
        f"repos/{repository}/releases",
        method="POST",
        data={
            "tag_name": stage_tag, "target_commitish": sha, "name": title,
            "draft": True, "prerelease": True, "make_latest": "false",
            "body": release_notes(repository, sha, artifacts, completed=False),
        },
    )
    stage_id = stage["id"]
    print(f"Staging {len(artifacts.files)} assets in private draft release {stage_id}")
    # No public release/tag is changed before all upload and integrity checks.
    try:
        run("gh", "release", "upload", stage_tag, "--repo", repository, *[str(p.resolve()) for p in artifacts.files])
        staged = gh_api(release_path(repository, stage_id))
        if staged.get("draft") is not True or staged.get("tag_name") != stage_tag:
            raise NightlyError("Unexpected staging release state")
        assert_uploaded(staged, artifacts)
    except (NightlyError, OSError):
        # Do not accumulate private drafts for transient upload failures. The
        # old nightly is untouched, and we only clean up our own known draft.
        clean_private_draft(repository, stage_id, stage_tag)
        print("Upload failed; old nightly was not changed.", file=sys.stderr)
        raise

    # Recheck to avoid replacing a newer release during the upload. Workflow
    # concurrency serializes scheduled/manual builds; the git lease also
    # rejects external changes to the rolling tag.
    try:
        current = nightly_release(repository)
        if release_identity(current) != release_identity(old) or tag_state() != old_tag:
            raise NightlyError("Nightly changed during staging; old release retained")
    except (NightlyError, OSError):
        clean_private_draft(repository, stage_id, stage_tag)
        raise
    ref = f"refs/tags/{NIGHTLY}"
    lease = old_tag.oid if old_tag else ""
    moved_tag = False
    try:
        # Acquire the rolling-tag lease before deleting the old release. If
        # another publisher moved it, our push fails and the old release stays.
        run("git", "push", f"--force-with-lease={ref}:{lease}", "origin", f"{sha}:{ref}")
        moved_tag = True
        if tag_state() != TagState(sha, sha):
            raise NightlyError("Remote nightly tag does not point to the exact source SHA")
        if old is not None:
            # The assets are already fully staged; remove only old metadata.
            gh_api(release_path(repository, old["id"]), method="DELETE")
        released = gh_api(
            release_path(repository, stage_id), method="PATCH",
            data={
                "tag_name": NIGHTLY, "target_commitish": sha, "name": title,
                "draft": False, "prerelease": True, "make_latest": "false",
                "body": release_notes(repository, sha, artifacts, completed=True),
            },
        )
        if released.get("tag_name") != NIGHTLY or released.get("draft") is not False or released.get("prerelease") is not True:
            raise NightlyError("Unexpected published release state")
    except (NightlyError, OSError):
        # If deletion failed and the old release still exists, undo our move
        # with a lease so its tag again matches its assets. If deletion did
        # succeed, retain the fully uploaded stage for recovery instead.
        if not moved_tag:
            # Lease rejected, or the Git push failed before we confirmed it:
            # our old release metadata is still intact. Only discard the
            # staging draft after checking the tag was never moved by us.
            try:
                if tag_state() == old_tag:
                    clean_private_draft(repository, stage_id, stage_tag)
            except (NightlyError, OSError) as exc:
                print(f"Could not confirm prior nightly tag: {exc}", file=sys.stderr)
        elif old is not None:
            try:
                surviving = nightly_release(repository)
                if release_identity(surviving) == release_identity(old):
                    prior = old_tag.oid if old_tag is not None else ""
                    run("git", "push", f"--force-with-lease={ref}:{sha}", "origin", f"{prior}:{ref}")
                    clean_private_draft(repository, stage_id, stage_tag)
            except (NightlyError, OSError) as exc:
                print(f"Could not restore prior nightly tag: {exc}", file=sys.stderr)
        print(f"Publication failed. Any remaining draft {stage_tag} (ID {stage_id}) is private and may be recoverable; next nightly will retry if publication is incomplete.", file=sys.stderr)
        raise

    # GitHub normally creates no tag for a draft. If one was created, delete
    # only our staging tag, transactionally, and never touch other tags.
    staged_ref = tag_state(stage_tag)
    if staged_ref is not None:
        ref = f"refs/tags/{stage_tag}"
        if staged_ref.commit == sha:
            run("git", "push", f"--force-with-lease={ref}:{staged_ref.oid}", "origin", f":{ref}")
    print(f"Published {sha}: {', '.join(artifacts.built)}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("check", "publish"):
        command = sub.add_parser(name)
        command.add_argument("--sha", required=True)
        command.add_argument("--repository", default=os.environ.get("GITHUB_REPOSITORY"))
        if name == "check":
            command.add_argument("--output", required=True)
        else:
            command.add_argument("--artifacts", required=True, type=Path)
    checksum = sub.add_parser("checksum", help="Write SHA-256 sidecars for build outputs")
    checksum.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args(argv)
    try:
        if args.command == "checksum":
            write_checksums(args.files)
            return 0
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", args.repository or ""):
            raise NightlyError("Set GITHUB_REPOSITORY (owner/repo) or pass --repository")
        sha = validate_sha(args.sha)
        verify_checkout(sha)
        if args.command == "check":
            check_changes(args.repository, sha, args.output)
        else:
            publish(args.repository, sha, args.artifacts)
    except (NightlyError, OSError) as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
