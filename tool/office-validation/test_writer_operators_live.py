"""Verify power and percent fields through LibreOffice recalculation."""

import argparse
from pathlib import Path
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from test_writer_formula_exchange_live import convert, verify_text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("resaved", type=Path)
    parser.add_argument("--soffice", default="soffice")
    args = parser.parse_args()
    source = args.fixture.resolve(strict=True)
    output = args.resaved.resolve()
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-operators-") as directory:
        work = Path(directory)
        changed = work / "changed-operators.odt"
        with ZipFile(source) as package, ZipFile(changed, "w") as edited:
            for part in package.infolist():
                data = package.read(part)
                if part.filename == "content.xml":
                    # Leave the formula caches stale to verify recalculation.
                    before = b">4</text:span>"
                    assert data.count(before) == 1
                    data = data.replace(before, b">6</text:span>")
                edited.writestr(part, data)
        convert(args.soffice, work, "pdf", work, source, changed)
        verify_text(work / f"{source.stem}.pdf", "4 16 2 -16")
        verify_text(changed.with_suffix(".pdf"), "6 36 3 -36")
        convert(args.soffice, work, "odt:writer8", output, changed)
        with ZipFile(output / changed.name) as package:
            content = ET.fromstring(package.read("content.xml"))
            formulas = [
                value
                for cell in content.findall(".//{*}table-cell")
                for key, value in cell.attrib.items()
                if key.endswith("}formula")
            ]
        assert len(formulas) == 3, formulas
        print("LibreOffice recalculated and resaved all three operator fields.")


if __name__ == "__main__":
    main()
