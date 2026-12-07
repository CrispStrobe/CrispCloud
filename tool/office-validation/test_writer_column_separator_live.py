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


def convert(soffice, work, *sources):
    subprocess.run(
        [
            soffice,
            f"-env:UserInstallation={(work / 'profile').as_uri()}",
            "--headless", "--convert-to", "pdf",
            "--outdir", str(work), *map(str, sources),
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
        "retained-merge-row-table": [
            {
                *merged_table_page((0, 1), (0,), set()),
                *((f"Line{line}", False) for line in range(8)),
                *((f"Line{line}", True) for line in range(8, 17)),
            },
            {
                *merged_table_page((0, 3, 4), (0, *range(5, 9)), {3}),
                *((f"Line{line}", False) for line in range(17, 20)),
                ("After", True),
            },
        ],
        "replayed-merge-row-table": [
            {
                *merged_table_page((0, 1), (0,), set()),
                *((f"Line{line}", False) for line in range(8)),
                *((f"Line{line}", True) for line in range(8, 17)),
            },
            {
                *merged_table_page((0,), (0, 3, 4), {3}),
                *((f"Line{line}", False) for line in range(17, 25)),
                *((f"Line{line}", True) for line in range(25, 30)),
                ("After", True),
            },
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
            "retained-merge-row-table": 1.01,
            "replayed-merge-row-table": 1.01,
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
            "retained-merge-row-table", "replayed-merge-row-table",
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


def verify_balanced_footnotes(args, work):
    stem = f"{args.prefix}-body-footnotes"
    source = Path(f"{stem}.odt").resolve(strict=True)
    convert(args.soffice, work, source)
    for index, pdf in enumerate((Path(f"{stem}-crisp.pdf"), work / f"{source.stem}.pdf")):
        markup = subprocess.check_output(
            [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
        )
        page, = ElementTree.fromstring(markup).findall(".//{*}page")
        words = page.findall(".//{*}word")
        body = [word for word in words if word.text.startswith("Body")]
        assert sorted(word.text for word in body) == [f"Body{i}" for i in range(1, 9)]
        note_words = [word for word in words if word.text in {"AlphaNote", "BetaNote"}]
        assert [word.text for word in note_words] == ["AlphaNote", "BetaNote"]
        note_top = min(float(word.attrib["yMin"]) for word in note_words)
        assert all(float(word.attrib["yMax"]) < note_top for word in body)
        for label in ("1", "2"):
            marks = [word for word in words if word.text == label]
            assert len(marks) == 2, (pdf, label)
            mark = min(marks, key=lambda word: float(word.attrib["yMin"]))
            reference_text = "Body1" if label == "1" else "Body6"
            reference = next(word for word in body if word.text == reference_text)
            marker_top = float(mark.attrib["yMin"])
            assert float(reference.attrib["yMin"]) <= marker_top < float(reference.attrib["yMax"])
            assert abs(float(mark.attrib["xMin"]) - float(reference.attrib["xMax"])) < 1
        # Writer currently distributes the body differently in LibreOffice.
        if index == 0:
            left = [word.text for word in body if float(word.attrib["xMin"]) < 200]
            assert left == ["Body1", "Body2", "Body3", "Body4"], left
    print("Both readers keep the two footnotes on their reference page in order.", flush=True)


def verify_balanced_frames(args, work):
    for wrap, left in (("square", 4), ("topBottom", 3)):
        stem = f"{args.prefix}-fixed-frame-{wrap}"
        source = Path(f"{stem}.odt").resolve(strict=True)
        convert(args.soffice, work, source)
        positions = []
        for pdf in (Path(f"{stem}-crisp.pdf"), work / f"{source.stem}.pdf"):
            markup = subprocess.check_output(
                [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
            )
            page, = ElementTree.fromstring(markup).findall(".//{*}page")
            words = page.findall(".//{*}word")
            assert sorted(word.text for word in words) == [
                *(f"Body{i}" for i in range(1, 9)), "Caption"
            ], pdf
            coords = {
                word.text: (float(word.attrib["xMin"]), float(word.attrib["yMin"]))
                for word in words
            }
            caption_x, caption_y = coords.pop("Caption")
            assert 30 <= caption_x < 102 and 24 <= caption_y < 60, (pdf, caption_x, caption_y)
            for i in range(1, 9):
                x, y = coords[f"Body{i}"]
                assert (x < 200) == (i <= left), (pdf, i, x, y)
                if i <= left and y < 60:
                    assert wrap == "square" and x >= 102, (pdf, i, x, y)
            positions.append(coords)
        for word, (x, y) in positions[0].items():
            ref_x, ref_y = positions[1][word]
            assert abs(x - ref_x) <= 1.1 and abs(y - ref_y) <= 1.1, (wrap, word)
        print(f"ODT {wrap} frame body positions agree within 1.1 pt.", flush=True)


def verify_balanced_pictures(args, anchor):
    for wrap, beside_x, left_count in (
        ("square", 108, 4), ("tight", 90, 4), ("through", 90, 4),
        ("topAndBottom", 30, 3),
    ):
        pdf = Path(f"{args.prefix}-{anchor}-picture-{wrap}-crisp.pdf")
        markup = subprocess.check_output(
            [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
        )
        page, = ElementTree.fromstring(markup).findall(".//{*}page")
        words = page.findall(".//{*}word")
        assert sorted(word.text for word in words) == [
            f"Body{i}" for i in range(1, 9)
        ], pdf
        for word in words:
            i = int(word.text.removeprefix("Body"))
            x = float(word.attrib["xMin"])
            y = float(word.attrib["yMin"])
            target_x = beside_x if i <= 3 else 30 if i == 4 else 250
            if i > left_count:
                target_x = 250
            assert abs(x - target_x) <= 0.1, (pdf, word.text, x)
            if wrap == "topAndBottom" and i <= left_count:
                assert y >= 64, (pdf, word.text, y)
        ppm = subprocess.check_output(
            [args.pdftoppm, "-r", "72", "-f", "1", "-l", "1", "-singlefile", str(pdf)],
            timeout=60,
        )
        magic, dimensions, maximum, pixels = ppm.split(b"\n", 3)
        assert magic == b"P6" and maximum == b"255", pdf
        width, height = map(int, dimensions.split())
        assert len(pixels) == width * height * 3, pdf
        ink = bytes((68, 175, 213))
        points = [
            (i % width, i // width)
            for i in range(width * height)
            if pixels[i * 3 : i * 3 + 3] == ink
        ]
        xs, ys = zip(*points)
        bounds = min(xs), min(ys), max(xs), max(ys)
        assert all(abs(a - b) <= 1 for a, b in zip(bounds, (30, 24, 101, 59))), (pdf, bounds)
        print(f"CrispOffice PDF preserves the {wrap} {anchor} picture anchor and balanced text.", flush=True)


def verify_exported_balanced_pictures(args, work, anchor, tolerance):
    for wrap, left_count in (
        ("square", 4), ("tight", 4), ("through", 4), ("topAndBottom", 3),
    ):
        stem = f"{args.prefix}-{anchor}-picture-{wrap}"
        source = Path(f"{stem}.odt").resolve(strict=True)
        convert(args.soffice, work, source)
        positions = []
        for pdf in (Path(f"{stem}-crisp.pdf"), work / f"{source.stem}.pdf"):
            markup = subprocess.check_output(
                [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
            )
            page, = ElementTree.fromstring(markup).findall(".//{*}page")
            words = page.findall(".//{*}word")
            assert sorted(word.text for word in words) == [
                f"Body{i}" for i in range(1, 9)
            ], pdf
            positions.append({
                word.text: (float(word.attrib["xMin"]), float(word.attrib["yMin"]))
                for word in words
            })
        for i in range(1, 9):
            word = f"Body{i}"
            x, y = positions[0][word]
            native_x, native_y = positions[1][word]
            assert (native_x < 200) == (i <= left_count), (wrap, word, native_x)
            assert abs(x - native_x) <= min(0.3, tolerance), (wrap, word, x, native_x)
            assert abs(y - native_y) <= tolerance, (wrap, word, y, native_y)
        print(f"LibreOffice matches the {wrap} {anchor} ODT picture's text positions within {tolerance} pt.", flush=True)


def verify_floating_picture_spacing(args, work):
    for case, expected, tolerance in (
        ("opening-offset", {"After"}, 0.2),
        ("body-offset", {"Before", "After"}, 0.2),
        ("body-clearance", {"Before", "After"}, 3.2),
    ):
        stem = f"{args.prefix}-picture-spacing-{case}"
        source = Path(f"{stem}.odt").resolve(strict=True)
        convert(args.soffice, work, source)
        positions = []
        for pdf in (Path(f"{stem}-crisp.pdf"), work / f"{source.stem}.pdf"):
            markup = subprocess.check_output(
                [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
            )
            page, = ElementTree.fromstring(markup).findall(".//{*}page")
            words = page.findall(".//{*}word")
            assert len(words) == len(expected), pdf
            positions.append({
                word.text: (float(word.attrib["xMin"]), float(word.attrib["yMin"]))
                for word in words
            })
            assert positions[-1].keys() == expected, pdf
        for word, (x, y) in positions[0].items():
            native_x, native_y = positions[1][word]
            assert abs(x - native_x) <= 0.2, (case, word, x, native_x)
            assert abs(y - native_y) <= tolerance, (case, word, y, native_y)
        print(f"ODT picture {case} text positions agree within {tolerance:g} pt.", flush=True)


def verify_list_pictures(args, work):
    for kind in ("bulleted", "numbered"):
        stem = f"{args.prefix}-{kind}"
        source = Path(f"{stem}.odt").resolve(strict=True)
        for folder, document in (
            (work / "odt", source), (work / "docx", source.with_suffix(".docx")),
        ):
            folder.mkdir(exist_ok=True)
            convert(args.soffice, folder, document)
        positions = []
        for pdf in (
            Path(f"{stem}-crisp.pdf"),
            work / "odt" / f"{source.stem}.pdf",
            work / "docx" / f"{source.stem}.pdf",
        ):
            markup = subprocess.check_output(
                [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
            )
            page, = ElementTree.fromstring(markup).findall(".//{*}page")
            entries = page.findall(".//{*}word")
            words = [word.text for word in entries]
            measured = {"Before", "Following", "4.", "5.", "6."}
            positions.append({
                word.text: float(word.attrib["xMin"])
                for word in entries if word.text in measured
            })
            assert [word for word in words if word in ("Before", "after", "Following")] == [
                "Before", "after", "Following",
            ], (pdf, words)
            if kind == "numbered":
                assert [word for word in words if word in ("4.", "5.", "6.")] == [
                    "4.", "5.", "6.",
                ], (pdf, words)
            images = subprocess.check_output(
                [args.pdfimages, "-list", str(pdf)], text=True, timeout=60
            )
            rasters = [row for line in images.splitlines()[2:]
                       if (row := line.split()) and row[2] == "image"]
            assert len(rasters) == 2 and all(row[0] == "1" for row in rasters), (pdf, images)
        crisp, odt, docx = positions
        for native in (odt, docx):
            assert crisp.keys() == native.keys(), (kind, crisp, native)
            for word, x in crisp.items():
                assert abs(x - native[word]) <= 0.2, (kind, word, x, native[word])
        print(
            f"Both readers render two pictures and match {kind} list positions within 0.2 pt.",
            flush=True,
        )


def verify_nested_lists(args, work):
    source = Path(f"{args.prefix}.odt").resolve(strict=True)
    convert(args.soffice, work, source)
    positions = []
    for pdf in (Path(f"{args.prefix}-crisp.pdf"), work / f"{source.stem}.pdf"):
        markup = subprocess.check_output(
            [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
        )
        page, = ElementTree.fromstring(markup).findall(".//{*}page")
        words = page.findall(".//{*}word")
        assert [word.text for word in words] == [
            "1.", "Item0", "1.", "Item1", "2.", "Item2", "2.", "Item3",
        ], (pdf, [word.text for word in words])
        positions.append([
            (float(word.attrib["xMin"]), float(word.attrib["yMin"]))
            for word in words
        ])
    for (x, y), (native_x, native_y) in zip(*positions):
        assert abs(x - native_x) <= 0.2 and abs(y - native_y) <= 0.2, (
            x, y, native_x, native_y,
        )
    print("Both readers match nested list text and marker positions within 0.2 pt.", flush=True)


def picture_ink_regions(pdf, pdftoppm, page=1):
    ppm = subprocess.check_output(
        [pdftoppm, "-r", "144", "-f", str(page), "-l", str(page), "-singlefile", str(pdf)],
        timeout=60,
    )
    magic, dimensions, maximum, pixels = ppm.split(b"\n", 3)
    assert magic == b"P6" and maximum == b"255", pdf
    width, height = map(int, dimensions.split())
    assert len(pixels) == width * height * 3, pdf
    points = []
    # Writer can encode a fixture as JPEG, shifting red by one level.
    for color in (bytes((68, 175, 213)), bytes((67, 175, 213))):
        offset = pixels.find(color)
        while offset >= 0:
            if offset % 3 == 0:
                x, y = offset // 3 % width, offset // 3 // width
                points.append((x, y))
            offset = pixels.find(color, offset + 1)
    points.sort(key=lambda point: point[1])
    regions = []
    for y, row in groupby(points, key=lambda point: point[1]):
        xs = [x for x, _ in row]
        if regions and y == regions[-1][3] + 1:
            left, top, right, _ = regions[-1]
            regions[-1] = (min(left, min(xs)), top, max(right, max(xs)), y)
        else:
            regions.append((min(xs), y, max(xs), y))
    return regions


def verify_cell_pictures(args, work):
    source = Path(f"{args.prefix}.odt").resolve(strict=True)
    docx = work / "docx"
    docx.mkdir()
    convert(args.soffice, work, source)
    convert(args.soffice, docx, source.with_suffix(".docx"))
    positions = []
    picture_positions = []
    for pdf in (
        Path(f"{args.prefix}-crisp.pdf"),
        work / f"{source.stem}.pdf",
        docx / f"{source.stem}.pdf",
    ):
        markup = subprocess.check_output(
            [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
        )
        page, = ElementTree.fromstring(markup).findall(".//{*}page")
        words = {
            word.text: (float(word.attrib["xMin"]), float(word.attrib["yMin"]))
            for word in page.findall(".//{*}word")
        }
        assert words.keys() == {"Owner", "text", "Neighbor", "Second"}, (pdf, words)
        positions.append(words)
        regions = picture_ink_regions(pdf, args.pdftoppm)
        assert len(regions) == 2, (pdf, regions)
        assert words["Owner"][1] > regions[0][3] / 2 + 5, (pdf, words, regions)
        assert words["Neighbor"][1] < regions[0][1] / 2 + 5, (pdf, words, regions)
        picture_positions.append(regions)
    for native in positions[1:]:
        for word, (x, y) in positions[0].items():
            ref_x, ref_y = native[word]
            assert abs(x - ref_x) <= 0.2 and abs(y - ref_y) <= 0.2, (word, x, y, ref_x, ref_y)
    for native in picture_positions[1:]:
        for crisp, expected in zip(picture_positions[0], native):
            assert all(abs(a - b) <= 2 for a, b in zip(crisp, expected)), (crisp, expected)
    print("Both readers paint the cell pictures within 1 pt and match text within 0.2 pt.", flush=True)


def verify_cell_side_wrap(args, work):
    for wrap in ("square", "tight", "through"):
        stem = f"{args.prefix}-{wrap}"
        source = Path(f"{stem}.odt").resolve(strict=True)
        for suffix in ("odt", "docx"):
            folder = work / suffix
            folder.mkdir(exist_ok=True)
            convert(args.soffice, folder, source.with_suffix(f".{suffix}"))
        positions = {}
        for label, pdf in (
            ("crisp", Path(f"{stem}-crisp.pdf")),
            ("odt", work / "odt" / f"{source.stem}.pdf"),
            ("docx", work / "docx" / f"{source.stem}.pdf"),
        ):
            markup = subprocess.check_output(
                [args.pdftotext, "-bbox", str(pdf), "-"], timeout=60
            )
            page, = ElementTree.fromstring(markup).findall(".//{*}page")
            positions[label] = {
                word.text: (float(word.attrib["xMin"]), float(word.attrib["yMin"]))
                for word in page.findall(".//{*}word")
            }
            assert positions[label].keys() == {"Owner", "Beside", "Below", "Neighbor"}, pdf
            rasters = subprocess.check_output(
                [args.pdfimages, "-list", str(pdf)], text=True, timeout=60
            )
            images = [row for line in rasters.splitlines()[2:]
                      if (row := line.split()) and row[2] == "image"]
            assert len(images) == 1 and images[0][0] == "1", pdf
        crisp = positions["crisp"]
        for label in ("odt", "docx"):
            native = positions[label]
            for word, (x, y) in crisp.items():
                ref_x, ref_y = native[word]
                assert abs(y - ref_y) <= 0.6, (label, wrap, word, y, ref_y)
                if label == "odt" and wrap == "square" and word == "Below":
                    # Writer's ODT conversion can quantize the picture bottom
                    # past this exact boundary. That line can still wrap.
                    assert min(abs(x - ref_x), abs(native["Beside"][0] - ref_x)) <= 0.2
                else:
                    assert abs(x - ref_x) <= 0.2, (label, wrap, word, x, ref_x)
        print(f"Matched {wrap} cell text and verified the exported picture.", flush=True)


def verify_cell_picture_flow(args, work):
    for case in ("first-paragraph", "cell-flow"):
        stem = f"{args.prefix}-{case}"
        source = Path(f"{stem}.odt").resolve(strict=True)
        convert(args.soffice, work, source)
        crisp = Path(f"{stem}-crisp.pdf")
        native = work / f"{source.stem}.pdf"
        check_column_positions(
            crisp, native, [{"Owner", "Following", "Below", "Neighbor"}],
            args.pdftotext, tolerance=0.6,
        )
        ink = [picture_ink_regions(pdf, args.pdftoppm) for pdf in (crisp, native)]
        assert all(len(regions) == 1 for regions in ink), (case, ink)
        assert all(abs(a - b) <= 2 for a, b in zip(ink[0][0], ink[1][0])), (case, ink)
        if case == "cell-flow":
            # 72 pt page margin plus the 120 pt table column.
            assert all(regions[0][2] <= 384 for regions in ink), (case, ink)
        print(f"Matched {case} cell text and picture placement.", flush=True)


def verify_horizontal_picture_anchors(args, work, *, aligned=False):
    variants = [
        f"{reference}-{alignment}" if alignment else reference
        for reference in ("page", "margin")
        for alignment in (("left", "center", "right") if aligned else ("",))
    ]
    verify_picture_positions(
        args, work, variants,
        text_words=None if aligned else {"First", "Owner", "Following"},
        separate_odt_preview=aligned,
    )


def verify_vertical_picture_anchors(args, work):
    verify_picture_positions(
        args, work,
        ["page-square", "margin-square", "margin-topAndBottom",
         "margin-inFront", "margin-behind"],
        text_words={"First", "Lead", "Owner", "Following", "Last"},
    )


def verify_vertical_picture_alignment(args, work):
    verify_picture_positions(
        args, work,
        [f"{reference}-{position}"
         for reference in ("page", "margin")
         for position in ("top", "center", "bottom")],
        text_words={"First", "Lead", "Owner", "Following", "Last"},
        separate_odt_preview=True,
    )


def verify_line_picture_anchors(args, work):
    verify_picture_positions(
        args, work, ["down", "up", "top", "center", "bottom"],
        text_words={"First", "Lead", "Owner", "Before", "Following"},
    )


def verify_wrapped_line_picture_anchors(args, work):
    verify_picture_positions(
        args, work, ["square", "character", "tight", "through", "top-bottom"],
        text_words={"Lead", "Anchor", "Next", "Around", "Clear", "Tail", "Following"},
    )


def verify_facing_picture_alignment(args, work):
    verify_picture_positions(
        args, work,
        [f"{reference}-{position}"
         for reference in ("page", "margin")
         for position in ("inside", "outside")],
        text_words={"Owner", "Next", "Tail"},
        separate_odt_preview=True,
        pages=3,
        # LibreOffice drops DOCX wrap distances for these margin alignments.
        docx_text_exceptions={"margin-inside", "margin-outside"},
    )


def verify_character_picture_offsets(args, work):
    verify_picture_positions(
        args, work, ["right", "left", "page", "margin"],
        text_words={"First", "Lead", "Owner", "BeforeAfter", "Following"},
    )


def verify_side_margin_picture_position(args, work):
    verify_picture_positions(
        args, work,
        [f"{side}Margin-{position}" for side in ("left", "right")
         for position in ("offset", "left", "center", "right")],
        text_words={"Owner", "Next"}, pages=2,
    )


def verify_binding_margin_picture_position(args, work):
    verify_picture_positions(
        args, work,
        [f"{side}Margin-{position}" for side in ("inside", "outside")
         for position in ("inside", "outside")],
        text_words={"Owner", "Next"}, pages=2, formats=("odt",),
    )
    # LibreOffice's DOCX importer preserves this pairing across both pages.
    verify_picture_positions(
        args, work, ["insideMargin-inside"],
        text_words={"Owner", "Next"}, pages=2, formats=("docx",),
    )


def verify_binding_margin_picture_offsets(args, work):
    verify_picture_positions(
        args, work, ["insideMargin-offset", "outsideMargin-offset"],
        text_words={"Owner", "Next"}, pages=2, formats=("odt",),
    )
    # LibreOffice interprets DOCX outsideMargin offsets as content offsets.
    verify_picture_positions(
        args, work, ["insideMargin-offset"],
        text_words={"Owner", "Next"}, pages=2, formats=("docx",),
    )


def verify_paragraph_margin_picture_position(args, work):
    verify_picture_positions(
        args, work, ["start-center", "start-offset", "end-right",
                     "end-offset", "start-inside", "end-outside"],
        text_words={"First", "Owner"}, pages=2,
    )


def verify_facing_picture_offsets(args, work):
    verify_picture_positions(
        args, work, [f"{area}-mirrored-offset"
                     for area in ("page", "margin", "column", "indent", "start", "end")],
        text_words={"First", "Owner"}, pages=2,
    )


def verify_character_picture_alignment(args, work):
    verify_picture_positions(
        args, work, ["align-left", "align-center", "align-right"],
        text_words={"First", "Lead", "Owner", "BeforeAfter", "Following"},
    )


def verify_facing_character_picture_alignment(args, work):
    verify_picture_positions(
        args, work, ["character-inside", "character-outside"],
        text_words={"Owner", "Next", "Tail"},
        separate_odt_preview=True, pages=3, formats=("odt",),
    )


def verify_facing_character_picture_offsets(args, work):
    variants = [f"character-{sign}-offset" for sign in ("positive", "negative")]
    words = {"Owner", "Next", "Tail"}
    # LibreOffice interprets character-relative ODT offsets from the same
    # edge on even pages. Its DOCX importer places the resolved offsets.
    verify_picture_positions(
        args, work, variants, text_words=words, pages=3,
        formats=("odt",), picture_pages=(1, 3),
    )
    verify_picture_positions(
        args, work, variants, text_words=words, pages=3, formats=("docx",),
    )


def verify_page_positioned_character_anchors(args, work):
    # LibreOffice 26.8 omits these ODT pictures on continuation pages.
    # CrispOffice's ODT reopen and placement are covered by the fixture test.
    verify_picture_positions(
        args, work, ["character-page", "character-margin", "character-binding"],
        formats=("docx",), picture_pages=(2,), empty_picture_pages=(1,),
    )
    verify_picture_positions(
        args, work, ["paragraph-page"],
        picture_pages=(1,), empty_picture_pages=(2,),
    )


def verify_column_picture_alignment(args, work):
    words = {"First", "Owner", "Following"}
    verify_picture_positions(
        args, work, ["left", "center", "right", "offset"], text_words=words,
    )
    verify_picture_positions(
        args, work, ["indented", "indented-left", "indented-center",
                     "indented-inside", "indented-outside"],
        text_words=words, formats=("odt",),
    )
    verify_picture_positions(
        args, work, ["indented-offset", "indented-negative-offset"],
        text_words=words,
    )


def verify_picture_positions(
    args, work, variants, *, text_words=None, separate_odt_preview=False, pages=1,
    docx_text_exceptions=(), formats=("odt", "docx"), picture_pages=None,
    empty_picture_pages=(),
):
    for suffix in formats:
        folder = work / suffix
        folder.mkdir(exist_ok=True)
        sources = [
            Path(f"{args.prefix}-{variant}.{suffix}").resolve(strict=True)
            for variant in variants
        ]
        convert(args.soffice, folder, *sources)
        for variant, source in zip(variants, sources):
            tag = "-odt" if separate_odt_preview and suffix == "odt" else ""
            crisp = source.with_name(f"{source.stem}{tag}-crisp.pdf")
            native = folder / f"{source.stem}.pdf"
            if text_words is not None and not (
                suffix == "docx" and variant in docx_text_exceptions
            ):
                check_column_positions(
                    crisp, native, [text_words] * pages,
                    args.pdftotext, tolerance=0.2,
                )
            for page in picture_pages or range(1, pages + 1):
                crisp_regions = picture_ink_regions(crisp, args.pdftoppm, page)
                native_regions = picture_ink_regions(native, args.pdftoppm, page)
                assert len(crisp_regions) == len(native_regions) == 1, (
                    source.name, page, crisp_regions, native_regions,
                )
                crisp_ink, = crisp_regions
                native_ink, = native_regions
                assert all(abs(a - b) <= 2 for a, b in zip(crisp_ink, native_ink)), (
                    source.name, page, crisp_ink, native_ink,
                )
            for page in empty_picture_pages:
                for pdf in (crisp, native):
                    assert not picture_ink_regions(pdf, args.pdftoppm, page), (
                        pdf.name, page, "picture on a page without its anchor",
                    )
            checked = "" if picture_pages is None else (
                f" on pages {', '.join(map(str, picture_pages))}"
            )
            print(f"Matched picture geometry for {source.name}{checked}.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--soffice", default="soffice")
    parser.add_argument("--pdftoppm", default="pdftoppm")
    parser.add_argument("--pdftotext", default="pdftotext")
    parser.add_argument("--pdfimages", default="pdfimages")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--patterns", action="store_true", help="also check the patterned rules")
    mode.add_argument("--page-style", action="store_true", help="check the two-page style fixture")
    mode.add_argument("--unequal-columns", action="store_true", help="check explicit ODT and DOCX widths")
    mode.add_argument("--widow-control", action="store_true", help="check paragraph breaks with widow control")
    mode.add_argument("--section-balance", action="store_true", help="check balanced and sequential ODT sections")
    mode.add_argument("--horizontal-picture-anchors", action="store_true", help="check page- and margin-relative pictures in two columns")
    mode.add_argument("--horizontal-picture-alignment", action="store_true", help="check left, center and right pictures relative to the page and margins")
    mode.add_argument("--vertical-picture-anchors", action="store_true", help="check page- and margin-relative vertical offsets across picture wrap modes")
    mode.add_argument("--vertical-picture-alignment", action="store_true", help="check top, center and bottom pictures relative to the page and margins")
    mode.add_argument("--wrapped-line-picture-anchors", action="store_true", help="check wraps around a picture positioned from its anchor line")
    mode.add_argument("--line-picture-anchors", action="store_true", help="check offsets and alignment of pictures anchored to a text line")
    mode.add_argument("--facing-picture-alignment", action="store_true", help="check inside and outside picture alignment on three facing pages")
    mode.add_argument("--side-margin-picture-position", action="store_true", help="check fixed side margins across two pages")
    mode.add_argument("--binding-margin-picture-position", action="store_true", help="check mirrored side margins across facing pages")
    mode.add_argument("--binding-margin-picture-offsets", action="store_true", help="check fixed offsets from mirrored margins")
    mode.add_argument("--facing-picture-offsets", action="store_true", help="check fixed offsets from alternating edges of ODT positioning areas")
    mode.add_argument("--paragraph-margin-picture-position", action="store_true", help="check paragraph margins in unequal columns")
    mode.add_argument("--character-picture-offsets", action="store_true", help="check positive and negative character-relative picture offsets")
    mode.add_argument("--character-picture-alignment", action="store_true", help="check left, center, and right alignment to a character anchor")
    mode.add_argument("--page-positioned-character-anchors", action="store_true", help="check the owning page of page-positioned character and paragraph pictures")
    mode.add_argument("--facing-character-picture-offsets", action="store_true", help="check signed facing-page offsets relative to the anchor character")
    mode.add_argument("--facing-character-picture-alignment", action="store_true", help="check inside and outside ODT alignment to a character across facing pages")
    mode.add_argument("--column-picture-alignment", action="store_true", help="check alignment and offsets inside unequal columns")
    mode.add_argument("--cell-picture-flow", action="store_true", help="check the cell containment and First Paragraph options")
    mode.add_argument("--cell-side-wrap", action="store_true", help="check the Square, Tight and Through cells")
    mode.add_argument("--cell-pictures", action="store_true", help="check the pictures anchored inside table cells")
    mode.add_argument("--nested-lists", action="store_true", help="check the repeatedly saved nested numbered lists")
    mode.add_argument("--list-pictures", action="store_true", help="check pictures inside numbered and bulleted lists")
    mode.add_argument("--shared-picture", action="store_true", help="check the picture anchored in authored text")
    parser.add_argument("prefix", type=Path, help="CRISP_WRITER_COLUMN_RULE_FIXTURE path")
    args = parser.parse_args()
    crisp = Path(f"{args.prefix}-crisp.pdf")
    with tempfile.TemporaryDirectory(prefix="crisp-writer-column-rule-live-") as directory:
        work = Path(directory)
        if args.horizontal_picture_anchors or args.horizontal_picture_alignment:
            verify_horizontal_picture_anchors(
                args, work, aligned=args.horizontal_picture_alignment,
            )
            return
        if args.vertical_picture_anchors:
            verify_vertical_picture_anchors(args, work)
            return
        if args.vertical_picture_alignment:
            verify_vertical_picture_alignment(args, work)
            return
        if args.wrapped_line_picture_anchors:
            verify_wrapped_line_picture_anchors(args, work)
            return
        if args.line_picture_anchors:
            verify_line_picture_anchors(args, work)
            return
        if args.facing_picture_alignment:
            verify_facing_picture_alignment(args, work)
            return
        if args.side_margin_picture_position:
            verify_side_margin_picture_position(args, work)
            return
        if args.binding_margin_picture_position:
            verify_binding_margin_picture_position(args, work)
            return
        if args.binding_margin_picture_offsets:
            verify_binding_margin_picture_offsets(args, work)
            return
        if args.facing_picture_offsets:
            verify_facing_picture_offsets(args, work)
            return
        if args.paragraph_margin_picture_position:
            verify_paragraph_margin_picture_position(args, work)
            return
        if args.character_picture_offsets:
            verify_character_picture_offsets(args, work)
            return
        if args.character_picture_alignment:
            verify_character_picture_alignment(args, work)
            return
        if args.page_positioned_character_anchors:
            verify_page_positioned_character_anchors(args, work)
            return
        if args.facing_character_picture_offsets:
            verify_facing_character_picture_offsets(args, work)
            return
        if args.facing_character_picture_alignment:
            verify_facing_character_picture_alignment(args, work)
            return
        if args.column_picture_alignment:
            verify_column_picture_alignment(args, work)
            return
        if args.cell_picture_flow:
            verify_cell_picture_flow(args, work)
            return
        if args.cell_side_wrap:
            verify_cell_side_wrap(args, work)
            return
        if args.cell_pictures:
            verify_cell_pictures(args, work)
            return
        if args.nested_lists:
            verify_nested_lists(args, work)
            return
        if args.list_pictures:
            verify_list_pictures(args, work)
            return
        if args.widow_control:
            verify_widow_control(args, work)
            return
        if args.section_balance:
            verify_section_balance(args, work)
            verify_balanced_footnotes(args, work)
            verify_balanced_frames(args, work)
            for anchor, tolerance in (("floating", 1.1), ("shared", 0.2)):
                verify_balanced_pictures(args, anchor)
                verify_exported_balanced_pictures(args, work, anchor, tolerance)
            verify_floating_picture_spacing(args, work)
            return
        source = Path(f"{args.prefix}.odt").resolve(strict=True)
        convert(args.soffice, work, source)
        native = work / f"{source.stem}.pdf"
        if args.shared_picture:
            check_column_positions(
                crisp, native, [{"Before", "linked", "after", "Next"}],
                args.pdftotext, tolerance=0.5,
            )
            for pdf in (crisp, native):
                ppm = subprocess.check_output(
                    [args.pdftoppm, "-r", "72", "-f", "1", "-l", "1",
                     "-singlefile", str(pdf)], timeout=60,
                )
                magic, dimensions, maximum, pixels = ppm.split(b"\n", 3)
                assert magic == b"P6" and maximum == b"255", pdf
                width, height = map(int, dimensions.split())
                assert len(pixels) == width * height * 3, pdf
                for x, y in ((73, 73), (94, 73), (73, 106), (94, 106)):
                    offset = (y * width + x) * 3
                    assert pixels[offset:offset + 3] == b"\0\0\0", (pdf, x, y)
            print("Both readers keep the picture and its host text within 0.5 pt.", flush=True)
            return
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
