"""Compare Writer table rendering in CrispOffice and LibreOffice."""

import argparse
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile


def raster(pdf, dpi):
    ppm = subprocess.check_output(["pdftoppm", "-r", str(dpi), "-singlefile", pdf])
    magic, size, depth, pixels = ppm.split(b"\n", 3)
    width, height = map(int, size.split())
    assert magic == b"P6" and depth == b"255"
    assert len(pixels) == width * height * 3
    return width, height, pixels


def check_border(pdf):
    width, height, pixels = raster(pdf, 144)
    red_columns = set()
    red_rows = set()
    for row in range(height):
        start = row * width * 3
        for col in range(width):
            offset = start + col * 3
            red, green, blue = pixels[offset:offset + 3]
            assert not (blue >= 200 and blue > red + 50 and blue > green + 50), pdf
            if red >= 200 and red > green + 50 and red > blue + 50:
                red_columns.add(col)
                red_rows.add(row)
    assert 3 <= len(red_columns) <= 5 and len(red_rows) >= 35, pdf
    assert max(red_columns) - min(red_columns) + 1 == len(red_columns), pdf


def pdf_text(pdf):
    return " ".join(
        subprocess.check_output(["pdftotext", "-layout", pdf, "-"]).decode().split()
    )


def colored_bands(pdf, dpi, minimum_row_pixels):
    width, _, pixels = raster(pdf, dpi)
    colors = {"red": {}, "blue": {}}
    for index, (red, green, blue) in enumerate(zip(pixels[::3], pixels[1::3], pixels[2::3])):
        if red >= 200 and red > green + 80 and red > blue + 80:
            rows = colors["red"]
        elif blue >= 200 and blue > green + 80 and blue > red + 80:
            rows = colors["blue"]
        else:
            continue
        row = index // width
        rows[row] = rows.get(row, 0) + 1
    result = {}
    for color, counts in colors.items():
        bands = []
        for row, count in counts.items():
            if count <= minimum_row_pixels:
                continue
            if not bands or row > bands[-1][-1] + 1:
                bands.append([])
            bands[-1].append(row)
        result[color] = bands
    return result


def check_asymmetric_borders(fixtures, output):
    expected = {
        "red": [(4, .75, .75), (4, 2, 2), (1.5, 4, .75)],
        "blue": [(.75, .75, 4), (2, 2, 4), (.75, 4, 1.5)],
    }
    for pdf in [
        fixtures / "crisp-asymmetric.pdf",
        output / "asymmetric.pdf",
        output / "asymmetric-docx.pdf",
    ]:
        assert "".join(pdf_text(pdf).split()) == "".join(f"Cell{i}" for i in range(1, 7)), pdf
        colors = colored_bands(pdf, 144, 100)
        assert all(len(bands) == 6 for bands in colors.values()), (pdf, colors)
        for color, bands in colors.items():
            parts = [
                (len(outer) / 2, (inner[0] - outer[-1] - 1) / 2, len(inner) / 2)
                for outer, inner in zip(bands[::2], bands[1::2])
            ]
            for measured, reference in zip(parts, expected[color]):
                assert all(abs(a - b) <= .5 for a, b in zip(measured, reference)), (
                    pdf, color, measured, reference,
                )
            print(f"{pdf.name} {color} outer, gap, inner widths {parts}")


