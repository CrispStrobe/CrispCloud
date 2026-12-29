"""Run the transfer contracts against disposable loopback OpenSSH and WebDAV."""

import getpass
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import tempfile
import time


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def launch(processes, command, port, log):
    process = subprocess.Popen(command, stdout=log, stderr=log)
    processes.append(process)
    for _ in range(100):
        if process.poll() is not None:
            log.seek(0)
            raise RuntimeError(log.read())
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                return
        except OSError:
            time.sleep(0.05)
    raise RuntimeError(f"Fixture did not bind port {port}")


def main():
    sshd, rclone = shutil.which("sshd"), shutil.which("rclone")
    if not sshd or not rclone:
        raise SystemExit("Install OpenSSH and rclone to run these loopback tests.")
    with tempfile.TemporaryDirectory(prefix="cc-transfer-", dir=Path.home()) as tmp:
        root = Path(tmp)
        for key in ["host", "client"]:
            subprocess.run(
                ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(root / key)],
                check=True,
            )
        user = getpass.getuser()
        ssh = free_port()
        config = root / "sshd.conf"
        config.write_text(
            f"""Port {ssh}
ListenAddress 127.0.0.1
HostKey {root}/host
PidFile {root}/sshd.pid
AuthorizedKeysFile {root}/client.pub
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowUsers {user}
DisableForwarding yes
PermitTTY no
Subsystem sftp internal-sftp
ForceCommand internal-sftp
"""
        )
        processes = []
        try:
            with (root / "log").open("w+") as log:
                launch(processes, [sshd, "-D", "-e", "-f", str(config)], ssh, log)
                dav = free_port()
                password = secrets.token_urlsafe(24)
                (root / "dav").mkdir()
                launch(
                    processes,
                    [
                        rclone,
                        "serve",
                        "webdav",
                        str(root / "dav"),
                        "--config",
                        os.devnull,
                        "--addr",
                        f"127.0.0.1:{dav}",
                        "--user",
                        "fixture",
                        "--pass",
                        password,
                    ],
                    dav,
                    log,
                )
                env = dict(
                    os.environ,
                    CRISPCLOUD_TRANSFER_FIXTURE="loopback",
                    SFTP_HOST="127.0.0.1",
                    SFTP_USER=user,
                    SFTP_PORT=str(ssh),
                    SFTP_TEST_ROOT=str(root.resolve()),
                    SFTP_PRIVATE_KEY_FILE=str(root / "client"),
                    WEBDAV_URL=f"http://127.0.0.1:{dav}",
                    WEBDAV_USER="fixture",
                    WEBDAV_PASSWORD=password,
                )
                subprocess.run(
                    [
                        "flutter",
                        "test",
                        "--no-pub",
                        "--concurrency=1",
                        "--tags",
                        "live",
                        "--run-skipped",
                        "-r",
                        "expanded",
                        "test/sftp_live_test.dart",
                        "test/webdav_live_test.dart",
                    ],
                    env=env,
                    check=True,
                    cwd=Path(__file__).resolve().parents[1],
                )
        except subprocess.CalledProcessError:
            for line in (root / "log").read_text().splitlines():
                if "Authentication" in line or "refused" in line or "Failed" in line:
                    print(line)
            raise
        finally:
            for process in processes:
                process.terminate()
                process.wait(timeout=10)


if __name__ == "__main__":
    main()
