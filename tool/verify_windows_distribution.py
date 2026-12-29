#!/usr/bin/env python3
"""Verify a packaged CrispCloud release in a disposable Windows desktop session."""

import argparse
import ctypes
from ctypes import wintypes
import hashlib
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import time
import zipfile


APP_ID = "{361FA60A-41A1-469B-B52B-B97FD90990BC}"
UNINSTALL_KEY = rf"Software\Microsoft\Windows\CurrentVersion\Uninstall\{APP_ID}_is1"
APP_FILES = (
    "crisp_cloud.exe",
    "flutter_windows.dll",
    "data/app.so",
    "data/icudtl.dat",
    "msvcp140.dll",
    "vcruntime140.dll",
    "vcruntime140_1.dll",
)
SETUP_FLAGS = ("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART")
FIRST_RUN = "Credential setup UI rendered"
MAIN_SHELL = "Application shell rendered after"
FATAL_STARTUP = (
    "Critical error creating config service",
    "Credential storage startup failed",
    "Credential policy check failed",
    "Credential vault inspection failed",
)
MIB = 1024 * 1024
LIMITS = {
    "fresh_startup_ms": 10_000,
    "warm_startup_median_ms": 6_000,
    "peak_working_set_mib": 400,
}


def verify_hash(path, expected):
    if not isinstance(expected, str) or not re.fullmatch(r"[a-fA-F0-9]{64}", expected):
        raise ValueError(f"{path.name} requires a SHA-256 pin.")
    with path.open("rb") as stream:
        actual = hashlib.file_digest(stream, "sha256").hexdigest()
    if actual != expected.lower():
        raise ValueError(f"SHA-256 mismatch for {path.name}.")
    return actual


def version_tuple(version):
    if not re.fullmatch(r"\d+(?:\.\d+){2,3}", version):
        raise ValueError(f"Unexpected installer version {version!r}.")
    parts = tuple(map(int, version.split(".")))
    return parts + (0,) * (4 - len(parts))


def install_state(required=True):
    import winreg

    try:
        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER,
            UNINSTALL_KEY,
            0,
            winreg.KEY_READ | winreg.KEY_WOW64_64KEY,
        ) as key:
            return {
                name: winreg.QueryValueEx(key, name)[0]
                for name in (
                    "DisplayVersion",
                    "InstallLocation",
                    "QuietUninstallString",
                )
            }
    except FileNotFoundError:
        if required:
            raise RuntimeError(
                "CrispCloud's per-user installer registration is missing."
            ) from None
        return None


def run_setup(installer, target, logfile):
    subprocess.run(
        [str(installer), *SETUP_FLAGS, f"/DIR={target}", f"/LOG={logfile}"],
        check=True,
        timeout=180,
        cwd=installer.parent,
    )
    state = install_state()
    if Path(state["InstallLocation"]).resolve() != target.resolve():
        raise RuntimeError("Installer registered a different installation directory.")
    for name in APP_FILES:
        path = target / name
        if not path.is_file() or path.stat().st_size == 0:
            raise RuntimeError(f"Missing or empty installed file {name}.")
    return state


def uninstall(target, logfile):
    command = install_state()["QuietUninstallString"]
    executable = re.match(r'^"([^"]+)"(?:\s|$)', command)
    if executable is None:
        raise RuntimeError("Unexpected uninstall registration.")
    path = Path(executable[1]).resolve()
    if path.parent != target.resolve() or not re.fullmatch(r"unins\d+\.exe", path.name):
        raise RuntimeError("Uninstaller is outside the disposable installation.")
    subprocess.run(
        [str(path), *SETUP_FLAGS, f"/LOG={logfile}"],
        check=True,
        timeout=180,
        cwd=target.parent,
    )
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if install_state(required=False) is None and not any(
            (target / file).exists() for file in APP_FILES
        ):
            return
        time.sleep(0.1)
    raise RuntimeError(
        "Uninstall left the registration or installed application files in place."
    )


class ProcessMemoryCounters(ctypes.Structure):
    _fields_ = [
        ("cb", wintypes.DWORD),
        ("PageFaultCount", wintypes.DWORD),
        *(
            (name, ctypes.c_size_t)
            for name in (
                "PeakWorkingSetSize",
                "WorkingSetSize",
                "QuotaPeakPagedPoolUsage",
                "QuotaPagedPoolUsage",
                "QuotaPeakNonPagedPoolUsage",
                "QuotaNonPagedPoolUsage",
                "PagefileUsage",
                "PeakPagefileUsage",
            )
        ),
    ]


