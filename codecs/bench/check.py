#!/usr/bin/env python3
"""Saves odd pictures (tiny, thin, noise, one color) with each Blood encoder and opens them with macOS, and with libjxl's
djxl too if it's installed. Lossless files have to be the same; lossy ones are measured against the app's encoders."""
import os, random, shutil, struct, subprocess
from concurrent.futures import ThreadPoolExecutor
from tools import *

DATE = b'2026:12:31 12:00:00\0'
OWNER = '© 2027 Zoë'.encode() + b'\0\0'
ABOUT = '2026:12:31 12:00:00|© 2027 Zoë|33.0472S 71.6127W'

def exif():
    """As `exif_block` in native/codecs.m makes it: the copyright, the date, and the place."""
    tag = lambda t, kind, n, data: struct.pack('<HHI', t, kind, n) + data.ljust(4, b'\0')
    at = lambda n: struct.pack('<I', n)
    turn = lambda *v: struct.pack('<6I', v[0], 1, v[1], 1, v[2], 1000)
    date = 8 + 2 + 3 * 12 + 4 + len(OWNER); place = date + 2 + 12 + 4 + len(DATE); more = place + 2 + 5 * 12 + 4
    return (b'II*\0' + at(8) + b'\x03\0' + tag(0x8298, 2, len(OWNER), at(date - len(OWNER))) + tag(0x8769, 4, 1, at(date)) + tag(0x8825, 4, 1, at(place)) + at(0) + OWNER
        + b'\x01\0' + tag(0x9003, 2, len(DATE), at(place - len(DATE))) + at(0) + DATE
        + b'\x05\0' + tag(0, 1, 4, b'\2\3\0\0') + tag(1, 2, 2, b'S\0') + tag(2, 5, 3, at(more)) + tag(3, 2, 2, b'W\0') + tag(4, 5, 3, at(more + 24)) + at(0)
        + turn(33, 2, 49920) + turn(71, 36, 45720))

def pictures():
    random.seed(5)
    def make(name, w, h, f): save_raw(f'{TMP}/{name}.raw', w, h, b''.join(bytes(f(x, y)) + b'\xff' for y in range(h) for x in range(w))); return name
    slope = lambda x, y: ((x * 3 + y) & 255, y * 2 & 255, (x + y) & 255)
    thin = lambda x, y: (x >> 6 & 255, (x * 7 + y * 3) & 255, x >> 3 & 255)
    out = [make(f'{w}x{h}', w, h, slope) for w, h in ((1, 1), (2, 1), (1, 2), (7, 9), (8, 8), (16, 16), (17, 5), (5, 17), (33, 31), (257, 3), (3, 257), (300, 270))]
    return out + [make('noise', 290, 280, lambda x, y: random.randbytes(3)), make('gray', 300, 270, lambda x, y: (x * x // 50 + y & 255,) * 3),
        make('smooth', 520, 300, lambda x, y: (min(255, x // 2 + 40), min(255, y // 2 + 20), min(255, (x + y) // 4))), make('black', 200, 150, lambda x, y: (0, 0, 0)),
        make('white', 513, 257, lambda x, y: (255, 255, 255)), make('edges', 256, 256, lambda x, y: (0, 0, 0) if (x // 3 + y // 5) % 2 else (255, 0, 255)),
        make('wide', 16383, 20, thin), make('tall', 20, 16383, lambda x, y: thin(y, x))]

def one(j):
    name, fmt, lossless, q = j
    raw = f'{TMP}/{name}.raw'; out = f'{TMP}/{name}-{fmt}{lossless}-{q}'
    encode(1, fmt, raw, out, q, lossless, 1, f'{TMP}/exif')
    psnr, most = compare(raw, out)
    bad = []
    if run(RIVALS, 'about', out).strip() != ABOUT: bad.append('its date, copyright or place is missing')
    if fmt == 'jxl' and shutil.which('djxl') and subprocess.run(['djxl', out, out + '.ppm'], capture_output=True).returncode: bad.append("djxl can't open it")
    if lossless and psnr != 99: bad.append(f'pixels changed by up to {most}')
    if not lossless:
        encode(0, fmt, raw, out, q, 0)
        rival = compare(raw, out)[0]
        if psnr < rival - 3: bad.append(f'PSNR {psnr:.1f}, and {rival:.1f} with the app\'s encoder')
    return [f'{name}, {fmt}{" lossless" if lossless else f" at {q}"}: {b}' for b in bad]

try:
    build()
    open(f'{TMP}/exif', 'wb').write(exif())
    kinds = [('png', 1, 90), ('webp', 1, 90), ('jxl', 1, 90)] + [(f, 0, q) for f in ('jpeg', 'webp', 'jxl') for q in (0, 40, 90, 100)]
    jobs = [(p, *k) for p in pictures() for k in kinds]
    with ThreadPoolExecutor(6) as ex: bad = [b for r in ex.map(one, jobs) for b in r]
    print(f'{len(jobs)} files, {len(bad)} remarks'); print('\n'.join(bad))
finally: shutil.rmtree(TMP)
