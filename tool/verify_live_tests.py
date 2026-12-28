"""Require every named Flutter live test to finish once without skips."""

from collections import Counter
import json
import os
from pathlib import Path
import sys


def verify_live_tests(report: Path, expected: list[str]) -> None:
    if not expected or len(set(expected)) != len(expected):
        raise ValueError("Expected distinct live test names")
    tests = {}
    seen = set()
    passed = []
    elapsed_ms = {}
    completed = False
    with report.open(encoding="utf-8") as events:
        for line in events:
            event = json.loads(line)
            kind = event["type"]
            if completed:
                raise ValueError("Extra events after the Flutter run ended")
            if kind == "testStart":
                test = event["test"]
                if test["id"] in seen:
                    raise ValueError("Repeated Flutter test ID")
                seen.add(test["id"])
                tests[test["id"]] = test["name"], event.get("time")
            elif kind == "testDone":
                if event["testID"] not in tests:
                    raise ValueError("Unexpected Flutter test completion")
                name, started = tests.pop(event["testID"])
                if event["result"] != "success" or event["skipped"]:
                    raise ValueError(f"Failed or skipped Flutter test: {name}")
                if not event["hidden"]:
                    passed.append(name)
                    ended = event.get("time")
                    if type(started) is int and type(ended) is int and ended >= started:
                        elapsed_ms[name] = ended - started
            elif kind == "done":
                if event.get("success") is not True:
                    raise ValueError("Flutter reported an unsuccessful run")
                completed = True
    if not completed or tests or Counter(passed) != Counter(expected):
        raise ValueError(f"Incomplete Flutter run. Expected {expected}, passed {passed}")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with Path(summary).open("a", encoding="utf-8") as output:
            output.write("### Verified live tests\n\n")
            for name in expected:
                duration = elapsed_ms.get(name)
                timing = "" if duration is None else f" ({duration / 1000:.2f} s)"
                output.write(f"- Passed — {name}{timing}\n")


if __name__ == "__main__":
    verify_live_tests(Path(sys.argv[1]), sys.argv[2:])
