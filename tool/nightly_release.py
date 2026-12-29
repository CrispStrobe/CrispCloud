#!/usr/bin/env python3
"""Build missing platforms and publish append-only nightly snapshots."""

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import uuid
from dataclasses import dataclass
from pathlib import Path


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
    for attempt in range(3):
        result = run(*args, check=False, input_text=json.dumps(data) if data is not None else None)
        headers, _, body = result.stdout.partition("\n\n")
        match = re.match(r"HTTP/\S+ (\d{3})(?:\s|$)", headers)
        status = int(match.group(1)) if match else None
        # A failed write may have taken effect. Never blindly replay it.
        if method != "GET" or status not in (502, 503, 504) or attempt == 2:
            break
        time.sleep(2 ** attempt)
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
    # Keep both the tag object and the source commit for annotated tags.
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


def live_asset(release, name):
    assets = [asset for asset in release.get("assets", []) if asset.get("name") == name]
    return (len(assets) == 1 and assets[0].get("state") == "uploaded"
            and type(assets[0].get("size")) is int and assets[0]["size"] > 0)


# Versioned releases are the history and index. No tag or published asset is
# ever moved, replaced or deleted, even during a repair of the same commit.
VERSIONED = re.compile(r"nightly-([0-9a-f]{40})-[0-9a-f]{12}")
REQUIRED = {"web", "windows-x64"}
JOBS = {"windows-x64": "windows", "linux-x64": "linux", "ios-nosign": "ios",
        "web": "web", "macos": "macos", "android": "android"}
MANIFEST = "nightly-manifest.json"


def latest_packages(repository):
    """Return one verified publication per platform, including prior revisions."""
    found = {}
    page = 1
    while len(found) < len(PLATFORMS):
        releases = gh_api(f"repos/{repository}/releases?per_page=100&page={page}")
        if not isinstance(releases, list):
            raise NightlyError("Expected a release list")
        for release in sorted(releases, key=lambda r: r.get("published_at") or "", reverse=True):
            tag = release.get("tag_name", "")
            match = VERSIONED.fullmatch(tag)
            if (not match or release.get("draft") is not False
                    or release.get("prerelease") is not True):
                continue
            sha = match[1]
            body = release.get("body") or ""
            if (body.count("<!-- nightly-build-sha:") != 1
                    or RELEASE_MARKER.format(sha) not in body
                    or not live_asset(release, MANIFEST)):
                continue
            candidates = [p for p, name in PLATFORMS.items() if p not in found
                          and live_asset(release, name) and live_asset(release, name + ".sha256")
                          and (p != "android" or live_asset(release, ANDROID_CERT))]
            if candidates:
                state = tag_state(tag)
                if state and state.commit == sha:
                    for platform in candidates:
                        found[platform] = tag
        if len(releases) < 100:
            break
        page += 1
    return found


def pending(sha, packages):
    return {p for p in PLATFORMS if not packages.get(p, "").startswith(f"nightly-{sha}-")}


def check_changes(repository, sha, output, force=False):
    needed = set(PLATFORMS) if force else pending(sha, latest_packages(repository))
    print(f"Source {sha}. Platforms due: {', '.join(sorted(needed)) or 'none'}")
    with Path(output).open("a", encoding="utf-8") as handle:
        handle.write(f"has_changes={str(bool(needed)).lower()}\nsha={sha}\n")
        for platform, job in JOBS.items():
            handle.write(f"{job}={str(platform in needed).lower()}\n")
    return bool(needed)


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


