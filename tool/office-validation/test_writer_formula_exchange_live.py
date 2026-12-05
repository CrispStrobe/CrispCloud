"""Check calculation and editable formula exchange in LibreOffice Writer."""

import argparse
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile


def change_source_value(source, destination):
    with ZipFile(source) as package, ZipFile(destination, "w") as output:
        for part in package.infolist():
            data = package.read(part)
            if part.filename == "content.xml":
                # Keep the stale formula caches to prove Writer recalculates.
                assert data.count(b">4</text:span>") == 1
                data = data.replace(b">4</text:span>", b">8</text:span>")
            output.writestr(part, data)


def convert(soffice, work, kind, output, *paths):
    subprocess.run([
        soffice, f"-env:UserInstallation={(work / 'profile').as_uri()}",
        "--headless", "--convert-to", kind, "--outdir", str(output),
        *map(str, paths),
    ], check=True, timeout=120)


def verify_text(pdf, expected):
    text = subprocess.check_output(["pdftotext", "-layout", pdf, "-"])
    assert text.decode().split() == expected.split(), text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("odt", type=Path)
    parser.add_argument("docx", type=Path)
    parser.add_argument("resaved", type=Path, help="Output directory for Writer's ODT")
    parser.add_argument("--soffice", default="soffice")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="crisp-writer-formula-live-") as directory:
        work = Path(directory)
        changed = work / "changed.odt"
        change_source_value(args.odt.resolve(strict=True), changed)
        docx = args.docx.resolve(strict=True)
        convert(args.soffice, work, "pdf", work, changed, docx)
        verify_text(work / "changed.pdf", "8 3 24 37 22 5.5 24 77")
        verify_text(work / f"{docx.stem}.pdf", "2 200 28")

        destination = args.resaved.resolve()
        destination.mkdir(parents=True, exist_ok=True)
        convert(args.soffice, work, "odt:writer8", destination, changed)
        with ZipFile(destination / changed.name) as package:
            document = ET.fromstring(package.read("content.xml"))
            formulas = [
                value for cell in document.findall(".//{*}table-cell")
                for attr, value in cell.attrib.items() if attr.endswith("}formula")
            ]
            assert len(formulas) == 5, formulas
        print("Writer recalculated five ODT fields and displayed the DOCX power and percentage result.")


if __name__ == "__main__":
    main()
