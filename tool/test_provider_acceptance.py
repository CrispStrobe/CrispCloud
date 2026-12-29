"""Portable fixture command and diagnostics regression tests."""
from contextlib import ExitStack
from pathlib import Path
import os
import sys
import unittest

from run_provider_acceptance import rclone_server_command, serve
from run_transfer_live_smoke import free_port


class ProviderFixtureTest(unittest.TestCase):
    def test_explicit_memory_config_for_both_servers(self):
        for kind in ("webdav", "s3"):
            with self.subTest(kind=kind):
                self.assertEqual(
                    rclone_server_command("rclone", kind, Path("fixture"), "--addr", "127.0.0.1:123"),
                    ["rclone", "serve", kind, "fixture", "--config=", "--addr", "127.0.0.1:123"],
                )

    def test_failure_retains_exit_and_redacts_credentials(self):
        secret = "synthetic-fixture-secret"
        with ExitStack() as stack:
            with self.assertRaises(RuntimeError) as failure:
                serve(stack, "DAV", [sys.executable, "-c",
                    f"import sys; print('startup failure {secret}', file=sys.stderr); sys.exit(7)"],
                    free_port(), os.environ.copy(), redact=(secret,))
            message = str(failure.exception)
            self.assertIn("exit 7", message)
            self.assertIn("startup failure <redacted>", message)
            self.assertNotIn(secret, message)


if __name__ == "__main__":
    unittest.main()
