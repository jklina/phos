#!/usr/bin/env python3
"""Makes pq.png: gray with a patch four times as bright as white, in BT.2100 PQ. White is at 203 cd/m2, as the standard has it."""
import os, struct, zlib

def pq(nits):
    y = (nits / 10000) ** .1593017578125
    return ((.8359375 + 18.8515625 * y) / (1 + 18.6875 * y)) ** 78.84375

def chunk(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

W, H = 96, 64
def row(y): return b"".join(struct.pack(">H", round(65535 * pq(203 * (4 if 32 <= x < 64 and 16 <= y < 48 else .2)))) * 3 for x in range(W))
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "pq.png"), "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 16, 2, 0, 0, 0)) + chunk(b"cICP", bytes([9, 16, 0, 1]))
            + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + row(y) for y in range(H)), 9)) + chunk(b"IEND", b""))
