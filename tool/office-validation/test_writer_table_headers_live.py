"""Check the repeating-header fixtures in CrispOffice PDF and LibreOffice."""

import argparse
from pathlib import Path
import re
import subprocess
import tempfile


def verify_pages(pdf, pdftotext):
    text = subprocess.check_output(
        [pdftotext, "-layout", str(pdf), "-"], text=True, timeout=60
    )
    pages = [page for page in text.split("\f") if page.strip()]
    if len(pages) < 2:
        raise AssertionError(f"{pdf.name} does not span multiple pages")
    items = []
    for index, page in enumerate(pages, 1):
        body = re.findall(r"\bItem\s+(\d+)\b", page)
        if not body or page.count("Invoice") != 1 or page.count("Description") != 1:
            raise AssertionError(f"{pdf.name} has incorrect content on page {index}")
        items.extend(body)
    if items != [str(index) for index in range(1, 10)]:
        raise AssertionError(f"{pdf.name} has missing or duplicate data rows: {items}")
    print(
        f"{pdf.name}: {len(pages)} pages with both headers and nine source items.",
        flush=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soffice", default="soffice")
    parser.add_argument("--pdftotext", default="pdftotext")
    parser.add_argument("prefix", type=Path, help="CRISP_WRITER_HEADER_FIXTURE path")
    args = parser.parse_args()
    print("CrispOffice PDF", flush=True)
    verify_pages(Path(f"{args.prefix}.pdf"), args.pdftotext)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-headers-") as directory:
        work = Path(directory)
        for extension in ("docx", "odt"):
            fixture = Path(f"{args.prefix}.{extension}").resolve(strict=True)
            target = work / extension
            target.mkdir()
            subprocess.run(
                [
                    args.soffice,
                    f"-env:UserInstallation={(work / 'profile').as_uri()}",
                    "--headless",
                    "--convert-to", "pdf",
                    "--outdir", str(target),
                    str(fixture),
                ],
                check=True,
                timeout=120,
            )
            print(f"LibreOffice {extension.upper()}", flush=True)
            verify_pages(target / f"{fixture.stem}.pdf", args.pdftotext)


if __name__ == "__main__":
    main()
