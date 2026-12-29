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
from nightly_health import problems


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


def snapshot(sha=SHA, platforms=None, **extra):
    platforms = nr.PLATFORMS if platforms is None else platforms
    assets = [asset_info(nr.MANIFEST)]
    for platform in platforms:
        name = nr.PLATFORMS[platform]
        assets += [asset_info(name), asset_info(name + ".sha256")]
        if platform == "android":
            assets.append(asset_info(ANDROID_CERT))
    return release(sha, tag_name=f"nightly-{sha}-0123456789ab", assets=assets, **extra)


class ChangeGuardTests(unittest.TestCase):
    def packages(self, *releases, sha=SHA):
        with patch.object(nr, "gh_api", return_value=releases and list(releases) or []), \
                patch.object(nr, "tag_state", return_value=nr.TagState(sha, sha)):
            return nr.latest_packages(REPO)

    def test_legacy_web_only_release_cannot_suppress_qualification(self):
        self.assertEqual(self.packages(release()), {})

    def test_complete_verified_snapshot_skips(self):
        self.assertFalse(nr.pending(SHA, self.packages(snapshot())))

    def test_missing_apple_repairs_only_apple(self):
        packages = self.packages(snapshot(platforms=["web", "windows-x64", "linux-x64", "android"]))
        self.assertEqual(nr.pending(SHA, packages), {"macos", "ios-nosign"})
        with patch.object(nr, "latest_packages", return_value=packages), tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "output"
            self.assertTrue(nr.check_changes(REPO, SHA, out))
            self.assertIn("windows=false", out.read_text())
            self.assertIn("macos=true", out.read_text())
            nr.check_changes(REPO, SHA, out, force=True)
            self.assertIn("windows=true", out.read_text())

    def test_repair_merges_prior_verified_assets_across_pages(self):
        first = [snapshot(platforms=["macos"])] + [release()] * 99
        second = [snapshot(platforms=set(nr.PLATFORMS) - {"macos"})]
        with patch.object(nr, "gh_api", side_effect=[first, second]), \
                patch.object(nr, "tag_state", return_value=nr.TagState(SHA, SHA)):
            self.assertEqual(nr.pending(SHA, nr.latest_packages(REPO)), set())

    def test_stale_tag_draft_unverified_or_duplicate_marker_is_rejected(self):
        self.assertFalse(self.packages(snapshot(), sha=OLD))
        for change in ({"draft": True}, {"prerelease": False}, {"body": ""},
                       {"body": nr.RELEASE_MARKER.format(SHA) * 2}):
            self.assertFalse(self.packages(snapshot(**change)))

    def test_missing_duplicate_or_empty_sidecar_triggers_repair(self):
        for state in ("missing", "duplicate", "empty"):
            item = snapshot()
            asset = next(a for a in item["assets"] if a["name"] == WEB + ".sha256")
            if state == "missing":
                item["assets"].remove(asset)
            elif state == "duplicate":
                item["assets"].append(asset)
            else:
                asset["size"] = 0
            self.assertEqual(nr.pending(SHA, self.packages(item)), {"web"})

    def test_missing_android_certificate_and_manifest(self):
        item = snapshot()
        item["assets"] = [a for a in item["assets"] if a["name"] != ANDROID_CERT]
        self.assertEqual(nr.pending(SHA, self.packages(item)), {"android"})
        item["assets"].pop(0)
        self.assertFalse(self.packages(item))

    def test_api_failure_never_counts_as_a_successful_check(self):
        with patch.object(nr, "gh_api", side_effect=nr.NightlyError("denied")):
            with self.assertRaises(nr.NightlyError):
                nr.latest_packages(REPO)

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

