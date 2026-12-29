"""Independently verify the queued ZIP fixture with Python's ZIP64 reader."""

from pathlib import Path
import sys
import zipfile


GIB = 1 << 30


def verify(path: Path, mode: str) -> None:
    if mode not in ("stored", "deflated"):
        raise ValueError(f"Unknown ZIP fixture {mode}")
    stored = mode == "stored"
    sizes = [3, 2, 2] if stored else [7]
    method = zipfile.ZIP_STORED if stored else zipfile.ZIP_DEFLATED
    with zipfile.ZipFile(path) as archive:
        if sorted(archive.namelist()) != [f"file {i}.bin" for i in range(len(sizes))]:
            raise ValueError("Missing or unexpected archive members")
        if stored and max(info.header_offset for info in archive.infolist()) < 4 * GIB:
            raise ValueError("Expected a member header beyond 4 GiB")
        for i, size in enumerate(sizes):
            info = archive.getinfo(f"file {i}.bin")
            if info.file_size != size * GIB or info.compress_type != method:
                raise ValueError(f"Wrong size or compression for {info.filename}")
            # Read through EOF for zipfile's CRC check and compare with the
            # original data, including markers on both sides of 4 GiB.
            with archive.open(info) as member, (path.parent / info.filename).open("rb") as source:
                while data := source.read(1024 * 1024):
                    if member.read(len(data)) != data:
                        raise ValueError(f"Incorrect data in {info.filename}")
                if member.read(1):
                    raise ValueError(f"Unexpected trailing data in {info.filename}")


if __name__ == "__main__":
    verify(Path(sys.argv[1]), sys.argv[2])
