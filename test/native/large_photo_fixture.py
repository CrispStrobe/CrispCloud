"""Generate a deterministic 48 MP grayscale PNG with no imaging dependencies."""

import random
import struct
import sys
import zlib
from pathlib import Path


def generate(destination: Path) -> None:
    width, height = 8000, 6000
    rng = random.Random(48)
    encoder = zlib.compressobj(level=1)
    with destination.open("xb") as output:
        def chunk(kind: bytes, data: bytes) -> None:
            output.write(struct.pack(">I", len(data)))
            output.write(kind)
            output.write(data)
            output.write(struct.pack(">I", zlib.crc32(data, zlib.crc32(kind))))

        output.write(b"\x89PNG\r\n\x1a\n")
        chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0))
        for _ in range(height):
            data = encoder.compress(b"\0" + rng.randbytes(width))
            if data:
                chunk(b"IDAT", data)
        chunk(b"IDAT", encoder.flush())
        chunk(b"IEND", b"")


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
