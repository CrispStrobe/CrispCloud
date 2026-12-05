"""Check that LibreOffice recalculates shared scalar ODT formula fields."""

import argparse
from pathlib import Path
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from test_writer_formula_exchange_live import convert, verify_text


def change_source_value(source, output):
    with ZipFile(source) as package, ZipFile(output, "w") as changed:
        for part in package.infolist():
            data = package.read(part)
            if part.filename == "content.xml":
                before = b">-4.5</text:span>"
                assert data.count(before) == 1
                # Leave the three cached results stale.
                data = data.replace(before, b">8.25</text:span>")
            changed.writestr(part, data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("resaved", type=Path, help="Directory for the resaved ODT")
    parser.add_argument("--soffice", default="soffice")
    args = parser.parse_args()

    output = args.resaved.resolve()
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-scalars-") as directory:
        work = Path(directory)
        fixture = args.fixture.resolve(strict=True)
        changed = work / "changed-scalars.odt"
        change_source_value(fixture, changed)
        convert(args.soffice, work, "pdf", work, fixture, changed)
        verify_text(work / f"{fixture.stem}.pdf", "-4.5 4.5 -1 -4")
        verify_text(changed.with_suffix(".pdf"), "8.25 8.25 1 8")
        convert(args.soffice, work, "odt:writer8", output, changed)
        with ZipFile(output / changed.name) as package:
            content = ET.fromstring(package.read("content.xml"))
            functions = [
                value.split(":", 1)[1].split()[0]
                for cell in content.findall(".//{*}table-cell")
                for key, value in cell.attrib.items()
                if key.endswith("}formula")
            ]
        assert functions == ["ABS", "SIGN", "INT"], functions
        print("LibreOffice recalculated and saved three active scalar formula fields.")


if __name__ == "__main__":
    main()