class GitHubApiTests(unittest.TestCase):
    def test_gateway_error_retries_reads_but_never_replays_writes(self):
        outage = subprocess.CompletedProcess([], 1, "HTTP/2 503 Service Unavailable\n\n", "")
        success = subprocess.CompletedProcess([], 0, "HTTP/2 200 OK\n\n[]", "")
        with patch.object(nr.time, "sleep"), patch.object(nr, "run", side_effect=[outage, success]):
            self.assertEqual(nr.gh_api("test"), [])
        with patch.object(nr, "run", return_value=outage) as post:
            with self.assertRaises(nr.NightlyError):
                nr.gh_api("test", method="POST")
            self.assertEqual(post.call_count, 1)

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
        self.root = Path(self.tmp.name).resolve()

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
        platform_asset(self.root, "windows")
        platform_asset(self.root, "android")
        cert = self.root / "nightly-android" / ANDROID_CERT
        cert.write_text(CERT_SHA + "\n")
        platform_asset(self.root, "macos")
        asset(self.root / "nightly-macos" / "nested", MAC_DMG)
        artifacts = nr.collect_artifacts(self.root)
        self.assertEqual(set(artifacts.built), {"web", "windows-x64", "macos", "android"})
        self.assertEqual({p.name for p in artifacts.files}, {
            WEB, WEB + ".sha256", PLATFORMS["windows"][1], PLATFORMS["windows"][1] + ".sha256", PLATFORMS["macos"][1], PLATFORMS["macos"][1] + ".sha256",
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
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        platform_asset(self.root, "web")
        platform_asset(self.root, "windows")
        self.previous = {p: snapshot()["tag_name"] for p in nr.PLATFORMS if p not in nr.REQUIRED}
        self.calls = []
        self.stage = None

    def fake_api(self, endpoint, method="GET", data=None, **kwargs):
        self.calls.append(method)
        if method == "POST":
            self.stage = {"id": 21, **data}
            self.assertTrue(data["draft"])
            self.assertRegex(data["tag_name"], nr.VERSIONED)
            self.assertEqual(data["target_commitish"], SHA)
        else:
            self.assertEqual(endpoint, nr.release_path(REPO, 21))
        if method == "PATCH":
            self.stage.update(data)
        return self.stage

    def upload(self, *args, **kwargs):
        self.assertEqual(args[:3], ("gh", "release", "upload"))
        self.stage["assets"] = [
            asset_info(Path(f).name, Path(f).stat().st_size, digest="sha256:" + nr.file_sha256(Path(f)))
            for f in args[6:]]
        self.calls.append("upload")

    def publish(self, upload=None, main=None):
        with patch.object(nr, "latest_packages", return_value=self.previous), \
                patch.object(nr, "assert_main", side_effect=main), \
                patch.object(nr, "tag_state", side_effect=[None, nr.TagState(SHA, SHA)]), \
                patch.object(nr, "run", side_effect=upload or self.upload), \
                patch.object(nr, "gh_api", side_effect=self.fake_api):
            nr.publish(REPO, SHA, self.root)

    def test_verified_publication_includes_pin_history_and_no_delete(self):
        self.publish()
        self.assertEqual(self.calls, ["POST", "upload", "GET", "PATCH"])
        manifest = json.loads((self.root / nr.MANIFEST).read_text())
        self.assertEqual(manifest["source"], SHA)
        self.assertIn("CrispOffice", manifest["components"])
        self.assertIn("internxt_client", manifest["components"]["dart"])
        self.assertIn(WEB, manifest["sha256"])
        self.assertEqual(manifest["platforms"]["macos"], self.previous["macos"])

    @patch.dict(os.environ, NIGHTLY_RESULTS="{}")
    def test_partial_publication_then_apple_repair_with_real_remote_refs(self):
        remote = self.root / "remote.git"
        checkout = self.root / "checkout"
        first = self.root / "first"
        repair = self.root / "repair"
        git = nr.run
        git("git", "init", "--bare", str(remote))
        git("git", "init", str(checkout))
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(checkout)
        git("git", "config", "core.hooksPath", str(self.root / "no-hooks"))
        git("git", "remote", "add", "origin", str(remote))
        git("git", "-c", "user.name=Nightly", "-c", "user.email=test@example.invalid",
            "commit", "--no-gpg-sign", "--allow-empty", "-m", "candidate")
        git("git", "push", "origin", "HEAD:refs/heads/main")
        sha = git("git", "rev-parse", "HEAD").stdout.strip()
        releases = []

        def api(endpoint, method="GET", data=None):
            if "?per_page=" in endpoint:
                return releases
            if method == "POST":
                self.stage = {"id": len(releases) + 1, **data}
            elif method == "PATCH":
                self.stage.update(data)
                git("git", "push", "origin", f"{sha}:refs/tags/{self.stage['tag_name']}")
                releases.append(self.stage)
            else:
                self.assertEqual(method, "GET")
            return self.stage

        def command(*args, **kwargs):
            if args[0] == "git":
                return git(*args, **kwargs)
            return self.upload(*args, **kwargs)

        for job in ("web", "windows", "linux", "android"):
            platform_asset(first, job)
        (first / "nightly-android" / ANDROID_CERT).write_text(CERT_SHA + "\n")
        with patch.object(nr, "run", side_effect=command), patch.object(nr, "gh_api", side_effect=api):
            with self.assertRaisesRegex(nr.NightlyError, "Partial publication"):
                nr.publish(REPO, sha, first)
            output = self.root / "outputs"
            self.assertTrue(nr.check_changes(REPO, sha, output))
            flags = dict(line.split("=", 1) for line in output.read_text().splitlines())
            self.assertEqual({job for job in nr.JOBS.values() if flags[job] == "true"},
                             {"macos", "ios"})
            for job in ("macos", "ios"):
                platform_asset(repair, job)
            nr.publish(REPO, sha, repair)
            self.assertFalse(nr.check_changes(REPO, sha, output))
            packages = nr.latest_packages(REPO)
            self.assertEqual(packages["windows-x64"], releases[0]["tag_name"])
            self.assertEqual(packages["macos"], releases[1]["tag_name"])
            self.assertNotEqual(packages["windows-x64"], packages["macos"])

    def test_repair_publishes_only_new_files(self):
        self.previous = {p: snapshot()["tag_name"] for p in nr.PLATFORMS if p != "macos"}
        self.root = self.root / "repair"
        platform_asset(self.root, "macos")
        self.publish()
        self.assertNotIn(WEB, [a["name"] for a in self.stage["assets"]])
        self.assertIn(WEB, self.stage["body"])

    def test_optional_failure_retains_the_previous_platform_and_reports_red(self):
        self.previous["macos"] = snapshot(OLD)["tag_name"]
        with self.assertRaisesRegex(nr.NightlyError, "macos"):
            self.publish()
        self.assertIn("PATCH", self.calls)
        self.assertIn(self.previous["macos"], self.stage["body"])
        self.assertIn("previous revision", self.stage["body"])

    def test_failed_windows_job_cannot_publish_leftover_files(self):
        results = {"build-web": {"result": "success"}, "build-windows": {"result": "failure"}}
        with patch.dict(os.environ, {"NIGHTLY_RESULTS": json.dumps(results)}):
            with self.assertRaisesRegex(nr.NightlyError, "windows"):
                self.publish()
        self.assertFalse(self.calls)

    def test_windows_is_required(self):
        (self.root / PLATFORMS["windows"][0] / PLATFORMS["windows"][1]).unlink()
        with self.assertRaisesRegex(nr.NightlyError, "windows"):
            self.publish()
        self.assertFalse(self.calls)

    def test_upload_failure_removes_only_own_draft(self):
        with self.assertRaises(nr.NightlyError):
            self.publish(upload=nr.NightlyError("interrupted"))
        self.assertEqual(self.calls, ["POST", "GET", "DELETE"])

    def test_stale_main_aborts_before_promotion(self):
        with self.assertRaises(nr.NightlyError):
            self.publish(main=[None, nr.NightlyError("newer main")])
        self.assertNotIn("PATCH", self.calls)

    def test_tampered_staged_assets_are_never_published(self):
        def corrupt(*args):
            self.upload(*args)
            self.stage["assets"][0]["digest"] = "sha256:" + "0" * 64
        with self.assertRaisesRegex(nr.NightlyError, "digest mismatch"):
            self.publish(upload=corrupt)
        self.assertNotIn("PATCH", self.calls)

    def test_duplicate_upload_rejected(self):
        def duplicate(*args):
            self.upload(*args)
            self.stage["assets"].append(self.stage["assets"][0])
        with self.assertRaises(nr.NightlyError):
            self.publish(upload=duplicate)
        self.assertNotIn("PATCH", self.calls)

    def test_cannot_clean_a_public_release(self):
        with patch.object(nr, "gh_api", return_value=snapshot()) as api:
            nr.clean_private_draft(REPO, 12, snapshot()["tag_name"])
            self.assertEqual(api.call_count, 1)


class NightlyHealthTests(unittest.TestCase):
    def setUp(self):
        self.now = nr.dt.datetime(2026, 12, 29, tzinfo=nr.dt.timezone.utc)
        self.artifact = {
            "name": "platform-check-heartbeat", "expired": False, "created_at": self.now.isoformat(),
            "workflow_run": {"head_branch": "main", "head_repository_id": 1, "repository_id": 1},
        }
        self.current = dict.fromkeys(nr.PLATFORMS, snapshot()["tag_name"])

    def test_only_recent_main_heartbeat_qualifies(self):
        self.assertEqual(problems([self.artifact], self.current, SHA, self.now), [])
        for change in ({"expired": True}, {"name": "other"}, {"created_at": "2026-01-01T00:00:00Z"},
                       {"workflow_run": dict(self.artifact["workflow_run"], head_repository_id=2)}):
            self.assertIn("30 hours", problems([{**self.artifact, **change}], self.current, SHA, self.now)[0])

    def test_reports_specific_missing_platform(self):
        del self.current["macos"]
        errors = problems([self.artifact], self.current, SHA, self.now)
        self.assertEqual(len(errors), 1)
        self.assertIn("macos", errors[0])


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
            if name in {"check-changes", "report", "qualify-windows-live"}:
                continue
            with self.subTest(job=name):
                self.assertIn("ref: ${{ needs.check-changes.outputs.sha }}", body)
        self.assertIn("needs.test.result == 'success'", jobs["publish-nightly"])
        self.assertIn("pattern: nightly-*", jobs["publish-nightly"])
        self.assertIn("needs.build-windows.result == 'success'", jobs["publish-nightly"])
        self.assertIn("qualify-windows-live", jobs["build-windows"])
        self.assertIn("crypto-hardware-macos", jobs["build-ios"])
        self.assertIn("crypto-hardware-macos", jobs["build-macos"])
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
