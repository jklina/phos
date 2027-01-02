#!/usr/bin/env python3
"""Makes shot.png: a plain picture whose Exif data has a camera, a place, a copyright and a date, all made up."""
import os, struct, zlib

def chunk(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
def text(s): b = s.encode() + b"\0"; return 2, len(b), b
def short(n): return 3, 1, struct.pack("<H", n)
def parts(*of): return 5, len(of), b"".join(struct.pack("<II", *x) for x in of)

def ifd(at, tags):
    """A block of tags that starts at byte `at`, with what doesn't fit in a tag after it."""
    head, more = struct.pack("<H", len(tags)), b""
    for tag, (kind, n, data) in sorted(tags.items()):
        head += struct.pack("<HHI", tag, kind, n)
        if len(data) <= 4: head += data.ljust(4, b"\0")
        else:
            head += struct.pack("<I", at + 2 + len(tags) * 12 + 4 + len(more))
            more += data + b"\0" * (len(data) % 2)
    return head + b"\0\0\0\0" + more

EXIF = {0x829a: parts((1, 250)), 0x829d: parts((28, 10)), 0x8827: short(100), 0x9003: text("2026:11:08 17:20:00"), 0x9011: text("+09:00"),
        0x920a: parts((35, 1)), 0xa405: short(35), 0xa434: text("RF35mm F1.8 MACRO IS STM")}
GPS = {1: text("N"), 2: parts((35, 1), (41, 1), (3768, 100)), 3: text("E"), 4: parts((139, 1), (42, 1), (1224, 100))}
def main(exif, gps): return {0x010f: text("Canon"), 0x0110: text("Canon EOS R5"), 0x8298: text("Somebody else"), 0x8769: (4, 1, struct.pack("<I", exif)), 0x8825: (4, 1, struct.pack("<I", gps))}
exif = 8 + len(ifd(8, main(0, 0)))
gps = exif + len(ifd(exif, EXIF))
data = b"II*\0\x08\0\0\0" + ifd(8, main(exif, gps)) + ifd(exif, EXIF) + ifd(gps, GPS)

W, H = 96, 64
row = lambda y: b"\0" + b"".join(bytes((x * 2, y * 3, 120)) for x in range(W))
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "shot.png"), "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0)) + chunk(b"eXIf", data)
            + chunk(b"IDAT", zlib.compress(b"".join(map(row, range(H))), 9)) + chunk(b"IEND", b""))