def check_double_borders_and_alignment(fixtures, output):
    for pdf in [
        fixtures / "crisp-odt-double.pdf",
        output / "odt-double.pdf",
        output / "odt-double-docx.pdf",
    ]:
        words = ET.fromstring(subprocess.check_output(
            ["pdftotext", "-bbox", pdf, "-"],
        )).findall(".//{*}word")
        by_y = {}
        for word in words:
            baseline = float(word.attrib["yMin"])
            by_y.setdefault(baseline, []).append((float(word.attrib["xMin"]), word.text))
        y = {
            "".join(text for _, text in sorted(parts)): baseline
            for baseline, parts in by_y.items()
        }
        assert set(y) == {"Upper", "Middle", "Lower"}, (pdf, y)
        assert 25 < y["Middle"] - y["Upper"] < 65, (pdf, y)
        assert 25 < y["Lower"] - y["Middle"] < 65, (pdf, y)
        bands = colored_bands(pdf, 144, 100)["red"]
        assert len(bands) == 2, (pdf, bands)
        assert abs(len(bands[0]) - len(bands[1])) <= 1, (pdf, bands)
        if pdf.name != "odt-double-docx.pdf":
            assert all(3 <= len(band) <= 5 for band in bands), (pdf, bands)
        print(f"{pdf.name} cell text y {y} and double border pixel rows {bands}")


def padding_defaults_fixture(source, target):
    table_ns = "{urn:oasis:names:tc:opendocument:xmlns:table:1.0}"
    style = table_ns + "style-name"
    default_style = table_ns + "default-cell-style-name"
    with zipfile.ZipFile(source) as original, zipfile.ZipFile(target, "w") as fixture:
        content = ET.fromstring(original.read("content.xml"))
        table = content.find(f".//{table_ns}table")
        first_column, second_column = table.findall(table_ns + "table-column")
        first_row, second_row = table.findall(table_ns + "table-row")
        first_cell, second_cell = first_row.findall(table_ns + "table-cell")
        third_cell = second_row.find(table_ns + "table-cell")
        first_cell.attrib.pop(style)
        first_column.set(default_style, second_cell.attrib[style])
        second_column.set(default_style, third_cell.attrib[style])
        second_row.set(default_style, third_cell.attrib.pop(style))
        for entry in original.infolist():
            fixture.writestr(
                entry,
                ET.tostring(content) if entry.filename == "content.xml" else original.read(entry),
            )


def check_local_padding(fixtures, output):
    for pdf in [
        fixtures / "crisp-local-padding.pdf",
        output / "local-padding.pdf",
        output / "local-padding-docx.pdf",
        output / "local-padding-defaults.pdf",
    ]:
        words = ET.fromstring(subprocess.check_output(
            ["pdftotext", "-bbox", pdf, "-"],
        )).findall(".//{*}word")
        positions = {
            word.text: (float(word.attrib["xMin"]), float(word.attrib["yMin"]))
            for word in words
        }
        assert set(positions) == {"A", "B", "C", "D"}, (pdf, positions)
        a, b, c, d = (positions[label] for label in "ABCD")
        if pdf.name == "local-padding-defaults.pdf":
            # Writer can prefer the column default even when the row has one.
            assert abs(b[0] - a[0] - 110) < 1, (pdf, positions)
            assert any(abs(c[0] - a[0] - expected) < 1
                       for expected in [0, 16]), (pdf, positions)
            assert abs(d[0] - b[0]) < 1, (pdf, positions)
            print(f"{pdf.name} cell style defaults positions {positions}")
            continue
        assert abs(c[0] - a[0] - 20) < 1, (pdf, positions)
        assert abs(d[0] - b[0]) < 1, (pdf, positions)
        if pdf.name != "local-padding-docx.pdf":
            assert abs((c[1] - a[1]) - (d[1] - b[1]) - 12) < 1, (pdf, positions)
        print(f"{pdf.name} padded cell text positions {positions}")


def stroke_extents(pdf, vertical):
    width, _, pixels = raster(pdf, 72)
    colors = {tuple(bytes.fromhex(value)): label for label, value in {
        "red": "FF0000", "blue": "0000FF", "green": "006600", "magenta": "FF00FF",
    }.items()}
    seen = {}
    for index, rgb in enumerate(zip(pixels[::3], pixels[1::3], pixels[2::3])):
        if rgb not in colors:
            continue
        x, y = index % width, index // width
        along, across = (y, x) if vertical else (x, y)
        name = colors[rgb]
        lo, hi, cross_lo, cross_hi = seen.get(name, (along, along, across, across))
        seen[name] = (
            min(lo, along), max(hi, along),
            min(cross_lo, across), max(cross_hi, across),
        )
    return seen


