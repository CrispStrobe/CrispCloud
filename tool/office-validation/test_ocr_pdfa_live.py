#!/usr/bin/env python3
"""Verify PDF/A preservation for an independently produced archival scan."""

import argparse
import filecmp
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "packages/quds_office_engine"
FONT = ROOT / "packages/quds_office_editor/fonts/LiberationSans-Regular.ttf"


def validate(executable, pdf, profile, expected, report_file):
    result = subprocess.run(
        [executable, "--format", "xml", "--flavour", profile, str(pdf)],
        capture_output=True,
        timeout=120,
    )
    report_file.write_bytes(result.stdout)
    report_file.with_suffix(".stderr.txt").write_bytes(result.stderr)
    report = ET.fromstring(result.stdout)
    runs = report.findall(".//validationReport")
    if len(runs) != 1 or f"PDF/A-{profile.upper()}" not in runs[0].get("profileName", "").upper():
        raise RuntimeError(f"{pdf}: expected exactly one PDF/A-{profile} report")
    validation = runs[0]
    rules = validation.findall(".//rule[@status='failed']")
    summary = report.find("batchSummary")
    totals = summary.find("validationReports") if summary is not None else None
    expected_result = "true" if expected else "false"
    if (
        validation.get("isCompliant") != expected_result
        or validation.get("jobEndStatus") != "normal"
        or result.returncode not in ({0} if expected else {0, 1})
        or bool(rules) != (not expected)
        or summary is None
        or summary.get("totalJobs") != "1"
        or any(summary.get(name) != "0"
               for name in ("failedToParse", "encrypted", "outOfMemory", "veraExceptions"))
        or totals is None
        or totals.get("failedJobs") != "0"
    ):
        raise RuntimeError(f"{pdf}: unexpected validation result, see {report_file}")
    verdict = f"conforms to PDF/A-{profile}" if expected else "rejected as expected"
    print(f"{pdf.name}: {verdict}", flush=True)


def check_layer(source, output):
    if not output.read_bytes().startswith(source.read_bytes()):
        raise RuntimeError(f"{output}: source revision was changed")
    raster = ["pdftoppm", "-r", "72", "-f", "1", "-l", "1", "-singlefile"]
    before = subprocess.check_output([*raster, str(source)], timeout=120)
    after = subprocess.check_output([*raster, str(output)], timeout=120)
    if before != after:
        raise RuntimeError(f"{output}: the first page's rendering changed")
    text = subprocess.check_output(
        ["pdftotext", "-raw", "-f", "1", "-l", "1", str(output), "-"],
        text=True,
        timeout=120,
    )
    if not all(probe in text for probe in ("CrispOffice archival OCR from Zürich", "東京", "𐐷")):
        raise RuntimeError(f"{output}: Poppler did not extract the test line")


def check_attachments(source, output):
    before = subprocess.check_output(["pdfdetach", "-list", str(source)], timeout=120)
    after = subprocess.check_output(["pdfdetach", "-list", str(output)], timeout=120)
    if before != after:
        raise RuntimeError(f"{output}: the embedded file listing changed")
    count = int(before.split(maxsplit=1)[0])
    if not count:
        return
    with tempfile.TemporaryDirectory(dir=output.parent) as directory:
        for index in range(1, count + 1):
            original_file = Path(directory) / f"original-{index}"
            copied_file = Path(directory) / f"copy-{index}"
            for pdf, destination in ((source, original_file), (output, copied_file)):
                subprocess.run(
                    ["pdfdetach", "-save", str(index), "-o", str(destination), str(pdf)],
                    check=True,
                    timeout=120,
                )
            if not filecmp.cmp(original_file, copied_file, shallow=False):
                raise RuntimeError(f"{output}: embedded file {index} changed")
            original_file.unlink()
            copied_file.unlink()
    print(f"{output.name}: verified {count} embedded file(s)", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archival-scan", required=True, type=Path)
    parser.add_argument("--ordinary-scan", required=True, type=Path)
    parser.add_argument("--artifacts", required=True, type=Path)
    parser.add_argument("--profile", default="2b", choices=("1b", "2b", "2u", "3b", "3u"))
    parser.add_argument("--verapdf", default="verapdf")
    parser.add_argument("--dart", default="dart")
    options = parser.parse_args()
    archival = options.archival_scan.resolve()
    ordinary = options.ordinary_scan.resolve()
    directory = options.artifacts.resolve()
    directory.mkdir(parents=True, exist_ok=True)
    # Validate the baseline before trying to attribute failures to the OCR layer.
    validate(options.verapdf, archival, options.profile, True, directory / "archival-source.xml")
    subprocess.run(
        [
            options.dart,
            f"--packages={ROOT / '.dart_tool/package_config.json'}",
            "tool/ocr_pdfa_fixture.dart",
            str(archival),
            str(ordinary),
            str(directory),
            str(FONT),
            options.profile,
        ],
        cwd=ENGINE,
        check=True,
        timeout=180,
    )
    for source, name, expected in [
        (archival, "archival-searchable", True),
        (ordinary, "ordinary-searchable", False),
    ]:
        output = directory / f"{name}.pdf"
        validate(options.verapdf, output, options.profile, expected, directory / f"{name}.xml")
        check_layer(source, output)
        if expected and options.profile.startswith("3"):
            check_attachments(source, output)
    print("Both OCR copies preserve the source bytes and page rendering and expose the probe text.")


if __name__ == "__main__":
    main()
