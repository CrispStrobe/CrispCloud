"""Verify formula bands exported as editable LibreOffice Writer ranges."""

import argparse
from pathlib import Path
import tempfile

from test_writer_formula_exchange_live import convert, verify_text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixtures", type=Path)
    parser.add_argument("resaved", type=Path)
    parser.add_argument("--soffice", default="soffice")
    args = parser.parse_args()
    source = args.fixtures.resolve(strict=True)
    resaved = args.resaved.resolve()
    resaved.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-bands-live-") as home:
        work = Path(home)
        base = source / "bands.odt"
        changed = source / "bands-changed.odt"
        convert(args.soffice, work, "pdf", work, base, changed)
        verify_text(work / "bands.pdf", "2 3 5 7 38 11 13 17 19")
        verify_text(work / "bands-changed.pdf", "2 3 5 9 40 11 13 17 19")
        convert(args.soffice, work, "odt:writer8", resaved, changed)
        print("LibreOffice recalculated the whole-band result from 38 to 40.")


if __name__ == "__main__":
    main()