class WindowsDesktop:
    def __init__(self):
        self.user32 = ctypes.WinDLL("user32", use_last_error=True)
        self.kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        self.psapi = ctypes.WinDLL("psapi", use_last_error=True)

        self.user32.FindWindowW.argtypes = [wintypes.LPCWSTR, wintypes.LPCWSTR]
        self.user32.FindWindowW.restype = wintypes.HWND
        self.user32.GetWindowThreadProcessId.argtypes = [
            wintypes.HWND,
            ctypes.POINTER(wintypes.DWORD),
        ]
        self.user32.GetWindowThreadProcessId.restype = wintypes.DWORD
        self.user32.IsWindowVisible.argtypes = [wintypes.HWND]
        self.user32.IsWindowVisible.restype = wintypes.BOOL
        self.user32.PostMessageW.argtypes = [
            wintypes.HWND,
            wintypes.UINT,
            wintypes.WPARAM,
            wintypes.LPARAM,
        ]
        self.user32.PostMessageW.restype = wintypes.BOOL

        self.kernel32.OpenProcess.argtypes = [
            wintypes.DWORD,
            wintypes.BOOL,
            wintypes.DWORD,
        ]
        self.kernel32.OpenProcess.restype = wintypes.HANDLE
        self.kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        self.kernel32.CloseHandle.restype = wintypes.BOOL
        self.psapi.GetProcessMemoryInfo.argtypes = [
            wintypes.HANDLE,
            ctypes.POINTER(ProcessMemoryCounters),
            wintypes.DWORD,
        ]
        self.psapi.GetProcessMemoryInfo.restype = wintypes.BOOL

    def app_window(self, pid=None):
        window = self.user32.FindWindowW("FLUTTER_RUNNER_WIN32_WINDOW", "CrispCloud")
        if window and pid is not None:
            owner = wintypes.DWORD()
            self.user32.GetWindowThreadProcessId(window, ctypes.byref(owner))
            if owner.value != pid or not self.user32.IsWindowVisible(window):
                return None
        return window

    def peak_working_set_mib(self, pid):
        process = self.kernel32.OpenProcess(0x0400 | 0x0010, False, pid)
        if not process:
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            counters = ProcessMemoryCounters()
            counters.cb = ctypes.sizeof(counters)
            if not self.psapi.GetProcessMemoryInfo(
                process, ctypes.byref(counters), counters.cb
            ):
                raise ctypes.WinError(ctypes.get_last_error())
            return counters.PeakWorkingSetSize / MIB
        finally:
            self.kernel32.CloseHandle(process)

    def close_app(self, window):
        if not self.user32.PostMessageW(window, 0x0010, 0, 0):  # WM_CLOSE
            raise ctypes.WinError(ctypes.get_last_error())


def launch(desktop, executable, logfile, ready_marker):
    with logfile.open("wb") as stream:
        started = time.monotonic()
        process = subprocess.Popen(
            [str(executable)],
            cwd=executable.parent,
            stdout=stream,
            stderr=subprocess.STDOUT,
        )
        try:
            while time.monotonic() - started < 30:
                log = verify_startup_log(logfile)
                window = desktop.app_window(process.pid)
                if process.poll() is not None:
                    raise RuntimeError(
                        f"CrispCloud exited during startup with status {process.returncode}."
                    )
                if window and ready_marker in log:
                    break
                time.sleep(0.05)
            else:
                raise RuntimeError(
                    f"CrispCloud did not show a ready window. See {logfile.name}."
                )
            startup_ms = round((time.monotonic() - started) * 1000)
            time.sleep(2)
            verify_startup_log(logfile)
            if process.poll() is not None:
                raise RuntimeError(
                    f"CrispCloud exited after startup with status {process.returncode}."
                )
            memory = desktop.peak_working_set_mib(process.pid)
            closing = time.monotonic()
            desktop.close_app(window)
            status = process.wait(timeout=15)
            verify_startup_log(logfile)
            if status != 0:
                raise RuntimeError(
                    f"CrispCloud exited after WM_CLOSE with status {status}."
                )
            return {
                "startup_ms": startup_ms,
                "peak_working_set_mib": round(memory, 2),
                "shutdown_ms": round((time.monotonic() - closing) * 1000),
            }
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=10)


def verify_startup_log(path):
    log = path.read_text(encoding="utf-8", errors="replace")
    for marker in FATAL_STARTUP:
        if marker in log:
            raise RuntimeError(f"{marker}. See {path.name}.")
    return log


def startup_statistics(fresh, warm):
    return {
        "fresh_startup_ms": fresh["startup_ms"],
        "warm_startup_median_ms": statistics.median(
            sample["startup_ms"] for sample in warm
        ),
        "peak_working_set_mib": max(
            sample["peak_working_set_mib"] for sample in [fresh, *warm]
        ),
        "warm_peak_working_set_mib": max(
            sample["peak_working_set_mib"] for sample in warm
        ),
    }