def collect_artifacts(root, *, required=REQUIRED, allowed=PLATFORMS):
    result = Artifacts([], [], {}, [])
    for platform, name in PLATFORMS.items():
        if platform not in allowed:
            result.unavailable[platform] = "not built successfully in this run"
            continue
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
    for platform in sorted(required):
        if platform not in result.built:
            raise NightlyError(f"No usable {platform} artifact; previous nightly retained: {result.unavailable[platform]}")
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
        lines += ["", "### Missing or invalid platforms (not included in this run)"]
        lines += [f"- {platform}: {reason}" for platform, reason in artifacts.unavailable.items()]
    if artifacts.warnings:
        lines += ["", "### Additional omitted assets", *[f"- {warning}" for warning in artifacts.warnings]]
    lines += [
        "",
        "All included binaries have matching SHA-256 files. Missing platforms contain no stale assets from a prior build.",
        "",
        f"This prerelease may be unstable. For production use, see the [latest stable release](https://github.com/{repository}/releases/latest).",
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


def source_pins(root):
    office = json.loads((root / "tool/office_fidelity_manifest.json").read_text())
    lock = (root / "pubspec.lock").read_text()
    git_pins = {}
    for package in re.split(r"(?m)^  (?=\w+:$)", lock):
        ref = re.search(r'(?m)^      resolved-ref: "?([a-f0-9]{40})"?$', package)
        if ref:
            git_pins[package.split(":")[0]] = ref[1]
    rust = (root / "packages/crisp_storage/rust_cloud/Cargo.toml").read_text()
    revision = re.search(r'crisp-cloud-rs\.git"\s*,\s*rev = "([a-f0-9]{40})"', rust)
    if not revision or not git_pins:
        raise NightlyError("Missing Rust or Dart dependency revisions")
    return {"CrispOffice": validate_sha(office["source_commit"]),
            "legacy-doc-parser": validate_sha(office["standalone_sources"]["packages/legacy_doc_parser"]["commit"]),
            "crisp-cloud-rs": revision[1], "dart": git_pins,
            "locks": {name: file_sha256(root / name) for name in (
                "pubspec.lock", "packages/crisp_storage/rust_cloud/Cargo.lock",
                "tool/office_fidelity_manifest.json")}}


def assert_main(sha):
    refs = run("git", "ls-remote", "--heads", "origin", "refs/heads/main").stdout.split()
    if refs != [sha, "refs/heads/main"]:
        raise NightlyError("main advanced during this build. Refusing stale promotion.")


def publish(repository, sha, root):
    root = root.resolve()
    previous = latest_packages(repository)
    needed = pending(sha, previous)
    results = json.loads(os.environ.get("NIGHTLY_RESULTS", "{}"))
    successful = {p for p, job in JOBS.items() if not results or
                  results.get("build-" + job, {}).get("result") == "success"}
    artifacts = collect_artifacts(root, required=REQUIRED & needed, allowed=successful)
    if not artifacts.built:
        raise NightlyError("No verified new packages. Previous downloads remain available.")
    tag = f"nightly-{sha}-{uuid.uuid4().hex[:12]}"
    sources = source_pins(Path(__file__).resolve().parents[1])
    index = {**previous, **dict.fromkeys(artifacts.built, tag)}
    snapshot = {"source": sha, "tag": tag, "components": sources,
                "run": os.environ.get("GITHUB_RUN_ID"), "attempt": os.environ.get("GITHUB_RUN_ATTEMPT"),
                "checks": {job: info["result"] for job, info in results.items()},
                "platforms": index,
                "sha256": {p.name: file_sha256(p) for p in artifacts.files}}
    manifest = root / MANIFEST
    with manifest.open("x", encoding="utf-8") as handle:
        json.dump(snapshot, handle, indent=2, sort_keys=True)
    artifacts.files.append(manifest)
    notes = release_notes(repository, sha, artifacts, completed=True)
    notes += "\n### Latest verified downloads by platform\n\n"
    for platform, name in PLATFORMS.items():
        if platform not in index:
            notes += f"- {platform} unavailable\n"
            continue
        version = index[platform]
        source = VERSIONED.fullmatch(version)[1]
        url = f"https://github.com/{repository}/releases/download/{version}/{name}"
        notes += f"- [{platform}]({url}) · [SHA-256]({url}.sha256) · `{source[:12]}`"
        notes += " (previous revision)\n" if source != sha else "\n"
    assert_main(sha)
    stage = gh_api(f"repos/{repository}/releases", method="POST", data={
        "tag_name": tag, "target_commitish": sha,
        "name": f"CrispCloud Nightly {dt.datetime.now(dt.timezone.utc):%Y-%m-%d %H:%M UTC} ({sha[:12]})",
        "body": notes, "draft": True, "prerelease": True, "make_latest": "false"})
    stage_id = stage["id"]
    endpoint = release_path(repository, stage_id)
    try:
        run("gh", "release", "upload", tag, "--repo", repository, *map(str, artifacts.files))
        staged = gh_api(endpoint)
        if (staged.get("draft") is not True or staged.get("tag_name") != tag
                or staged.get("target_commitish") != sha or (staged.get("body") or "").replace("\r\n", "\n").strip() != notes.strip()):
            raise NightlyError("Draft metadata changed during upload")
        assert_uploaded(staged, artifacts)
        assert_main(sha)
        if tag_state(tag) is not None:
            raise NightlyError("Nightly tag already exists")
        released = gh_api(endpoint, method="PATCH", data={"draft": False, "make_latest": "false"})
        state = tag_state(tag)
        if (released.get("tag_name") != tag or released.get("draft") is not False
                or released.get("prerelease") is not True or not state or state.commit != sha):
            raise NightlyError("Unexpected published release or source tag")
        assert_uploaded(released, artifacts)
    except (NightlyError, OSError):
        clean_private_draft(repository, stage_id, tag)
        raise
    print(f"Published {tag}: {', '.join(artifacts.built)}")
    missing = needed - set(artifacts.built)
    if missing:
        raise NightlyError("Partial publication. Next scheduled run retries " + ", ".join(sorted(missing)))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("check", "publish"):
        command = sub.add_parser(name)
        command.add_argument("--sha", required=True)
        command.add_argument("--repository", default=os.environ.get("GITHUB_REPOSITORY"))
        if name == "check":
            command.add_argument("--output", required=True)
            command.add_argument("--force", action="store_true")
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
            check_changes(args.repository, sha, args.output, args.force)
        else:
            publish(args.repository, sha, args.artifacts)
    except (NightlyError, OSError) as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
