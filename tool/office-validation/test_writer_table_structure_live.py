"""Check DOCX table structure and rendered ODT styles in LibreOffice Writer."""

import argparse
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile


NS = {
    "table": "urn:oasis:names:tc:opendocument:xmlns:table:1.0",
    "style": "urn:oasis:names:tc:opendocument:xmlns:style:1.0",
}


def verify_tables(path, expected, expected_headers=None):
    with ZipFile(path) as package:
        root = ET.fromstring(package.read("content.xml"))
    tables = root.findall(".//table:table", NS)
    values = [
        [
            "".join(row.itertext())
            for row in table.findall(".//table:table-row", NS)
        ]
        for table in tables
    ]
    if values != expected:
        raise AssertionError(f"{path.name} has incorrect table rows: {values!r}")
    headers = [table.find("table:table-header-rows", NS) for table in tables]
    if expected_headers is None:
        expected_headers = ["Stock"] + [None] * (len(expected) - 1)
    actual_headers = [
        None if header is None else "".join(header.itertext()) for header in headers
    ]
    if actual_headers != expected_headers:
        raise AssertionError(f"{path.name} has incorrect repeating headers: {actual_headers!r}")
    print(f"{path.name}: {len(tables)} table(s) with the expected rows and headers.")


def verify_refined_join(path):
    with ZipFile(path) as package:
        root = ET.fromstring(package.read("content.xml"))
    tables = root.findall(".//table:table", NS)
    assert len(tables) == 1, f"{path.name}: expected one joined table"
    table_ns = "{" + NS["table"] + "}"
    style_ns = "{" + NS["style"] + "}"
    widths = {}
    for style in root.findall(".//style:style", NS):
        properties = style.find("style:table-column-properties", NS)
        if properties is None:
            continue
        length = properties.attrib[style_ns + "column-width"]
        point_width = float(length[:-2]) * {"pt": 1, "in": 72}[length[-2:]]
        widths[style.attrib[style_ns + "name"]] = point_width
    columns = [
        widths[column.attrib[table_ns + "style-name"]]
        for column in tables[0].findall("table:table-column", NS)
        for _ in range(int(column.get(table_ns + "number-columns-repeated", "1")))
    ]
    assert len(columns) == 4 and all(
        abs(actual - expected) < 0.02
        for actual, expected in zip(columns, [30, 30, 30, 90])
    ), f"{path.name}: incorrect common grid {columns!r}"
    rows = [
        row.findall("table:table-cell", NS)
        for row in tables[0].findall("table:table-row", NS)
    ]
    assert [["".join(cell.itertext()) for cell in row] for row in rows] == [
        ["Upper A", "Upper B"],
        ["Lower A", "Lower B", "Lower C"],
    ], f"{path.name}: incorrect joined rows"
    assert [
        [int(cell.get(table_ns + "number-columns-spanned", "1")) for cell in row]
        for row in rows
    ] == [[2, 2], [1, 2, 1]], f"{path.name}: incorrect cell spans"
    print(f"{path.name}: joined grid and all five original cell extents match.")


def verify_unequal_join(pdf, narrow_word="Narrow"):
    markup = subprocess.check_output(["pdftotext", "-bbox", str(pdf), "-"])
    root = ET.fromstring(markup)
    words = {
        word.text: float(word.attrib["xMin"]) for word in root.findall(".//{*}word")
    }
    assert set(words) == {"Wide", narrow_word}, f"{pdf.name}: wrong joined text"
    offset = words[narrow_word] - words["Wide"]
    assert abs(offset - 40) <= 0.1, f"{pdf.name}: wrong center offset {offset} pt"
    print(f"{pdf.name}: the narrow row is centered at {offset:.2f} pt from the wide row.")


