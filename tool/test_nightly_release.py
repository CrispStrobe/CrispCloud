"""Regression tests for the changed-only nightly guard and staged publisher.

All GitHub calls below are mocked. The Git integration test uses a new local
bare repository, never a public remote.
"""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import nightly_release as nr


SHA = "a" * 40
OLD = "b" * 40
REPO = "CrispStrobe/CrispCloud"
ROOT = Path(__file__).resolve().parents[1]
CERT_SHA = (ROOT / "android/release-signing-cert.sha256").read_text().strip()
PLATFORMS = {
    "web": ("nightly-web", "crispcloud-nightly-web.tar.gz"),
    "linux": ("nightly-linux-x64", "crispcloud-nightly-linux-x64.tar.gz"),
    "windows": ("nightly-windows-x64", "crispcloud-nightly-windows-x64.zip"),
    "macos": ("nightly-macos", "crispcloud-nightly-macos.zip"),
    "android": ("nightly-android", "crispcloud-nightly-android.apk"),
    "ios": ("nightly-ios-nosign", "crispcloud-nightly-ios-nosign.zip"),
}
MAC_DMG = "crispcloud-nightly-macos.dmg"
ANDROID_CERT = "crispcloud-nightly-android-signing-cert.sha256.txt"
WEB = PLATFORMS["web"][1]


def asset_info(name, size=32, state="uploaded", **extra):
    return {"name": name, "size": size, "state": state, **extra}


def release(sha=SHA, **extra):
    # GitHub's target_commitish can refer to the branch used for creation,
    # even when the rolling tag actually points at a different commit.
    return {
        "id": 12,
        "tag_name": "nightly",
        "prerelease": True,
        "draft": False,
        "target_commitish": "main",
        "body": nr.RELEASE_MARKER.format(sha),
        "assets": [asset_info(WEB), asset_info(WEB + ".sha256")],
        **extra,
    }


def asset(directory, name, *, body=b"example binary bytes", checksum=None, raw=False):
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / name
    path.write_bytes(body)
    digest = checksum if checksum is not None else hashlib.sha256(body).hexdigest()
    suffix = "" if raw else f"  {name}"
    (directory / (name + ".sha256")).write_text(digest + suffix + "\n")
    return path


def platform_asset(root, platform, **kwargs):
    directory, name = PLATFORMS[platform]
    return asset(root / directory, name, **kwargs)


