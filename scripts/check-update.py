#!/usr/bin/env python3
"""Checks that Phos updates itself, and refuses what it should. Run scripts/package.sh first.

Makes a pretend version 99.0.0 of the packaged app, serves it on this Mac only, and has copies of the
packaged app update from it, with stock photos and a database of their own. Their windows stay behind the others.
Nothing is installed: all of it happens in a temporary folder. Takes about a minute.
"""
import functools, http.server, json, os, pathlib, plistlib, re, shutil, subprocess, sys, tempfile, threading, time

root = pathlib.Path(__file__).resolve().parent.parent
packed = root / "build/share/Phos/Phos.app"
stock = root / "mockups/assets/stock.tsv"
if not packed.exists():
    sys.exit("check-update.py: run scripts/package.sh first")
sign = os.environ.get("PHOS_SIGN_ID") or re.search(r"1\) (\w+)", subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"], capture_output=True, text=True).stdout)[1]
about = lambda app: plistlib.loads((app / "Contents/Info.plist").read_bytes())
version, models = about(packed)["CFBundleShortVersionString"], about(packed)["PhosModels"]
run = lambda *a: subprocess.run([str(x) for x in a], check=True, capture_output=True)
top = pathlib.Path(tempfile.mkdtemp(prefix="phos-update-"))
asked = []


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        asked.append(self.path)
        super().do_GET()


def newer(name, says="99.0.0", by=sign):
    """A signed copy that says it is another version."""
    app = top / "made" / name / "Phos/Phos.app"
    app.parent.mkdir(parents=True)
    run("cp", "-cR", packed, app)
    info = about(app) | {"CFBundleShortVersionString": says}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    run("codesign", "--force", "--sign", by, app)
    return app


def zipped(app, to, small):
    if small:
        for m in app.glob("Contents/Resources/*.mlmodelc"): shutil.rmtree(m)
    to.parent.mkdir(parents=True, exist_ok=True)
    run("ditto", "-c", "-k", "--norsrc", "--keepParent", app.parent, to)


def offer(case, small, full, same=True):
    """Lays out a release as GitHub does."""
    at = top / "web" / case
    part = lambda f: {"file": f, "bytes": (at / "download/v99.0.0" / f).stat().st_size}
    (at / "latest/download").mkdir(parents=True)
    (at / "latest/download/update.json").write_text(json.dumps({"version": "99.0.0", "macos": "15.0", "notes": "A pretend version.",
        "models": models if same else "others", "small": part(small), "full": part(full)}))


def files(case): return top / "web" / case / "download/v99.0.0"


def start(case):
    home = top / "apps" / case
    home.mkdir(parents=True)
    run("cp", "-cR", packed, home / "Phos.app")
    run("open", "-n", "-g", "--stdout", home / "log", "--stderr", home / "err", home / "Phos.app", "--args", "-stock", stock, "-data", home / "data.sqlite",
        "-updates", f"http://localhost:{port}/{case}/", "-snapshot", home / "shot.png", "-scene", "updateall")
    return home


try:
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(top / "web")))
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    good = newer("good")
    zipped(good, files("full") / "Phos.zip", False)
    offer("full", "Phos.zip", "Phos.zip", same=False)
    zipped(good, files("small") / "Phos-update.zip", True)
    offer("small", "Phos-update.zip", "Phos-update.zip")

    changed = newer("changed")   # one file is different from what was signed
    with open(changed / "Contents/Resources/Search-merges.txt", "a") as f: f.write("x")
    zipped(changed, files("changed") / "Phos-update.zip", True)
    offer("changed", "Phos-update.zip", "Phos-update.zip")
    zipped(newer("stranger", by="-"), files("stranger") / "Phos-update.zip", True)
    offer("stranger", "Phos-update.zip", "Phos-update.zip")
    zipped(newer("older", says="0.0.1"), files("older") / "Phos-update.zip", True)
    offer("older", "Phos-update.zip", "Phos-update.zip")

    updated, refused, bad = ["small", "full"], ["changed", "stranger", "older"], 0
    homes = {c: start(c) for c in updated + refused}
    until = time.time() + 100
    while time.time() < until and not all((h / "shot.png").exists() for h in homes.values()): time.sleep(0.5)
    time.sleep(2)
    for case, home in homes.items():
        app, log = home / "Phos.app", (home / "log").read_text()
        now = about(app)["CFBundleShortVersionString"]
        whole = subprocess.run(["codesign", "--verify", "--strict", "--deep", app], capture_output=True).returncode == 0
        said = re.findall(r"update: (.*)", log)
        checks = {"it ended": (home / "shot.png").exists(), "the app is whole": whole}
        if case in updated:
            checks |= {"it is the new version": now == "99.0.0", "it was downloaded once": sum(p.startswith(f"/{case}/download/") for p in asked) == 1,
                       "the new one opened and looked": sum(p.startswith(f"/{case}/latest/") for p in asked) == 2}
        else:
            checks |= {"it is still the old version": now == version, "it said why": bool(said) and "Failed" in said[0] and "trusted" in said[0]}
        for what, ok in checks.items():
            bad += not ok
            print(f"{'ok  ' if ok else 'FAIL'} {case}: {what}")
        if not all(checks.values()): print("   ", now, said, [p for p in asked if p.startswith(f"/{case}/")], (home / "err").read_text()[-400:])
    if shots := os.environ.get("PHOS_SHOTS"):
        for case, home in homes.items():
            if (home / "shot.png").exists(): shutil.copy(home / "shot.png", f"{shots}/update-{case}.png")
finally:
    subprocess.run(["pkill", "-f", str(top)])   # only the copies in there
    time.sleep(0.5)
    shutil.rmtree(top, ignore_errors=True)
print("all checks passed" if not bad else f"{bad} failed")
sys.exit(bool(bad))