def verify_omitted_column_edit(pdf):
    markup = subprocess.check_output(["pdftotext", "-bbox", str(pdf), "-"])
    root = ET.fromstring(markup)
    words = {
        word.text: float(word.attrib["xMin"]) for word in root.findall(".//{*}word")
    }
    assert set(words) == {"Wide", "Inserted", "Narrow"}, pdf
    leading = words["Inserted"] - words["Wide"]
    cell = words["Narrow"] - words["Inserted"]
    assert abs(leading - 40) <= 0.1, f"{pdf.name}: wrong leading offset {leading}"
    assert abs(cell - 100) <= 0.1, f"{pdf.name}: wrong inserted column width {cell}"
    print(f"{pdf.name}: leading offset {leading:.2f} pt, inserted width {cell:.2f} pt.")


def verify_responsive_join(before, after):
    def positions(pdf):
        markup = subprocess.check_output(["pdftotext", "-bbox", str(pdf), "-"])
        root = ET.fromstring(markup)
        words = root.findall(".//{*}word")
        assert sorted(word.text for word in words) == [
            "NarrowLeft", "NarrowRight", "WideLeft", "WideRight"
        ], pdf
        return {word.text: float(word.attrib["xMin"]) for word in words}

    original = positions(before)
    joined = positions(after)
    for word, x in original.items():
        drift = joined[word] - x
        assert abs(drift) <= 0.1, f"{after.name}: {word} moved {drift:.2f} pt"
    print(f"{after.name}: both responsive rows keep their horizontal positions.")


def verify_header_bands(pdf, expected):
    ppm = subprocess.check_output(
        ["pdftoppm", "-r", "72", "-singlefile", str(pdf)]
    )
    magic, dimensions, maximum, pixels = ppm.split(b"\n", 3)
    assert magic == b"P6" and maximum == b"255"
    width, height = map(int, dimensions.split())
    row_size = width * 3
    assert len(pixels) == row_size * height
    fill = bytes.fromhex("228844")
    filled_rows = set()
    for y in range(height):
        row = pixels[y * row_size : (y + 1) * row_size]
        if any(row[offset : offset + 3] == fill for offset in range(0, row_size, 3)):
            filled_rows.add(y)
    bands = sum(y - 1 not in filled_rows for y in filled_rows)
    assert bands == expected, f"{pdf.name}: expected {expected} header bands, got {bands}"
    text = subprocess.check_output(["pdftotext", str(pdf), "-"], text=True)
    assert set(text.split()) == {"Amber", "AmberValue", "Pear", "PearValue", "Zulu", "ZuluValue"}
    print(f"{pdf.name}: {bands} conditional header bands and all six cells.")


def native_cell_fixture(prefix, soffice, *, include_headers=False):
    style_ns = "{" + NS["style"] + "}"
    table_ns = "{" + NS["table"] + "}"
    background = "{urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0}background-color"
    with tempfile.TemporaryDirectory(prefix="crisp-writer-cells-") as directory:
        work = Path(directory)
        for extension in ("docx", "odt"):
            source = Path(f"{prefix}.{extension}").resolve(strict=True)
            out = work / extension
            out.mkdir()
            subprocess.run(
                [
                    soffice,
                    f"-env:UserInstallation={(work / 'profile').as_uri()}",
                    "--headless",
                    "--convert-to",
                    "odt",
                    "--outdir",
                    str(out),
                    str(source),
                ],
                check=True,
                timeout=120,
            )
            with ZipFile(out / f"{source.stem}.odt") as package:
                content = ET.fromstring(package.read("content.xml"))
                named = ET.fromstring(package.read("styles.xml"))
            fills = {}
            for root in (named, content):
                for style in root.findall(".//style:style", NS):
                    props = style.find("style:table-cell-properties", NS)
                    if props is not None:
                        color = props.get(background, "transparent").lower()
                        fills[style.attrib[style_ns + "name"]] = (
                            None if color == "transparent" else color
                        )

            def value(cell):
                return (
                    "".join(cell.itertext()).strip(),
                    fills.get(cell.get(table_ns + "style-name")),
                )

            def rows(table):
                if include_headers:
                    yield from table.findall("table:table-header-rows/table:table-row", NS)
                yield from table.findall("table:table-row", NS)

            yield extension, [
                [
                    [value(cell) for cell in row.findall("table:table-cell", NS)]
                    for row in rows(table)
                ]
                for table in content.findall(".//table:table", NS)
            ]


