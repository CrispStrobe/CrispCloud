"""Check authored table arithmetic and indentation in LibreOffice Writer."""

import argparse
from pathlib import Path
import re
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile


def change_geometry(source, destination, *, indent, padding):
    with ZipFile(source) as package, ZipFile(destination, "w") as output:
        for member in package.infolist():
            data = package.read(member)
            if member.filename == "word/document.xml":
                if not indent:
                    data, count = re.subn(rb"<w:tblInd\b[^>]*/>", b"", data)
                    assert count == 1
                if not padding:
                    data, count = re.subn(
                        rb"(<w:tblCellMar>)(.*?)(</w:tblCellMar>)",
                        lambda match: match[1] + re.sub(
                            rb'w:w="[^"]+"', b'w:w="0"', match[2]
                        ) + match[3],
                        data,
                        flags=re.DOTALL,
                    )
                    assert count == 1
            output.writestr(member, data)


def positions(path):
    pdf = subprocess.check_output(["pdftotext", "-bbox-layout", path, "-"])
    return [(word.text, float(word.attrib["xMin"]))
            for word in ET.fromstring(pdf).findall(".//{*}word")]


def verify_shift(original, indented, expected):
    a, b = positions(original), positions(indented)
    assert len(a) == len(b) > 0
    for (plain, x), (shifted, moved_x) in zip(a, b):
        assert plain == shifted
        assert abs(moved_x - x - expected) < 0.15, (plain, x, moved_x, expected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("arithmetic", type=Path)
    parser.add_argument("indent", type=Path)
    parser.add_argument("--soffice", default="soffice")
    args = parser.parse_args()
    arithmetic = args.arithmetic.resolve(strict=True)
    authored_indent = args.indent.resolve(strict=True)

    with tempfile.TemporaryDirectory(prefix="crisp-writer-geometry-") as directory:
        work = Path(directory)
        inputs = [arithmetic]
        for name, indent, padding in [
            ("padded-baseline", False, True),
            ("padded-indent", True, True),
            ("zero-baseline", False, False),
            ("zero-indent", True, False),
        ]:
            destination = work / f"{name}.docx"
            change_geometry(authored_indent, destination, indent=indent, padding=padding)
            inputs.append(destination)
        subprocess.run([
            args.soffice, f"-env:UserInstallation={(work / 'profile').as_uri()}",
            "--headless", "--convert-to", "pdf", "--outdir", str(work),
            *map(str, inputs),
        ], check=True, timeout=120)
        results = [word.replace(",", "") for word, _ in positions(
            work / f"{arithmetic.stem}.pdf"
        )]
        assert results == ["4000", "1333.33", "4000"], results
        verify_shift(work / "zero-baseline.pdf", work / "zero-indent.pdf", 15)
        verify_shift(work / "padded-baseline.pdf", work / "padded-indent.pdf", 11.25)
        print("LibreOffice displayed the arithmetic results and the measured table offsets.")


if __name__ == "__main__":
    main()