def check_partial_borders(fixtures, output, word_pdf_dir):
    for name, vertical, color, expected_text in [
        ("spanning-border", False, "blue", ["Strong", "Blocked", "Neutral", "Total"]),
        ("merged-border", True, "green", ["Merged", "Strong", "Blocked", "Weak"]),
    ]:
        crisp_pdf = fixtures / f"crisp-{name}.pdf"
        writer_pdf = output / f"{name}.pdf"
        assert "".join(pdf_text(crisp_pdf).split()) == "".join(expected_text)
        assert pdf_text(writer_pdf).split() == expected_text
        crisp = stroke_extents(crisp_pdf, vertical)
        assert set(crisp) == {"red", color}, crisp
        upper = crisp["red"]
        lower = crisp[color]
        assert lower[0] - upper[1] > 4, crisp
        assert max(upper[2], lower[2]) <= min(upper[3], lower[3]), crisp
        print(f"{name} CrispOffice extents {crisp}")
        print(f"{name} LibreOffice extents {stroke_extents(writer_pdf, vertical)}")
        if word_pdf_dir is not None:
            word_pdf = word_pdf_dir / f"word-{name}.pdf"
            assert pdf_text(word_pdf).split() == expected_text
            print(f"{name} Microsoft Word extents {stroke_extents(word_pdf, vertical)}")


def check_continuation_borders(fixtures, output, word_pdf_dir):
    cases = (
        ("continuation-border", True, "Merged Top neighbor Middle neighbor Bottom neighbor Below"),
        ("themed-border", False, " ".join(f"R{row}C{col}" for row in range(6) for col in range(5))),
    )
    for name, vertical, expected in cases:
        crisp_pdf = fixtures / f"crisp-{name}.pdf"
        writer_pdf = output / f"{name}.pdf"
        assert "".join(pdf_text(crisp_pdf).split()) == "".join(expected.split())
        assert pdf_text(writer_pdf).split() == expected.split()
        crisp = stroke_extents(crisp_pdf, vertical)
        if vertical:
            assert set(crisp) == {"red", "blue", "magenta"}, crisp
            assert crisp["blue"][0] - crisp["red"][1] > 4, crisp
            assert max(crisp["red"][2], crisp["blue"][2]) <= min(
                crisp["red"][3], crisp["blue"][3]
            ), crisp
            assert abs(crisp["magenta"][0] - crisp["blue"][1]) <= 4, crisp
        else:
            assert set(crisp) == {"blue"} and crisp["blue"][1] - crisp["blue"][0] > 35, crisp
        libreoffice = stroke_extents(writer_pdf, vertical)
        if vertical:
            assert "magenta" in libreoffice, libreoffice
        print(f"{name} CrispOffice extents {crisp}")
        print(f"{name} LibreOffice extents {libreoffice}")
        if word_pdf_dir is not None:
            word_pdf = word_pdf_dir / f"word-{name}.pdf"
            assert "".join(pdf_text(word_pdf).split()) == "".join(expected.split())
            word = stroke_extents(word_pdf, vertical)
            if vertical:
                assert "magenta" in word, word
            else:
                assert set(word) == {"blue"}, word
            print(f"{name} Microsoft Word extents {word}")


def check_mixed_odt_borders(fixtures, output):
    for path in (
        fixtures / "crisp-odt-mixed.pdf",
        output / "odt-mixed.pdf",
        output / "odt-mixed-docx.pdf",
    ):
        assert "".join(pdf_text(path).split()) == "FirstcellSecondcell", path
        strokes = stroke_extents(path, False)
        assert set(strokes) == {"red", "green", "blue"}, (path, strokes)
        assert strokes["red"][1] - strokes["red"][0] > 30, (path, strokes)
        assert strokes["blue"][1] - strokes["blue"][0] > 30, (path, strokes)
        assert strokes["green"][3] - strokes["green"][2] > 10, (path, strokes)
        print(f"{path.name} mixed strokes {strokes}")