def verify_selected_cell_layout(prefix, soffice):
    expected = [
        [
            (f"{col}{row}", "#228844" if col in "AB" else
             "#f0eedd" if row == 2 else None)
            for col in "ABC"
        ]
        for row in (1, 2, 3)
    ]
    for extension, tables in native_cell_fixture(prefix, soffice):
        assert tables == [expected], f"{extension}: incorrect cell backgrounds {tables}"
        print(f"{extension}: LibreOffice kept the six-cell formatting rectangle.")


def verify_cell_clipboard(prefix, soffice):
    original = [
        [(f"Source{col}{row}", "#228844" if row == 1 and col == "A" else None)
         for col in "ABC"]
        for row in (1, 2, 3)
    ]
    target = [
        [("TargetA1", None), ("SourceA1", "#228844"), ("SourceB1", None)],
        [("TargetA2", None), ("SourceA2", None), ("SourceB2", None)],
        [("TargetA3", None), ("TargetB3", None), ("TargetC3", None)],
    ]
    for extension, tables in native_cell_fixture(prefix, soffice):
        assert tables == [original, target], f"{extension}: incorrect cell paste {tables}"
        print(f"{extension}: LibreOffice kept the pasted rectangle and its neighboring cells.")


def verify_cross_page_cells(prefix, soffice):
    expected = [
        [(f"{column}{row}", "#228844" if column == "B" and 1 <= row <= 4 else None)
         for column in "ABC"]
        for row in range(9)
    ]
    for extension, tables in native_cell_fixture(prefix, soffice, include_headers=True):
        assert tables == [expected], f"{extension}: incorrect cross-page cells {tables}"
        print(f"{extension}: LibreOffice kept the four formatted cells and every neighboring cell.")


def native_writer_content(source, soffice):
    source = source.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-table-") as directory:
        work = Path(directory)
        subprocess.run(
            [
                soffice,
                f"-env:UserInstallation={(work / 'profile').as_uri()}",
                "--headless",
                "--convert-to",
                "odt:writer8",
                "--outdir",
                str(work),
                str(source),
            ],
            check=True,
            timeout=120,
        )
        with ZipFile(work / f"{source.stem}.odt") as package:
            return ET.fromstring(package.read("content.xml"))

def verify_html_table_clipboard(source, soffice):
    root = native_writer_content(source, soffice)
    table_ns = "{" + NS["table"] + "}"
    style_ns = "{" + NS["style"] + "}"
    fo_ns = "{urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0}"
    table, = root.findall(".//table:table", NS)
    rows = [row.findall("table:table-cell", NS) for row in table.findall("table:table-row", NS)]
    values = [["".join(cell.itertext()).strip() for cell in row] for row in rows]
    assert values == [["Owner <&>", "Across"], ["B2", "C2"], ["", "B3", "C3"]], values
    owner, across = rows[0]
    assert owner.get(table_ns + "number-rows-spanned") == "2"
    assert across.get(table_ns + "number-columns-spanned") == "2"
    cell_styles = {
        style.get(style_ns + "name"): style.find("style:table-cell-properties", NS)
        for style in root.findall(".//style:style", NS)
    }
    props = cell_styles[owner.get(table_ns + "style-name")]
    assert props.get(fo_ns + "background-color") == "#228844"
    assert props.get(fo_ns + "border-bottom") == "1pt solid #000000"
    print("LibreOffice kept the HTML cell text, merged grid, fill and bottom border.")


