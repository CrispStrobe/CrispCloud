"""Open native DOCX table formulas in installed LibreOffice Writer."""

import argparse
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile


def verify_display(path):
    display = subprocess.check_output(["pdftotext", "-layout", path, "-"], text=True)
    assert [line.split() for line in display.splitlines() if line.strip()] == [
        ["Quantity", "Price", "Total"],
        ["8", "2.50", "20"],
        ["6", "2", "12"],
        ["32"],
    ], display


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("--soffice", default="soffice")
    args = parser.parse_args()
    source = args.fixture.resolve(strict=True)

    with tempfile.TemporaryDirectory(prefix="crisp-writer-formulas-") as directory:
        work = Path(directory)
        for extension in ("pdf", "odt"):
            subprocess.run([
                args.soffice, f"-env:UserInstallation={(work / 'profile').as_uri()}",
                "--headless", "--convert-to", extension, "--outdir",
                str(work), str(source),
            ], check=True, timeout=120)

        verify_display(work / f"{source.stem}.pdf")
        odt_path = work / f"{source.stem}.odt"
        with ZipFile(odt_path) as package:
            odt = ET.fromstring(package.read("content.xml"))
        fields = odt.findall(".//{*}table-formula")
        formulas = [next(v for k, v in field.attrib.items() if k.endswith("}formula"))
                    for field in fields]
        assert [formula.split(":", 1)[1].split("(", 1)[0] for formula in formulas] == [
            "PRODUCT", "PRODUCT", "SUM",
        ], formulas
        print("LibreOffice rendered all totals and retained all three formulas in ODT.")
        print("LibreOffice wrote ODT caches", ["".join(field.itertext()) for field in fields])


if __name__ == "__main__":
    main()
