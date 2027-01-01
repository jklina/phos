#!/usr/bin/env python3
"""Makes the film files in films/ from measurements of film and paper.

    python3 scripts/make-films.py FOLDER

FOLDER has the profiles of spektrafilm (src/spektrafilm/data/profiles in https://github.com/andreavolpato/spektrafilm), which
the color films come from. Tri-X and its paper are read off Kodak's and Ilford's data sheets, below. docs/film.md explains
the file and the model. Needs nothing but Python; takes a second or two.
"""
import json, math, os, sys
from concurrent.futures import ProcessPoolExecutor

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "films")
WL = list(range(380, 781, 10))
GREY = .184              # what a gray card gives back, and where the curves' log exposure is 0
STEPS, LOW, HIGH = 128, -3., 4.
SIZE = 33
AXIS = [LOW + (HIGH - LOW) * i / (STEPS - 1) for i in range(STEPS)]

# ---- light and the eye ----

# CIE daylight, every 10 nm from 380: the mean and its two directions of change.
S0 = [63.4, 65.8, 94.8, 104.8, 105.9, 96.8, 113.9, 125.6, 125.5, 121.3, 121.3, 113.5, 113.1, 110.8, 106.5, 108.8, 105.3, 104.4, 100, 96, 95.1, 89.1, 90.5, 90.3, 88.4, 84, 85.1, 81.9, 82.6, 84.9, 81.3, 71.9, 74.3, 76.4, 63.3, 71.7, 77, 65.2, 47.7, 68.6, 65]
S1 = [38.5, 35, 43.4, 46.3, 43.9, 37.1, 36.7, 35.9, 32.6, 27.9, 24.3, 20.1, 16.2, 13.2, 8.6, 6.1, 4.2, 1.9, 0, -1.6, -3.5, -3.5, -5.8, -7.2, -8.6, -9.5, -10.9, -10.7, -12, -14, -13.6, -12, -13.3, -12.9, -10.6, -11.6, -12.2, -10.2, -7.8, -11.2, -10.4]
S2 = [3, 1.2, -1.1, -.5, -.7, -1.2, -2.6, -2.9, -2.8, -2.6, -2.6, -1.8, -1.5, -1.3, -1.2, -1, -.5, -.3, 0, .2, .5, 2.1, 3.2, 4.1, 4.7, 5.1, 6.7, 7.3, 8.6, 9.8, 10.2, 8.3, 9.6, 8.5, 7, 7.6, 8, 6.7, 5.2, 7.4, 6.8]


def daylight(kelvin):
    t = kelvin * 1.4388 / 1.438
    x = (-4.607e9 / t**3 + 2.9678e6 / t**2 + .09911e3 / t + .244063) if t <= 7000 else (-2.0064e9 / t**3 + 1.9018e6 / t**2 + .24748e3 / t + .23704)
    y = -3 * x * x + 2.87 * x - .275
    m = .0241 + .2562 * x - .7341 * y
    a, b = (-1.3515 - 1.7703 * x + 5.9114 * y) / m, (.03 - 31.4424 * x + 30.0717 * y) / m
    return [p + a * q + b * r for p, q, r in zip(S0, S1, S2)]


def glowing(kelvin):
    return [(w / 560)**-5 * (math.exp(14388e3 / (560 * kelvin)) - 1) / (math.exp(14388e3 / (w * kelvin)) - 1) for w in WL]


def bell(w, mid, below, above):
    return math.exp(-.5 * ((w - mid) / (below if w < mid else above))**2)


# The eye's response, in Wyman, Sloan and Shirley's fit.
EYE = [[1.056 * bell(w, 599.8, 37.9, 31) + .362 * bell(w, 442, 16, 26.7) - .065 * bell(w, 501.1, 20.4, 26.2) for w in WL],
       [.821 * bell(w, 568.8, 46.9, 40.5) + .286 * bell(w, 530.9, 16.3, 31.1) for w in WL],
       [1.217 * bell(w, 437, 11.8, 36) + .681 * bell(w, 459, 26, 13.8) for w in WL]]
TO_RGB = [[3.2409699, -1.5373832, -.4986108], [-.9692436, 1.8759675, .0415551], [.0556301, -.203977, 1.0569715]]
BRADFORD = [[.8951, .2664, -.1614], [-.7502, 1.7135, .0367], [.0389, -.0685, 1.0296]]


