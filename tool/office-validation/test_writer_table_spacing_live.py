"""Measure visible table gaps in CrispOffice and Microsoft Word PDFs."""

import argparse
from itertools import groupby
from pathlib import Path
import subprocess


def projections(pdf, shade):
    ppm = subprocess.check_output(["pdftoppm", "-r", "144", "-singlefile", pdf])
    magic, size, depth, pixels = ppm.split(b"\n", 3)
    width, height = map(int, size.split())
    assert magic == b"P6" and depth == b"255"
    assert len(pixels) == width * height * 3
    cols, rows = set(), set()
    color = bytes([shade] * 3)
    for offset in range(0, len(pixels), 3):
        if pixels[offset:offset + 3] == color:
            row, col = divmod(offset // 3, width)
            cols.add(col)
            rows.add(row)

    def bands(values):
        runs = []
        for _, group in groupby(enumerate(sorted(values)), lambda pair: pair[1] - pair[0]):
            coordinates = [index for _, index in group]
            if len(coordinates) >= 4:
                runs.append((coordinates[0] / 2, (coordinates[-1] + 1) / 2))
        return runs

    return bands(cols), bands(rows)


def check_spacing(baseline, spaced, shade, expected):
    old_x, old_y = projections(baseline, shade)
    new_x, new_y = projections(spaced, shade)
    for old, new in [(old_x, new_x), (old_y, new_y)]:
        assert old and len(new) == 2, (baseline, spaced, old, new)
        leading = new[0][0] - old[0][0]
        gap = new[1][0] - new[0][1]
        assert abs(leading - expected) <= 1, (spaced, leading)
        # The fill stops inside its border stroke in some exporters.
        assert expected - 1 <= gap <= expected + 3, (spaced, gap)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixtures", type=Path)
    args = parser.parse_args()
    fixtures = args.fixtures.resolve(strict=True)
    check_spacing(fixtures / "crisp-baseline.pdf", fixtures / "crisp-spacing.pdf", 204, 24)
    check_spacing(fixtures / "word-baseline.pdf", fixtures / "word-spaced.pdf", 238, 24)
    print("CrispOffice and Microsoft Word show matching 24-point inner and outer gaps.")


if __name__ == "__main__":
    main()
