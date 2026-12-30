"""Drive photo export using a verified packaged CrispCloud Windows application."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import time
import zipfile

from verify_windows_distribution import MAIN_SHELL, WindowsDesktop, verify_startup_log

REPO = Path(__file__).resolve().parents[1]
PNG = b"\x89PNG\r\n\x1a\n"
JPEG = b"\xff\xd8"
MANIFEST = "crispcloud-export-report.json"
MENU_LABEL = "Convert / resize copies"
FOLDER_LABEL = "Convert to folder…"
ZIP_LABEL = "Save ZIP…"
GIB = 1 << 30


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def wait_for(description, probe, timeout=30):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = probe()
        if result:
            return result
        time.sleep(0.15)
    raise RuntimeError(f"Timed out waiting for {description}.")


def file_digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify_zip(path, sources, output_format, *, large=False):
    with zipfile.ZipFile(path) as archive:
        manifest = json.loads(archive.read(MANIFEST))
        require(manifest["application"] == "CrispCloud", "Wrong manifest application.")
        require(manifest["format"] == output_format, "Wrong manifest format.")
        report = {row["sourceName"]: row for row in manifest["files"]}
        require(
            set(report) == set(sources), "Manifest source names do not match selection."
        )
        exported = {
            row["outputName"] for row in report.values() if row["status"] == "exported"
        }
        require(
            len(exported) + 1 == len(archive.namelist()),
            "Unexpected ZIP entries or duplicates.",
        )
        require(
            exported | {MANIFEST} == set(archive.namelist()),
            "ZIP and manifest disagree.",
        )
        for source, row in report.items():
            status = row["status"]
            if source.endswith(".heic") and status == "heifUnavailable":
                require(
                    row["outputName"] is None, "Missing HEIF codec generated an output."
                )
                continue
            require(
                status == "exported", f"{source} was unexpectedly skipped: {status}."
            )
            member = archive.getinfo(row["outputName"])
            if large:
                require(
                    row["width"] == 8000 and row["height"] == 6000,
                    "Large photo was resized.",
                )
                require(member.file_size > 32 << 20, "Large photo is below 32 MiB.")
            with archive.open(member) as image:
                header = image.read(24)
            if output_format == "png":
                require(header.startswith(PNG), f"{source} was not archived as PNG.")
                if large:
                    require(
                        struct.unpack_from(">II", header, 16) == (8000, 6000),
                        "PNG header confirms a resized large photo.",
                    )
            else:
                require(header.startswith(JPEG), f"{source} was not archived as JPEG.")
        require(archive.testzip() is None, "ZIP member CRC verification failed.")
        if large:
            require(path.stat().st_size > 4 * GIB, "Packaged ZIP did not cross 4 GiB.")
            require(
                max(item.header_offset for item in archive.infolist()) > 4 * GIB,
                "ZIP did not exercise a ZIP64 central-directory member offset.",
            )
        return {source: row["status"] for source, row in report.items()}


class PhotoUi:
    def __init__(self, process, handle):
        # Imports stay Windows-only so archive checks can also be tested locally.
        from pywinauto import Desktop, keyboard, mouse
        from pywinauto.findwindows import ElementNotFoundError
        from comtypes import COMError
        import win32clipboard

        self.process = process
        self.desktop = Desktop(backend="uia")
        self.native = Desktop(backend="win32")
        self.keys = keyboard.send_keys
        self.mouse = mouse
        self.clipboard = win32clipboard
        self.transient = (ElementNotFoundError, COMError)
        self.window = self.desktop.window(handle=handle).wrapper_object()
        self.window.maximize()
        self.window.set_focus()

    def visible(self, text, *, contains=False, control_types=None):
        if self.process.poll() is not None:
            raise RuntimeError(
                f"Packaged app exited with status {self.process.returncode}."
            )
        try:
            for element in self.window.descendants():
                name = element.element_info.name
                matches = text in name if contains else name.strip() == text
                if (
                    matches
                    and (
                        control_types is None
                        or element.element_info.control_type in control_types
                    )
                    and element.is_visible()
                    and element.rectangle().width() > 0
                ):
                    return element
        except self.transient:
            return None
        return None

    def find(self, text, *, contains=False, timeout=30, control_types=None):
        return wait_for(
            repr(text),
            lambda: self.visible(text, contains=contains, control_types=control_types),
            timeout,
        )

    def paste(self, value):
        clipboard = self.clipboard
        clipboard.OpenClipboard()
        try:
            clipboard.EmptyClipboard()
            clipboard.SetClipboardText(str(value), clipboard.CF_UNICODETEXT)
        finally:
            clipboard.CloseClipboard()
        self.keys("^v")

    def navigate(self, path, first):
        self.keys("^g")
        self.find("Go to Path")
        self.keys("^a")
        self.paste(path)
        self.keys("{ENTER}")
        self.find(first, contains=True)

    def open_converter(self, first, count):
        row = self.find(first, contains=True)
        row.click_input()
        self.keys("^a")
        row = self.find(first, contains=True)
        center = row.rectangle().mid_point()
        row.click_input(button="right")
        # Menu sections above the image tool can fill a short CI desktop.
        for _ in range(10):
            entry = self.visible(MENU_LABEL)
            if entry is not None:
                entry.click_input()
                break
            self.mouse.scroll(coords=(center.x + 24, center.y + 42), wheel_dist=-2)
            time.sleep(0.18)
        else:
            raise RuntimeError(
                "The selected rows did not offer the image conversion tool."
            )
        self.find(f"{count} images selected", contains=True)

    def folder_dialog(self):
        def probe():
            try:
                popup = self.native.window(
                    process=self.process.pid, class_name="#32770"
                )
                return popup if popup.exists(timeout=0) and popup.is_visible() else None
            except self.transient:
                return None

        return wait_for("the native folder picker", probe)

    def choose_destination(self, button, destination=None):
        self.find(button).click_input()
        popup = self.folder_dialog()
        popup.set_focus()
        if destination is None:
            self.keys("{ESC}")
        else:
            self.keys("%d")
            self.paste(destination)
            self.keys("{ENTER}")
            select = popup.child_window(control_id=1, class_name="Button")
            select.wait("visible enabled", timeout=10)
            confirmed_at = time.monotonic()
            select.click_input()
        popup.wait_not("visible", timeout=15)
        return confirmed_at if destination is not None else None

    def select_png(self):
        choice = wait_for(
            "the JPEG format control",
            lambda: self.visible("JPEG")
            or self.visible(
                "JPEG", contains=True, control_types={"Button", "ComboBox"}
            ),
        )
        choice.click_input()
        self.find("PNG").click_input()

    def rotate_and_resize(self):
        self.find("0°", contains=True).click_input()
        self.find("90°").click_input()
        self.find("Resize to fit", contains=True).click_input()

    def close_converter(self):
        self.find("Close").click_input()

    def write_diagnostics(self, path):
        with path.open("w", encoding="utf-8") as output:
            try:
                for element in self.window.descendants():
                    name = element.element_info.name
                    if name:
                        print(
                            element.element_info.control_type, repr(name), file=output
                        )
            except Exception as error:
                print(f"Could not inspect the UI tree: {error}", file=output)


def make_mixed_fixture(source):
    native = REPO / "windows" / "runner" / "tests"
    sources = {
        "sample-heif.heic": native / "gradient.heic",
        "sample-jpeg.jpg": native / "oriented.jpg",
        "sample-png.png": native / "oriented-transparent.png",
    }
    for name, fixture in sources.items():
        shutil.copyfile(fixture, source / name)
    # A complete one-pixel, single-frame GIF. This exercises the Dart path.
    gif = bytes.fromhex(
        "47494638396101000100800000ffffff000000"
        "21f90400000000002c00000000010001000002024401003b"
    )
    (source / "sample-gif.gif").write_bytes(gif)
    return sorted(item.name for item in source.iterdir())


def verify_mixed(ui, root, source, sources):
    output = root / "folder-copies"
    archive_dir = root / "zip-copies"
    output.mkdir()
    archive_dir.mkdir()
    original_hashes = {name: file_digest(source / name) for name in sources}
    sentinel = b"leave existing file alone"
    collision = output / "sample-jpeg.jpg"
    collision.write_bytes(sentinel)

    ui.open_converter(sources[0], len(sources))
    ui.choose_destination(FOLDER_LABEL)
    ui.find(FOLDER_LABEL)
    require(set(output.iterdir()) == {collision}, "Cancelling the picker wrote output.")
    ui.choose_destination(FOLDER_LABEL, output)
    ui.find("Saved to ", contains=True, timeout=90)
    require(
        collision.read_bytes() == sentinel,
        "An existing destination photo was overwritten.",
    )
    expected = {"sample-jpeg (2).jpg", "sample-png.jpg", "sample-gif.jpg"}
    require(
        all((output / name).read_bytes().startswith(JPEG) for name in expected),
        "Mixed-format folder conversion did not write independent JPEG copies.",
    )
    ui.close_converter()

    archive_collision = archive_dir / "crispcloud-images.zip"
    archive_collision.write_bytes(sentinel)
    ui.open_converter(sources[0], len(sources))
    ui.select_png()
    ui.choose_destination(ZIP_LABEL, archive_dir)
    archive_path = archive_dir / "crispcloud-images (2).zip"
    wait_for("the published mixed-format ZIP", archive_path.is_file, timeout=90)
    statuses = verify_zip(archive_path, sources, "png")
    require(
        archive_collision.read_bytes() == sentinel, "An existing ZIP was overwritten."
    )
    heif_path = output / "sample-heif.jpg"
    if statuses["sample-heif.heic"] == "heifUnavailable":
        require(
            not heif_path.exists(), "The unavailable HEIF decoder wrote a folder copy."
        )
    else:
        require(
            heif_path.read_bytes().startswith(JPEG),
            "The available HEIF decoder did not write a JPEG.",
        )
    require(
        all(
            file_digest(source / name) == digest
            for name, digest in original_hashes.items()
        ),
        "Export changed input photos.",
    )
    ui.close_converter()
    return statuses


def verify_full_size_photo(ui, root):
    source = root / "48mp-source"
    output = root / "48mp-copies"
    for folder in (source, output):
        folder.mkdir()
    fixture = source / "large.png"
    subprocess.run(
        [
            sys.executable,
            str(REPO / "test/native/large_photo_fixture.py"),
            str(fixture),
        ],
        check=True,
        timeout=120,
    )
    require(fixture.stat().st_size > 32 << 20, "48 MP input did not cross 32 MiB.")
    digest = file_digest(fixture)
    ui.navigate(source, fixture.name)
    ui.open_converter(fixture.name, 1)
    ui.select_png()
    ui.rotate_and_resize()
    confirmed_at = ui.choose_destination(FOLDER_LABEL, output)
    ui.find("Saved to ", contains=True, timeout=150)
    elapsed_ms = round((time.monotonic() - confirmed_at) * 1000)
    with (output / fixture.name).open("rb") as converted:
        header = converted.read(24)
    require(
        header.startswith(PNG)
        and struct.unpack_from(">II", header, 16) == (1536, 2048),
        "The 48 MP file was not rotated and resized to 1536 × 2048.",
    )
    require(file_digest(fixture) == digest, "The 48 MP original changed.")
    ui.close_converter()
    return fixture, elapsed_ms


def verify_large(ui, root, fixture):
    source = root / "large-source"
    cancelled = root / "cancelled-zip"
    output = root / "large-zip"
    for folder in (source, cancelled, output):
        folder.mkdir()
    count = (4 * GIB) // fixture.stat().st_size + 4
    names = [f"large-{index:03d}.png" for index in range(count)]
    for name in names:
        os.link(fixture, source / name)
    require(
        shutil.disk_usage(root).free > 9 * GIB,
        "Insufficient disk space for ZIP64 qualification.",
    )

    ui.navigate(source, names[0])
    ui.open_converter(names[0], count)
    ui.select_png()
    ui.choose_destination(ZIP_LABEL, cancelled)
    ui.find("Cancel after this image").click_input()
    ui.find("Export cancelled. No file was saved.", timeout=150)
    wait_for(
        "cancelled ZIP staging cleanup",
        lambda: not list(cancelled.iterdir()),
        timeout=30,
    )
    ui.close_converter()

    ui.open_converter(names[0], count)
    ui.select_png()
    ui.choose_destination(ZIP_LABEL, output)
    path = output / "crispcloud-images.zip"
    wait_for("the complete packaged ZIP64 export", path.is_file, timeout=1500)
    verify_zip(path, names, "png", large=True)
    require(
        set(output.iterdir()) == {path}, "The completed archive left temporary files."
    )
    return {
        "size_bytes": path.stat().st_size,
        "image_count": count,
        "cancelled_zip_cleaned_up": True,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--executable", type=Path, required=True)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--large", action="store_true")
    args = parser.parse_args()
    evidence = args.evidence.resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    # This runs only on the already-disposable profile used by package verification.
    executable = args.executable.resolve(strict=True)
    desktop = WindowsDesktop()
    require(not desktop.app_window(), "A CrispCloud window is already open.")
    root = evidence.parent / "windows-photo-work"
    root.mkdir()
    source = root / "mixed-source"
    source.mkdir()
    sources = make_mixed_fixture(source)
    logfile = evidence / "windows-photo-app.log"
    ui = None
    try:
        with logfile.open("wb") as stream:
            process = subprocess.Popen(
                [str(executable), str(source)],
                cwd=executable.parent,
                stdout=stream,
                stderr=subprocess.STDOUT,
            )
            try:

                def startup():
                    require(
                        process.poll() is None,
                        "Packaged app exited before photo qualification.",
                    )
                    return (
                        desktop.app_window(process.pid)
                        if MAIN_SHELL in verify_startup_log(logfile)
                        else None
                    )

                handle = wait_for("the packaged application shell", startup, timeout=60)
                ui = PhotoUi(process, handle)
                report = {
                    "mixed_formats": verify_mixed(ui, root, source, sources),
                    "folder_picker_cancelled": True,
                    "collision_preserved": True,
                }
                fixture, elapsed_ms = verify_full_size_photo(ui, root)
                report["48mp_rotation_and_resize"] = {"width": 1536, "height": 2048}
                if args.large:
                    report["large_zip"] = verify_large(ui, root, fixture)
                desktop.close_app(handle)
                require(
                    process.wait(timeout=15) == 0, "Packaged app did not exit cleanly."
                )
                verify_startup_log(logfile)
                (evidence / "windows-photo-acceptance.json").write_text(
                    json.dumps(report, indent=2) + "\n", encoding="utf-8"
                )
            except Exception:
                if ui is not None and process.poll() is None:
                    ui.write_diagnostics(evidence / "windows-photo-controls.txt")
                raise
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=10)
    finally:
        shutil.rmtree(root)


if __name__ == "__main__":
    main()
