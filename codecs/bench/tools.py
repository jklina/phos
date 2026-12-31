"""What run.py and check.py share: building both programs, and calling them."""
import os, struct, subprocess, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PACKAGE = os.path.dirname(HERE)
ROOT = os.path.dirname(PACKAGE)
TMP = tempfile.mkdtemp(prefix='phos-codecs-')
BLOOD = os.path.join(TMP, 'blood'); RIVALS = os.path.join(TMP, 'rivals')

def run(*a):
    r = subprocess.run([str(x) for x in a], capture_output=True, text=True)
    if r.returncode: raise SystemExit(f'{" ".join(map(str, a))}\n{r.stdout[-2000:]}{r.stderr[-2000:]}')
    return r.stdout

def build():
    n = os.path.join(ROOT, 'native')
    if not os.path.exists(f'{n}/codecs/libphoscodecs.a'): raise SystemExit('Run scripts/build-codecs.sh first.')
    run('clang', '-O2', '-fobjc-arc', f'-I{n}/codecs/include', f'-L{n}/codecs', '-o', RIVALS, f'{HERE}/rivals.m', f'{n}/codecs.m', '-lphoscodecs',
        '-lc++', '-framework', 'Foundation', '-framework', 'CoreGraphics', '-framework', 'ImageIO', '-mmacosx-version-min=15.0')
    blood = os.path.expanduser('~/.blood/bin/blood')
    r = subprocess.run([blood, 'build', 'codecs.tool.main', '-o', BLOOD], cwd=PACKAGE, capture_output=True, text=True)
    if r.returncode: raise SystemExit(r.stdout + r.stderr)

def encode(blood, fmt, raw, out, quality, lossless, times=1, exif=None):
    """Each time in ms, then the size."""
    if blood: a = [BLOOD, fmt, raw, out, quality, int(lossless), times] + ([exif] if exif else [])
    else: a = [RIVALS, fmt, raw, out, quality / 100, int(lossless), times]
    v = run(*a).split()
    return [float(x) for x in v[:-1]], int(v[-1])

def compare(raw, file):
    """PSNR (99: the same) and the largest difference, as macOS opens the file."""
    run(RIVALS, 'open', file, file + '.raw')
    r = subprocess.run([RIVALS, 'compare', raw, file + '.raw'], capture_output=True, text=True).stdout.split()
    os.remove(file + '.raw')
    return float(r[0]), r[1]

def save_raw(path, w, h, px):
    with open(path, 'wb') as f: f.write(struct.pack('<II', w, h) + px)
