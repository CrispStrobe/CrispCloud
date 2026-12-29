#!/usr/bin/env python3
"""Stage release uploads privately; publish only a complete binary inventory."""

import argparse
import hashlib
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path
from urllib.parse import quote


REQUIRED_ASSETS = frozenset({
    "crispcloud-web.tar.gz",
    "crispcloud-linux-x64.tar.gz",
    "crispcloud-macos.zip",
    "crispcloud-macos.dmg",
    "macos-app-notarization.json",
    "macos-dmg-notarization.json",
    "crispcloud-windows-x64.zip",
    "crispcloud-windows-x64-setup.exe",
    "crispcloud-android.apk",
    "crispcloud-android-signing-cert.sha256.txt",
    "crispcloud-ios-nosign.zip",
    "crispcloud-cli-ubuntu-latest.zip",
    "crispcloud-cli-macos-15.zip",
    "crispcloud-cli-macos-15-intel.zip",
    "crispcloud-cli-macos-15.notarization.json",
    "crispcloud-cli-macos-15-intel.notarization.json",
    "crispcloud-cli-windows-latest.zip",
})


def release_info(repo, tag):
    result = subprocess.run(
        ["gh", "api", f"repos/{repo}/releases/tags/{quote(tag, safe='')}"],
        capture_output=True, text=True,
    )
    if result.returncode:
        if "(HTTP 404)" in result.stderr:
            # GitHub can omit drafts from the by-tag endpoint even though the
            # authenticated releases list contains them. Search every page so
            # reruns retain an older draft and its partial binary uploads.
            listing = subprocess.run(
                ["gh", "api", f"repos/{repo}/releases", "--paginate", "--slurp"],
                capture_output=True, text=True,
            )
            if listing.returncode:
                raise RuntimeError(f"Could not inspect release drafts: {listing.stderr.strip()}")
            matches = [item for page in json.loads(listing.stdout) for item in page
                       if item.get("tag_name") == tag]
            if len(matches) > 1:
                raise RuntimeError("Multiple releases match the requested tag.")
            return matches[0] if matches else None
        raise RuntimeError(f"Could not inspect release: {result.stderr.strip()}")
    info = json.loads(result.stdout)
    if info.get("tag_name") != tag:
        raise RuntimeError("Release metadata does not match the requested tag.")
    return info


def prepare(repo, tag, title, notes_file, prerelease=False):
    existing = release_info(repo, tag)
    if existing is not None:
        # Reruns must never delete existing assets or unpublish a release.
        print(f"Keeping existing release {tag} and its assets.")
        return
    command = ["gh", "release", "create", tag, "--repo", repo,
               "--verify-tag", "--draft", "--title", title,
               "--notes-file", notes_file]
    if prerelease:
        command.append("--prerelease")
    subprocess.run(command, check=True)


def asset_inventory(info):
    """Pin each download to a specific, completed upload."""
    assets = {}
    for item in info["assets"]:
        name = item["name"]
        if name not in REQUIRED_ASSETS:
            continue
        if (name in assets or type(item.get("id")) is not int or
                item.get("state") != "uploaded" or
                not re.fullmatch(r"sha256:[0-9a-f]{64}", item.get("digest") or "")):
            raise RuntimeError(f"Ambiguous or incomplete release asset: {name}")
        assets[name] = (item["id"], item["size"], item["digest"][7:])
    if assets.keys() != REQUIRED_ASSETS:
        raise RuntimeError("The release inventory changed during verification.")
    return assets


def verify_downloads(repo, tag, info):
    assets = asset_inventory(info)
    with tempfile.TemporaryDirectory() as directory:
        manifest = Path(directory) / "SHA256SUMS"
        lines = []
        for name, (identifier, size, expected) in sorted(assets.items()):
            # Stream one platform at a time to keep memory and disk usage bounded.
            digest = hashlib.sha256()
            with tempfile.TemporaryFile(dir=directory) as binary:
                subprocess.run(["gh", "api", f"repos/{repo}/releases/assets/{identifier}",
                                "-H", "Accept: application/octet-stream"],
                               check=True, stdout=binary)
                if binary.tell() != size:
                    raise RuntimeError(f"Downloaded size mismatch for {name}")
                binary.seek(0)
                for chunk in iter(lambda: binary.read(1024 * 1024), b""):
                    digest.update(chunk)
            if digest.hexdigest() != expected:
                raise RuntimeError(f"Downloaded digest mismatch for {name}")
            lines.append(f"{expected}  {name}\n")
        manifest.write_bytes("".join(lines).encode())
        subprocess.run(["gh", "release", "upload", tag, str(manifest), "--repo", repo,
                        "--clobber"], check=True)
        updated = release_info(repo, tag)
        checksum = "sha256:" + hashlib.sha256(manifest.read_bytes()).hexdigest()
        if (not updated or updated.get("id") != info.get("id") or not updated.get("draft")
                or asset_inventory(updated) != assets
                or not any(a["name"] == manifest.name and a.get("digest") == checksum
                           for a in updated["assets"])):
            raise RuntimeError("Release assets changed or checksum upload failed.")


def publish(repo, tag):
    info = release_info(repo, tag)
    if info is None:
        raise RuntimeError("Release draft is missing; no release was published.")
    sizes = {asset.get("name"): asset.get("size")
             for asset in info.get("assets", [])}
    missing = sorted(name for name in REQUIRED_ASSETS
                     if type(sizes.get(name)) is not int or sizes[name] <= 0)
    if missing:
        raise RuntimeError("Release binaries are missing or empty: " + ", ".join(missing))
    if info.get("draft") is not True:
        print(f"Release {tag} is already published; binary inventory verified.")
        return
    verify_downloads(repo, tag, info)
    command = ["gh", "release", "edit", tag, "--repo", repo,
               "--verify-tag", "--draft=false"]
    if info.get("prerelease") is not True:
        command.append("--latest")
    subprocess.run(command, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["prepare", "publish"])
    parser.add_argument("tag")
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY"))
    parser.add_argument("--title")
    parser.add_argument("--notes-file")
    parser.add_argument("--prerelease", choices=["true", "false"], default="false")
    args = parser.parse_args()
    if not args.repo or not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repo):
        parser.error("Set GITHUB_REPOSITORY or pass --repo owner/name.")
    try:
        if args.action == "prepare":
            if not args.title or not args.notes_file:
                parser.error("prepare requires --title and --notes-file.")
            prepare(args.repo, args.tag, args.title, args.notes_file,
                    args.prerelease == "true")
        else:
            publish(args.repo, args.tag)
    except (RuntimeError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
