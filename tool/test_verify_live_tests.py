"""Regression tests for the Windows ZIP64 and WebDAV acceptance gates."""

import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from verify_live_tests import verify_live_tests


def case(identifier, name, *, skipped=False, result="success", hidden=False):
    return [
        {"type": "testStart", "test": {"id": identifier, "name": name}},
        {"type": "testDone", "testID": identifier, "result": result,
         "skipped": skipped, "hidden": hidden},
    ]


DONE = {"type": "done", "success": True}


class LiveTestResults(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.report = Path(directory.name) / "events.json"
        self.summary = Path(directory.name) / "summary.md"
        summary_env = patch.dict(os.environ, GITHUB_STEP_SUMMARY=str(self.summary))
        summary_env.start()
        self.addCleanup(summary_env.stop)

    def verify(self, events):
        self.report.write_text(
            "".join(json.dumps(event) + "\n" for event in events), encoding="utf-8"
        )
        verify_live_tests(self.report, ["one", "two"])

    def test_requires_named_tests_and_omits_setup_and_logs_from_summary(self):
        self.verify([
            *case(1, "loading private/local/path", hidden=True),
            *case(2, "two"), {"type": "print", "message": "fixture secret"},
            *case(3, "one"), DONE,
        ])
        self.assertEqual(self.summary.read_text(encoding="utf-8").splitlines(), [
            "### Verified live tests", "", "- Passed — one", "- Passed — two",
        ])

    def test_rejects_missing_substituted_repeated_hidden_skipped_or_failed_case(self):
        for other in [
            [], case(2, "different"), case(2, "one"), case(2, "two", hidden=True),
            case(1, "two"), case(2, "two")[1:],
            case(2, "two", skipped=True), case(2, "two", result="failure"),
            [*case(2, "two"), *case(3, "two")], case(2, "two")[:1],
        ]:
            with self.subTest(other=other), self.assertRaises(ValueError):
                self.verify([*case(1, "one"), *other, DONE])
        self.assertFalse(self.summary.exists())

    def test_rejects_truncated_or_unsuccessful_run(self):
        for tail in [[], [{"type": "done", "success": False}], [DONE, DONE]]:
            with self.subTest(tail=tail), self.assertRaises(ValueError):
                self.verify([*case(1, "one"), *case(2, "two"), *tail])
        self.assertFalse(self.summary.exists())
