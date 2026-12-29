"""Exercise the local Git operations behind sibling refreshes."""

import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import refresh_siblings as refresh


class RefreshTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "host"
        self.root.mkdir()
        root = patch.object(refresh, "ROOT", self.root)
        root.start()
        self.addCleanup(root.stop)
        # Git helpers normally default to the actual tool's workspace.
        original_run = refresh.run
        original_git = refresh.git

        def run(*args, cwd=self.root, **kwargs):
            return original_run(*args, cwd=cwd, **kwargs)

        def git(*args, cwd=self.root):
            return original_git(*args, cwd=cwd)

        for name, value in (("run", run), ("git", git)):
            override = patch.object(refresh, name, value)
            override.start()
            self.addCleanup(override.stop)
        refresh.git("init", "--initial-branch=main")
        refresh.git("config", "user.name", "Test")
        refresh.git("config", "user.email", "test@example.invalid")

    def commit(self, text):
        (self.root / "text").write_text(text)
        refresh.git("add", "text")
        refresh.git("commit", "-m", text)
        return refresh.git("rev-parse", "HEAD")

    def test_selects_forward_only_candidates(self):
        old = self.commit("old")
        pin = self.commit("pinned feature commits")
        next_tip = self.commit("next feature commits")
        self.assertEqual(refresh.choose_revision(self.root, pin, old, next_tip),
                         (next_tip, "ahead"))
        self.assertEqual(refresh.choose_revision(self.root, pin, next_tip, pin),
                         (next_tip, "ahead"))
        self.assertEqual(refresh.choose_revision(self.root, pin, old), (old, "behind"))
        self.assertEqual(refresh.choose_revision(self.root, pin, old, pin), (pin, "same"))
        refresh.git("checkout", "--detach", old)
        divergent = self.commit("unmerged main work")
        with self.assertRaisesRegex(refresh.RefreshError, "diverged"):
            refresh.choose_revision(self.root, pin, divergent, next_tip)

    def test_pin_edit_validates_all_manifest_occurrences(self):
        pin = "a" * 40
        successor = "b" * 40
        manifest = self.root / "pubspec.yaml"
        manifest.write_bytes(
            f"      url: https://github.com/CrispStrobe/libdbm\r\n"
            f"      ref: {pin}\r\n"
            f"      url: https://github.com/elsewhere/libdbm\r\n"
            f"      ref: {pin}\r\n".encode()
        )
        self.assertEqual(refresh.current_pin("libdbm"), pin)
        refresh.update_pins("libdbm", successor)
        self.assertEqual(refresh.current_pin("libdbm"), successor)
        self.assertIn(f"      ref: {pin}\r\n".encode(), manifest.read_bytes())
        manifest.write_text(manifest.read_text().replace(successor, "main"))
        with self.assertRaisesRegex(refresh.RefreshError, "Unexpected number"):
            refresh.current_pin("libdbm")

    def test_reports_legacy_parser_drift_without_preparing_a_patch(self):
        manifest = self.root / refresh.LEGACY
        manifest.parent.mkdir(parents=True)
        manifest.write_text(json.dumps({
            "repository": "CrispStrobe/legacy-doc-parser", "commit": "a" * 40,
        }))
        with patch.object(refresh, "git", return_value=f'{"b" * 40}\trefs/heads/main'), \
                patch.object(refresh, "report") as summary:
            self.assertIsNone(refresh.detect("legacy-doc-parser"))
        self.assertIn("requires manual review", summary.call_args.args[0])

    def test_filen_uses_only_the_published_archive_record_and_pub_dev(self):
        manifest = self.root / refresh.FILEN / "UPSTREAM.md"
        manifest.parent.mkdir(parents=True)
        manifest.write_text("<https://pub.dev/api/archives/filen_client-0.2.2.tar.gz>")
        release = b'{"latest": {"version": "0.2.3"}}'
        with patch.object(refresh, "run", return_value=release) as request, \
                patch.object(refresh, "report") as summary:
            self.assertIsNone(refresh.detect("filen-client"))
        self.assertEqual(request.call_args.args[-1], "https://pub.dev/api/packages/filen_client")
        self.assertEqual(request.call_count, 1)
        self.assertIn("0.2.2. Latest on pub.dev is 0.2.3", summary.call_args.args[0])

    def test_madedit_only_tracks_pinned_review_branch(self):
        package = self.root / refresh.MADEDIT
        package.mkdir(parents=True)
        revision = "a" * 40
        (package / "FORK.json").write_text(json.dumps({
            "repository": "https://github.com/CrispStrobe/madedit2",
            "revision": revision, "path": refresh.MADEDIT,
        }))
        (package / "UPSTREAM.md").write_text("Pinned review branch: `fix/fixture`\n")
        ref = "refs/heads/fix/fixture"
        with patch.object(refresh, "git", side_effect=["", f"{revision}\t{ref}"]) as git, \
                patch.object(refresh, "report") as summary:
            self.assertIsNone(refresh.detect("madedit2"))
        git.assert_called_with("ls-remote", "--exit-code", "https://github.com/CrispStrobe/madedit2", ref)
        self.assertIn("verify the vendored package manually", summary.call_args.args[0])

    def test_office_refresh_allows_only_the_revision_declaration(self):
        self.assertTrue(refresh.allowed_path("office", refresh.office.SOURCE_REVISION))
        self.assertFalse(refresh.allowed_path("office", "lib/services/office_device_export.dart"))

    def test_rejects_artifact_that_changes_unrelated_paths(self):
        self.commit("initial")
        refresh.git("add", "-N", "text")
        manifest = self.root / ".github/workflows/overwrite.yml"
        manifest.parent.mkdir(parents=True)
        manifest.write_text("changed")
        refresh.git("add", "--all")
        with self.assertRaisesRegex(refresh.RefreshError, "Unexpected staged paths"):
            refresh.validate_index("office")

    def test_pr_publishes_exact_tree_and_retries_after_push(self):
        before, revision = "a" * 40, "b" * 40
        manifest = self.root / "pubspec.yaml"
        manifest.write_text(
            "      url: https://github.com/CrispStrobe/libdbm\n"
            f"      ref: {before}\n"
        )
        refresh.git("add", "pubspec.yaml")
        base = self.commit("base")
        remote = self.root.parent / "remote.git"
        refresh.run("git", "init", "--bare", str(remote))
        refresh.git("remote", "add", "origin", str(remote))
        refresh.git("push", "origin", "HEAD:refs/heads/main")

        artifact = self.root.parent / "artifact"
        artifact.mkdir()
        refresh.update_pins("libdbm", revision)
        refresh.git("add", "pubspec.yaml")
        (artifact / "change.patch").write_bytes(refresh.run(
            "git", "diff", "--cached", "--binary", capture=True,
        ))
        (artifact / "change.json").write_text(json.dumps({
            "source": "libdbm", "before": before, "revision": revision, "base": base,
        }))
        refresh.git("restore", "--source=HEAD", "--staged", "--worktree", "pubspec.yaml")

        commands = []
        original_run = refresh.run

        def run(*args, **kwargs):
            if args[:3] == ("gh", "api", "--method"):
                return b"[]"
            if args[:3] == ("gh", "pr", "create"):
                commands.append(args)
                return b"https://github.com/CrispStrobe/CrispCloud/pull/42\n"
            return original_run(*args, **kwargs)

        branch = refresh.branch_name("libdbm", revision)
        with patch.object(refresh, "run", run), patch.dict(os.environ, {"GH_TOKEN": "fixture"}):
            with self.assertRaisesRegex(refresh.RefreshError, "Artifact disagrees"):
                refresh.publish("libdbm", artifact, "CrispStrobe/CrispCloud", "main", "c" * 40)
            refresh.publish("libdbm", artifact, "CrispStrobe/CrispCloud", "main", revision)
            first_commit = refresh.git("rev-parse", branch, cwd=remote)
            refresh.git("reset", "HEAD")
            refresh.publish("libdbm", artifact, "CrispStrobe/CrispCloud", "main", revision)
            self.assertEqual(refresh.git("rev-parse", branch, cwd=remote), first_commit)
            refresh.git("reset", "HEAD")
            with patch.object(refresh, "report") as summary:
                refresh.publish("libdbm", artifact, "CrispStrobe/CrispCloud", "main", revision,
                                branch_only=True)
                self.assertIn(f"compare/main...{branch}?expand=1", summary.call_args.args[0])

        self.assertEqual(refresh.git("rev-parse", "main", cwd=remote), base)
        self.assertIn(revision, refresh.git("show", f"{branch}:pubspec.yaml", cwd=remote))
        self.assertEqual(len(commands), 2)
        self.assertIn(branch, commands[0])


if __name__ == "__main__":
    unittest.main()