def performance_findings(summary, baseline=None):
    warnings = [
        f"{key}={summary[key]} exceeds provisional budget {limit}"
        for key, limit in LIMITS.items()
        if summary[key] > limit
    ]
    failures = []
    if baseline:
        for key, allowance in (
            ("warm_startup_median_ms", 500),
            ("warm_peak_working_set_mib", 32),
        ):
            limit = baseline[key] * 1.30 + allowance
            if summary[key] > limit:
                failures.append(
                    f"{key}={summary[key]} exceeds prior-release tolerance {limit:.2f}"
                )
    return warnings, failures


def _check_machine(name, header):
    """Check the format shipped by the Flutter Windows x64 release build."""
    if name == "data/app.so":
        if header[:6] != b"\x7fELF\x02\x01" or header[18:20] != b"\x3e\x00":
            raise ValueError(f"{name} must be a little-endian x64 AOT image.")
        return
    offset = int.from_bytes(header[60:64], "little")
    if (
        header[:2] != b"MZ"
        or offset < 64
        or header[offset : offset + 6] != b"PE\0\0\x64\x86"
        or header[offset + 24 : offset + 26] != b"\x0b\x02"
    ):
        raise ValueError(f"{name} must be a Windows x64 PE32+ binary.")


def verify_portable(archive, *, destination=None):
    """Verify all bytes and architecture before launching a portable build."""
    hashes = {}
    seen = set()
    with zipfile.ZipFile(archive) as portable:
        for member in portable.infolist():
            name = member.filename.replace("\\", "/")
            parts = name.removesuffix("/").split("/")
            key = name.removesuffix("/").casefold()
            if (
                any(
                    part in ("", ".", "..")
                    or part.endswith((" ", "."))
                    or re.search(r'[<>:"|?*\x00-\x1f]', part)
                    or re.fullmatch(
                        r"(?i)(?:con|nul|prn|aux|com[1-9]|lpt[1-9])(?:\..*)?", part
                    )
                    for part in parts
                )
                or key in seen
                or member.external_attr >> 28 == 0o12
            ):
                raise ValueError(f"Unsafe or ambiguous Windows ZIP entry {name!r}.")
            seen.add(key)
            if member.is_dir():
                continue
            with portable.open(member) as source:
                header = source.read(65536)
                if key == "data/app.so" or (
                    len(parts) == 1 and key.endswith((".dll", ".exe"))
                ):
                    _check_machine(key, header)
                if key in APP_FILES and not header:
                    raise ValueError(f"Empty ZIP member {name}.")
                digest = hashlib.sha256(header)
                for chunk in iter(lambda: source.read(1024 * 1024), b""):
                    digest.update(chunk)
                hashes[name] = digest.hexdigest()
        # Windows resolves DLLs case-insensitively. Keep the original ZIP
        # spelling for payload comparisons on case-sensitive test hosts.
        missing = sorted(set(APP_FILES).difference(name.casefold() for name in hashes))
        if missing:
            raise ValueError(f"Missing ZIP members: {', '.join(missing)}")
        if destination is not None:
            destination.mkdir()
            portable.extractall(destination)
    return hashes


def verify_installed_payload(target, hashes):
    # The installer adds its own uninstaller. Every portable file must also
    # exist, byte for byte, in the installed application.
    for name, digest in hashes.items():
        verify_hash(target / name, digest)


