"""Check sorted DOCX rows in an installed LibreOffice Writer."""

import argparse
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile


NS = {"table": "urn:oasis:names:tc:opendocument:xmlns:table:1.0"}
EXPECTED = [
    ["Item", "Units"],
    ["Apples", "2"],
    ["Plums", "2"],
    ["Pears", "10"],
    ["Other", "n/a"],
    ["Uncounted", ""],
]


def verify_rows(path):
    with ZipFile(path) as package:
        content = ET.fromstring(package.read("content.xml"))
    tables = content.findall(".//table:table", NS)
    if len(tables) != 1:
        raise AssertionError(f"Writer opened {len(tables)} tables instead of one")
    table = tables[0]
    rows = [
        ["".join(cell.itertext()) for cell in row.findall("table:table-cell", NS)]
        for row in table.findall(".//table:table-row", NS)
    ]
    if rows != EXPECTED:
        raise AssertionError(f"Writer opened unexpected rows: {rows!r}")
    header = table.findall("table:table-header-rows/table:table-row", NS)
    if len(header) != 1 or "".join(header[0].itertext()) != "ItemUnits":
        raise AssertionError("Writer lost the repeating header")
    print("LibreOffice preserved all six sorted rows, ties and the repeating header.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soffice", default="soffice")
    parser.add_argument("fixture", type=Path)
    args = parser.parse_args()
    source = args.fixture.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-sort-") as directory:
        work = Path(directory)
        subprocess.run(
            [
                args.soffice,
                f"-env:UserInstallation={(work / 'profile').as_uri()}",
                "--headless",
                "--convert-to",
                "odt",
                "--outdir",
                str(work),
                str(source),
            ],
            check=True,
            timeout=120,
        )
        verify_rows(work / f"{source.stem}.odt")


if __name__ == "__main__":
    main()
