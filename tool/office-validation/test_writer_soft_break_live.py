"""Check body and cell soft line breaks in CrispOffice and LibreOffice PDFs."""

import argparse
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree


def verify_lines(pdf, pdftotext):
    markup = subprocess.check_output(
        [pdftotext, "-bbox", str(pdf), "-"], timeout=60
    )
    root = ElementTree.fromstring(markup)
    pages = root.findall(".//{*}page")
    words = sorted(
        (float(word.attrib["yMin"]), word.text) for word in root.findall(".//{*}word")
    )
    if len(pages) != 1 or [word for _, word in words] != ["FirstLine", "SecondLine"] * 2:
        raise AssertionError(f"{pdf}: expected two pairs of words on one page, got {words}")
    gaps = [words[index + 1][0] - words[index][0] for index in (0, 2)]
    if not all(20 < gap < 45 for gap in gaps):
        raise AssertionError(f"{pdf}: incorrect body or cell line gaps {gaps}")
    return gaps


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soffice", default="soffice")
    parser.add_argument("--pdftotext", default="pdftotext")
    parser.add_argument("fixtures", type=Path, help="CRISP_WRITER_SOFT_BREAK_FIXTURE directory")
    args = parser.parse_args()
    crisp_gaps = verify_lines(args.fixtures / "crisp.pdf", args.pdftotext)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-soft-break-live-") as directory:
        work = Path(directory)
        for extension in ("docx", "odt"):
            source = (args.fixtures / f"soft-break.{extension}").resolve(strict=True)
            out = work / extension
            out.mkdir()
            subprocess.run(
                [
                    args.soffice,
                    f"-env:UserInstallation={(work / 'profile').as_uri()}",
                    "--headless", "--convert-to", "pdf",
                    "--outdir", str(out), str(source),
                ],
                check=True,
                timeout=120,
            )
            gaps = verify_lines(out / "soft-break.pdf", args.pdftotext)
            if any(abs(native - crisp) > 1 for native, crisp in zip(gaps, crisp_gaps)):
                raise AssertionError(f"{extension}: LibreOffice gaps {gaps}, CrispOffice {crisp_gaps}")
            print(f"{extension}: rendered body and cell line gaps agree within 1 pt.", flush=True)


if __name__ == "__main__":
    main()