def verify_nested_navigation(source, soffice):
    root = native_writer_content(source, soffice)
    ns = {**NS, "text": "urn:oasis:names:tc:opendocument:xmlns:text:1.0"}
    body, inner = root.findall(".//table:table", NS)
    row, = body.findall("table:table-row", NS)
    left, middle, right = row.findall("table:table-cell", NS)
    assert "".join(left.itertext()).strip() == "Outer first"
    assert "".join(right.itertext()).strip() == "Outer last"
    assert middle.find("table:table", NS) is inner
    rows = inner.findall("table:table-header-rows/table:table-row", NS)
    rows += inner.findall("table:table-row", NS)
    cells = [row.findall("table:table-cell", NS) for row in rows]
    values = [["".join(cell.itertext()).strip() for cell in row] for row in cells]
    assert values == [["Inner first"], ["Inner last"], [""]], values
    assert cells[1][0].find(".//text:tab", ns) is not None
    print("LibreOffice kept the outer table, three inner rows and the in-cell tab.")


def verify_keep_table(prefix, soffice):
    sources = [Path(f"{prefix}{suffix}.odt").resolve(strict=True) for suffix in ("", "-split")]
    with tempfile.TemporaryDirectory(prefix="crisp-writer-keep-table-") as directory:
        work = Path(directory)
        subprocess.run(
            [
                soffice,
                f"-env:UserInstallation={(work / 'profile').as_uri()}",
                "--headless",
                "--convert-to",
                "pdf",
                "--outdir",
                str(work),
                *map(str, sources),
            ],
            check=True,
            timeout=120,
        )
        verify_kept_table_pdfs([work / f"{source.stem}.pdf" for source in sources])


def verify_kept_table_pdfs(pdfs):
    expected = [
        [[], ["InvoiceRow0", "InvoiceRow1", "InvoiceRow2"]],
        [["InvoiceRow0", "InvoiceRow1"], ["InvoiceRow0", "InvoiceRow2"]],
    ]
    for pdf, expected_rows in zip(pdfs, expected, strict=True):
        text = subprocess.check_output(
            ["pdftotext", "-layout", str(pdf), "-"], text=True
        )
        pages = [page.split() for page in text.split("\f") if page.strip()]
        actual = [[word for word in page if word.startswith("InvoiceRow")] for page in pages]
        assert actual == expected_rows, (pdf.name, actual)
        assert "BeforeThree" in pages[0] and "AfterTable" in pages[1], pdf
        print(f"{pdf.name}: checked invoice rows on each page.")


def verify_row_split_pdf(pdf, *, kept=False, first_page_words=3):
    text = subprocess.check_output(
        ["pdftotext", "-layout", str(pdf), "-"], text=True
    )
    pages = [page.split() for page in text.split("\f") if page.strip()]
    row_lines = [
        [word for word in page if word.startswith("BreakLine")]
        for page in pages
    ]
    expected = [f"BreakLine{line}" for line in range(1, 8)]
    assert [word for page in row_lines for word in page] == expected, (pdf, row_lines)
    if kept:
        assert row_lines[:2] == [[], expected], (pdf, row_lines)
    elif first_page_words is None:
        assert len(row_lines) >= 2 and row_lines[0] and row_lines[1], (pdf, row_lines)
    else:
        assert row_lines[:2] == [expected[:first_page_words], expected[first_page_words:]], (
            pdf, row_lines
        )
    assert all("InvoiceHeading" in page for page in pages[:2]), pdf
    assert sum(page.count("Peer") for page in pages) == 1, pdf
    assert "InvoiceAfter" in pages[-1], pdf
    print(f"{pdf.name}: verified row sequence with page word counts {[len(page) for page in row_lines]}.")


