import hashlib
from pathlib import Path
import tempfile
import unittest
import zipfile

import verify_windows_distribution as windows


class WindowsDistributionTests(unittest.TestCase):
    def test_runner_does_not_reopen_inherited_diagnostic_handles(self):
        # The installed-app test launches without a console with stdout/stderr
        # redirected to a file. The pinned Flutter engine's resync API reopens
        # CONOUT$ and can fail-fast in that setting; only the real console
        # creation path may use it. Keep the stderr-only case safe as well.
        root = Path(__file__).resolve().parents[1]
        runner = (root / "windows/runner/main.cpp").read_text(encoding="utf-8")
        entry = runner.split("int APIENTRY wWinMain", 1)[1]
        code = "\n".join(line.split("//", 1)[0] for line in entry.splitlines())
        self.assertNotIn("FlutterDesktopResyncOutputStreams(", code)
        self.assertIn("GetStdHandle(STD_OUTPUT_HANDLE)", code)
        self.assertIn("GetStdHandle(STD_ERROR_HANDLE)", code)
        self.assertIn("if (!redirected && !::AttachConsole", code)
        self.assertIn("CreateAndAttachConsole();", code)

    @staticmethod
    def portable(path, *, omit=(), changes=None, uppercase_dlls=False):
        pe = bytearray(256)
        pe[:2] = b"MZ"
        pe[60:64] = (128).to_bytes(4, "little")
        pe[128:134] = b"PE\0\0\x64\x86"
        pe[152:154] = b"\x0b\x02"
        files = dict.fromkeys(windows.APP_FILES, pe)
        files["data/app.so"] = b"\x7fELF\x02\x01" + bytes(12) + b"\x3e\x00"
        files["data/icudtl.dat"] = b"icu"
        files["data/flutter_assets/AssetManifest.bin"] = b"asset"
        with zipfile.ZipFile(path, "w") as archive:
            for name, data in (files | (changes or {})).items():
                if name not in omit:
                    if uppercase_dlls and name.endswith(".dll"):
                        name = name.upper()
                    archive.writestr(name, data)

    def test_portable_and_installer_must_match_every_payload_file(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "portable.zip"
            target = Path(folder) / "install with spaces"
            self.portable(path)
            hashes = windows.verify_portable(path, destination=target)
            windows.verify_installed_payload(target, hashes)
            (target / "data/flutter_assets/AssetManifest.bin").write_bytes(b"old")
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                windows.verify_installed_payload(target, hashes)

    def test_runtime_lookup_preserves_the_original_library_name(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "portable.zip"
            target = Path(folder) / "install"
            self.portable(path, uppercase_dlls=True)
            hashes = windows.verify_portable(path, destination=target)
            self.assertIn("VCRUNTIME140_1.DLL", hashes)
            windows.verify_installed_payload(target, hashes)

    def test_zip_requires_all_runtime_libraries_before_extracting(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "portable.zip"
            target = Path(folder) / "install"
            for name in windows.APP_FILES:
                with self.subTest(name=name):
                    self.portable(path, omit={name})
                    with self.assertRaisesRegex(ValueError, "Missing ZIP members"):
                        windows.verify_portable(path, destination=target)
                    self.assertFalse(target.exists())

    def test_wrong_architecture_and_invalid_zip_entries_are_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "portable.zip"
            for name, data in [
                ("data/app.so", b"\x7fELF\x02\x01" + bytes(12) + b"\xb7\x00"),
                ("plugin.dll", b"MZ" + bytes(100)),
                ("data/icudtl.dat", b""),
                ("DATA/ICUDTL.DAT", b"ambiguous"),
                ("../file", b"unexpected"),
                ("C:\\file", b"unexpected"),
                ("data/AUX.txt", b"unexpected"),
            ]:
                with self.subTest(name=name):
                    self.portable(path, changes={name: data})
                    with self.assertRaises(ValueError):
                        windows.verify_portable(path)

    def test_validates_installer_bytes_against_exact_pin(self):
        with tempfile.TemporaryDirectory() as directory:
            installer = Path(directory) / "setup.exe"
            installer.write_bytes(b"pinned setup")
            pin = hashlib.sha256(installer.read_bytes()).hexdigest()
            self.assertEqual(windows.verify_hash(installer, pin.upper()), pin)
            with self.assertRaisesRegex(ValueError, "requires a SHA-256 pin"):
                windows.verify_hash(installer, "bad")
            installer.write_bytes(b"replacement setup")
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                windows.verify_hash(installer, pin)

    def test_installer_versions_compare_numerically(self):
        self.assertGreater(
            windows.version_tuple("1.11.0.0"), windows.version_tuple("1.9.9.999")
        )
        self.assertEqual(
            windows.version_tuple("1.2.3"), windows.version_tuple("1.2.3.0")
        )
        with self.assertRaisesRegex(ValueError, "Unexpected installer version"):
            windows.version_tuple("1.2.3-alpha")

    def test_first_frame_with_startup_failure_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "startup.log"
            log.write_text(windows.FIRST_RUN, encoding="utf-8")
            self.assertIn(windows.FIRST_RUN, windows.verify_startup_log(log))
            log.write_text(
                f"{windows.FIRST_RUN}\nCredential storage startup failed\n",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(
                RuntimeError, "Credential storage startup failed"
            ):
                windows.verify_startup_log(log)

    def test_benchmarks_use_median_warm_startup_and_peak_memory(self):
        fresh = {"startup_ms": 4000, "peak_working_set_mib": 220}
        warm = [
            {"startup_ms": 300, "peak_working_set_mib": 200},
            {"startup_ms": 350, "peak_working_set_mib": 226},
            {"startup_ms": 900, "peak_working_set_mib": 240},
        ]
        self.assertEqual(
            windows.startup_statistics(fresh, warm),
            {
                "fresh_startup_ms": 4000,
                "warm_startup_median_ms": 350,
                "peak_working_set_mib": 240,
                "warm_peak_working_set_mib": 240,
            },
        )

    def test_warns_about_provisional_budgets_and_gates_prior_regressions(self):
        prior = {
            "fresh_startup_ms": 2500,
            "warm_startup_median_ms": 1000,
            "peak_working_set_mib": 100,
            "warm_peak_working_set_mib": 100,
        }
        self.assertEqual(windows.performance_findings(prior, prior), ([], []))
        regression = {
            "fresh_startup_ms": 10001,
            "warm_startup_median_ms": 1850,
            "peak_working_set_mib": 180,
            "warm_peak_working_set_mib": 180,
        }
        warnings, failures = windows.performance_findings(regression)
        self.assertEqual(len(warnings), 1)
        self.assertFalse(failures)
        warnings, relative = windows.performance_findings(regression, prior)
        self.assertEqual(len(warnings), 1)
        self.assertEqual(len(relative), 2)
        self.assertIn("prior-release tolerance", relative[-1])


if __name__ == "__main__":
    unittest.main()
