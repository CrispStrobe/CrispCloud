"""Release publication failures and workflow dependency contracts; no network."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch
import zipfile

import release_publication as release


ROOT = Path(__file__).resolve().parents[1]


def workflow_jobs(name):
    workflow = (ROOT / f".github/workflows/{name}.yml").read_text().split("\njobs:\n", 1)[1]
    return dict(re.findall(r"(?ms)^  ([\w-]+):\n(.*?)(?=^  [\w-]+:|\Z)", workflow))


def job_steps(job):
    return re.findall(r"(?ms)^      - .*?(?=^      - |\Z)", job)


def step_named(job, name):
    return next(s for s in job_steps(job) if s.startswith(f"      - name: {name}\n"))


def script(step):
    return textwrap.dedent(step.split("        run: |\n", 1)[1]).rstrip() + "\n"


class ReleasePublicationTests(unittest.TestCase):
    repo = "owner/repo"
    tag = "v1.2.3"

    def complete(self, **extra):
        return {"tag_name": self.tag, "draft": True, "prerelease": False,
                "assets": [{"name": name, "size": 100}
                           for name in release.REQUIRED_ASSETS]} | extra

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info", return_value=None)
    def test_new_release_is_always_a_draft(self, info, run):
        release.prepare(self.repo, self.tag, "Title", "notes.md")
        command = run.call_args.args[0]
        self.assertIn("--draft", command)
        self.assertIn("--verify-tag", command)
        self.assertNotIn("delete", command)

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info")
    def test_prepare_retains_existing_draft_and_published_assets(self, info, run):
        for draft in [True, False]:
            info.return_value = self.complete(draft=draft)
            release.prepare(self.repo, self.tag, "Title", "notes.md")
        run.assert_not_called()

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info")
    def test_source_archives_alone_cannot_publish(self, info, run):
        # GitHub's automatic source ZIP/TAR links aren't uploaded binary assets.
        info.return_value = self.complete(assets=[])
        with self.assertRaisesRegex(RuntimeError, "missing or empty"):
            release.publish(self.repo, self.tag)
        run.assert_not_called()

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info")
    def test_each_platform_binary_is_mandatory_and_nonempty(self, info, run):
        for name in release.REQUIRED_ASSETS:
            for size in [None, 0, -1, True, "100"]:
                data = self.complete()
                for asset in data["assets"]:
                    if asset["name"] == name:
                        asset["size"] = size
                info.return_value = data
                with self.subTest(name=name, size=size), self.assertRaises(RuntimeError):
                    release.publish(self.repo, self.tag)
        run.assert_not_called()

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info")
    @patch.object(release, "verify_downloads")
    def test_complete_stable_draft_is_published_as_latest(self, verify, info, run):
        info.return_value = self.complete()
        release.publish(self.repo, self.tag)
        verify.assert_called_once_with(self.repo, self.tag, info.return_value)
        self.assertIn("--draft=false", run.call_args.args[0])
        self.assertIn("--latest", run.call_args.args[0])

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info")
    @patch.object(release, "verify_downloads")
    def test_prerelease_does_not_become_latest(self, verify, info, run):
        info.return_value = self.complete(prerelease=True)
        release.publish(self.repo, self.tag)
        verify.assert_called_once_with(self.repo, self.tag, info.return_value)
        self.assertNotIn("--latest", run.call_args.args[0])

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info")
    def test_complete_published_release_is_not_mutated(self, info, run):
        info.return_value = self.complete(draft=False)
        release.publish(self.repo, self.tag)
        run.assert_not_called()

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info", return_value=None)
    def test_missing_draft_cannot_publish(self, info, run):
        with self.assertRaisesRegex(RuntimeError, "draft is missing"):
            release.publish(self.repo, self.tag)
        run.assert_not_called()

    @patch.object(release.subprocess, "run")
    def test_api_permission_or_network_error_is_not_a_missing_release(self, run):
        run.return_value = subprocess.CompletedProcess([], 1, "", "gh: forbidden (HTTP 403)")
        with self.assertRaises(RuntimeError):
            release.prepare(self.repo, self.tag, "Title", "notes.md")
        self.assertEqual(run.call_count, 1)

    @patch.object(release.subprocess, "run")
    def test_missing_release_requires_empty_authenticated_listing(self, run):
        run.side_effect = [
            subprocess.CompletedProcess([], 1, "", "gh: not found (HTTP 404)"),
            subprocess.CompletedProcess([], 0, "[[]]", ""),
        ]
        self.assertIsNone(release.release_info(self.repo, self.tag))

    @patch.object(release.subprocess, "run")
    def test_draft_hidden_from_tag_lookup_is_retained_from_later_page(self, run):
        draft = self.complete(assets=[{"name": "partial.zip", "size": 50}])
        run.side_effect = [
            subprocess.CompletedProcess([], 1, "", "gh: not found (HTTP 404)"),
            subprocess.CompletedProcess([], 0, json.dumps([
                [{"tag_name": "v0.9.0"}], [draft],
            ]), ""),
        ]
        release.prepare(self.repo, self.tag, "Title", "notes.md")
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args.args[0][-2:], ["--paginate", "--slurp"])

    @patch.object(release.subprocess, "run")
    def test_draft_listing_error_cannot_create_or_publish_release(self, run):
        for action in [lambda: release.prepare(self.repo, self.tag, "Title", "notes.md"),
                       lambda: release.publish(self.repo, self.tag)]:
            run.reset_mock()
            run.side_effect = [
                subprocess.CompletedProcess([], 1, "", "gh: not found (HTTP 404)"),
                subprocess.CompletedProcess([], 1, "", "gh: forbidden (HTTP 403)"),
            ]
            with self.assertRaisesRegex(RuntimeError, "inspect release drafts"):
                action()
            self.assertEqual(run.call_count, 2)

    @patch.object(release.subprocess, "run")
    def test_duplicate_tag_in_draft_listing_is_rejected(self, run):
        run.side_effect = [
            subprocess.CompletedProcess([], 1, "", "gh: not found (HTTP 404)"),
            subprocess.CompletedProcess([], 0, json.dumps([[self.complete(), self.complete()]]), ""),
        ]
        with self.assertRaisesRegex(RuntimeError, "Multiple releases"):
            release.release_info(self.repo, self.tag)

    @patch.object(release.subprocess, "run")
    def test_wrong_tag_metadata_is_rejected(self, run):
        run.return_value = subprocess.CompletedProcess([], 0, json.dumps({"tag_name": "other"}), "")
        with self.assertRaisesRegex(RuntimeError, "requested tag"):
            release.release_info(self.repo, self.tag)

    @patch.object(release.subprocess, "run")
    @patch.object(release, "release_info")
    def test_downloads_are_verified_and_bound_to_the_uploaded_inventory(self, info, run):
        data = self.complete()
        digest = hashlib.sha256(b"ok").hexdigest()
        for index, item in enumerate(data["assets"]):
            item.update(id=index+1, size=2, state="uploaded", digest="sha256:" + digest)
        info.return_value = data
        def respond(command, **kwargs):
            if command[1] == "api":
                kwargs["stdout"].write(b"ok")
            elif command[2] == "upload":
                manifest = Path(command[4]).read_bytes()
                self.assertEqual(manifest.decode().splitlines(),
                                 [f"{digest}  {name}" for name in sorted(release.REQUIRED_ASSETS)])
                data["assets"].append(dict(name="SHA256SUMS",
                                           digest="sha256:" + hashlib.sha256(manifest).hexdigest()))
        run.side_effect = respond
        release.publish(self.repo, self.tag)
        self.assertIn("--draft=false", run.call_args.args[0])
        data["assets"][0]["digest"] = "sha256:" + "a"*64
        with self.assertRaisesRegex(RuntimeError, "digest mismatch"):
            release.publish(self.repo, self.tag)
        data["assets"][0]["digest"] = None
        with self.assertRaisesRegex(RuntimeError, "incomplete"):
            release.publish(self.repo, self.tag)

    def test_one_platform_dispatch_preserves_full_tag_builds(self):
        jobs = workflow_jobs("app-binaries")
        platforms = {"windows", "linux", "macos", "web", "ios", "android"}
        self.assertEqual(set(jobs), platforms)
        for platform, job in jobs.items():
            self.assertIn("github.event_name == 'push' || inputs.platform == 'all' || "
                          f"inputs.platform == '{platform}'", job)
            self.assertNotIn("gh release", job)

    def test_apple_builds_select_and_verify_their_distribution(self):
        for workflow in ("ios-release", "release", "app-binaries", "ci", "nightly"):
            jobs = workflow_jobs(workflow)
            job = jobs[{"ios-release": "build-upload", "app-binaries": "ios"}.get(workflow, "build-ios")]
            with self.subTest(workflow=workflow):
                self.assertIn("--dart-define=CRISP_DISTRIBUTION=appstore", job)
                self.assertIn("--dart-define=CRISP_ENABLE_FUSE=false", job)
                self.assertNotIn("crisp_ios_shell", job)
                self.assertIn("check_distribution_components.py --apple-store --artifact", job)
                if workflow == "ios-release":
                    self.assertIn('check_distribution_components.py --signed-ios-app "$APP"', job)
        for workflow in ("release", "app-binaries", "nightly", "macos-release"):
            job = workflow_jobs(workflow)[{"macos-release": "build-upload", "app-binaries": "macos"}.get(workflow, "build-macos")]
            profile = "appstore" if workflow == "macos-release" else "github"
            with self.subTest(workflow=workflow):
                self.assertIn(f"macos_distribution.py build --profile {profile}", job)
                self.assertIn(f"macos_distribution.py verify --profile {profile}", job)
                if profile == "github":
                    self.assertIn("--profile github --fuse", job)
        mac = workflow_jobs("ci")["build-macos"]
        self.assertIn("profile: [appstore, github]", mac)
        self.assertIn("fail-fast: false", mac)
        self.assertIn("test/distribution_capabilities_test.dart", mac)
        self.assertIn('macos_distribution.py verify --profile "$PROFILE"', mac)
        self.assertIn("crispcloud-macos-release-${{ matrix.profile }}", mac)

    def test_workflow_waits_for_every_platform_and_cli_before_publication(self):
        root = Path(__file__).resolve().parents[1]
        workflow = (root / ".github/workflows/release.yml").read_text().split("\njobs:\n", 1)[1]
        jobs = dict(re.findall(r"(?ms)^  ([\w-]+):\n(.*?)(?=^  [\w-]+:|\Z)", workflow))
        final = jobs["publish-release"]
        needs = set(re.search(r"needs: \[([^]]+)\]", final).group(1).replace(" ", "").split(","))
        self.assertEqual(needs, {name for name in jobs if name.startswith("build-")} | {"create-release"})
        self.assertNotIn("if: always()", final)
        self.assertIn('release_publication.py publish "$RELEASE_TAG"', final)
        self.assertIn("release_publication.py prepare", jobs["create-release"])
        self.assertNotIn("gh release delete", jobs["create-release"])

    def test_windows_live_runs_large_archives_and_parallel_uploads_independently(self):
        caller = workflow_jobs("ci")["windows-live"]
        self.assertIn("uses: ./.github/workflows/windows-live.yml", caller)
        live = workflow_jobs("windows-live")["live"]
        self.assertIn("runs-on: windows-latest", live)
        self.assertIn("fail-fast: false", live)
        self.assertIn("github.event_name == 'push' && startsWith(github.ref_name, 'integration/windows-live-parallel-')", live)
        self.assertIn("""'["parallel uploads"]' || '["deflated member","stored selection","parallel uploads","local copies"]'""", live)
        for case in ("deflated member", "stored selection", "parallel uploads", "local copies"):
            self.assertIn(f"'{case}'", live)
        self.assertIn("test/transfer_sha256_test.dart", live)
        self.assertIn("test/widget/archive_zip_space_test.dart", live)
        self.assertIn("tool/verify_live_tests.py folders.json", live)
        self.assertIn("test/local_parallel_copy_test.dart", live)
        self.assertIn("tool/verify_live_tests.py local-copy.json", live)
        self.assertIn("crisp_file_drag_data_test.exe", live)
        self.assertIn("uses: ./.github/actions/windows-uploads", live)
        action = (ROOT / ".github/actions/windows-uploads/action.yml").read_text()
        self.assertIn("tool/run_provider_acceptance.py --parallel-uploads --parallel-downloads", action)
        self.assertIn("--dart-define=CRISP_PHOTO_ZIP_7G=true", live)
        self.assertIn("tool/verify_live_tests.py photo-zip.json 'desktop photo ZIP 7 GiB'", live)
        self.assertIn("--dart-define=CRISP_ZIP_7G=true", live)
        self.assertIn("--file-reporter json:zip-events.json", live)
        self.assertIn('tool/verify_live_tests.py zip-events.json "$env:ZIP_TEST"', live)

    def test_windows_nightly_requires_live_checks_and_smoke_before_upload(self):
        jobs = workflow_jobs("nightly")
        live = jobs["qualify-windows-live"]
        package = jobs["build-windows"]
        self.assertIn("uses: ./.github/workflows/windows-live.yml", live)
        self.assertIn("source_sha: ${{ needs.check-changes.outputs.sha }}", live)
        self.assertIn("ref: ${{ inputs.source_sha || github.sha }}", workflow_jobs("windows-live")["live"])
        self.assertRegex(package, r"(?m)^    needs: .*\bqualify-windows-live\b")
        steps = job_steps(package)
        smoke = step_named(package, "Verify the packaged Windows app starts")
        self.assertIn("windows_startup_smoke.ps1 -Archive crispcloud-nightly-windows-x64.zip", smoke)
        checksum = step_named(package, "Checksum packaged binaries")
        upload = next(step for step in steps if "name: nightly-windows-x64" in step)
        self.assertLess(steps.index(step_named(package, "Package")), steps.index(smoke))
        self.assertLess(steps.index(smoke), steps.index(checksum))
        self.assertLess(steps.index(checksum), steps.index(upload))

    def test_testflight_rebuilds_each_approved_source_through_apple_qualification(self):
        jobs = workflow_jobs("testflight-promotion")
        self.assertIn("github.ref == 'refs/heads/main'", jobs["approve"])
        self.assertIn("environment: testflight", jobs["approve"])
        for platform in ("ios", "macos"):
            with self.subTest(platform=platform):
                caller = jobs[f"promote-{platform}"]
                self.assertIn("needs: approve", caller)
                self.assertIn(f"inputs.platform == '{platform}'", caller)
                self.assertIn(f"uses: ./.github/workflows/{platform}-release.yml", caller)
                self.assertIn("source_sha: ${{ github.sha }}", caller)
                self.assertIn("dry_run: false", caller)
                self.assertIn("distribute_testflight: true", caller)
                build = workflow_jobs(f"{platform}-release")["build-upload"]
                self.assertIn("inputs.source_sha == github.sha", build)
                self.assertIn("ref: ${{ inputs.source_sha || github.sha }}", build)
                steps = job_steps(build)
                compatibility = step_named(build, "Check crypto release inputs and compatibility")
                boundary = step_named(build, "Check distribution component boundary")
                upload = step_named(build, "Upload to App Store Connect")
                self.assertIn("apple_export_preflight.py", upload)
                distribute = step_named(build, "Distribute to reviewed internal and external TestFlight groups")
                self.assertIn("TESTFLIGHT_INCLUDE_INTERNAL: '1'", distribute)
                self.assertIn("ruby tool/testflight_external.rb", distribute)
                self.assertLess(steps.index(compatibility), steps.index(upload))
                self.assertLess(steps.index(boundary), steps.index(upload))
                self.assertLess(steps.index(upload), steps.index(distribute))

    def test_windows_starts_immediately_but_upload_waits_for_checks(self):
        jobs = workflow_jobs("release")
        live = jobs["qualify-windows-live"]
        self.assertIn("uses: ./.github/workflows/windows-live.yml", live)
        self.assertIn("source_sha: ${{ github.sha }}", live)
        self.assertNotIn("needs:", live)
        self.assertNotIn("WIN_CERT", live)
        self.assertNotIn("secrets: inherit", live)
        caller = jobs["windows-binaries"]
        standalone = workflow_jobs("app-binaries")["windows"]
        for job in (caller, standalone):
            self.assertIn("uses: ./.github/workflows/windows-binaries.yml", job)
            self.assertNotIn("needs:", job)
            self.assertNotIn("secrets: inherit", job)
        self.assertIn("WIN_CERT_PFX", caller)
        self.assertNotIn("WIN_CERT", standalone)
        checks = workflow_jobs("windows-binaries")
        package = checks["windows-package"]
        self.assertNotIn("needs:", package)
        self.assertNotIn("gh release upload", package)
        self.assertIn("contents: read", package)
        build = step_named(package, "Build Windows")
        self.assertIn("pubspec.yaml", build)
        self.assertIn("APP_VERSION=", build)
        self.assertIn("GIT_HASH=", build)
        self.assertIn("crisp_file_drag_data_test.exe", package)
        archive = step_named(package, "Verify native pane ZIP creation and queue progress")
        self.assertIn("test/archive_zip_creation_live_test.dart", archive)
        self.assertLess(package.index(archive), package.index("Package Windows build"))
        parallel = step_named(package, "Verify parallel Windows uploads from panes and native drops")
        self.assertIn("uses: ./.github/actions/windows-uploads", parallel)
        uploads = (ROOT / ".github/actions/windows-uploads/action.yml").read_text()
        self.assertIn("Get-FileHash", uploads)
        self.assertIn("tool/run_provider_acceptance.py --parallel-uploads", uploads)
        self.assertLess(package.index(parallel), package.index("Package Windows build"))
        self.assertIn("check_distribution_components.py", package)
        bundle = step_named(package, "Package Windows build")
        name = re.search(r'set\(BINARY_NAME "([^"]+)"', (ROOT / "windows/CMakeLists.txt").read_text())[1]
        for file in (name + ".exe", "flutter_windows.dll", "data/app.so", "data/icudtl.dat"):
            self.assertIn(file, bundle)
        upload = jobs["build-windows"]
        verify = checks["windows-verify"]
        self.assertIn("needs: windows-package", verify)
        self.assertIn("runs-on: windows-latest", verify)
        self.assertIn("tool/verify_windows_distribution.py --disposable-runner", verify)
        self.assertIn("needs: [test, create-release, windows-binaries, qualify-windows-live]", upload)
        self.assertIn("actions/download-artifact@", upload)
        self.assertNotIn("name: crispcloud-windows-x64\n", package)
        for job in (package, verify):
            self.assertIn("name: crispcloud-windows-candidate\n", job)
            self.assertNotIn("gh release upload", job)
        self.assertLess(verify.index("tool/verify_windows_distribution.py --disposable-runner"),
                        verify.index("name: crispcloud-windows-x64\n"))
        for job in (verify, upload):
            self.assertIn("name: crispcloud-windows-x64\n", job)
        self.assertIn(
            'gh release upload "$RELEASE_TAG" crispcloud-windows-x64.zip crispcloud-windows-x64-setup.exe',
            upload,
        )
        self.assertIn("crispcloud-windows-x64-setup.exe", release.REQUIRED_ASSETS)

    @unittest.skipUnless(shutil.which("bash"), "workflow uses Bash")
    def test_candidate_tags_cannot_publish_as_stable(self):
        job = workflow_jobs("release")["create-release"]
        meta = script(step_named(job, "Determine tag and release flags"))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "pubspec.yaml").write_text("version: 1.3.15+64\n")
            output = root / "outputs"
            for event, tag, expected in [
                ("push", "v1.3.15-rc.1", "true"),
                ("workflow_dispatch", "v1.3.15-rc.2", "true"),
                ("push", "v1.3.15", "false"),
                ("push", "v1.3.14", None),
                ("push", "v1.3.15-rc.invalid", None),
            ]:
                with self.subTest(event=event, tag=tag):
                    output.write_text("")
                    env = dict(os.environ, GITHUB_EVENT_NAME=event, GITHUB_OUTPUT=str(output),
                               GITHUB_REF="refs/tags/" + tag, REQUESTED_TAG=tag,
                               REQUESTED_PRERELEASE="false")
                    result = subprocess.run(["bash", "-c", meta], cwd=root, env=env, capture_output=True)
                    if expected is None:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertEqual(output.read_text(), "")
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(output.read_text().splitlines(), [
                            "app_version=1.3.15+64", "tag=" + tag, "is_prerelease=" + expected])

    def test_stable_release_uses_versioned_notes_and_binary_revision(self):
        changelog = script(step_named(workflow_jobs("release")["create-release"], "Generate changelog"))
        self.assertIn('"$TAG" == "v$VERSION"', changelog)
        self.assertIn('cp "docs/releases/$VERSION.md" changelog.md', changelog)
        self.assertIn('git rev-parse HEAD', changelog)

    def test_unsigned_ios_zip_required_and_staged_before_optional_signing(self):
        ios = workflow_jobs("release")["build-ios"]
        steps = job_steps(ios)
        archive = step_named(ios, "Archive unsigned .app")
        upload = next(s for s in steps if "name: crispcloud-ios-nosign" in s)
        to_release = step_named(ios, "Upload to Release")
        signing = step_named(ios, "Install signing credentials")
        build = step_named(ios, "Build iOS (migrate plugins, no codesign)")
        self.assertIn("crispcloud-ios-nosign.zip", release.REQUIRED_ASSETS)
        self.assertLess(steps.index(build), steps.index(archive))
        self.assertLess(steps.index(archive), steps.index(upload))
        self.assertLess(steps.index(upload), steps.index(to_release))
        self.assertLess(steps.index(to_release), steps.index(signing))
        for step in (archive, upload, to_release):
            self.assertNotIn("        if:", step)
        self.assertIn("if-no-files-found: error", upload)
        self.assertIn("check_distribution_components.py", archive)
        self.assertIn("crispcloud-ios-nosign.zip --clobber", to_release)
        self.assertIn("if: env.HAS_APPSTORE_KEY == 'true'", signing)

    def test_android_compile_smokes_require_success_and_known_app_outputs(self):
        for workflow, job, build_step, mode in [
            ("release", "build-android", "Build APK", "release"),
            ("ci", "build-ubuntu", "Build Android debug APK (compile smoke; no release secrets)", "debug"),
        ]:
            with self.subTest(workflow=workflow):
                android = workflow_jobs(workflow)[job]
                build = step_named(android, build_step)
                select = step_named(android, "Find and rename APK")
                self.assertIn(f"flutter build apk --{mode}", build)
                self.assertNotIn("|| true", build)
                self.assertNotIn("find .", select)
                for path in (f"build/app/outputs/flutter-apk/app-{mode}.apk",
                             f"build/app/outputs/apk/{mode}/app-{mode}.apk"):
                    self.assertIn(path, build)
                    self.assertIn(path, select)
                self.assertLess(build.index("rm -f"), build.index("flutter build apk"))
                self.assertIn('[ -s "$CANDIDATE" ]', select)
        stable = workflow_jobs("release")["build-android"]
        self.assertIn('if [ "$SIZE" -lt 5000000 ]', stable)
        self.assertIn("verify_android_signing.py --apksigner", stable)
        self.assertIn("        if: always()", step_named(stable, "Remove temporary Android signing material"))

    def test_android_release_builds_regenerate_the_plugin_registrant(self):
        # flutter build --no-pub skips the release-mode plugin regeneration and
        # compiles the committed debug registrant, which names the dev-only
        # integration_test plugin that release builds leave out.
        for workflow, job, build_step in [
            ("release", "build-android", "Build APK"),
            ("nightly", "build-android", "Build APK"),
            ("google-play-bundle", "build", "Build signed Android App Bundle"),
        ]:
            with self.subTest(workflow=workflow):
                build = step_named(workflow_jobs(workflow)[job], build_step)
                self.assertRegex(build, r"flutter build (apk|appbundle) --release")
                self.assertNotIn("--no-pub", build.split("run: |", 1)[1].replace("No --no-pub", ""))

    @unittest.skipUnless(sys.platform.startswith("linux") and shutil.which("bash")
                         and shutil.which("truncate"), "requires Linux shell tools from Android CI")
    def test_android_build_script_rejects_failure_stale_and_unrelated_outputs(self):
        for workflow, job, build_step, mode, output in [
            ("release", "build-android", "Build APK", "release", "crispcloud-android.apk"),
            ("ci", "build-ubuntu", "Build Android debug APK (compile smoke; no release secrets)",
             "debug", "crispcloud-android-debug.apk"),
        ]:
            android = workflow_jobs(workflow)[job]
            build = script(step_named(android, build_step)).replace(
                '${{ needs.create-release.outputs.app_version }}', "1.2.3")
            select = script(step_named(android, "Find and rename APK"))
            known = f"build/app/outputs/flutter-apk/app-{mode}.apk"
            secondary = f"build/app/outputs/apk/{mode}/app-{mode}.apk"
            fake = f"mkdir -p {Path(secondary).parent}; truncate -s 5000001 {secondary}"
            cases = [
                ("failing build writes plausible APK", f"{fake}; return 1", False),
                ("successful build produces nothing", "return 0", False),
                ("successful build produces expected APK", fake, True),
            ]
            if mode == "release":
                cases.append(("incomplete APK", f"mkdir -p {Path(secondary).parent}; echo tiny > {secondary}", False))
            for case, flutter, succeeds in cases:
                with self.subTest(workflow=workflow, case=case), tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    # A stale valid-sized output and a broad-find false positive
                    # must not substitute for the current app/Gradle output.
                    for stale in (known, f"unrelated/app-{mode}.apk"):
                        path = root / stale
                        path.parent.mkdir(parents=True, exist_ok=True)
                        with path.open("wb") as stream:
                            stream.truncate(5000001)
                    result = subprocess.run(
                        ["bash", "-eo", "pipefail", "-c",
                         f"flutter() {{ {flutter}; }}\ngit() {{ echo deadbeef; }}\n{build}{select}"],
                        cwd=root, capture_output=True, text=True, timeout=15,
                    )
                    self.assertEqual(result.returncode == 0, succeeds, result.stdout + result.stderr)
                    self.assertEqual((root / output).is_file(), succeeds)
                    self.assertFalse((root / known).exists())
                    if succeeds:
                        self.assertEqual((root / output).stat().st_size, 5000001)

    @unittest.skipUnless(os.name == "posix" and shutil.which("bash") and shutil.which("zip"),
                         "requires POSIX shell and ZIP command from Apple CI")
    def test_unsigned_ios_archive_rejects_missing_incomplete_and_duplicate_bundles(self):
        for workflow, name in [("release", "Archive unsigned .app"), ("ci", "Archive .app for later signing")]:
            archive = script(step_named(workflow_jobs(workflow)["build-ios"], name))
            for case in ("missing", "incomplete", "duplicate", "valid"):
                with self.subTest(workflow=workflow, case=case), tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    (root / "tool").symlink_to(ROOT / "tool", target_is_directory=True)
                    iphoneos = root / "build/ios/iphoneos"
                    iphoneos.mkdir(parents=True)
                    if case != "missing":
                        (iphoneos / "Runner.app").mkdir()
                    if case in ("valid", "duplicate"):
                        (iphoneos / "Runner.app/Info.plist").write_text("plist")
                        (iphoneos / "Runner.app/Runner").write_text("binary")
                    if case == "duplicate":
                        (iphoneos / "Other.app").mkdir()
                        (iphoneos / "Other.app/Info.plist").write_text("plist")
                    result = subprocess.run(
                        ["bash", "-eo", "pipefail", "-c", archive],
                        cwd=root, env={**os.environ, "GITHUB_WORKSPACE": str(root)},
                        capture_output=True, text=True, timeout=15,
                    )
                    output = root / "crispcloud-ios-nosign.zip"
                    succeeds = case == "valid"
                    self.assertEqual(result.returncode == 0, succeeds, result.stdout + result.stderr)
                    self.assertEqual(output.is_file(), succeeds)
                    if succeeds:
                        with zipfile.ZipFile(output) as zipped:
                            self.assertIn("Runner.app/Info.plist", zipped.namelist())
                            self.assertIn("Runner.app/Runner", zipped.namelist())

    def test_release_resolves_link_safety_analyzer_dependencies(self):
        root = Path(__file__).resolve().parents[1]
        workflow = (root / ".github/workflows/release.yml").read_text()
        self.assertIn("(cd packages/crisp_link_safety && dart pub get)", workflow)
        self.assertIn("(cd packages/crisp_link_safety_flutter && flutter pub get)", workflow)


if __name__ == "__main__":
    unittest.main()