def check_covered_odt_borders(fixtures, output, compound=False):
    name = "compound-ink" if compound else "odt-covered-ink"
    expected_text = "Compoundmerge" if compound else "Mergedcell"
    crisp_pdf = fixtures / f"crisp-{name}.pdf"
    crisp = stroke_extents(crisp_pdf, True)
    expected = {"red", "blue", "magenta"}
    if compound:
        expected.add("green")
    assert set(crisp) == expected, crisp
    assert crisp["blue"][0] - crisp["red"][1] > 22, crisp
    assert abs(crisp["magenta"][0] - crisp["blue"][1]) <= 4, crisp
    assert crisp["magenta"][3] - crisp["magenta"][2] > 110, crisp
    if compound:
        assert abs(crisp["green"][2] - crisp["magenta"][3]) <= 4, crisp
    for path in (crisp_pdf, output / f"{name}.pdf", output / f"{name}-docx.pdf"):
        assert "".join(pdf_text(path).split()) == expected_text, path
        print(f"{path.name} continuation strokes {stroke_extents(path, True)}")


def check_patterned_odt_borders(fixtures, output):
    for path in (
        fixtures / "crisp-odt-patterned.pdf",
        output / "odt-patterned.pdf",
        output / "odt-patterned-docx.pdf",
    ):
        assert "".join(pdf_text(path).split()) == "FirstcellSecondcell", path
        width, _, pixels = raster(path, 144)
        positions = {"red": set(), "blue": set()}
        for index, rgb in enumerate(zip(pixels[::3], pixels[1::3], pixels[2::3])):
            if rgb == (255, 0, 0):
                positions["red"].add(index % width)
            elif rgb == (0, 0, 255):
                positions["blue"].add(index % width)
        coverage = {}
        for color, columns in positions.items():
            assert columns, (path, color)
            span = max(columns) - min(columns) + 1
            coverage[color] = round(len(columns) / span, 2)
            assert span >= 200 and 0.1 < coverage[color] < 0.95, (path, coverage)
        points = (max(positions["blue"]) - min(positions["red"]) + 1) / 2
        assert abs(points - 240) < 15, (path, points)
        print(f"{path.name} fixed stroke span {points}pt, pattern coverage {coverage}")


def check_style_region_borders(fixtures, output, word_pdf_dir):
    expected = "".join(f"R{row}C{col}" for row in range(6) for col in range(5))
    paths = [
        fixtures / "crisp-region-ink.pdf",
        output / "region-ink-odt.pdf",
        output / "region-ink.pdf",
    ]
    if word_pdf_dir is not None:
        paths.append(word_pdf_dir / "word-region-ink.pdf")
    for path in paths:
        assert "".join(pdf_text(path).split()) == expected, path
        strokes = stroke_extents(path, False)
        if path in paths[:2]:
            assert set(strokes) == {"red", "green", "blue"}, (path, strokes)
            assert strokes["red"][1] - strokes["red"][0] > 30, (path, strokes)
            assert strokes["blue"][1] - strokes["blue"][0] > 110, (path, strokes)
            assert strokes["green"][3] - strokes["green"][2] > 10, (path, strokes)
        print(f"{path.name} conditional strokes {strokes}")


def check_irregular_style_borders(fixtures, output):
    for stem, words in [
        ("irregular-style", ["Lead", "Header", "Inset", "Left", "Right"]),
        ("merged-style", ["Lead", "Header", "Middle", "Foot"]),
        ("merged-style-rtl", ["Lead", "Header", "Middle", "Foot"]),
    ]:
        paths = [
            fixtures / f"crisp-{stem}.pdf",
            output / f"{stem}-odt.pdf",
            output / f"{stem}.pdf",
        ]
        for index, path in enumerate(paths):
            text = "".join(pdf_text(path).split())
            assert len(text) == sum(map(len, words)), (path, text)
            assert all(text.count(word) == 1 for word in words), (path, text)
            strokes = stroke_extents(path, False)
            if index == 0 or (index == 1 and stem != "merged-style-rtl"):
                assert set(strokes) == {"red", "green", "blue"}, (path, strokes)
                red, green, blue = (strokes[color] for color in ("red", "green", "blue"))
                if stem == "merged-style-rtl":
                    assert blue[0] < green[0] < red[0], (path, strokes)
                else:
                    assert red[0] < green[0] < blue[1], (path, strokes)
            if index < 2 and stem.startswith("merged-style"):
                bands = colored_bands(path, 72, 300)["blue"]
                assert len(bands) == 1 and len(bands[0]) >= 2, (path, bands)
            print(f"{path.name} conditional strokes {strokes}")


