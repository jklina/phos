#!/usr/bin/env python3
"""How the Blood encoders do against what the app exports with (ImageIO, libwebp, libjxl).

  bench/run.py [PICTURE...]     default: the stock photos, and all of them on one sheet

Run it with nothing else going on. Encoders take turns, one at a time. "Same quality" is the size at equal PSNR, from a
curve over qualities 60 to 95; at quality 90 both sizes and PSNRs are shown as they are.
"""
import glob, math, os, shutil, statistics, struct, sys
from concurrent.futures import ThreadPoolExecutor
from tools import *

KINDS = [('jpeg', 0), ('png', 1), ('webp', 0), ('webp', 1), ('jxl', 0), ('jxl', 1)]
NAMES = {('jpeg', 0): 'JPEG', ('png', 1): 'PNG', ('webp', 0): 'WebP', ('webp', 1): 'WebP lossless', ('jxl', 0): 'JPEG XL', ('jxl', 1): 'JPEG XL lossless'}
CURVE = [60, 75, 85, 90, 95]

def size_at(curve, psnr):
    c = sorted(curve, key=lambda x: x[1])
    for (s, p), (t, q) in zip(c, c[1:]):
        if p <= psnr <= q: k = (psnr - p) / (q - p + 1e-12); return math.log(s) * (1 - k) + math.log(t) * k

def sheet(raws, path, across=6, w=1050, h=700):
    """Parts of all pictures, side by side: as many pixels as a camera's photo."""
    rows = []
    n = len(raws) // across * across
    parts = []
    for r in raws[:n]:
        d = open(r, 'rb').read(); pw, ph = struct.unpack('<II', d[:8])
        parts.append([d[8 + y % ph * pw * 4:][:min(w, pw) * 4].ljust(w * 4, b'\xff') for y in range(h)])
    for i in range(0, n, across):
        for y in range(h): rows += [p[y] for p in parts[i:i + across]]
    save_raw(path, w * across, h * (n // across), b''.join(rows))

def main():
    build()
    files = sys.argv[1:] or sorted(glob.glob(f'{ROOT}/mockups/assets/stock/*.jpg'))
    raws = []
    for i, f in enumerate(files):
        raws.append(f'{TMP}/{i}.raw'); run(RIVALS, 'open', f, raws[-1])
    timed = raws
    if not sys.argv[1:]: timed = [f'{TMP}/sheet.raw']; sheet(raws, timed[0])
    print(f'{len(files)} pictures. Times: median of 5 (3 for slow ones), on ' + ('one sheet of them, ' if len(timed) < len(raws) else 'all of them, ')
          + f'{sum(os.path.getsize(r) for r in timed) / 4e6:.1f} megapixels.\n')
    # Sizes don't depend on what else runs, so these go side by side. Times are taken afterwards, alone.
    def one(j):
        r, k, blood, q = j
        out = f'{TMP}/{os.path.basename(r)}-{k[0]}{k[1]}-{blood}-{q}'
        size = encode(blood, k[0], r, out, q, k[1])[1]
        psnr = compare(r, out)[0]; os.remove(out)
        if k[1] and psnr != 99: raise SystemExit(f'{NAMES[k]} changed pixels of {r}')
        return size, psnr
    jobs = [(r, k, b, q) for r in raws for k in KINDS for b in (0, 1) for q in ([90] if k[1] else CURVE)]
    with ThreadPoolExecutor(6) as ex: got = dict(zip(jobs, ex.map(one, jobs)))
    print(f'{"":17} {"now":>9} {"Blood":>9} {"faster":>7}   {"size":>7} {"same quality":>13} {"PSNR now":>9} {"Blood":>6}')
    for k in KINDS:
        ms = [0.0, 0.0]
        for r in timed:
            t = ([], [])
            encode(1, k[0], r, f'{TMP}/o', 90, k[1])
            slow = encode(0, k[0], r, f'{TMP}/o', 90, k[1])[0][0]
            for _ in range(3 if slow > 700 else 5):
                for b in (0, 1): t[b].append(encode(b, k[0], r, f'{TMP}/o', 90, k[1], 2)[0][1] if slow < 1500 or b else encode(b, k[0], r, f'{TMP}/o', 90, k[1])[0][0])
            for b in (0, 1): ms[b] += statistics.median(t[b])
        total = [sum(got[r, k, b, 90][0] for r in raws) for b in (0, 1)]
        line = f'{NAMES[k]:17} {ms[0]:6.0f} ms {ms[1]:6.1f} ms {ms[0] / ms[1]:6.1f}x   {total[1] / total[0] - 1:+7.1%}'
        if not k[1]:
            d = []
            for r in raws:
                a = [got[r, k, 0, q] for q in CURVE]
                v = [math.log(s) - at for s, p in (got[r, k, 1, q] for q in CURVE) if (at := size_at(a, p)) is not None]
                if v: d.append(sum(v) / len(v))
            line += f' {math.exp(sum(d) / len(d)) - 1:+13.1%} ' + ' '.join(f'{sum(got[r, k, b, 90][1] for r in raws) / len(raws):{9 if not b else 6}.2f}' for b in (0, 1))
        print(line, flush=True)

try: main()
finally: shutil.rmtree(TMP)
