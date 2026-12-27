"""Exercise the actual grouped runner in a disposable project."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


TOOLS = Path(__file__).resolve().parent


@unittest.skipUnless(
    shutil.which("bash") and shutil.which("timeout"), "needs bash and timeout"
)
class GroupedRunnerTests(unittest.TestCase):
    def test_timeout_preserves_uncommitted_dependencies_for_next_group(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "tool").mkdir()
            (root / "test").mkdir()
            for name in ("first", "second"):
                (root / "test" / f"{name}_test.dart").touch()
            shutil.copyfile(
                TOOLS / "run_test_groups.sh", root / "tool/run_test_groups.sh"
            )
            shutil.copyfile(TOOLS / "with_ci_system_sqlite.py", root / "tool/sqlite.py")
            # Exercise Linux hook insertion even on hosts without Linux SQLite.
            (root / "tool/with_ci_system_sqlite.py").write_text(
                "import sys\nfrom sqlite import run_with_system_sqlite\n"
                "assert sys.argv[1] == 'timeout'\n"
                "sys.exit(run_with_system_sqlite(sys.argv[1:]))\n"
            )
            original = b"name: sample\ndependencies:\n  local_change: 1.0.0\n"
            (root / "pubspec.yaml").write_bytes(original)
            # Guard against restoring a Git revision over the working copy.
            git = root / "git"
            git.write_text('#!/bin/sh\nif [ "$1" = checkout ]; then touch reset; fi\n')
            git.chmod(0o700)
            flutter = root / "flutter"
            flutter.write_text(
                "#!/bin/sh\nset -e\n"
                "grep -q 'local_change: 1.0.0' pubspec.yaml\n"
                "grep -q 'source: system' pubspec.yaml\n"
                'echo "$*" >> calls\n'
                'case "$*" in *first_test.dart*) exec sleep 15 ;; esac\n'
            )
            flutter.chmod(0o700)
            result = subprocess.run(
                ["bash", "tool/run_test_groups.sh", "--groups", "2", "--limit", "1s"],
                cwd=root,
                env=dict(os.environ, PATH=str(root) + os.pathsep + os.environ["PATH"]),
                capture_output=True,
                text=True,
                timeout=12,
            )
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("Test group(s) failed: 1 of 2", result.stdout, result.stderr)
            self.assertFalse((root / "reset").exists())
            self.assertEqual((root / "pubspec.yaml").read_bytes(), original)
            calls = (root / "calls").read_text().splitlines()
            self.assertEqual(len(calls), 2)
            self.assertIn("first_test.dart", calls[0])
            self.assertIn("second_test.dart", calls[1])


if __name__ == "__main__":
    unittest.main()