def check_split_style_borders(fixtures, output, *, odt=False):
    crisp = fixtures / "crisp-split-style.pdf"
    libreoffice = output / "split-style.pdf"
    split_pdfs = [crisp]
    if odt:
        split_pdfs += [
            fixtures / "crisp-split-style-odt.pdf",
            output / "split-style-odt.pdf",
        ]
    for path in [*split_pdfs, libreoffice]:
        assert "".join(pdf_text(path).split()) == "WideInset", path

    for path in split_pdfs:
        check_split_style_widths(path)
    print(f"{libreoffice.name} conditional strokes {stroke_extents(libreoffice, False)}")
    if odt:
        for index, path in enumerate([
            fixtures / "crisp-split-horizontal.pdf",
            output / "split-horizontal.pdf",
        ]):
            assert "".join(pdf_text(path).split()) == "Span", path
            colors = stroke_extents(path, False)
            if index == 0:
                assert set(colors) == {"red", "green", "blue"}, (path, colors)
                assert colors["blue"][1] - colors["blue"][0] + 1 == 90, colors
                assert colors["green"][1] - colors["green"][0] + 1 == 80, colors
            print(f"{path.name} authored split strokes {colors}")


def check_split_style_widths(pdf, expected=(60, 85, 110)):
    width, height, pixels = raster(pdf, 72)
    red = bytes.fromhex("FF0000")
    blue = bytes.fromhex("0000FF")
    for row in range(height):
        row_start = row * width * 3
        runs = []
        for x in range(width):
            at = row_start + x * 3
            color = pixels[at:at + 3]
            if color not in (red, blue):
                continue
            if runs and runs[-1][0] == color and runs[-1][2] == x:
                runs[-1] = (color, runs[-1][1], x + 1)
            else:
                runs.append((color, x, x + 1))
        if [color for color, _, _ in runs] == [red, blue, red]:
            widths = [end - start for _, start, end in runs]
            if all(abs(a - b) <= 1 for a, b in zip(widths, expected)):
                assert all(a[2] == b[1] for a, b in zip(runs, runs[1:])), runs
                print(f"{pdf.name} red, blue, red stroke widths {widths}pt")
                return
    raise AssertionError(f"Missing partitioned stroke in {pdf}")


def check_custom_odt_borders(fixtures, output, soffice):
    def colors(path, expected_text):
        assert "".join(pdf_text(path).split()) == expected_text, path
        return stroke_extents(path, False)

    source_pdf = fixtures / "crisp-custom-width.pdf"
    rendered_pdf = output / "custom-width.pdf"
    for path in (source_pdf, rendered_pdf):
        assert set(colors(path, "FirstcellSecondcell")) == {"red", "blue"}, path
    crisp = colors(fixtures / "crisp-split-covered.pdf", "Compoundmerge")
    assert set(crisp) == {"red", "blue", "green", "magenta"}, crisp
    split = colors(output / "split-covered.pdf", "Compoundmerge")
    print(f"LibreOffice split-bottom fixture strokes {split}")

    resaved = output / "resaved"
    resaved.mkdir()
    subprocess.run([
        soffice, f"-env:UserInstallation={(output / 'profile').as_uri()}",
        "--headless", "--convert-to", "odt", "--outdir", str(resaved),
        str(fixtures / "custom-width.odt"),
    ], check=True, timeout=120)
    ns = "{urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0}"
    with zipfile.ZipFile(resaved / "custom-width.odt") as package:
        root = ET.fromstring(package.read("content.xml"))
    widths = {}
    for props in root.findall(".//{*}table-cell-properties"):
        parts = props.get(ns + "border-top", "").lower().split()
        if len(parts) == 3 and parts[2] in ("#ff0000", "#0000ff"):
            assert parts[0].endswith("pt"), parts
            widths[parts[2]] = float(parts[0][:-2])
    expected = {"#ff0000": 0.340157, "#0000ff": 1.07}
    assert set(widths) == set(expected), widths
    assert all(abs(widths[color] - width) <= .03 for color, width in expected.items()), widths
    print(f"LibreOffice ODT resave border widths {widths}pt")


