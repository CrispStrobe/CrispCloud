#!/usr/bin/env python3
"""Check sibling repositories and prepare or publish one reviewed-pin PR."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import sync_office_fidelity as office

ROOT = Path(__file__).resolve().parents[1]
STORAGE = "packages/crisp_storage"
RUST = f"{STORAGE}/rust_cloud"
OFFICE = "tool/office_fidelity_manifest.json"
EBOOK = "docs/ebook-source-manifest.json"
LEGACY = "packages/legacy_doc_parser/UPSTREAM.json"
MADEDIT = "packages/madedit2_hex"
FILEN = "packages/filen_client"
FILEN_API = "https://pub.dev/api/packages/filen_client"
SHA = r"[0-9a-f]{40}"


@dataclass(frozen=True)
class Source:
    repo: str
    manifests: tuple[tuple[str, int], ...] = ()
    feature_branch: str | None = None

    @property
    def url(self):
        return f"https://github.com/CrispStrobe/{self.repo}.git"


SOURCES = {
    "office": Source("quds_office_suite"),
    "crisperbooks": Source("crisperbooks", (("pubspec.yaml", 4),)),
    "internxt-dart": Source(
        "internxt-dart", (("pubspec.yaml", 1), (f"{STORAGE}/pubspec.yaml", 1)),
        "perf/native-file-aes",
    ),
    "libdbm": Source("libdbm", (("pubspec.yaml", 1),)),
    "crisp-cloud-rs": Source("crisp-cloud-rs", feature_branch="perf/internxt-parallel-listing"),
    "legacy-doc-parser": Source("legacy-doc-parser"),
}

MANUAL_SOURCES = {"legacy-doc-parser", "filen-client", "madedit2"}


class RefreshError(ValueError):
    pass


def run(*args, cwd=ROOT, capture=False, **kwargs):
    return subprocess.run(
        args, cwd=cwd, check=True, stdout=subprocess.PIPE if capture else None,
        **kwargs,
    ).stdout


def git(*args, cwd=ROOT):
    return run("git", *args, cwd=cwd, capture=True).decode().strip()


def require_sha(value):
    if not isinstance(value, str) or not re.fullmatch(SHA, value):
        raise RefreshError(f"Expected an exact commit SHA, got {value!r}")
    return value


def file_bytes(path, staged=False):
    if staged:
        return run("git", "show", f":{path}", capture=True)
    return (ROOT / path).read_bytes()


def metadata(path, staged=False):
    return json.loads(file_bytes(path, staged))


def manifest_pattern(name):
    url = re.escape(SOURCES[name].url.removesuffix(".git"))
    if name == "crisp-cloud-rs":
        return rf'(git = "{url}\.git", rev = ")({SHA})(?=")'
    return rf"(      url: {url}(?:\.git)?\r?\n      ref: )({SHA})(?=\r?$)"


def manifest_paths(name):
    if name == "crisp-cloud-rs":
        return ((f"{RUST}/Cargo.toml", 1),)
    return SOURCES[name].manifests


def pin_entries(name, staged=False):
    pattern = re.compile(manifest_pattern(name).encode(), re.MULTILINE)
    entries = []
    for path, count in manifest_paths(name):
        raw = file_bytes(path, staged)
        matches = list(pattern.finditer(raw))
        if len(matches) != count:
            raise RefreshError(f"Unexpected number of {name} pins in {path}")
        entries.append((ROOT / path, raw, pattern, matches))
    return entries


def current_pin(name, staged=False):
    pins = [match[2].decode() for _, _, _, matches in pin_entries(name, staged) for match in matches]
    if name == "office":
        manifest = metadata(OFFICE, staged)
        if (manifest["source_repository"] != "CrispStrobe/quds_office_suite"
                or manifest["source_branch"] != "main"):
            raise RefreshError("Office source repository or branch changed")
        pins.append(manifest["source_commit"])
    elif name == "crisperbooks":
        manifest = metadata(EBOOK, staged)
        if manifest["repository"] != SOURCES[name].url:
            raise RefreshError("Unexpected ebook source repository")
        pins.append(manifest["revision"])
    elif name == "legacy-doc-parser":
        manifest = metadata(LEGACY, staged)
        if manifest["repository"] != "CrispStrobe/legacy-doc-parser":
            raise RefreshError("Unexpected legacy parser source repository")
        pins.append(manifest["commit"])
    if len(set(pins)) != 1:
        raise RefreshError(f"{name} source pins disagree")
    return require_sha(pins[0])


def report(message):
    print(message, flush=True)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with Path(summary).open("a") as out:
            out.write(message + "\n\n")


def fetch_source(directory, source, *refs, blobless=False):
    run("git", "init", "-q", "--bare", str(directory))
    filters = ["--filter=blob:none"] if blobless else []
    run("git", "fetch", "--no-tags", *filters, source.url, *refs, cwd=directory)


def relationship(directory, pin, tip):
    before_only, tip_only = map(int, git(
        "rev-list", "--left-right", "--count", f"{pin}...{tip}", cwd=directory,
    ).split())
    if before_only and tip_only:
        return "diverged"
    if before_only:
        return "behind"
    return "ahead" if tip_only else "same"


def choose_revision(directory, pin, main, feature=None):
    relation = relationship(directory, pin, main)
    if relation == "diverged":
        raise RefreshError(f"main {main} diverged from installed pin {pin}; reconcile upstream")
    if relation == "ahead" or feature is None:
        return main, relation
    feature_relation = relationship(directory, pin, feature)
    if feature_relation == "diverged":
        raise RefreshError(f"Feature branch {feature} diverged from installed pin {pin}; reconcile upstream")
    if feature_relation == "ahead" or relation == "behind":
        return feature, feature_relation
    return main, relation


def manual_report(name):
    if name == "filen-client":
        provenance = (ROOT / FILEN / "UPSTREAM.md").read_text()
        archive = re.search(r"https://pub\.dev/api/archives/filen_client-([0-9.]+)\.tar\.gz", provenance)
        if not archive:
            raise RefreshError("Missing versioned Filen source archive reference")
        response = run("curl", "--fail", "--silent", "--show-error", "--max-time", "30",
                       "--proto", "=https", FILEN_API, capture=True)
        latest = json.loads(response)["latest"]["version"]
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][a-zA-Z0-9.-]+)*", latest):
            raise RefreshError("Invalid Filen release version from pub.dev")
        if latest != archive[1]:
            print("::warning::Review the published Filen archive against the CrispCloud patches.")
        report(f"Filen: vendored published archive {archive[1]}. Latest on pub.dev is {latest}. "
               "The local sandbox, path, credential storage and key validation changes are "
               "documented in packages/filen_client/UPSTREAM.md for manual review.")
        return

    if name == "madedit2":
        manifest = metadata(f"{MADEDIT}/FORK.json")
        url = manifest["repository"]
        if url != "https://github.com/CrispStrobe/madedit2" or manifest["path"] != MADEDIT:
            raise RefreshError("Unexpected MadEdit2 fork or package path")
        provenance = (ROOT / MADEDIT / "UPSTREAM.md").read_text()
        review_branch = re.search(r"^Pinned review branch: `([^\r\n`]+)`$", provenance, re.MULTILINE)
        if not review_branch:
            raise RefreshError("Missing pinned MadEdit2 review branch")
        ref = f"refs/heads/{review_branch[1]}"
        git("check-ref-format", ref)
        pin = require_sha(manifest["revision"])
        notes = "Review and verify the vendored package manually."
    else:
        pin = current_pin(name)
        url = SOURCES[name].url
        ref = "refs/heads/main"
        notes = "Vendored update requires manual review with tool/sync_legacy_doc_parser.py."
    remote = git("ls-remote", "--exit-code", url, ref).split()
    if len(remote) != 2 or remote[1] != ref:
        raise RefreshError(f"Unexpected remote ref for {name}: {ref}")
    tip = require_sha(remote[0])
    if tip != pin:
        print(f"::warning::Review the new {name} revision manually.")
    report(f"{name}: installed {pin}. {ref.removeprefix('refs/heads/')} is at {tip}. {notes}")


def detect(name):
    if name in MANUAL_SOURCES:
        manual_report(name)
        return None
    source = SOURCES[name]
    pin = current_pin(name)

    with tempfile.TemporaryDirectory() as temporary:
        directory = Path(temporary)
        refs = ["refs/heads/main:refs/heads/main"]
        if source.feature_branch:
            remote = f"refs/heads/{source.feature_branch}"
            if git("ls-remote", source.url, remote):
                refs.append(f"{remote}:refs/heads/feature")
        fetch_source(directory, source, *refs, blobless=True)
        main = git("rev-parse", "refs/heads/main", cwd=directory)
        feature = git("rev-parse", "refs/heads/feature", cwd=directory) if len(refs) > 1 else None
        target, relation = choose_revision(directory, pin, main, feature)
        if target != main or relation == "behind":
            report(f"{name}: retained installed feature history. main is at {main}.")
        if relation != "ahead":
            report(f"{name}: retained {pin} ({relation}).")
            return None
        branch = "main" if target == main else source.feature_branch
        report(f"{name}: {pin} → {target} from {branch}.")
        return {"source": name, "before": pin, "revision": target}


def update_pins(name, revision):
    for path, data, pattern, _ in pin_entries(name):
        path.write_bytes(pattern.sub(lambda match: match[1] + revision.encode(), data))


def update_pub(name, revision):
    update_pins(name, revision)
    run("flutter", "pub", "get")
    run("flutter", "pub", "get", "--enforce-lockfile")
    if name == "internxt-dart":
        run("dart", "pub", "get", cwd=ROOT / "cli")
        run("dart", "pub", "get", "--enforce-lockfile", cwd=ROOT / "cli")
    if name == "crisperbooks":
        run("python3", "tool/verify_ebook_sources.py")


def update_rust(before, revision):
    update_pins("crisp-cloud-rs", revision)
    run("cargo", "update", "--manifest-path", f"{RUST}/Cargo.toml", "-p", "crisp-internxt")
    provenance = ROOT / STORAGE / "native/UPSTREAM-CLOUD.md"
    original = provenance.read_bytes()
    if original.count(before.encode()) != 1:
        raise RefreshError("Unexpected Rust cloud source documentation pin")
    provenance.write_bytes(original.replace(before.encode(), revision.encode()))
    inventory_tool = f"{STORAGE}/tool/check_rust_licenses.py"
    run("python3", inventory_tool, "--bridge", "cloud", "--record")
    run("cargo", "fetch", "--locked", "--manifest-path", f"{STORAGE}/rust/Cargo.toml")
    run("python3", "tool/generate_storage_notices.py", "--write")
    run("python3", "tool/generate_storage_notices.py", "--check")


def compatible(name):
    if name == "crisp-cloud-rs":
        run("cargo", "test", "--manifest-path", f"{RUST}/Cargo.toml", "--locked")
    elif name == "office":
        run("flutter", "pub", "get", "--enforce-lockfile")
        run("flutter", "test", "--no-pub", "test/widget/preview_pane_office_test.dart",
            "test/office_source_revision_test.dart")
    elif name == "internxt-dart":
        run("flutter", "test", "--no-pub", "test/internxt_rewire_test.dart",
            "test/internxt_download_path_test.dart", "test/internxt_bounded_transfer_test.dart")
        run("dart", "analyze", "lib", "bin", cwd=ROOT / "cli")
        storage = ROOT / STORAGE
        run("dart", "pub", "get", cwd=storage)
        run("dart", "test", "test/internxt_move_batch_test.dart",
            "test/internxt_recent_uploads_test.dart", "test/internxt_copy_upload_test.dart",
            cwd=storage)
    elif name == "crisperbooks":
        run("flutter", "test", "--no-pub", "test/widget/ebook_editor_dialog_test.dart",
            "test/ebook_library_test.dart")
    elif name == "libdbm":
        # shelf_dav pulls libdbm into the Filen WebDAV CLI.
        run("dart", "analyze", f"{FILEN}/lib/cli.dart")


def allowed_path(name, path):
    if name == "office":
        return path in {OFFICE, office.SOURCE_REVISION} or (
            not path.startswith("packages/legacy_doc_parser/")
            and not any(part.startswith(".") for part in Path(path).parts)
            and office.shared(path)
        )
    paths = {
        "crisperbooks": {"pubspec.yaml", "pubspec.lock", EBOOK},
        "internxt-dart": {"pubspec.yaml", "pubspec.lock", "cli/pubspec.lock",
                         f"{STORAGE}/pubspec.yaml"},
        "libdbm": {"pubspec.yaml", "pubspec.lock"},
        "crisp-cloud-rs": {
            f"{RUST}/Cargo.toml", f"{RUST}/Cargo.lock", f"{STORAGE}/NOTICES",
            f"{STORAGE}/native/UPSTREAM-CLOUD.md",
            f"{STORAGE}/licensing/rust_cloud_dependencies.json",
            f"{STORAGE}/licensing/bundled_notices.json",
        },
    }
    return path in paths[name]


def validate_index(name):
    changes = git("diff", "--cached", "--name-only", "--no-renames", "-z", "--").split("\0")
    if not changes[0] or any(not allowed_path(name, path) for path in changes if path):
        raise RefreshError(f"Unexpected staged paths for {name}: {changes}")
    for record in git("ls-files", "-s", "-z", "--", *filter(None, changes)).split("\0"):
        if record and record.split()[0] != "100644":
            # The Office mirror has existing checked-in executable validation scripts.
            mode, _, _, path = record.split(maxsplit=3)
            original = git("ls-tree", "HEAD", "--", path)
            if mode != "100755" or not original.startswith("100755 "):
                raise RefreshError(f"Unexpected file mode in sibling update: {record}")


def prepare(name, before, revision, output):
    if git("status", "--porcelain"):
        raise RefreshError("Sibling refresh requires a clean checkout")
    if name in MANUAL_SOURCES or current_pin(name) != before or before == revision:
        raise RefreshError(f"Unexpected refresh for {name}")
    base = git("rev-parse", "HEAD")
    with tempfile.TemporaryDirectory() as temporary:
        directory = Path(temporary)
        vendors = name in {"office", "crisperbooks"}
        fetch_source(directory, SOURCES[name], before, revision, blobless=not vendors)
        if relationship(directory, before, revision) != "ahead":
            raise RefreshError(f"{name} update is not a fast-forward")
        if name == "office":
            run("python3", "tool/sync_office_fidelity.py", "--source", str(directory),
                "--ref", revision, "--branch", "main", "--reconcile-local-patches", "--apply")
        elif name == "crisperbooks":
            run("python3", "tool/update_ebook_sources.py", "--checkout", str(directory),
                "--revision", revision)
    if name in {"libdbm", "internxt-dart", "crisperbooks"}:
        update_pub(name, revision)
    elif name == "crisp-cloud-rs":
        update_rust(before, revision)
    if current_pin(name) != revision:
        raise RefreshError("Prepared source pin disagrees with detected revision")

    run("git", "add", "--all")
    validate_index(name)
    if name == "office":
        run("python3", "tool/verify_office_fidelity.py", "--require-tracked")
    patch = run("git", "diff", "--cached", "--binary", "--full-index", "--no-ext-diff",
                "--no-textconv", capture=True)
    compatible(name)
    output.mkdir(parents=True, exist_ok=True)
    (output / "change.patch").write_bytes(patch)
    (output / "change.json").write_text(json.dumps({
        "source": name, "before": before, "revision": revision, "base": base,
    }) + "\n")


def branch_name(name, revision):
    return f"sibling-refresh/{name}/{require_sha(revision)}"


def publish(name, directory, repository, default_branch, expected_revision, *, branch_only=False):
    if repository != "CrispStrobe/CrispCloud":
        raise RefreshError(f"Unexpected publication repository {repository!r}")
    info = json.loads((directory / "change.json").read_text())
    revision, before, base = map(require_sha, (info["revision"], info["before"], info["base"]))
    if (name in MANUAL_SOURCES or info["source"] != name or git("rev-parse", "HEAD") != base
            or current_pin(name) != before or before == revision or revision != expected_revision
            or git("status", "--porcelain")):
        raise RefreshError("Artifact disagrees with the base checkout")
    branch = branch_name(name, revision)
    if not os.environ.get("GH_TOKEN"):
        raise RefreshError("A repository token is required to publish a sibling refresh")
    if not branch_only:
        existing = json.loads(run(
            "gh", "api", "--method", "GET", f"repos/{repository}/pulls", "-f",
            f"head=CrispStrobe:{branch}", "-f", f"base={default_branch}",
            "-f", "state=all", capture=True,
        ))
        if existing:
            report(f"{name}: PR already recorded for {revision}: {existing[0]['html_url']}")
            return
    run("git", "apply", "--cached", "--binary", "--whitespace=nowarn",
        str(directory / "change.patch"))
    validate_index(name)
    if current_pin(name, staged=True) != revision:
        raise RefreshError("Patch source pin disagrees with the verified candidate")
    tree = git("write-tree")
    auth = ("-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential")
    remote = git(*auth, "ls-remote", "origin", f"refs/heads/{branch}")
    if remote:
        # A previous run may have pushed successfully before PR creation failed.
        git(*auth, "fetch", "--no-tags", "--depth=2", "origin", f"refs/heads/{branch}")
        if (git("rev-parse", "FETCH_HEAD^{tree}") != tree
                or git("show", "-s", "--format=%P", "FETCH_HEAD") != base):
            raise RefreshError(f"Existing branch {branch} differs from the prepared update")
    else:
        newest = git(*auth, "ls-remote", "origin", f"refs/heads/{default_branch}").split()
        if not newest or newest[0] != base:
            raise RefreshError("Default branch advanced while preparing the refresh; retry on its new head")
        commit = git("-c", "user.name=CrispCloud sibling refresh",
                     "-c", "user.email=41898282+github-actions[bot]@users.noreply.github.com",
                     "commit-tree", tree, "-p", base, "-m", f"Bump {name} to {revision[:12]}")
        git(*auth, "push", "origin", f"{commit}:refs/heads/{branch}")
    if branch_only:
        compare = f"https://github.com/{repository}/compare/{default_branch}...{branch}?expand=1"
        print("::warning::SIBLING_UPDATE_TOKEN is unavailable. Open the PR from the compare URL.")
        report(f"{name}: published {branch}. [Open pull request]({compare}).")
        return
    repo_url = SOURCES[name].url.removesuffix(".git")
    body = (f"Updates `{name}` from `{before}` to `{revision}`.\n\n"
            f"[Review upstream changes]({repo_url}/compare/{before}...{revision}). "
            "The sibling refresh validation passed.\n")
    url = run("gh", "pr", "create", "--repo", repository, "--base", default_branch,
              "--head", branch, "--title", f"Bump {name} to {revision[:12]}",
              "--body", body, capture=True).decode().strip()
    report(f"{name}: opened {url}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["detect", "prepare", "publish"])
    parser.add_argument("source", choices=sorted(SOURCES.keys() | MANUAL_SOURCES))
    parser.add_argument("--before", type=require_sha)
    parser.add_argument("--revision", type=require_sha)
    parser.add_argument("--artifact", type=lambda path: Path(path).resolve())
    parser.add_argument("--repository")
    parser.add_argument("--default-branch")
    parser.add_argument("--branch-only", action="store_true")
    args = parser.parse_args()
    if args.command == "detect":
        update = detect(args.source)
        if update and (output := os.environ.get("GITHUB_OUTPUT")):
            with Path(output).open("a") as out:
                out.write(f"revision={update['revision']}\nbefore={update['before']}\n")
    elif args.command == "prepare":
        if not all((args.before, args.revision, args.artifact)):
            parser.error("prepare requires --before, --revision, and --artifact")
        prepare(args.source, args.before, args.revision, args.artifact)
    else:
        if not all((args.artifact, args.repository, args.default_branch, args.revision)):
            parser.error("publish requires --artifact, --repository, --default-branch, and --revision")
        publish(args.source, args.artifact, args.repository, args.default_branch, args.revision,
                branch_only=args.branch_only)


if __name__ == "__main__":
    try:
        main()
    except (RefreshError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
