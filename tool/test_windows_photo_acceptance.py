"""Platform-independent checks for packaged Windows export evidence."""

import json
from pathlib import Path
import tempfile
import unittest
import zipfile

from windows_photo_acceptance import MANIFEST, make_mixed_fixture, verify_zip


class WindowsPhotoAcceptanceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.archive = self.root / "photos.zip"
        self.sources = make_mixed_fixture(self.root)
        self.rows = [
            {
                "sourceName": source,
                "outputName": f"output-{index}.png",
                "status": "exported",
            }
            for index, source in enumerate(self.sources)
        ]

    def write_archive(self, *, extra=False):
        sample = (self.root / "sample-png.png").read_bytes()
        manifest = {"application": "CrispCloud", "format": "png", "files": self.rows}
        with zipfile.ZipFile(self.archive, "w") as archive:
            for row in self.rows:
                if row["outputName"]:
                    archive.writestr(row["outputName"], sample)
            archive.writestr(MANIFEST, json.dumps(manifest))
            if extra:
                archive.writestr("unexpected.png", sample)

    def test_available_and_unavailable_system_codec(self):
        self.write_archive()
        self.assertEqual(
            set(verify_zip(self.archive, self.sources, "png").values()), {"exported"}
        )
        heif = next(row for row in self.rows if row["sourceName"].endswith(".heic"))
        heif.update(status="heifUnavailable", outputName=None)
        self.write_archive()
        self.assertEqual(
            verify_zip(self.archive, self.sources, "png")["sample-heif.heic"],
            "heifUnavailable",
        )

    def test_malformed_image_is_not_missing_codec(self):
        heif = next(row for row in self.rows if row["sourceName"].endswith(".heic"))
        heif.update(status="invalidImage", outputName=None)
        self.write_archive()
        with self.assertRaisesRegex(
            RuntimeError, r"unexpectedly skipped: invalidImage"
        ):
            verify_zip(self.archive, self.sources, "png")

    def test_untracked_entries_fail_qualification(self):
        self.write_archive(extra=True)
        with self.assertRaisesRegex(RuntimeError, r"Unexpected ZIP entries"):
            verify_zip(self.archive, self.sources, "png")


if __name__ == "__main__":
    unittest.main()