def times(m, v): return [sum(a * b for a, b in zip(r, v)) for r in m]
def over(a, b): return [[sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]


def turned(m):
    (a, b, c), (d, e, f), (g, h, i) = m
    k = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    return [[(e * i - f * h) / k, (c * h - b * i) / k, (b * f - c * e) / k], [(f * g - d * i) / k, (a * i - c * g) / k, (c * d - a * f) / k],
            [(d * h - e * g) / k, (b * g - a * h) / k, (a * e - b * d) / k]]


def seen_under(light):
    """What each wavelength adds to linear sRGB for an eye used to `light`; all of it together is white."""
    k = sum(a * b for a, b in zip(EYE[1], light))
    xyz = [[e[w] * light[w] / k for w in range(len(WL))] for e in EYE]
    white = times(BRADFORD, [sum(r) for r in xyz])
    want = times(BRADFORD, times(turned(TO_RGB), [1, 1, 1]))
    scale = [[want[i] / white[i] if i == j else 0 for j in range(3)] for i in range(3)]
    m = over(TO_RGB, over(turned(BRADFORD), over(scale, BRADFORD)))
    return [[sum(m[c][k] * xyz[k][w] for k in range(3)) for w in range(len(WL))] for c in range(3)]


def paints():
    """Smooth reflections that look like the red, green and blue of sRGB and add up to white."""
    def step(w, at, wide): return 1 / (1 + math.exp(-(w - at) / wide))
    blue = [1 - step(w, 492, 7) for w in WL]
    red = [step(w, 588, 6) + .06 * bell(w, 420, 20, 20) for w in WL]
    blue = [b - .06 * bell(w, 420, 20, 20) for b, w in zip(blue, WL)]
    green = [1 - r - b for r, b in zip(red, blue)]
    see = seen_under(daylight(6500))
    got = [[sum(p[w] * see[c][w] for w in range(len(WL))) for p in (red, green, blue)] for c in range(3)]
    fix = turned(got)  # what is left is put right by mixing them a little
    return [[sum(fix[k][c] * p[w] for k, p in enumerate((red, green, blue))) for w in range(len(WL))] for c in range(3)]


def shown(c):
    """Linear light as an sRGB value; colors outside sRGB lose saturation, not their hue."""
    y = min(max(.2126 * c[0] + .7152 * c[1] + .0722 * c[2], 0), 1)
    k = 1
    if min(c) < 0: k = min(k, y / max(y - min(c), 1e-9))
    if max(c) > 1: k = min(k, (1 - y) / max(max(c) - y, 1e-9))
    c = [min(max(y + (x - y) * k, 0), 1) for x in c]
    return [12.92 * x if x <= .0031308 else 1.055 * x**(1 / 2.4) - .055 for x in c]


# ---- film and paper ----

def along(points, x):
    if x <= points[0][0]: return points[0][1]
    for (a, p), (b, q) in zip(points, points[1:]):
        if x <= b: return p + (q - p) * (x - a) / (b - a)
    return points[-1][1]


def sheet(folder, name):
    """A profile with everything at WL and AXIS: how sensitive each layer is, its dye, the clear base, and its curve."""
    d = json.load(open(os.path.join(folder, name + ".json")))["data"]
    at = [d["wavelengths"].index(w) for w in WL]

    def column(key, c):
        known = [(w, r if c is None else r[c]) for w, r in zip(d["wavelengths"], d[key])]
        known = [(w, v) for w, v in known if v is not None]
        return [along(known, w) for w in WL]
    return {"sees": [[10**d["log_sensitivity"][i][c] if d["log_sensitivity"][i][c] is not None else 0 for i in at] for c in range(3)],
            "dye": [column("channel_density", c) for c in range(3)], "base": column("base_density", None),
            "curve": [[max(along(list(zip(d["log_exposure"], (r[c] for r in d["density_curves"]))), x), 0) for x in AXIS] for c in range(3)]}


def value(curve, x):
    t = min(max((x - LOW) / (HIGH - LOW) * (STEPS - 1), 0), STEPS - 1.001)
    i = int(t)
    return curve[i] + (curve[i + 1] - curve[i]) * (t - i)


def through(s, d, light):
    """What is left of `light` after the base and the dyes."""
    return [l * 10**-(b + d[0] * p + d[1] * q + d[2] * r) for l, b, p, q, r in zip(light, s["base"], *s["dye"])]


def exposing(s, tungsten=False):
    """How much each layer gets of red, green and blue light; white gives each 1. In the light the film is made for."""
    sun, paint = glowing(3200) if tungsten else daylight(5500), paints()
    rows = []
    for layer in s["sees"]:
        all_of = sum(a * b for a, b in zip(layer, sun))
        row = [sum(a * b * c for a, b, c in zip(layer, sun, p)) / all_of for p in paint]
        rows.append([x / sum(row) for x in row])
    return rows


def freed(curves, held, hold):
    """The published curves were measured with the layers holding each other back. This is how each develops left alone,
    so that gray comes out as published once they do."""
    out = []
    for l in range(3):
        xs = [x - sum(hold[l][c] * held[c][i] for c in range(3)) for i, x in enumerate(AXIS)]
        assert all(b > a for a, b in zip(xs, xs[1:])), "held back too much: more light would give less"
        points = list(zip(xs, curves[l]))
        out.append([along(points, x) for x in AXIS])
    return out


def solve(f, x=(0., 0., 0.)):
    """Where f, of three numbers, is 0."""
    x = list(x)
    for _ in range(60):
        r = f(x)
        if max(map(abs, r)) < 1e-9: break
        cols = [[(b - a) / 1e-4 for a, b in zip(r, f([v + (1e-4 if i == j else 0) for j, v in enumerate(x)]))] for i in range(3)]
        step = times(turned([list(z) for z in zip(*cols)]), r)
        x = [v - min(max(s, -.3), .3) for v, s in zip(x, step)]
    assert max(map(abs, r)) < 1e-6
    return x


def write(name, about, head, curves, held, cube):
    path = os.path.join(OUT, name + ".phosfilm")
    with open(path, "w") as f:
        for line in about: f.write("# " + line + "\n")
        f.write("PHOS_FILM 1\nTITLE %s\n" % name)
        for k, v in head.items(): f.write(k + " " + " ".join("%.6g" % x for x in (v if isinstance(v, list) else [v])) + "\n")
        f.write("CURVE_SIZE %d\nCOLOR_SIZE %d\n" % (STEPS, SIZE))
        f.write("# The density of each layer after a log exposure from -3 to 4, and what it lets out to hold the others back\n")
        for i in range(STEPS): f.write(" ".join("%.4g" % max(c[i], 0) for c in curves + held) + "\n")
        f.write("# The color seen for each density of the layers, red changing fastest\n")
        for row in cube: f.write(" ".join("%.4g" % round(x, 4) for x in row) + "\n")
    print("%-14s %d KB" % (name, os.path.getsize(path) // 1024))


BLACK = .75  # of the darkest a print gets, this much is taken as black, as anyone who scans one does


def scanned(color, darkest):
    off = BLACK * min(darkest)
    return lambda d: [(x - off) / (1 - off) for x in color(d)]


def grid(top, color):
    return [shown(color([top[0] * r / (SIZE - 1), top[1] * g / (SIZE - 1), top[2] * b / (SIZE - 1)])) for b in range(SIZE) for g in range(SIZE) for r in range(SIZE)]


def head_of(expose, hold, top, grain, cloud, halo, soft, mono=0):
    """Estimates, as no maker publishes them: hold, cloud and halo, and grain but for Tri-X. Lengths are in thousandths of a
    millimeter on the film: how wide light spreads on its way in (soft) and back from the base (halo), and how far what
    holds development back gets (REACH)."""
    return {"EXPOSE": sum(expose, []), "HOLD": sum(hold, []), "TOP": top, "GRAIN": grain, "CLOUD": cloud, "HALO": halo, "HALO_SIZE": 60, "SOFT": soft, "REACH": 20, "FRAME": 36000, "MONO": mono}


DERIVED = ["Derived from spektrafilm by Andrea Volpato", "https://github.com/andreavolpato/spektrafilm", "Licensed CC BY-SA 4.0, https://creativecommons.org/licenses/by-sa/4.0/",
           "Modified for Phos by scripts/make-films.py: see CHANGELOG.txt"]


def negative(folder, name, film, paper, about, hold, tungsten=False, **rest):
    f, p = sheet(folder, film), sheet(folder, paper)
    expose = exposing(f, tungsten)
    held = f["curve"]
    # The enlarger's lamp, without the heat its glass keeps back.
    lamp = [x / (1 + math.exp((w - 710) / 12)) for x, w in zip(glowing(3200), WL)]
    see = seen_under(daylight(5000))

    def caught(d):
        light = through(f, d, lamp)
        return [sum(a * b for a, b in zip(layer, light)) for layer in p["sees"]]
    gray = caught([value(c, 0) for c in f["curve"]])

    def seen(x):
        light = through(p, [value(c, v) for c, v in zip(p["curve"], x)], [1] * len(WL))
        return [sum(a * b for a, b in zip(s, light)) for s in see]
    clear = seen([LOW] * 3)

    def bare(x): return [a / b for a, b in zip(seen(x), clear)]
    print_of = scanned(bare, bare([HIGH] * 3))
    lights = solve(lambda x: [a - GREY for a in print_of(x)])  # as a lab sets its filters: gray prints gray
    top = [1.12 * max(c) for c in f["curve"]]
    cube = grid(top, lambda d: print_of([x + math.log10(c / g) for x, c, g in zip(lights, caught(d), gray)]))
    write(name, [about] + DERIVED, head_of(expose, hold, top, **rest), freed(f["curve"], held, hold), held, cube)


def slide(folder, name, film, about, hold, **rest):
    f = sheet(folder, film)
    see = seen_under(daylight(5000))

    def look(d):
        light = through(f, d, [1] * len(WL))
        return [sum(a * b for a, b in zip(s, light)) for s in see]
    clear = look([0, 0, 0])

    def color(d): return [a / b for a, b in zip(look(d), clear)]
    # A photographer exposes a slide so that gray comes out as gray: there is no print to put it right.
    low, high = -3., 3.
    for _ in range(40):
        mid = (low + high) / 2
        y = sum(a * b for a, b in zip((.2126, .7152, .0722), color([value(c, mid) for c in f["curve"]])))
        low, high = (mid, high) if y < GREY else (low, mid)
    curves = [[value(c, x + mid) for x in AXIS] for c in f["curve"]]
    held = [[max(c) - v for v in c] for c in curves]
    top = [1.05 * max(c) for c in curves]
    write(name, [about] + DERIVED, head_of(exposing(f), hold, top, **rest), freed(curves, held, hold), held, grid(top, color))


# Kodak F-4017, page 8: 400TX, 35 mm, D-76 in a large tank, 8 minutes. Log exposure from -3.4 in steps of .2.
TRIX = [.29, .299, .315, .349, .409, .497, .602, .714, .829, .949, 1.075, 1.206, 1.335, 1.465, 1.589, 1.71, 1.824, 1.929, 2.024]
# Page 7: log sensitivity every 10 nm from 380, 1.0 above fog.
TRIX_SEES = [(443 - y) / 37.83 for y in [340.4, 340.6, 340.9, 341.3, 341.9, 342.8, 344, 345.5, 347.5, 350.3, 353.5, 356.5, 358.5, 358.6, 357.2, 355.5, 353.7, 352.3, 351.1, 350.3, 350.4, 351.9, 353.2, 352.6, 351.7, 354.4, 367.7, 400.3, 427.4]]
# Ilford, Multigrade IV RC, page 2: filter 3. Log exposure from 1.5 in steps of .1.
GRADE_3 = [.01, .01, .01, .02, .05, .11, .23, .36, .52, .7, .96, 1.32, 1.69, 1.9, 1.99, 2.03, 2.04, 2.05, 2.05]


def silver(name, about, hold, **rest):
    sees = [10**x for x in TRIX_SEES] + [0] * (len(WL) - len(TRIX_SEES))
    expose = exposing({"sees": [sees] * 3})
    # At ISO 400 a gray card gives the film .02 lux seconds. Past the end of the sheet the curve flattens slowly.
    points = [(-3.4 + .2 * i - math.log10(8 / 400), d - TRIX[0]) for i, d in enumerate(TRIX)]
    rise = (points[-1][1] - points[-2][1]) / .2
    for i in range(1, 20): points.append((points[-1][0] + .2, points[-1][1] + .2 * rise * .8**i))
    curve = [along(points, x) for x in AXIS]
    paper = [(1.5 + .1 * i, d) for i, d in enumerate(GRADE_3)]
    tone = scanned(lambda x: [10**-(along(paper, x) - paper[0][1])] * 3, [10**-(paper[-1][1] - paper[0][1])])
    gray = value(curve, 0)
    low, high = 1.5, 3.3
    for _ in range(40):
        mid = (low + high) / 2
        low, high = (mid, high) if tone(mid)[0] > GREY else (low, mid)
    top = [1.12 * max(curve)] * 3
    cube = grid(top, lambda d: tone(mid + gray - sum(d) / 3))
    write(name, about, head_of(expose, hold, top, mono=1, **rest), freed([curve] * 3, [curve] * 3, hold), [curve] * 3, cube)


NEGATIVE = [[.1, .12, .04], [.16, .1, .16], [.05, .2, .1]]   # HOLD, see head_of
SLIDE = [[.03, .07, .02], [.05, .03, .05], [.02, .07, .03]]
PAPERS = {"kodak_portra_endura": "Portra Endura paper", "fujifilm_crystal_archive_typeii": "Fujicolor Crystal Archive paper", "kodak_2383": "Kodak 2383, the film cinemas show"}

# Name, maker, profile, what it is printed on or None for a slide, grain of the green layer, and whether its back lets light return.
# Grain is an estimate for negatives, by speed and age. For slides it is what the makers publish.
COLOR = [
    ("Portra 160", "Kodak", "kodak_portra_160", "kodak_portra_endura", .0048, False),
    ("Portra 400", "Kodak", "kodak_portra_400", "kodak_portra_endura", .006, False),
    ("Portra 800", "Kodak", "kodak_portra_800", "kodak_portra_endura", .0085, False),
    ("Ektar 100", "Kodak", "kodak_ektar_100", "kodak_portra_endura", .004, False),
    ("Gold 200", "Kodak", "kodak_gold_200", "kodak_portra_endura", .0075, True),
    ("UltraMax 400", "Kodak", "kodak_ultramax_400", "kodak_portra_endura", .009, True),
    ("Pro 400H", "Fujifilm", "fujifilm_pro_400h", "fujifilm_crystal_archive_typeii", .0065, False),
    ("C200", "Fujifilm", "fujifilm_c200", "fujifilm_crystal_archive_typeii", .0075, True),
    ("X-Tra 400", "Fujifilm", "fujifilm_xtra_400", "fujifilm_crystal_archive_typeii", .0085, True),
    ("Velvia 100", "Fujifilm", "fujifilm_velvia_100", None, .008, False),
    ("Provia 100F", "Fujifilm", "fujifilm_provia_100f", None, .008, False),
    ("Ektachrome E100", "Kodak", "kodak_ektachrome_100", None, .008, False),
    ("Kodachrome 64", "Kodak", "kodak_kodachrome_64", None, .01, True),
    ("Vision3 50D", "Kodak", "kodak_vision3_50d", "kodak_2383", .0035, False),
    ("Vision3 250D", "Kodak", "kodak_vision3_250d", "kodak_2383", .0055, False),
    ("Vision3 200T", "Kodak", "kodak_vision3_200t", "kodak_2383", .005, False),
    ("Vision3 500T", "Kodak", "kodak_vision3_500t", "kodak_2383", .007, False),
    ("Verita 200D", "Kodak", "kodak_verita_200d", "kodak_2383", .0055, False),
]


def make(which):
    folder = sys.argv[1]
    if which == len(COLOR):
        silver("Tri-X 400", ["Kodak Tri-X 400 in D-76, printed on Ilford Multigrade IV with filter 3", "From the makers' data sheets: Kodak F-4017, and Ilford's for Multigrade IV RC. Copyright (c) 2026 Joshua Klina, MIT License"],
               [[.03, .03, .03]] * 3, grain=[.017] * 3, cloud=9, halo=[.02] * 3, soft=3.4)
        return
    name, maker, film, paper, grain, returns = COLOR[which]
    if paper:
        negative(folder, name, film, paper, "%s %s printed on %s" % (maker, name, PAPERS[paper]), NEGATIVE, tungsten=film.endswith("t"),
                 grain=[round(grain * k, 5) for k in (5 / 6, 1, 11 / 6)], cloud=6, halo=[.045, .013, 0] if returns else [.014, .004, 0], soft=3.2)
    else:
        slide(folder, name, film, "%s %s, a slide" % (maker, name), SLIDE, grain=[grain, grain, 1.25 * grain], cloud=5, halo=[.03, .009, 0] if returns else [.01, .003, 0], soft=2.6)


if __name__ == "__main__":
    if len(sys.argv) != 2: sys.exit(__doc__)
    white = daylight(6504)
    assert abs(white[18] - 100) < .01 and abs(white[8] - 117.8) < .3, "the daylight table is wrong"
    with ProcessPoolExecutor() as pool: list(pool.map(make, range(len(COLOR) + 1)))