class ChangeGuardTests(unittest.TestCase):
    def test_same_actual_tag_and_completion_marker_skips_even_target_is_main(self):
        self.assertFalse(nr.should_build(SHA, nr.TagState(OLD, SHA), release()))

    def test_target_commitish_equal_head_is_not_enough(self):
        # A stale tag must not be hidden by a misleading target_commitish.
        self.assertTrue(nr.should_build(
            SHA, nr.TagState(OLD, OLD), release(OLD, target_commitish=SHA)
        ))

    def test_new_source_or_missing_tag_or_release_builds(self):
        for tag, info in [
            (nr.TagState(OLD, OLD), release(OLD)),
            (None, release()),
            (nr.TagState(SHA, SHA), None),
        ]:
            with self.subTest(tag=tag, info=info):
                self.assertTrue(nr.should_build(SHA, tag, info))

    def test_incomplete_or_draft_release_retries(self):
        tag = nr.TagState(SHA, SHA)
        for incomplete in [
            release(body="incomplete"),
            release(body=nr.RELEASE_MARKER.format(SHA) + "\n" + nr.RELEASE_MARKER.format(OLD)),
            release(draft=True),
            release(assets=[]),
            release(assets=[asset_info(WEB, size=0), asset_info(WEB + ".sha256")]),
            release(assets=[asset_info(WEB, state="starter"), asset_info(WEB + ".sha256")]),
            release(assets=[asset_info(WEB)]),
            release(assets=[asset_info(WEB), asset_info(WEB + ".sha256"), asset_info(WEB)]),
        ]:
            with self.subTest(release=incomplete):
                self.assertTrue(nr.should_build(SHA, tag, incomplete))

    def test_existing_legacy_unchanged_release_skips_if_identity_is_corroborated(self):
        legacy = release(body=f"Commit: `{SHA[:7]}` on `main`", assets=[asset_info(WEB)])
        self.assertFalse(nr.should_build(SHA, nr.TagState(SHA, SHA), legacy))
        # A legacy body without today's exact peeled tag identity does not
        # silently count as successfully published.
        self.assertTrue(nr.should_build(SHA, nr.TagState(SHA, SHA),
                                        dict(legacy, body=f"Commit: `{OLD[:7]}` on `main`")))
        self.assertTrue(nr.should_build(SHA, nr.TagState(SHA, SHA),
                                        dict(legacy, body="Nightly Build")))
        self.assertTrue(nr.should_build(SHA, nr.TagState(SHA, SHA), dict(legacy, assets=[])))
        self.assertTrue(nr.should_build(SHA, nr.TagState(SHA, SHA), dict(
            legacy, body=f"{legacy['body']}\nCommit: `{OLD[:7]}` on `main`")))

    @patch.object(nr, "release_info", return_value=None)
    def test_missing_release_is_absent_not_an_error(self, lookup):
        self.assertIsNone(nr.nightly_release(REPO))
        lookup.assert_called_once_with(REPO, "nightly")

    @patch.object(nr, "release_info", side_effect=RuntimeError("gh: Forbidden (HTTP 403)"))
    def test_permission_and_network_errors_are_not_missing_release(self, lookup):
        for error in [RuntimeError("gh: Forbidden (HTTP 403)"),
                      RuntimeError("failed to connect"), ValueError("invalid JSON")]:
            lookup.side_effect = error
            with self.subTest(error=error), self.assertRaises(nr.NightlyError):
                nr.nightly_release(REPO)

    @patch.object(nr, "release_info", return_value=release(prerelease=False))
    def test_refuses_to_replace_stable_nightly(self, lookup):
        with self.assertRaisesRegex(nr.NightlyError, "non-prerelease"):
            nr.nightly_release(REPO)

    @patch.object(nr, "run", return_value=subprocess.CompletedProcess(
        [], 0, f"{OLD}\trefs/tags/nightly\n{SHA}\trefs/tags/nightly^{{}}\n", ""
    ))
    def test_resolves_annotated_tag_and_records_unpeeled_oid(self, run):
        self.assertEqual(nr.tag_state(), nr.TagState(OLD, SHA))
        run.assert_called_once_with("git", "ls-remote", "--tags", "origin",
                                    "refs/tags/nightly", "refs/tags/nightly^{}")

    @patch.object(nr, "run", return_value=subprocess.CompletedProcess([], 0, "", ""))
    def test_missing_tag_is_not_an_error(self, run):
        self.assertIsNone(nr.tag_state())

    @patch.object(nr, "nightly_release", return_value=release())
    @patch.object(nr, "tag_state", return_value=nr.TagState(SHA, SHA))
    def test_guard_output_contains_exact_sha_and_skip(self, tag, api):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "github_output"
            self.assertFalse(nr.check_changes(REPO, SHA, output))
            self.assertEqual(output.read_text(), f"has_changes=false\nsha={SHA}\n")

    @patch.object(nr, "run", return_value=subprocess.CompletedProcess([], 0, OLD + "\n", ""))
    def test_checkout_sha_mismatch_is_rejected(self, run):
        with self.assertRaisesRegex(nr.NightlyError, "does not match"):
            nr.verify_checkout(SHA)

    def test_actual_git_annotated_and_lightweight_tag_with_stale_lease(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            subprocess.run(["git", "init", "--bare", str(root / "remote")],
                           capture_output=True, check=True)
            subprocess.run(["git", "init", str(root / "checkout")],
                           capture_output=True, check=True)
            before = Path.cwd()
            try:
                os.chdir(root / "checkout")
                nr.run("git", "config", "user.name", "Nightly Test")
                nr.run("git", "config", "user.email", "nightly@example.invalid")
                nr.run("git", "config", "commit.gpgsign", "false")
                nr.run("git", "config", "tag.gpgSign", "false")
                nr.run("git", "config", "core.hooksPath", str(root / "no-hooks"))
                nr.run("git", "remote", "add", "origin", str(root / "remote"))
                self.assertIsNone(nr.tag_state())
                nr.run("git", "commit", "--allow-empty", "-m", "old")
                old_commit = nr.run("git", "rev-parse", "HEAD").stdout.strip()
                nr.run("git", "tag", "-a", "nightly", "-m", "old nightly")
                nr.run("git", "tag", "stable-v1")
                nr.run("git", "push", "origin", "nightly", "stable-v1")
                old_tag = nr.tag_state()
                self.assertEqual(old_tag.commit, old_commit)
                self.assertNotEqual(old_tag.oid, old_commit)
                nr.run("git", "commit", "--allow-empty", "-m", "new")
                new_commit = nr.run("git", "rev-parse", "HEAD").stdout.strip()
                ref = "refs/tags/nightly"
                nr.run("git", "push", f"--force-with-lease={ref}:{old_tag.oid}",
                       "origin", f"{new_commit}:{ref}")
                self.assertEqual(nr.tag_state(), nr.TagState(new_commit, new_commit))
                with self.assertRaises(nr.NightlyError):
                    nr.run("git", "push", f"--force-with-lease={ref}:{old_tag.oid}",
                           "origin", f"{old_commit}:{ref}")
                self.assertEqual(nr.tag_state(), nr.TagState(new_commit, new_commit))
                self.assertEqual(nr.tag_state("stable-v1"), nr.TagState(old_commit, old_commit))
            finally:
                os.chdir(before)

    def test_guard_cli_with_real_local_git_and_stubbed_github_metadata(self):
        # Exercise the actual CLI, Git subprocess and shared release_info
        # parser together without contacting GitHub or touching real releases.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            checkout = root / "checkout"
            subprocess.run(["git", "init", "--bare", str(root / "remote")],
                           capture_output=True, check=True)
            subprocess.run(["git", "init", str(checkout)], capture_output=True, check=True)

            def git(*args):
                return subprocess.run(["git", "-C", str(checkout), *args],
                                      capture_output=True, text=True, check=True).stdout.strip()

            git("config", "user.name", "Nightly Test")
            git("config", "user.email", "nightly@example.invalid")
            git("config", "commit.gpgsign", "false")
            git("config", "tag.gpgSign", "false")
            git("config", "core.hooksPath", str(root / "no-hooks"))
            git("remote", "add", "origin", str(root / "remote"))
            git("commit", "--allow-empty", "-m", "published")
            published = git("rev-parse", "HEAD")
            git("tag", "-a", "nightly", "-m", "published nightly")
            git("push", "origin", "nightly")
            fixture = root / "release.json"
            fixture.write_text(json.dumps(release(published)))
            gh = root / "gh"
            gh.write_text(f"#!{os.sys.executable}\n" + '''import os, sys
from pathlib import Path
mode = os.environ.get("GH_FIXTURE_MODE", "ok")
args = sys.argv[1:]
if args[:2] == ["api", "repos/CrispStrobe/CrispCloud/releases/tags/nightly"]:
    if mode == "ok":
        print(Path(os.environ["GH_FIXTURE"]).read_text())
    else:
        print("gh: Not Found (HTTP 404)" if mode == "missing" else "gh: Forbidden (HTTP 403)", file=sys.stderr)
        sys.exit(1)
elif args == ["api", "repos/CrispStrobe/CrispCloud/releases", "--paginate", "--slurp"] and mode == "missing":
    print("[[]]")
else:
    sys.exit(2)
''')
            gh.chmod(0o755)
            output = root / "output"

            def check(sha, *, mode="ok", change):
                output.unlink(missing_ok=True)
                result = subprocess.run(
                    [os.sys.executable, str(ROOT / "tool/nightly_release.py"), "check",
                     "--repository", REPO, "--sha", sha, "--output", str(output)],
                    cwd=checkout, capture_output=True, text=True,
                    env={**os.environ, "PATH": str(root) + os.pathsep + os.environ["PATH"],
                         "GH_FIXTURE": str(fixture), "GH_FIXTURE_MODE": mode},
                )
                if change is None:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("Forbidden", result.stderr)
                    self.assertFalse(output.exists())
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(output.read_text(),
                                     f"has_changes={str(change).lower()}\nsha={sha}\n")

            check(published, change=False)
            check(published, mode="missing", change=True)
            check(published, mode="forbidden", change=None)
            git("commit", "--allow-empty", "-m", "unpublished")
            check(git("rev-parse", "HEAD"), change=True)


class GitHubApiTests(unittest.TestCase):
    @patch.object(nr, "run")
    def test_api_parses_http_response_and_serializes_json_request(self, run):
        payload = {"tag_name": "nightly-stage-example", "draft": True}
        run.return_value = subprocess.CompletedProcess(
            [], 0, 'HTTP/2.0 201 Created\nContent-Type: application/json\n\n{"id":42}', ""
        )
        self.assertEqual(nr.gh_api("repos/owner/repo/releases", method="POST",
                                   data=payload), {"id": 42})
        command, kwargs = run.call_args
        self.assertEqual(command[-2:], ("--input", "-"))
        self.assertEqual(json.loads(kwargs["input_text"]), payload)

    @patch.object(nr, "run")
    def test_api_tolerates_only_explicitly_missing_or_no_content(self, run):
        run.return_value = subprocess.CompletedProcess([], 1, "HTTP/2.0 404 Not Found\n\n{}", "")
        self.assertIsNone(nr.gh_api("repos/owner/repo/releases/42", allow_missing=True))
        with self.assertRaises(nr.NightlyError):
            nr.gh_api("repos/owner/repo/releases/42")
        run.return_value = subprocess.CompletedProcess([], 0, "HTTP/2.0 204 No Content\n\n", "")
        self.assertIsNone(nr.gh_api("repos/owner/repo/releases/42", method="DELETE"))

    @patch.object(nr, "run")
    def test_api_permissions_transport_and_malformed_json_errors_fail_closed(self, run):
        for response in [
            subprocess.CompletedProcess([], 1, "HTTP/2.0 403 Forbidden\n\n{}", ""),
            subprocess.CompletedProcess([], 1, "", "connection timed out"),
            subprocess.CompletedProcess([], 0, "HTTP/2.0 200 OK\n\nnot json", ""),
        ]:
            run.return_value = response
            with self.subTest(response=response), self.assertRaises(nr.NightlyError):
                nr.gh_api("repos/owner/repo/releases/42", allow_missing=True)


class ArtifactTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_web_required_even_if_a_desktop_artifact_is_valid(self):
        platform_asset(self.root, "linux")
        with self.assertRaisesRegex(nr.NightlyError, "(?i)web"):
            nr.collect_artifacts(self.root)
        platform_asset(self.root, "web", checksum="0" * 64)
        with self.assertRaisesRegex(nr.NightlyError, "(?i)web"):
            nr.collect_artifacts(self.root)

    def test_verified_web_and_current_run_partial_release_notes(self):
        platform_asset(self.root, "web")
        asset(self.root / "nightly-windows-x64" / "build" / "runner",
              PLATFORMS["windows"][1], raw=True)
        platform_asset(self.root, "linux", checksum="0" * 64)
        artifacts = nr.collect_artifacts(self.root)
        self.assertEqual(set(artifacts.built), {"web", "windows-x64"})
        self.assertEqual(set(artifacts.unavailable), {"linux-x64", "macos", "android", "ios-nosign"})
        self.assertIn("checksum mismatch", artifacts.unavailable["linux-x64"])
        notes = nr.release_notes(REPO, SHA, artifacts, completed=True)
        self.assertIn(nr.RELEASE_MARKER.format(SHA), notes)
        self.assertIn("Missing or invalid", notes)
        self.assertIn("linux-x64: checksum mismatch", notes)
        self.assertNotIn(nr.RELEASE_MARKER.format(SHA),
                         nr.release_notes(REPO, SHA, artifacts, completed=False))

    def test_mac_dmg_and_android_cert_are_included_and_validated(self):
        platform_asset(self.root, "web")
        platform_asset(self.root, "android")
        cert = self.root / "nightly-android" / ANDROID_CERT
        cert.write_text(CERT_SHA + "\n")
        platform_asset(self.root, "macos")
        asset(self.root / "nightly-macos" / "nested", MAC_DMG)
        artifacts = nr.collect_artifacts(self.root)
        self.assertEqual(set(artifacts.built), {"web", "macos", "android"})
        self.assertEqual({p.name for p in artifacts.files}, {
            WEB, WEB + ".sha256", PLATFORMS["macos"][1], PLATFORMS["macos"][1] + ".sha256",
            MAC_DMG, MAC_DMG + ".sha256", PLATFORMS["android"][1],
            PLATFORMS["android"][1] + ".sha256", ANDROID_CERT,
        })
        self.assertEqual(artifacts.warnings, [])
        cert.write_text("0" * 64)
        (self.root / "nightly-macos" / "nested" / (MAC_DMG + ".sha256")).write_text("0" * 64)
        artifacts = nr.collect_artifacts(self.root)
        self.assertIn("certificate", artifacts.unavailable["android"])
        self.assertIn("DMG", " ".join(artifacts.warnings))
        self.assertNotIn(MAC_DMG, {p.name for p in artifacts.files})
        self.assertIn("macos", artifacts.built)

    def test_duplicate_basename_and_missing_web_sidecar_stop_publication(self):
        platform_asset(self.root, "web")
        asset(self.root / "nightly-web" / "duplicate", WEB)
        with self.assertRaisesRegex(nr.NightlyError, "duplicate"):
            nr.collect_artifacts(self.root)
        import shutil
        shutil.rmtree(self.root / "nightly-web" / "duplicate")
        (self.root / "nightly-web" / (WEB + ".sha256")).unlink()
        with self.assertRaisesRegex(nr.NightlyError, "missing"):
            nr.collect_artifacts(self.root)

    def test_nonempty_binary_and_provenance_of_checksum(self):
        web = platform_asset(self.root, "web")
        (web.with_name(web.name + ".sha256")).write_text(
            hashlib.sha256(web.read_bytes()).hexdigest() + "  different.tar.gz\n"
        )
        with self.assertRaisesRegex(nr.NightlyError, "checksum"):
            nr.collect_artifacts(self.root)
        platform_asset(self.root, "web", body=b"")
        with self.assertRaisesRegex(nr.NightlyError, "empty"):
            nr.collect_artifacts(self.root)

    def test_checksum_cli_produces_normalized_sidecars(self):
        self.root.mkdir(exist_ok=True)
        file = self.root / "fixture.zip"
        file.write_bytes(b"fixture")
        cp = subprocess.run(
            [os.sys.executable, str(ROOT / "tool/nightly_release.py"), "checksum", str(file)],
            capture_output=True, text=True,
        )
        self.assertEqual(cp.returncode, 0, cp.stderr)
        sidecar = file.with_name(file.name + ".sha256").read_text().split()
        self.assertEqual(sidecar, [hashlib.sha256(file.read_bytes()).hexdigest(), file.name])


class PublicationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        platform_asset(self.root, "web")
        platform_asset(self.root, "linux")
        self.files = nr.collect_artifacts(self.root).files
        self.old = release(OLD)
        self.old_tag = nr.TagState(OLD, OLD)
        self.events = []
        self.state = {"tag": self.old_tag, "old": self.old, "stage": None}

    def fake_publish(self, *, incomplete=False, upload_fails=False, lease_fails=False,
                     delete_fails=False, server_digest_mismatch=False, duplicate_upload=False,
                     concurrent_change=False, patch_fails=False):
        state = self.state
        old_lookups = 0

        def api(endpoint, *, method="GET", data=None, allow_missing=False):
            self.events.append((method, endpoint, data))
            if method == "POST":
                self.assertTrue(data["draft"])
                self.assertTrue(data["prerelease"])
                self.assertEqual(data["make_latest"], "false")
                self.assertEqual(data["target_commitish"], SHA)
                self.assertRegex(data["tag_name"], r"^nightly-stage-")
                self.assertNotIn(nr.RELEASE_MARKER.format(SHA), data["body"])
                state["stage"] = {**data, "id": 34}
                return state["stage"]
            if method == "GET":
                self.assertTrue(endpoint.endswith("/34"))
                info = [{**asset_info(f.name, size=f.stat().st_size),
                         "digest": "sha256:" + hashlib.sha256(f.read_bytes()).hexdigest()}
                        for f in self.files]
                if server_digest_mismatch:
                    info[0]["digest"] = "sha256:" + "0" * 64
                if duplicate_upload:
                    info.append(info[0])
                return {**state["stage"], "assets": [] if incomplete else info}
            if method == "DELETE":
                if endpoint.endswith("/34"):
                    state["stage"] = None
                else:
                    self.assertTrue(endpoint.endswith("/12"))
                    if delete_fails:
                        raise nr.NightlyError("DELETE failed")
                    state["old"] = None
                return None
            if method == "PATCH":
                self.assertTrue(endpoint.endswith("/34"))
                self.assertEqual(data["tag_name"], "nightly")
                self.assertFalse(data["draft"])
                self.assertTrue(data["prerelease"])
                self.assertEqual(data["make_latest"], "false")
                self.assertIn(nr.RELEASE_MARKER.format(SHA), data["body"])
                if patch_fails:
                    raise nr.NightlyError("PATCH failed")
                state["old"] = data
                return data
            self.fail(f"Unexpected API call {method} {endpoint}")

        def run(*args, **kwargs):
            self.events.append(args)
            if args[:2] == ("gh", "release") and upload_fails:
                raise nr.NightlyError("upload failed")
            if args[:2] == ("git", "push"):
                if lease_fails:
                    raise nr.NightlyError("stale lease")
                if f"{SHA}:refs/tags/nightly" in args:
                    self.assertIn(f"--force-with-lease=refs/tags/nightly:{OLD}", args)
                    state["tag"] = nr.TagState(SHA, SHA)
                else:
                    self.assertIn(f"{OLD}:refs/tags/nightly", args)
                    self.assertIn(f"--force-with-lease=refs/tags/nightly:{SHA}", args)
                    state["tag"] = self.old_tag
            return subprocess.CompletedProcess(args, 0, "", "")

        def tag(tag_name=nr.NIGHTLY):
            return state["tag"] if tag_name == "nightly" else None

        def old(repo):
            nonlocal old_lookups
            self.assertEqual(repo, REPO)
            old_lookups += 1
            if old_lookups == 2 and concurrent_change:
                state["old"] = dict(self.old, assets=[asset_info(WEB, size=47)])
            return state["old"]

        with patch.object(nr, "gh_api", side_effect=api), \
             patch.object(nr, "run", side_effect=run), \
             patch.object(nr, "tag_state", side_effect=tag), \
             patch.object(nr, "nightly_release", side_effect=old):
            nr.publish(REPO, SHA, self.root)

    def test_stages_validated_assets_before_replacing_only_rolling_release(self):
        self.fake_publish()
        methods = [event[0] for event in self.events]
        self.assertLess(methods.index("POST"), methods.index("gh"))
        self.assertLess(methods.index("gh"), methods.index("git"))
        self.assertLess(methods.index("git"), methods.index("DELETE"))
        self.assertLess(methods.index("DELETE"), methods.index("PATCH"))
        self.assertEqual(self.state["tag"], nr.TagState(SHA, SHA))

    def test_incomplete_upload_draft_never_deletes_release_or_moves_tag(self):
        with self.assertRaisesRegex(nr.NightlyError, "Staged draft assets"):
            self.fake_publish(incomplete=True)
        self.assert_old_retained()
        self.assertTrue(any(event[0] == "DELETE" and event[1].endswith("/34")
                            for event in self.events))
        self.assertNotIn("git", [event[0] for event in self.events])

    def test_upload_failure_preserves_old_release(self):
        with self.assertRaisesRegex(nr.NightlyError, "upload failed"):
            self.fake_publish(upload_fails=True)
        self.assert_old_retained()

    def test_mismatched_remote_digest_preserves_old_release(self):
        with self.assertRaisesRegex(nr.NightlyError, "(?i)digest mismatch"):
            self.fake_publish(server_digest_mismatch=True)
        self.assert_old_retained()

    def test_duplicate_remote_asset_preserves_old_release(self):
        with self.assertRaisesRegex(nr.NightlyError, "Staged draft assets"):
            self.fake_publish(duplicate_upload=True)
        self.assert_old_retained()
        self.assertIsNone(self.state["stage"])

    def test_concurrent_asset_change_preserves_newer_release_and_cleans_draft(self):
        with self.assertRaisesRegex(nr.NightlyError, "Nightly changed during staging"):
            self.fake_publish(concurrent_change=True)
        self.assertEqual(self.state["old"]["assets"], [asset_info(WEB, size=47)])
        self.assertEqual(self.state["tag"], self.old_tag)
        self.assertIsNone(self.state["stage"])
        self.assertNotIn("git", [event[0] for event in self.events])

    def test_stale_tag_lease_does_not_remove_previous_release(self):
        with self.assertRaisesRegex(nr.NightlyError, "stale lease"):
            self.fake_publish(lease_fails=True)
        self.assert_old_retained()
        self.assertIsNone(self.state["stage"])

    def test_delete_failure_rolls_back_tag_with_compare_and_swap(self):
        with self.assertRaisesRegex(nr.NightlyError, "DELETE failed"):
            self.fake_publish(delete_fails=True)
        self.assertEqual(self.state["old"], self.old)
        self.assertEqual(self.state["tag"], self.old_tag)
        pushes = [e for e in self.events if e[:2] == ("git", "push")]
        self.assertEqual(len(pushes), 2)
        self.assertNotIn("PATCH", [event[0] for event in self.events])
        self.assertIsNone(self.state["stage"])

    def test_finalization_failure_retains_complete_private_draft_for_recovery(self):
        with self.assertRaisesRegex(nr.NightlyError, "PATCH failed"):
            self.fake_publish(patch_fails=True)
        self.assertIsNone(self.state["old"])
        # A failed final PATCH must never present the private draft as complete.
        # A retry builds again, even though Git already moved the rolling tag.
        self.assertTrue(self.state["stage"]["draft"])
        self.assertNotIn(nr.RELEASE_MARKER.format(SHA), self.state["stage"]["body"])
        self.assertTrue(nr.should_build(SHA, self.state["tag"], self.state["old"]))

    def assert_old_retained(self):
        self.assertEqual(self.state["old"], self.old)
        self.assertEqual(self.state["tag"], self.old_tag)
        self.assertFalse(any(event[0] == "DELETE" and event[1].endswith("/12")
                             for event in self.events))
        self.assertNotIn("PATCH", [event[0] for event in self.events])


class WorkflowContractTests(unittest.TestCase):
    def test_workflow_uses_real_guard_and_staged_publisher(self):
        workflow = (ROOT / ".github/workflows/nightly.yml").read_text()
        self.assertNotIn("--json targetCommitish", workflow)
        self.assertNotIn("git tag -f", workflow)
        self.assertNotIn("gh release delete", workflow)
        self.assertIn("tool/nightly_release.py check", workflow)
        self.assertIn("tool/nightly_release.py publish", workflow)
        self.assertIn("test_nightly_release.py", workflow)
        self.assertIn("cancel-in-progress: false", workflow)
        for directory, name in PLATFORMS.values():
            self.assertIn(f"name: {directory}", workflow)
            self.assertIn(name, workflow)
            self.assertIn(name + ".sha256", workflow)
        self.assertIn(MAC_DMG + ".sha256", workflow)
        self.assertIn(ANDROID_CERT, workflow)
        self.assertIn("retention-days: 5", workflow)

    def test_web_and_tests_remain_publication_prerequisites(self):
        workflow = (ROOT / ".github/workflows/nightly.yml").read_text().split("\njobs:\n", 1)[1]
        jobs = dict(re.findall(r"(?ms)^  ([\w-]+):\n(.*?)(?=^  [\w-]+:|\Z)", workflow))
        self.assertIn("github.ref == 'refs/heads/main'", jobs["check-changes"])
        self.assertIn("ref: ${{ github.sha }}", jobs["check-changes"])
        self.assertIn("sha: ${{ steps.check.outputs.sha }}", jobs["check-changes"])
        self.assertIn("app_version: ${{ steps.version.outputs.app_version }}", jobs["check-changes"])
        for name, body in jobs.items():
            if name == "check-changes":
                continue
            with self.subTest(job=name):
                self.assertIn("ref: ${{ needs.check-changes.outputs.sha }}", body)
        self.assertIn("needs.test.result == 'success'", jobs["publish-nightly"])
        self.assertIn("pattern: nightly-*", jobs["publish-nightly"])
        self.assertIn("needs.build-web.result == 'success'", jobs["publish-nightly"])
        for name, body in jobs.items():
            if name.startswith("build-"):
                self.assertRegex(body, r"(?m)^    needs: .*\btest\b")
                self.assertIn("retention-days: 5", body)
                self.assertIn("if-no-files-found: error", body)
                self.assertIn("APP_VERSION: ${{ needs.check-changes.outputs.app_version }}", body)
                self.assertRegex(body, r'--dart-define=APP_VERSION="\$(?:env:)?APP_VERSION"')
                self.assertIn('--dart-define=GIT_HASH="$(git rev-parse HEAD)"', body)
        self.assertIn("outputs.has_changes == 'true'", jobs["test"])


if __name__ == "__main__":
    unittest.main()