def verify_remaining_row(prefix, soffice):
    verify_row_split_pdf(Path(f"{prefix}-crisp.pdf"))
    with tempfile.TemporaryDirectory(prefix="crisp-writer-remaining-row-") as directory:
        work = Path(directory)
        for extension in ("docx", "odt"):
            out = work / extension
            out.mkdir()
            source = Path(f"{prefix}.{extension}").resolve(strict=True)
            kept = Path(f"{prefix}-kept.{extension}").resolve(strict=True)
            subprocess.run(
                [
                    soffice,
                    f"-env:UserInstallation={(work / 'profile').as_uri()}",
                    "--headless",
                    "--convert-to",
                    "pdf",
                    "--outdir",
                    str(out),
                    str(source),
                    str(kept),
                ],
                check=True,
                timeout=120,
            )
            verify_row_split_pdf(out / f"{source.stem}.pdf")
            verify_row_split_pdf(out / f"{kept.stem}.pdf", kept=True)


def verify_column_row_pdf(pdf, first_column_words):
    markup = subprocess.check_output(["pdftotext", "-bbox", str(pdf), "-"], timeout=60)
    root = ET.fromstring(markup)
    page, = root.findall(".//{*}page")
    center = float(page.attrib["width"]) / 2
    columns = [[], []]
    for word in page.findall(".//{*}word"):
        columns[float(word.attrib["xMin"]) >= center].append(
            (float(word.attrib["yMin"]), (word.text or "").strip())
        )
    words = [[text for _, text in sorted(column)] for column in columns]
    lines = [word for column in words for word in column if word.startswith("BreakLine")]
    assert lines == [f"BreakLine{index}" for index in range(1, 8)], (pdf, words)
    assert sum(word.startswith("BreakLine") for word in words[0]) == first_column_words, words
    assert all(column.count("Invoice") == 1 for column in words), words
    assert words[1][-1] == "InvoiceAfter", words
    print(f"{pdf.name}: checks both columns, repeated headings, and following text.")