def check_spaced_odt_borders(fixtures, output, soffice):
    for path in [fixtures / "crisp-independent-edges.pdf", output / "independent-edges.pdf"]:
        assert "".join(pdf_text(path).split()) == "FirstcellSecondcell", path
        colors = stroke_extents(path, True)
        assert set(colors) == {"red", "blue"}, (path, colors)
        red, blue = colors["red"], colors["blue"]
        assert red[3] - red[2] + 1 == 2 and blue[3] - blue[2] + 1 == 3, colors
        assert red[3] + 1 == blue[2], (path, colors)
        print(f"{path.name} opposing borders painted side by side")

    crisp = fixtures / "crisp-spaced-conditional.pdf"
    libreoffice = output / "spaced-conditional.pdf"
    for path in [crisp, libreoffice]:
        assert "".join(pdf_text(path).split()) == "WideInsetFirstSecond", path
    check_split_style_widths(crisp, (70, 90, 100))
    colors = stroke_extents(libreoffice, False)
    assert {"red", "blue", "green"} <= set(colors), (libreoffice, colors)
    print(f"{libreoffice.name} spaced table strokes {colors}")

    resaved = output / "resaved"
    resaved.mkdir()
    subprocess.run([
        soffice, f"-env:UserInstallation={(output / 'profile').as_uri()}",
        "--headless", "--convert-to", "odt", "--outdir", str(resaved),
        str(fixtures / "spaced-conditional.odt"),
    ], check=True, timeout=120)
    ns = "{urn:crispoffice:xmlns:odf-table:1.0}"
    for path in [fixtures / "spaced-conditional.odt", resaved / "spaced-conditional.odt"]:
        with zipfile.ZipFile(path) as package:
            root = ET.fromstring(package.read("content.xml"))
        observed = [
            node.attrib[ns + "cell-spacing-twips"]
            for node in root.iter()
            if ns + "cell-spacing-twips" in node.attrib
        ]
        if path.parent == fixtures:
            assert set(observed) == {"100", "0", "40"}, (path, observed)
        print(f"{path} numeric spacing values {observed}")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixtures", type=Path)
    parser.add_argument("--soffice", default="soffice")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--partial", action="store_true")
    group.add_argument("--continuations", action="store_true")
    group.add_argument("--odt-mixed", action="store_true")
    group.add_argument("--odt-covered", action="store_true")
    group.add_argument("--odt-compound", action="store_true")
    group.add_argument("--odt-patterned", action="store_true")
    group.add_argument("--odt-double", action="store_true")
    group.add_argument("--odt-asymmetric", action="store_true")
    group.add_argument("--odt-padding", action="store_true")
    group.add_argument("--style-regions", action="store_true")
    group.add_argument("--irregular-styles", action="store_true")
    group.add_argument("--split-style", action="store_true")
    group.add_argument("--odt-span-styles", action="store_true")
    group.add_argument("--odt-spaced-borders", action="store_true")
    group.add_argument("--odt-custom-borders", action="store_true")
    parser.add_argument("--word-pdf-dir", type=Path)
    args = parser.parse_args()
    fixtures = args.fixtures.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="crisp-writer-shared-borders-") as folder:
        output = Path(folder)
        if args.odt_compound:
            names = ["compound-ink.odt", "compound-ink-docx.docx"]
        elif args.odt_custom_borders:
            names = ["custom-width.odt", "split-covered.odt"]
        elif args.odt_spaced_borders:
            names = ["independent-edges.odt", "spaced-conditional.odt"]
        elif args.odt_span_styles:
            names = ["split-style.docx", "split-style-odt.odt", "split-horizontal.odt"]
        elif args.split_style:
            names = ["split-style.docx"]
        elif args.irregular_styles:
            names = [
                f"{stem}{suffix}"
                for stem in ("irregular-style", "merged-style", "merged-style-rtl")
                for suffix in (".docx", "-odt.odt")
            ]
        elif args.style_regions:
            names = ["region-ink.docx", "region-ink-odt.odt"]
        elif args.odt_covered:
            names = ["odt-covered-ink.odt", "odt-covered-ink-docx.docx"]
        elif args.odt_patterned:
            names = ["odt-patterned.odt", "odt-patterned-docx.docx"]
        elif args.odt_double:
            names = ["odt-double.odt", "odt-double-docx.docx"]
        elif args.odt_asymmetric:
            names = ["asymmetric.odt", "asymmetric-docx.docx"]
        elif args.odt_padding:
            names = ["local-padding.odt", "local-padding-docx.docx"]
        elif args.odt_mixed:
            names = ["odt-mixed.odt", "odt-mixed-docx.docx"]
        elif args.continuations:
            names = ["continuation-border.docx", "themed-border.docx"]
        elif args.partial:
            names = ["spanning-border.docx", "merged-border.docx"]
        else:
            names = ["shared-border.docx", "conditional.docx"]
        inputs = [fixtures / name for name in names]
        if args.odt_padding:
            defaults = output / "local-padding-defaults.odt"
            padding_defaults_fixture(inputs[0], defaults)
            inputs.append(defaults)
        subprocess.run([
            args.soffice, f"-env:UserInstallation={(output / 'profile').as_uri()}",
            "--headless", "--convert-to", "pdf", "--outdir", str(output),
            *(str(path) for path in inputs),
        ], check=True, timeout=120)
        if args.partial:
            check_partial_borders(fixtures, output, args.word_pdf_dir)
            return
        if args.continuations:
            check_continuation_borders(fixtures, output, args.word_pdf_dir)
            return
        if args.odt_mixed:
            check_mixed_odt_borders(fixtures, output)
            return
        if args.odt_covered or args.odt_compound:
            check_covered_odt_borders(fixtures, output, compound=args.odt_compound)
            return
        if args.odt_patterned:
            check_patterned_odt_borders(fixtures, output)
            return
        if args.odt_double:
            check_double_borders_and_alignment(fixtures, output)
            return
        if args.odt_asymmetric:
            check_asymmetric_borders(fixtures, output)
            return
        if args.odt_padding:
            check_local_padding(fixtures, output)
            return
        if args.odt_spaced_borders:
            check_spaced_odt_borders(fixtures, output, args.soffice)
            return
        if args.odt_custom_borders:
            check_custom_odt_borders(fixtures, output, args.soffice)
            return
        if args.split_style or args.odt_span_styles:
            check_split_style_borders(fixtures, output, odt=args.odt_span_styles)
            return
        if args.irregular_styles:
            check_irregular_style_borders(fixtures, output)
            return
        if args.style_regions:
            check_style_region_borders(fixtures, output, args.word_pdf_dir)
            return
        check_border(fixtures / "crisp-shared-border.pdf")
        check_border(output / "shared-border.pdf")
        assert pdf_text(fixtures / "conditional.docx.pdf") == "4 3 1"
        print("CrispOffice and LibreOffice rendered one red border and zero blue strokes.")
        print(f"LibreOffice DOCX conditional output: {pdf_text(output / 'conditional.pdf')}")


if __name__ == "__main__":
    main()
