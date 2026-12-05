"""Check the editor conversion fixtures with an installed LibreOffice Writer."""

import argparse
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile


NS = {
    "fo": "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0",
    "style": "urn:oasis:names:tc:opendocument:xmlns:style:1.0",
    "table": "urn:oasis:names:tc:opendocument:xmlns:table:1.0",
    "text": "urn:oasis:names:tc:opendocument:xmlns:text:1.0",
}


def odt_content(path):
    with ZipFile(path) as package:
        return ET.fromstring(package.read("content.xml"))


def verify_bold_name(content):
    styles = {
        style.get(f"{{{NS['style']}}}name"): style
        for style in content.findall(".//style:style", NS)
    }
    for span in content.findall(".//text:span", NS):
        if span.text != "Name":
            continue
        style = styles[span.get(f"{{{NS['text']}}}style-name")]
        properties = style.find("style:text-properties", NS)
        if properties is not None and properties.get(
            f"{{{NS['fo']}}}font-weight"
        ) == "bold":
            return
    raise AssertionError("Writer did not preserve the bold Name run")


def verify_table(content):
    rows = content.findall(".//table:table/table:table-row", NS)
    actual = [
        [
            "".join(cell.itertext())
            for cell in row.findall("table:table-cell", NS)
        ]
        for row in rows
    ]
    if actual != [["Name", "City"], ["Ada", "Zürich"]]:
        raise AssertionError(f"Unexpected table from Writer: {actual!r}")


def verify_text(content):
    if content.find(".//table:table", NS) is not None:
        raise AssertionError("Writer found a table after conversion to text")
    paragraphs = [
        paragraph
        for paragraph in content.findall(".//text:p", NS)
        if "".join(paragraph.itertext()).strip()
    ]
    actual = ["".join(paragraph.itertext()) for paragraph in paragraphs]
    if actual != ["NameCity", "AdaZürich"]:
        raise AssertionError(f"Unexpected text from Writer: {actual!r}")
    if any(len(p.findall(".//text:tab", NS)) != 1 for p in paragraphs):
        raise AssertionError("Writer did not preserve a native tab in each row")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soffice", default="soffice")
    parser.add_argument(
        "prefix", type=Path, help="CRISP_WRITER_CONVERSION_FIXTURE filename prefix"
    )
    args = parser.parse_args()
    fixtures = [
        Path(f"{args.prefix}-{kind}.docx").resolve(strict=True)
        for kind in ("table", "text")
    ]
    with tempfile.TemporaryDirectory(prefix="crisp-writer-lo-") as directory:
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
                *map(str, fixtures),
            ],
            check=True,
            timeout=120,
        )
        table = odt_content(work / f"{fixtures[0].stem}.odt")
        paragraphs = odt_content(work / f"{fixtures[1].stem}.odt")
        verify_table(table)
        verify_text(paragraphs)
        verify_bold_name(table)
        verify_bold_name(paragraphs)
    print("LibreOffice preserved both fixtures' structure and bold formatting.")


if __name__ == "__main__":
    main()