def verify_column_row(prefix, soffice):
    verify_column_row_pdf(Path(f"{prefix}-crisp.pdf"), 3)
    verify_column_row_pdf(Path(f"{prefix}-control-crisp.pdf"), 3)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-column-row-") as directory:
        work = Path(directory)
        for extension, first_column_words in (("docx", 3), ("odt", 2)):
            out = work / extension
            out.mkdir()
            source = Path(f"{prefix}-control.{extension}").resolve(strict=True)
            subprocess.run(
                [
                    soffice,
                    f"-env:UserInstallation={(work / 'profile').as_uri()}",
                    "--headless", "--convert-to", "pdf",
                    "--outdir", str(out), str(source),
                ],
                check=True,
                timeout=120,
            )
            verify_column_row_pdf(out / f"{source.stem}.pdf", first_column_words)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soffice", default="soffice")
    parser.add_argument(
        "prefix", type=Path, help="fixture prefix or input file, depending on the selected mode"
    )
    parser.add_argument(
        "--word-keep-pdfs", nargs=2, type=Path, metavar=("KEPT", "SPLIT"),
        help="also check PDFs exported by Microsoft Word in keep-table mode",
    )
    parser.add_argument(
        "--word-row-pdfs", nargs=2, type=Path, metavar=("SPLIT", "KEPT"),
        help="also check Microsoft Word PDFs in remaining-row mode",
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--cell-layout", action="store_true", help="validate the Cell Layout fixture"
    )
    mode.add_argument(
        "--cell-clipboard", action="store_true", help="validate the Cell Clipboard fixture"
    )
    mode.add_argument(
        "--html-table-clipboard", action="store_true", help="validate the clipboard HTML fixture"
    )
    mode.add_argument(
        "--nested-navigation", action="store_true", help="validate the nested table DOCX fixture"
    )
    mode.add_argument(
        "--keep-table", action="store_true", help="compare kept and split ODT table pagination"
    )
    mode.add_argument(
        "--cross-page-cells", action="store_true", help="validate a selection across repeated table headers"
    )
    mode.add_argument(
        "--remaining-row", action="store_true", help="validate partial-page row continuation"
    )
    mode.add_argument(
        "--column-row", action="store_true", help="validate same-page column continuation"
    )
    args = parser.parse_args()
    if args.column_row:
        verify_column_row(args.prefix, args.soffice)
        return
    if args.remaining_row:
        verify_remaining_row(args.prefix, args.soffice)
        if args.word_row_pdfs:
            split, kept = args.word_row_pdfs
            verify_row_split_pdf(split, first_page_words=None)
            verify_row_split_pdf(kept, kept=True)
        return
    if args.cross_page_cells:
        verify_cross_page_cells(args.prefix, args.soffice)
        return
    if args.keep_table:
        verify_keep_table(args.prefix, args.soffice)
        if args.word_keep_pdfs:
            verify_kept_table_pdfs(args.word_keep_pdfs)
        return
    if args.nested_navigation:
        verify_nested_navigation(args.prefix, args.soffice)
        return
    if args.html_table_clipboard:
        verify_html_table_clipboard(args.prefix, args.soffice)
        return
    if args.cell_layout:
        verify_selected_cell_layout(args.prefix, args.soffice)
        return
    if args.cell_clipboard:
        verify_cell_clipboard(args.prefix, args.soffice)
        return
    fixtures = [
        Path(f"{args.prefix}-{suffix}.docx").resolve(strict=True)
        for suffix in ("split", "joined", "copied-heading", "refined-join")
    ]
    styled = [
        Path(f"{args.prefix}-styled-{suffix}.odt").resolve(strict=True)
        for suffix in ("split", "joined")
    ]
    with tempfile.TemporaryDirectory(prefix="crisp-writer-structure-") as directory:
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
        verify_tables(
            work / f"{fixtures[0].stem}.odt", [["Stock", "Apples"], ["Pears", "Plums"]]
        )
        verify_tables(
            work / f"{fixtures[1].stem}.odt", [["Stock", "Apples", "Pears", "Plums"]]
        )
        verify_tables(
            work / f"{fixtures[2].stem}.odt",
            [["Stock", "Apples"], ["Stock", "Pears", "Plums"]],
            ["Stock", "Stock"],
        )
        verify_refined_join(work / f"{fixtures[3].stem}.odt")
        verify_refined_join(Path(f"{args.prefix}-refined-join.odt").resolve(strict=True))
        subprocess.run(
            [
                args.soffice,
                f"-env:UserInstallation={(work / 'profile').as_uri()}",
                "--headless",
                "--convert-to",
                "pdf",
                "--outdir",
                str(work),
                *map(str, styled),
            ],
            check=True,
            timeout=120,
        )
        for fixture, bands in zip(styled, (2, 1), strict=True):
            verify_header_bands(work / f"{fixture.stem}.pdf", bands)
        for extension in ("docx", "odt"):
            fixture = Path(f"{args.prefix}-unequal-join.{extension}").resolve(strict=True)
            responsive_before = Path(
                f"{args.prefix}-responsive-before.{extension}"
            ).resolve(strict=True)
            responsive_join = Path(
                f"{args.prefix}-responsive-join.{extension}"
            ).resolve(strict=True)
            edited_rows = Path(
                f"{args.prefix}-omitted-row-edit.{extension}"
            ).resolve(strict=True)
            edited_columns = Path(
                f"{args.prefix}-omitted-column-edit.{extension}"
            ).resolve(strict=True)
            result = work / extension
            result.mkdir()
            subprocess.run(
                [
                    args.soffice,
                    f"-env:UserInstallation={(work / 'profile').as_uri()}",
                    "--headless",
                    "--convert-to",
                    "pdf",
                    "--outdir",
                    str(result),
                    str(fixture),
                    str(responsive_before),
                    str(responsive_join),
                    str(edited_rows),
                    str(edited_columns),
                ],
                check=True,
                timeout=120,
            )
            verify_unequal_join(result / f"{fixture.stem}.pdf")
            verify_unequal_join(result / f"{edited_rows.stem}.pdf", "Inserted")
            verify_omitted_column_edit(result / f"{edited_columns.stem}.pdf")
            verify_responsive_join(
                result / f"{responsive_before.stem}.pdf",
                result / f"{responsive_join.stem}.pdf",
            )


if __name__ == "__main__":
    main()
