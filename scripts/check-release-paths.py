#!/usr/bin/env python3
"""Reject local build paths in the actual ZIP sent to Apple or users."""

import struct
import sys
from pathlib import Path
from typing import BinaryIO
from zipfile import BadZipFile, ZipFile


ROOTS = {
    "/Users/", "/home/", "/var/folders/", "/tmp/", "/private/tmp/",
    "/DerivedData/", "/Intermediates.noindex/", "/.build/",
    str(Path.home()) + "/", str(Path(__file__).resolve().parents[1]) + "/",
}
MARKERS = tuple(root.encode(encoding) for root in ROOTS
                for encoding in ("utf-8", "utf-16le", "utf-16be"))
OVERLAP = max(map(len, MARKERS)) - 1
# Local file header signature, fixed fields, filename length and extra length.
LOCAL_HEADER = struct.Struct("<4s22xHH")


def check(data: bytes, label: str) -> None:
    if any(marker in data for marker in MARKERS):
        # Do not echo the path or the surrounding bytes into a build log.
        sys.exit(f"error: local build path detected in {label}")


def check_local_header(source: BinaryIO, offset: int) -> None:
    # ZipInfo.extra describes the central directory. The local header can
    # carry different extra fields that survive a byte-for-byte ZIP copy.
    source.seek(offset)
    header = source.read(LOCAL_HEADER.size)
    if len(header) != LOCAL_HEADER.size:
        raise BadZipFile("Incomplete local header")
    signature, name_size, extra_size = LOCAL_HEADER.unpack(header)
    if signature != b"PK\x03\x04":
        raise BadZipFile("Invalid local header")
    metadata = source.read(name_size + extra_size)
    if len(metadata) != name_size + extra_size:
        raise BadZipFile("Incomplete local metadata")
    check(metadata, "ZIP local header")


def check_archive(path: str) -> None:
    with open(path, "rb") as source, ZipFile(source) as archive:
        check(archive.comment, "ZIP comment")
        for entry in archive.infolist():
            check_local_header(source, entry.header_offset)
            check(entry.filename.encode() + entry.extra + entry.comment, "ZIP metadata")
            name = Path(entry.filename).name
            label = name if name in ("LaunchNext", "SwiftUpdater") else "ZIP entry"
            with archive.open(entry) as stream:
                tail = b""
                while chunk := stream.read(1024 * 1024):
                    data = tail + chunk
                    check(data, label)
                    tail = data[-OVERLAP:]


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: check-release-paths.py ARCHIVE.zip")
    try:
        check_archive(sys.argv[1])
    except (OSError, BadZipFile, RuntimeError):
        sys.exit("error: could not read release ZIP for local path checks")
    print("Release ZIP passed local path checks.")
