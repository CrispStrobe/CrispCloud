"""Verify Writer table formulas and number formats through LibreOffice."""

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
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--affixes", action="store_true",
                       help="Verify the currency and percentage fixture")
    group.add_argument(
        "--formula-case",
        choices=("vertical", "horizontal", "merge-logic", "nested", "wide", "sqrt", "compare"),
    )
    args = parser.parse_args()
    source = args.fixture.resolve(strict=True)
    output = args.resaved.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if args.formula_case == "vertical":
        filename = "vertical-changed.odt"
        before, after = b">5</text:span>", b">8</text:span>"
        original_text = "12 4 9 24 25 5 10 21 19"
        changed_text = "12 4 12 24 25 8 16 21 28"
        field_count = 5
    elif args.formula_case == "merge-logic":
        filename = "merge-logic-changed.odt"
        before, after = b">5</text:span>", b">8</text:span>"
        original_text = "6 5 12 1 1 0 13"
        changed_text = "9 8 18 0 0 1 19"
        field_count = 6
    elif args.formula_case == "horizontal":
        filename = "horizontal-changed.odt"
        before, after = b">20</text:span>", b">25</text:span>"
        original_text = "10 20 30 50 60 21 81 51"
        changed_text = "10 25 35 50 70 26 96 51"
        field_count = 4
    elif args.formula_case == "wide":
        filename = "wide-changed.odt"
        before, after = b">27</text:span>", b">30</text:span>"
        original_text = " ".join(map(str, [*range(1, 29), 81, 81]))
        changed_text = " ".join(map(str, [*range(1, 27), 30, 28, 84, 84]))
        field_count = 2
    elif args.formula_case == "nested":
        filename = "nested-changed.odt"
        before, after = b">4</text:span>", b">25</text:span>"
        original_text = "4 3 1 2 3"
        changed_text = "25 3 0 5 5"
        field_count = 3
    elif args.formula_case == "sqrt":
        filename = "sqrt-changed.odt"
        before, after = b">4</text:span>", b">25</text:span>"
        original_text = "4 3 2 11 14 3.5 2 77"
        changed_text = "25 3 5 35 56 14 5 77"
        field_count = 5
    elif args.formula_case == "compare":
        filename = "compare-changed.odt"
        before, after = b">4</text:span>", b">10</text:span>"
        original_text = "4 3 1 10 14 3.5 1 77"
        changed_text = "10 3 0 15 26 6.5 0 77"
        field_count = 5
    elif args.affixes:
        filename = "affixes-changed.odt"
        before, after = b">8</text:span>", b">14</text:span>"
        original_text = "8 -000,25 € -12,50 % -1"
        changed_text = "14 000,50 € 25,00 % 2"
        field_count = 3
    else:
        filename = "numbers-changed.odt"
        before, after = b">1201</text:span>", b">1302</text:span>"
        original_text = "1201 1.201,38 2402.750 0001 -1200"
        changed_text = "1302 1.302,38 2604.750 0102 -1300"
        field_count = 4
    with tempfile.TemporaryDirectory(prefix="crisp-writer-number-formats-") as home:
        work = Path(home)
        changed = work / filename
        with ZipFile(source) as package, ZipFile(changed, "w") as edited:
            for part in package.infolist():
                data = package.read(part)
                if part.filename == "content.xml":
                    # Keep the old numeric and display caches until Writer recalculates.
                    if args.formula_case == "sqrt":
                        # The stale square-root cache also contains 4.
                        assert 0 <= data.find(before) < data.find(b"table:formula")
                    else:
                        assert data.count(before) == 1
                    data = data.replace(before, after, 1)
                edited.writestr(part, data)
        convert(args.soffice, work, "pdf", work, source, changed)
        verify_text(work / f"{source.stem}.pdf", original_text)
        verify_text(changed.with_suffix(".pdf"), changed_text)
        convert(args.soffice, work, "odt:writer8", output, changed)
        with ZipFile(output / changed.name) as package:
            content = ET.fromstring(package.read("content.xml"))
            formulas = [
                value
                for cell in content.findall(".//{*}table-cell")
                for key, value in cell.attrib.items()
                if key.endswith("}formula")
            ]
        assert len(formulas) == field_count, formulas
        print(f"LibreOffice recalculated and resaved {field_count} editable fields.")


if __name__ == "__main__":
    main()
