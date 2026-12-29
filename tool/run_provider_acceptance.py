"""Run provider acceptance with disposable loopback DAV and S3 fixtures."""

import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import tempfile
import time

from run_transfer_live_smoke import free_port
from verify_live_tests import verify_live_tests


DOWNLOAD_PREFIX = "Nextcloud parallel downloads"
DOWNLOAD_CASES = [f"{DOWNLOAD_PREFIX} {mode} disk reservation" for mode in ("without", "with")]
UPLOAD_PREFIX = "Nextcloud parallel uploads from"
UPLOAD_CASES = [
    f"{UPLOAD_PREFIX} {case}" for case in (
        "a pane selection",
        "a native drop",
        "a pane selection when the limit rises from one to three",
        "four independent native drops",
        "four independent folder drops",
        "one drop containing four folders",
        "one drop merging four existing folders",
        "two batches sharing an increase from two to four slots",
        "a selection interleaved with existing files",
        "a selection keeping both versions after a late conflict",
        "a selection creating two missing destination levels",
        "a selection sharing one client speed limit",
    )
]


def serve(stack, label, command, port, env):
    process = subprocess.Popen(
        command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env
    )

    def stop():
        if process.poll() is not None:
            return
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)

    stack.callback(stop)
    for _ in range(100):
        if process.poll() is not None:
            raise RuntimeError(f"{label} fixture exited during startup")
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                return
        except OSError:
            time.sleep(0.05)
    raise RuntimeError(f"{label} fixture did not start")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--parallel-uploads", action="store_true",
                        help="Run the pane selection and native file drop concurrency checks only")
    parser.add_argument("--parallel-downloads", action="store_true",
                        help="Check concurrent downloads with and without disk reservation")
    args = parser.parse_args()
    expected = []
    if args.parallel_uploads:
        expected.extend(UPLOAD_CASES)
    if args.parallel_downloads:
        expected.extend(DOWNLOAD_CASES)
    flutter = shutil.which("flutter")
    if not flutter:
        raise SystemExit("Install Flutter to run the disposable provider fixtures.")
    rclone = shutil.which("rclone")
    if not rclone:
        raise SystemExit("Install rclone to run the disposable provider fixtures.")
    with ExitStack() as stack:
        root = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="cc-provider-")))
        # The test process receives only fixture credentials. Ignore inherited
        # acceptance configuration, including other provider accounts.
        env = {
            key: value
            for key, value in os.environ.items()
            if not key.startswith("CC_ACCEPTANCE_")
        }
        env["CC_ACCEPTANCE_MODE"] = "loopback"
        # rclone accepts environment equivalents for server flags. Keep the
        # user's rclone defaults out of the disposable server process.
        server_env = {
            key: value for key, value in env.items()
            if not key.upper().startswith("RCLONE_")
        }
        accounts = ["NEXTCLOUD"]
        if not expected:
            accounts.append("NEXTCLOUD_SECOND")
        for index, prefix in enumerate(accounts):
            user = f"fixture-{index}"
            password = secrets.token_hex(24)
            dav = root / user
            (dav / "remote.php" / "dav" / "files" / user).mkdir(parents=True)
            port = free_port()
            addr = f"127.0.0.1:{port}"
            serve(
                stack, "DAV",
                [rclone, "serve", "webdav", str(dav), "--config", os.devnull,
                 "--addr", addr, "--user", user, "--pass", password],
                port,
                server_env,
            )
            env[f"CC_ACCEPTANCE_{prefix}_URL"] = f"http://{addr}"
            env[f"CC_ACCEPTANCE_{prefix}_USER"] = user
            env[f"CC_ACCEPTANCE_{prefix}_PASSWORD"] = password

        tests = ["test/provider_acceptance_live_test.dart"]
        if expected:
            report = root / "parallel.json"
            prefix = "Nextcloud parallel " if args.parallel_uploads and args.parallel_downloads else (
                UPLOAD_PREFIX if args.parallel_uploads else DOWNLOAD_PREFIX
            )
            tests.extend(["--plain-name", prefix, "--file-reporter", f"json:{report}"])
        else:
            tests.append("test/provider_enhancements_live_test.dart")
            # An independent S3 server checks the URLs issued by the adapter.
            # The in-process mock in the queue tests does not validate signatures.
            bucket = "crispcloud-acceptance"
            s3 = root / "s3"
            (s3 / bucket).mkdir(parents=True)
            port = free_port()
            addr = f"127.0.0.1:{port}"
            key, secret = secrets.token_hex(10), secrets.token_hex(20)
            serve(
                stack, "S3",
                [rclone, "serve", "s3", str(s3), "--config", os.devnull,
                 "--addr", addr, "--auth-key", f"{key},{secret}"],
                port,
                server_env,
            )
            env.update(
                CC_ACCEPTANCE_S3_URL=f"http://{addr}",
                CC_ACCEPTANCE_S3_BUCKET=bucket,
                CC_ACCEPTANCE_S3_KEY=key,
                CC_ACCEPTANCE_S3_SECRET=secret,
            )
        result = subprocess.run(
            [flutter, "test", "--no-pub", "-j", "1", "--tags", "live",
             "--run-skipped", "-r", "expanded",
             *tests],
            cwd=Path(__file__).resolve().parents[1],
            env=env,
        )
        if expected and result.returncode == 0:
            verify_live_tests(report, expected)
        return result.returncode


if __name__ == "__main__":
    raise SystemExit(main())
