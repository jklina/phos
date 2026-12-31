#!/usr/bin/env python3
"""Makes native/places/Places.bin, the towns Phos names places with, from GeoNames' lists.

    python3 -I scripts/make-places.py FOLDER

FOLDER holds cities500.zip, admin1CodesASCII.txt and countryInfo.txt from
https://download.geonames.org/export/dump/. They change daily, so the result is in git. src/places.blood
reads it. Little-endian numbers:
    u32       "SLP1", then how many towns, regions and countries
    181 x u32 the first town of each degree of latitude, from -90, and the number of towns
    towns     u32 degrees from the south pole and from 180° west, in 1/100,000, u32 name, u16 region, u16 reach in 10 m;
              by degree of latitude, then by longitude
    regions   u32 name, u32 country; a region without a name stands for its whole country
    countries u32 name
    names     u8 length and UTF-8 text each; a name's number is where it starts here
"""
import math, os, struct, sys, zipfile

src = sys.argv[1]
to = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "native", "places")
# Towns and cities; left out are their quarters (PPLX), farms, and places that are gone.
KINDS = {"PPL", "PPLA", "PPLA2", "PPLA3", "PPLA4", "PPLA5", "PPLC", "PPLG", "PPLS", "PPLF", "PPLL"}

names, name_at = bytearray(), {}


def name(text):
    if text not in name_at:
        raw = text.encode()
        assert len(raw) < 256, text
        name_at[text] = len(names)
        names.append(len(raw))
        names.extend(raw)
    return name_at[text]


def lines(f):
    return (x.rstrip("\n").split("\t") for x in f if x.strip() and not x.startswith("#"))


countries, regions, region_at = [], [], {}
country_at = {}
for f in lines(open(src + "/countryInfo.txt", encoding="utf-8")):
    country_at[f[0]] = len(countries)
    countries.append(name(f[4]))
region_names = {f[0]: f[1] for f in lines(open(src + "/admin1CodesASCII.txt", encoding="utf-8"))}

found = []
with zipfile.ZipFile(src + "/cities500.zip") as z:
    for f in lines(z.read("cities500.txt").decode().splitlines()):
        if f[7] not in KINDS or f[8] not in country_at:
            continue
        code = f[8] + "." + f[10]
        if code not in region_at:
            region_at[code] = len(regions)
            regions.append((name(region_names.get(code, "")), country_at[f[8]]))
        lat, lon = float(f[4]), float(f[5])
        # How far a town reaches, as if 4,000 people lived on each square kilometer.
        reach = min(15.0, max(1.5, math.sqrt(int(f[14] or 0) / (4000 * math.pi))))
        found.append((lat, lon, name(f[1]), region_at[code], reach, int(f[14] or 0)))

# Parts of a city are often in the list as towns. What lies well inside a town of the same region that is
# over 20 times larger goes by the name of that one.
large = {}
for x in found:
    if x[4] >= 2:
        large.setdefault(x[3], []).append(x)


def part_of_larger(x):
    for y in large.get(x[3], []):
        north, east = (x[0] - y[0]) * 111.2, (x[1] - y[1]) * 111.2 * math.cos(math.radians(y[0]))
        if y[5] > 20 * x[5] and math.hypot(north, east) < 0.6 * y[4]:
            return True
    return False


bands = [[] for _ in range(180)]
for x in found:
    if not part_of_larger(x):
        bands[min(179, int(math.floor(x[0])) + 90)].append(
            (round((x[1] + 180) * 1e5), round((x[0] + 90) * 1e5), x[2], x[3], round(x[4] * 100)))

starts, towns = [], []
for b in bands:
    starts.append(len(towns))
    towns += sorted(b)
starts.append(len(towns))
assert len(regions) < 65536
out = struct.pack("<4s3I", b"SLP1", len(towns), len(regions), len(countries)) + struct.pack("<181I", *starts)
out += b"".join(struct.pack("<IIIHH", lat, lon, n, r, reach) for lon, lat, n, r, reach in towns)
out += b"".join(struct.pack("<II", *r) for r in regions) + struct.pack(f"<{len(countries)}I", *countries) + bytes(names)
os.makedirs(to, exist_ok=True)
with open(to + "/Places.bin", "wb") as f:
    f.write(out)
print(f"{len(towns)} towns, {len(regions)} regions, {len(countries)} countries, {len(out) / 1e6:.1f} MB")
