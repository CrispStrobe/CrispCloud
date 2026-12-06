"""Compare Writer column geometry and separators with LibreOffice."""

import argparse
from itertools import groupby
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree


def rule_bounds(pdf, pdftoppm, page=1):
    ppm = subprocess.check_output(
        [pdftoppm, "-r", "144", "-f", str(page), "-l", str(page), "-singlefile", str(pdf)],
        timeout=60,
    )
    magic, dimensions, maximum, pixels = ppm.split(b"\n", 3)
    assert magic == b"P6" and maximum == b"255", pdf
    width, height = map(int, dimensions.split())
    assert len(pixels) == width * height * 3, pdf
    color = bytes.fromhex("C00000")
    points = []
    offset = pixels.find(color)
    while offset >= 0:
        if offset % 3 == 0:
            pixel = offset // 3
            points.append((pixel % width, pixel // width))
        offset = pixels.find(color, offset + 1)
    assert points, f"{pdf}: the red column rule is missing"
    xs, ys = zip(*points)
    return min(xs) / 2, min(ys) / 2, max(xs) / 2, max(ys) / 2


def check_paragraphs(pdf, pdftotext):
    root = ElementTree.fromstring(
        subprocess.check_output([pdftotext, "-bbox", str(pdf), "-"], timeout=60)
    )
    page, = root.findall(".//{*}page")
    words = {word.text: float(word.attrib["yMin"]) for word in page.findall(".//{*}word")}
    assert words.keys() == {"Before", "LeftOne", "LeftTwo", "RightOne", "RightTwo", "After"}, pdf
    return words


def check_pattern(pdf, pdftoppm, pdftotext):
    # At 720 dpi a tenth of a point spans one pixel. Crop around the column
    # midpoint to keep memory use small even at that resolution.
    markup = subprocess.check_output([pdftotext, "-bbox", str(pdf), "-"], timeout=60)
    root = ElementTree.fromstring(markup)
    page, = root.findall(".//{*}page")
    x = round(float(page.attrib["width"]) * 5) - 25
    words = {word.text: float(word.attrib["yMin"]) for word in page.findall(".//{*}word")}
    start = int((words["LeftOne"] - 6) * 10)
    height = round(words["After"] * 10) - start
    ppm = subprocess.check_output(
        [
            pdftoppm, "-r", "720", "-x", str(x), "-y", str(start),
            "-W", "50", "-H", str(height), "-singlefile", str(pdf),
        ],
        timeout=60,
    )
    magic, dimensions, maximum, pixels = ppm.split(b"\n", 3)
    assert magic == b"P6" and maximum == b"255", pdf
    width, height = map(int, dimensions.split())
    rows = [
        any(
            pixels[i] > 170 and pixels[i + 1] < 140 and pixels[i + 2] < 140
            for i in range(y * width * 3, (y + 1) * width * 3, 3)
        )
        for y in range(height)
    ]
    return [len(list(run)) for painted, run in groupby(rows) if painted]


def verify_patterns(args, work):
    for pattern, expected in (("dotted", 120), ("dashed", 18), ("dot-dashed", 28)):
        stem = f"{args.prefix}-{pattern}"
        crisp = Path(f"{stem}-crisp.pdf")
        source = Path(f"{stem}.odt").resolve(strict=True)
        convert(args.soffice, work, source)
        native = work / f"{source.stem}.pdf"
        actual = check_pattern(crisp, args.pdftoppm, args.pdftotext)
        reference = check_pattern(native, args.pdftoppm, args.pdftotext)
        assert abs(len(actual) - expected) <= 1, (pattern, actual)
        if pattern == "dot-dashed":
            assert actual[1] >= 10 * actual[0], actual
            assert reference, native
        else:
            assert abs(len(actual) - len(reference)) <= 1, (pattern, actual, reference)
        print(f"{pattern}: CrispOffice {len(actual)} strokes, LibreOffice {len(reference)}.", flush=True)


def convert(soffice, work, source):
    subprocess.run(
        [
            soffice,
            f"-env:UserInstallation={(work / 'profile').as_uri()}",
            "--headless", "--convert-to", "pdf",
            "--outdir", str(work), str(source),
        ],
        check=True,
        timeout=120,
    )


def check_column_positions(crisp, native, expected_words, pdftotext, *,
                           column_split=None, distinguish_columns=False, tolerance=0.5):
    def page_positions(page):
        words = [
            (word.text, float(word.attrib["xMin"]), float(word.attrib["yMin"]))
            for word in page.findall(".//{*}word")
        ]
        if column_split is None:
            return {text: (x, y) for text, x, y in words}
        if distinguish_columns:
            positions = {}
            for text, x, y in words:
                key = (text, x >= column_split)
                assert key not in positions, key
                positions[key] = (x, y)
            return positions
        # A PDF text run may represent an entire line as one bounding box.
        # Compare tokens and line origins per column instead of PDF segmentation.
        columns = {}
        for text, x, y in words:
            columns.setdefault((x >= column_split, y), []).append((x, text))
        positions = {}
        for (_, y), words in columns.items():
            text = " ".join(token for _, value in sorted(words) for token in value.split())
            positions[text] = (min(x for x, _ in words), y)
        return positions

    def positions(pdf):
        markup = subprocess.check_output(
            [pdftotext, "-bbox", str(pdf), "-"], timeout=60
        )
        return [
            page_positions(page)
            for page in ElementTree.fromstring(markup).findall(".//{*}page")
        ]

    for actual, expected, words in zip(
        positions(crisp), positions(native), expected_words, strict=True
    ):
        assert actual.keys() == expected.keys() == words
        assert all(
            abs(a - b) <= tolerance
            for key, actual_point in actual.items()
            for a, b in zip(actual_point, expected[key])
        ), (actual, expected)


def check_page_style(crisp, native, args):
    words = [{"LeftOne", "RightOne"}, {"LeftTwo", "RightTwo"}]
    check_column_positions(crisp, native, words, args.pdftotext)
    for index in range(1, len(words) + 1):
        actual_rule = rule_bounds(crisp, args.pdftoppm, index)
        native_rule = rule_bounds(native, args.pdftoppm, index)
        assert all(abs(a - b) <= 0.5 for a, b in zip(actual_rule, native_rule)), (
            actual_rule, native_rule
        )
    print("Both pages retain the text columns and dashed rule within half a point.", flush=True)


def verify_widow_control(args, work):
    words = [{"Intro1", "Intro2", *(f"Closing{index}" for index in range(1, 6))}]
    for suffix in ("on", "off"):
        stem = f"{args.prefix}-{suffix}"
        crisp = Path(f"{stem}-crisp.pdf")
        for format_name in ("odt", "docx"):
            output = work / format_name
            output.mkdir(exist_ok=True)
            source = Path(f"{stem}.{format_name}").resolve(strict=True)
            convert(args.soffice, output, source)
            check_column_positions(crisp, output / f"{source.stem}.pdf", words, args.pdftotext)
    print("Both formats match with widow control enabled and disabled.", flush=True)


def merged_table_page(left_rows, right_rows, covered_rows):
    return {
        (f"{side}{row}", right_column)
        for right_column, rows in ((False, left_rows), (True, right_rows))
        for row in rows
        for side in ("Left", "Right")
        if side == "Right" or row not in covered_rows
    }


def verify_section_balance(args, work):
    word_sets = {
        "on": [{"Before", "One", "Two", "Three", "Four", "Five", "Six", "After"}],
        "off": [{"Before", "One", "Two", "Three", "Four", "Five", "Six", "After"}],
        "unequal": [{
            " ".join(f"Word00{index}" for index in range(first, end))
            for first, end in [(0, 5), (5, 10), (10, 14), (14, 16), (16, 18), (18, 19)]
        }],
        "multipage": [
            {f"Line{index}" for index in range(20)},
            {f"Line{index}" for index in range(20, 25)},
        ],
        "continuation": [
            {f"Line{index}" for index in range(20)},
            {"After", *(f"Line{index}" for index in range(20, 25))},
        ],
        "authored-column": [
            {"Intro1", "Intro2", "After", *(f"Body{index}" for index in range(1, 9))},
        ],
        "leading-inline-column": [
            {"Intro1", "Intro2", "After", *(f"Body{index}" for index in range(1, 9))},
        ],
        "middle-inline-column": [
            {"Intro", "After", *(f"Body{index}" for index in range(1, 9))},
        ],
        "repeated-inline-column": [
            {"Left"},
            {"Right", *(f"Body{index}" for index in range(1, 8))},
        ],
        "authored-page": [
            {f"Intro{index}" for index in range(1, 13)},
            {f"Body{index}" for index in range(1, 9)},
        ],
        "page-opening-column": [
            {f"Intro{index}" for index in range(1, 13)},
            {f"Body{index}" for index in range(1, 9)},
        ],
        "keep-next": [
            {"Intro1", "Intro2", "Heading", "Subtitle", "Body1", "Body2", "After"},
        ],
        "kept-table": [
            {"Intro1", "Intro2", "Intro3", "Row0", "Row1", "End1", "End2", "After"},
        ],
        "split-table": [{
            *((word, False) for word in ("Intro", "Row0", "Row1", "Row2")),
            *((word, True) for word in ("Row0", "Row3", "Row4", "End")),
        }],
        "continued-table": [
            {
                *((f"Row{row}", False) for row in range(10)),
                ("Row0", True),
                *((f"Row{row}", True) for row in range(10, 19)),
            },
            {
                ("Row0", False),
                *((f"Row{row}", False) for row in range(19, 23)),
                *((word, True) for word in ("Row0", "Row23", "Row24", "After")),
            },
        ],
        "row-fragment-table": [
            {
                *((f"Line{line}", False) for line in range(10)),
                *((f"Line{line}", True) for line in range(10, 20)),
            },
            {
                *((word, False) for word in ("Line20", "Line21", "Row1", "Row2", "Row3")),
                *((word, True) for word in ("Row4", "Row5", "Row6", "After", "End")),
            },
        ],
        "row-fragment-tie-table": [
            {
                *((f"Line{line}", False) for line in range(10)),
                *((f"Line{line}", True) for line in range(10, 20)),
            },
            {
                *((word, False) for word in ("Line20", "Line21", "Row1", "Row2")),
                *((word, True) for word in ("Row3", "Row4", "Row5", "Row6", "After")),
            },
        ],
        "continued-merged-table": [
            merged_table_page(range(10), (0, *range(10, 19)), {3}),
            merged_table_page((0, *range(19, 23)), (0, 23, 24), {21, 24}) | {("After", True)},
        ],
        "continued-merged-header-table": [
            merged_table_page(range(10), (0, 1, *range(10, 18)), {1, 3}),
            merged_table_page((0, 1, *range(18, 22)), (0, 1, 22, 23, 24), {1, 21, 24}) | {("After", True)},
        ],
        "page-inside-merge-table": [
            merged_table_page(range(10), (0, *range(10, 19)), {3}),
            merged_table_page((0, *range(19, 23)), (0, 23, 24), {19, 24}) | {("After", True)},
        ],
        "page-inside-merge-header-table": [
            merged_table_page(range(10), (0, 1, *range(10, 18)), {1, 3}),
            merged_table_page((0, 1, *range(18, 22)), (0, 1, 22, 23, 24), {1, 18, 24}) | {("After", True)},
        ],
        "spanning-merge-table": [
            merged_table_page(range(10), (0, *range(10, 19)), {3}),
            merged_table_page((0, *range(19, 26)), (0, *range(26, 33)), set(range(19, 31))) | {("After", True)},
        ],
        "spanning-merge-header-table": [
            merged_table_page(range(10), (0, 1, *range(10, 18)), {1, 3}),
            merged_table_page((0, 1, *range(18, 25)), (0, 1, *range(25, 31)), {1, *range(18, 29)}) | {("After", True)},
        ],
        "nested-table": [{
            *((word, False) for word in ("Intro", "Row0", "Row1", "Row2", "Row3")),
            *((word, True) for word in ("Row0", "Nested1", "Nested2", "CellEnd", "End")),
        }],
        "merged-table": [{
            *((word, False) for word in (
                "Intro", "Left0", "Right0", "Left1", "Right1", "Right2", "Left3",
            )),
            *((word, True) for word in (
                "Left0", "Right0", "Left4", "Right4", "Left5", "Right5", "Left6", "Right6", "End",
            )),
        }],
    }
    for suffix, ranges, header in (
        ("spanning-row-fragment-table", [(0, 10, 20), (20, 29, 36)], False),
        ("spanning-row-header-fragment-table", [(0, 9, 18), (18, 27, 34)], True),
    ):
        word_sets[suffix] = [
            {
                *((f"Line{line}", False) for line in range(start, split)),
                *((f"Line{line}", True) for line in range(split, end)),
                *({("Header", False), ("Header", True)} if header else set()),
                *({("After", True)} if page == 1 else set()),
            }
            for page, (start, split, end) in enumerate(ranges)
        ]
    for mode in ("leading", "middle", "trailing", "moved-mark"):
        word_sets[f"inline-page-{mode}"] = [
            {"Intro"},
            {f"Body{index}" for index in range(1, 8 if mode == "moved-mark" else 9)},
        ]
    for suffix, words in word_sets.items():
        stem = f"{args.prefix}-{suffix}"
        source = Path(f"{stem}.odt").resolve(strict=True)
        convert(args.soffice, work, source)
        # LibreOffice text positions differ around some table borders.
        tolerance = {
            "nested-table": 2.51,
            "continued-merged-header-table": 1.01,
            "page-inside-merge-header-table": 1.01,
            "spanning-merge-table": 1.01,
            "spanning-merge-header-table": 1.01,
            "row-fragment-table": 1.01,
            "row-fragment-tie-table": 1.01,
            "spanning-row-fragment-table": 1.01,
            "spanning-row-header-fragment-table": 1.51,
        }.get(suffix, 0.51 if suffix.endswith("-table") else 0.5)
        table_columns = suffix in (
            "split-table", "merged-table", "nested-table", "continued-table",
            "continued-merged-table", "continued-merged-header-table",
            "page-inside-merge-table", "page-inside-merge-header-table",
            "spanning-merge-table", "spanning-merge-header-table",
            "row-fragment-table", "row-fragment-tie-table",
            "spanning-row-fragment-table", "spanning-row-header-fragment-table",
        )
        check_column_positions(
            Path(f"{stem}-crisp.pdf"),
            work / f"{source.stem}.pdf",
            words,
            args.pdftotext,
            column_split=200 if table_columns else 300 if suffix == "unequal" else None,
            distinguish_columns=table_columns,
            tolerance=tolerance,
        )
        print(f"ODT {suffix} section text positions agree within {tolerance:g} pt.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soffice", default="soffice")
    parser.add_argument("--pdftoppm", default="pdftoppm")
    parser.add_argument("--pdftotext", default="pdftotext")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--patterns", action="store_true", help="also check the patterned rules")
    mode.add_argument("--page-style", action="store_true", help="check the two-page style fixture")
    mode.add_argument("--unequal-columns", action="store_true", help="check explicit ODT and DOCX widths")
    mode.add_argument("--widow-control", action="store_true", help="check paragraph breaks with widow control")
    mode.add_argument("--section-balance", action="store_true", help="check balanced and sequential ODT sections")
    parser.add_argument("prefix", type=Path, help="CRISP_WRITER_COLUMN_RULE_FIXTURE path")
    args = parser.parse_args()
    crisp = Path(f"{args.prefix}-crisp.pdf")
    with tempfile.TemporaryDirectory(prefix="crisp-writer-column-rule-live-") as directory:
        work = Path(directory)
        if args.widow_control:
            verify_widow_control(args, work)
            return
        if args.section_balance:
            verify_section_balance(args, work)
            return
        source = Path(f"{args.prefix}.odt").resolve(strict=True)
        convert(args.soffice, work, source)
        native = work / f"{source.stem}.pdf"
        if args.page_style:
            check_page_style(crisp, native, args)
            return
        if args.unequal_columns:
            words = [{"Wide", "Middle", "Narrow"}]
            check_column_positions(crisp, native, words, args.pdftotext)
            word = work / "docx"
            word.mkdir()
            convert(args.soffice, word, source.with_suffix(".docx"))
            check_column_positions(crisp, word / native.name, words, args.pdftotext)
            print("ODT and DOCX column positions agree within half a point.", flush=True)
            return
        actual = rule_bounds(crisp, args.pdftoppm)
        expected = rule_bounds(native, args.pdftoppm)
        assert all(abs(a - b) <= 0.5 for a, b in zip(actual, expected)), (actual, expected)
        crisp_text = check_paragraphs(crisp, args.pdftotext)
        native_text = check_paragraphs(native, args.pdftotext)
        assert all(abs(y - native_text[word]) <= 0.5 for word, y in crisp_text.items())
        print("Column rule and paragraph positions agree within half a point.", flush=True)
        if args.patterns:
            verify_patterns(args, work)


if __name__ == "__main__":
    main()