def verify_release(args):
    desktop = WindowsDesktop()
    profile = Path(os.environ["APPDATA"]) / "CrispStrobe" / "CrispCloud"
    if (
        profile.exists()
        or desktop.app_window()
        or install_state(required=False) is not None
    ):
        raise RuntimeError(
            "Windows verification requires a clean disposable desktop user."
        )

    artifacts = args.artifacts.resolve()
    evidence = args.evidence.resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    package = json.loads(
        (artifacts / "windows-package.json").read_text(encoding="utf-8-sig")
    )
    candidate = artifacts / "crispcloud-windows-x64-setup.exe"
    verify_hash(candidate, package["installer_sha256"])
    if args.prior:
        prior = args.prior.resolve()
        prior_hash = verify_hash(prior, args.prior_sha256)
    else:
        prior = artifacts / "crispcloud-windows-upgrade-fixture.exe"
        prior_hash = verify_hash(prior, package["fixture_sha256"])

    portable = artifacts / "crispcloud-windows-x64.zip"
    verify_hash(portable, package["portable_sha256"])
    unpacked = evidence.parent / "portable CrispCloud"
    hashes = verify_portable(portable, destination=unpacked)
    verify_hash(unpacked / "crisp_cloud.exe", package["executable_sha256"])

    target = evidence.parent / "installed CrispCloud"
    target.mkdir()  # refuses to overwrite an existing installation path
    executable = target / "crisp_cloud.exe"
    state = run_setup(candidate, target, evidence / "install.log")
    if version_tuple(state["DisplayVersion"]) != version_tuple(package["version"]):
        raise RuntimeError("Fresh setup registered the wrong version.")
    verify_installed_payload(target, hashes)
    fresh = launch(desktop, executable, evidence / "fresh-startup.log", FIRST_RUN)
    uninstall(target, evidence / "fresh-uninstall.log")

    # Populate only non-secret preferences in this disposable user. The real
    # startup path must honor the configured credential backend after upgrade.
    profile.mkdir(parents=True, exist_ok=True)
    preferences = profile / "shared_preferences.json"
    seed = {
        "flutter.credential_storage_mode_v1": "systemKeychain",
        "flutter.upgrade_smoke": "preserve",
    }
    preferences.write_text(json.dumps(seed), encoding="utf-8")
    previous = run_setup(prior, target, evidence / "prior-install.log")
    if version_tuple(previous["DisplayVersion"]) >= version_tuple(package["version"]):
        raise RuntimeError(
            "Upgrade test requires a prior installer version below the candidate."
        )
    baseline = [
        launch(desktop, executable, evidence / f"prior-startup-{index}.log", MAIN_SHELL)
        for index in range(1, 4)
    ]
    if not args.prior:
        # The fixture has the same payload. Alter one installed file to prove
        # that upgrading actually replaces payload bytes as well as metadata.
        (target / "data/app.so").write_bytes(b"old fixture data")
    upgraded = run_setup(candidate, target, evidence / "upgrade.log")
    if (
        version_tuple(upgraded["DisplayVersion"]) != version_tuple(package["version"])
        or previous["QuietUninstallString"] != upgraded["QuietUninstallString"]
    ):
        raise RuntimeError(
            "Upgrade did not replace the registered installation in place."
        )
    verify_installed_payload(target, hashes)
    warm = [
        launch(
            desktop, executable, evidence / f"upgraded-startup-{index}.log", MAIN_SHELL
        )
        for index in range(1, 4)
    ]
    uninstall(target, evidence / "upgrade-uninstall.log")
    # Launch from the unpacked ZIP only after uninstalling the app, so the
    # portable launch cannot pick up files in the installation directory.
    portable_sample = launch(
        desktop,
        unpacked / "crisp_cloud.exe",
        evidence / "portable-startup.log",
        MAIN_SHELL,
    )
    persisted = json.loads(preferences.read_text(encoding="utf-8"))
    if persisted.get("flutter.upgrade_smoke") != seed["flutter.upgrade_smoke"]:
        raise RuntimeError(
            "Upgrade or uninstall removed the existing profile preference."
        )

    summary = startup_statistics(fresh, warm)
    baseline_summary = startup_statistics(baseline[0], baseline)
    warnings, failures = performance_findings(
        summary, baseline_summary if args.prior else None
    )
    report = {
        "revision": args.revision,
        "package": package,
        "upgrade_source": "pinned_release" if args.prior else "older_installer_fixture",
        "prior_version": previous["DisplayVersion"],
        "prior_installer_sha256": prior_hash,
        "fresh": fresh,
        "prior": baseline,
        "upgraded": warm,
        "portable": portable_sample,
        "limits": LIMITS,
        "summary": summary,
        "prior_summary": baseline_summary,
        "performance_warnings": warnings,
        "regressions": failures,
    }
    (evidence / "windows-startup.json").write_text(
        json.dumps(report, indent=2) + "\n", encoding="utf-8"
    )
    print(json.dumps(report, indent=2))
    for warning in warnings:
        print(f"::warning::{warning}")
    if failures:
        raise RuntimeError("Windows startup regression gate failed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--portable-zip",
        type=Path,
        help="Inspect a ZIP on any host without executing it",
    )
    mode.add_argument("--disposable-runner", action="store_true")
    parser.add_argument("--artifacts", type=Path)
    parser.add_argument("--evidence", type=Path)
    parser.add_argument("--revision")
    parser.add_argument("--prior", type=Path)
    parser.add_argument("--prior-sha256")
    args = parser.parse_args()
    if args.portable_zip:
        try:
            files = verify_portable(args.portable_zip)
        except (ValueError, OSError, zipfile.BadZipFile) as error:
            parser.error(str(error))
        print(f"Verified {len(files)} portable files including the x64 runtime.")
        return
    if not (args.artifacts and args.evidence and args.revision):
        parser.error(
            "--disposable-runner requires --artifacts, --evidence and --revision."
        )
    if os.name != "nt":
        parser.error("Verification requires Windows and an interactive desktop.")
    if bool(args.prior) != bool(args.prior_sha256):
        parser.error("--prior and --prior-sha256 must be supplied together.")
    verify_release(args)


if __name__ == "__main__":
    main()
