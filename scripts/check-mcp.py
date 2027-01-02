#!/usr/bin/env python3
"""Drives phos-mcp the way an AI app does, against a copy of Phos that shows stock photos.

    python3 scripts/check-mcp.py [FOLDER FOR THE PICTURES]

Build first with scripts/run.sh --build-only. It opens a window for some seconds. Nothing of the
user's is read or written: the copy has its own database and socket in a temporary folder.
"""
import base64, json, os, select, socket, sqlite3, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = ROOT + "/build/Phos.app/Contents/MacOS/"
stock = ROOT + "/mockups/assets/stock.tsv"
tmp = tempfile.mkdtemp(prefix="sl", dir="/tmp")
data, sock = tmp + "/t.sqlite", tmp + "/t.sqlite.sock"
passed = 0


def ok(what, cond, extra=""):
    global passed
    if not cond:
        raise SystemExit(f"FAILED: {what} {str(extra)[:1500]}")
    passed += 1
    print("ok  ", what, flush=True)


class Mcp:
    def __init__(self, path):
        self.p = subprocess.Popen([BIN + "phos-mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  bufsize=0, env={**os.environ, "PHOS_SOCKET": path})
        self.n = 0
        self.got = b""
        self.hello = self.ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                             "clientInfo": {"name": "claude-code", "version": "1"}})
        self.write({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def write(self, m):
        self.p.stdin.write((json.dumps(m) + "\n").encode())

    def line(self, seconds=12):
        end = time.time() + seconds
        while b"\n" not in self.got:
            if not select.select([self.p.stdout], [], [], max(0, end - time.time()))[0]:
                raise SystemExit("FAILED: no answer in time")
            more = os.read(self.p.stdout.fileno(), 1 << 20)
            if not more:
                raise SystemExit("FAILED: phos-mcp ended")
            self.got += more
        line, self.got = self.got.split(b"\n", 1)
        return line

    def ask(self, method, params):
        self.n += 1
        self.write({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params})
        while True:
            m = json.loads(self.line())
            if m.get("id") == self.n:
                return m

    def call(self, tool, **args):
        m = self.ask("tools/call", {"name": tool, "arguments": args})
        if "error" in m:
            return True, m["error"]["message"], []
        r = m["result"]
        texts = [c["text"] for c in r["content"] if c["type"] == "text"]
        pics = [base64.b64decode(c["data"]) for c in r["content"] if c["type"] == "image"]
        return r.get("isError", False), "\n".join(texts), pics

    def good(self, tool, **args):
        bad, text, pics = self.call(tool, **args)
        ok(f"{tool} {json.dumps(args)[:70]}", not bad, text)
        if len(sys.argv) > 1:  # a folder to keep the pictures in
            for p in pics:
                open(f"{sys.argv[1]}/{passed:03}-{len(p)}.jpg", "wb").write(p)
        return pics if pics else text

    def bad(self, tool, has, **args):
        bad, text, _ = self.call(tool, **args)
        ok(f"{tool} refuses {json.dumps(args)[:60]}", bad and has in text, text)


def size(jpeg):
    i = 2
    while True:
        kind, n = jpeg[i + 1], int.from_bytes(jpeg[i + 2:i + 4], "big")
        if 0xC0 <= kind <= 0xC2:
            return int.from_bytes(jpeg[i + 7:i + 9], "big"), int.from_bytes(jpeg[i + 5:i + 7], "big")
        i += 2 + n


def db(sql):
    with sqlite3.connect(data) as c:
        return c.execute(sql).fetchall()


def start():
    app = subprocess.Popen([BIN + "Phos", "-stock", stock, "-data", data, "-quiet", "1"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return app


def wait(cond, seconds=15):
    end = time.time() + seconds
    while time.time() < end:
        if cond():
            return True
        time.sleep(0.1)
    return False


app = None
m = Mcp(sock)
try:
    ok("introduces itself", m.hello["result"]["serverInfo"]["name"] == "phos" and "never change" in m.hello["result"]["instructions"], m.hello)
    ok("lists 8 tools", len(m.ask("tools/list", {})["result"]["tools"]) == 8)
    m.bad("library_overview", "AI access is off")

    app = start()
    ok("a new database starts", wait(lambda: os.path.exists(data)))
    time.sleep(2)
    ok("no socket while AI access is off", not os.path.exists(sock))
    app.terminate(); app.wait()
    db("INSERT OR REPLACE INTO pref VALUES('ai', 'on')")
    app = start()
    ok("the socket opens when it is on", wait(lambda: os.path.exists(sock)))
    ok("only the user can open it", os.stat(sock).st_mode & 0o777 == 0o600, oct(os.stat(sock).st_mode))

    o = json.loads(m.good("library_overview"))
    total = o["photos"]
    f = json.loads(m.good("find_photos", limit=200, sort="oldest"))
    photos = f["photos"]
    ok("finds every photo", f["total"] == total == len(photos), f["total"])
    ok("oldest first", [p["taken"] for p in photos] == sorted(p["taken"] for p in photos))
    a, b, c = photos[0], photos[1], photos[2]
    ids = [a["id"], b["id"], c["id"]]
    month = b["taken"][:7]
    got = json.loads(m.good("find_photos", **{"from": month, "to": month}))["photos"]
    ok("finds by date", {p["id"] for p in got} == {p["id"] for p in photos if p["taken"].startswith(month)}, got)
    for wrong in ("June 2025", "2025-06-01T00:00", "2025-6-1"):
        m.bad("find_photos", "is a date such as", **{"from": wrong})
    m.bad("find_photos", "Unknown name", colour="red")
    for t in ("delete_event", "delete_photos"):
        m.bad(t, "unknown tool")
    m.bad("view_photos", "no photo with the id", ids=["nope"])
    m.bad("view_photos", "At most 8", ids=[p["id"] for p in photos[:9]])

    plain = m.good("view_photos", ids=ids, size=512)
    ok("three pictures, 512 long", len(plain) == 3 and all(max(size(p)) == 512 for p in plain), [size(p) for p in plain])
    ok("without metadata", all(b"Exif" not in p and b"GPS" not in p for p in plain))
    ok("1024 at most", max(size(m.good("view_photos", ids=[ids[0]], size=1024)[0])) == 1024)

    def like(text, **more):
        """The filenames found, once the copy has looked at all its photos."""
        end = time.time() + 40
        while True:
            r = json.loads(m.good("find_photos", looks_like=text, **more))
            if "note" not in r or time.time() > end:
                return [p["file"] for p in r["photos"]]
            time.sleep(0.5)
    ok("finds a dog by what it looks like", like("dog running on the beach") == ["Beach run"])
    ok("finds both cats", set(like("Cat")) == {"Evening sun", "Tabby on the sill"}, like("Cat"))
    ok("finds both coffees", set(like("coffee")) == {"Morning coffee", "Two coffees"}, like("coffee"))
    ok("finds no airplane", like("airplane") == [], like("airplane"))
    ok("together with a date", like("cat", to="1999") == [])
    m.bad("find_photos", "short description", looks_like="x")
    n = db("SELECT count(*), min(length(data)), max(length(data)) FROM seen WHERE model = 'mobileclip-s2'")
    ok("what the model saw is saved", n and n[0] == (total, 512, 512), n)

    m.good("update_photos", changes=[{"ids": [ids[0]], "title": "Glimmering shore", "rating": 5}, {"ids": ids, "add_tags": ["Trip", "outdoors"], "flag": "pick"}])
    got = json.loads(m.good("find_photos", tag="trip", min_rating=5))["photos"]
    ok("title, stars, tags and flag are set", len(got) == 1 and got[0]["title"] == "Glimmering shore" and got[0]["tags"] == ["Trip", "outdoors"] and got[0]["flag"] == "pick", got)
    ok("finds by title", json.loads(m.good("find_photos", text="GLIMMERING sh"))["total"] == 1)
    m.bad("update_photos", "from 0 to 5", changes=[{"ids": [ids[1]], "title": "Oops"}, {"ids": ids, "rating": 9}])
    ok("a refused change changes nothing", json.loads(m.good("find_photos", text="oops"))["total"] == 0)
    m.bad("update_photos", "one photo", changes=[{"ids": ids, "title": "Same"}])
    m.good("update_photos", changes=[{"ids": [ids[2]], "archived": True}])
    ok("archived photos leave the list", json.loads(m.good("find_photos"))["total"] == total - 1)
    ok("and are in the archive", json.loads(m.good("find_photos", archived=True))["total"] == 1)

    m.good("organize_album", album="Best of", add=ids[:2])
    ok("the album has two", json.loads(m.good("find_photos", album="best of"))["total"] == 2)
    m.bad("organize_album", "no Phos album", album="Nothing", remove=ids[:1])

    opts = json.loads(m.good("editing_options"))
    ok("79 settings and presets", len(opts["settings_as_min_max_default"]) == 79 and opts["presets"], list(opts["presets"]))
    m.bad("edit_photos", "no setting called", ids=ids[:1], settings={"sparkle": 3})
    m.bad("edit_photos", "from -100 to 100", ids=ids[:1], settings={"contrast": 300})
    m.bad("edit_photos", "past the edge", ids=ids[:1], crop={"x": 0.5, "width": 0.8})
    m.good("edit_photos", ids=ids[:1], settings={"exposure": 1, "contrast": 20}, curve=[[0, 0], [0.5, 0.6], [1, 1]], blue_curve=[[0, 0.1], [1, 1]], crop={"x": 0.25, "y": 0.25, "width": 0.5, "height": 0.25})
    e = json.loads(m.good("get_edits", id=ids[0]))
    ok("the edit is kept", e["settings"] == {"exposure": 1, "contrast": 20} and e["crop"]["width"] == 0.5 and len(e["curve"]) == 3 and e["blue_curve"][0] == [0, 0.1] and "red_curve" not in e, e)
    after = m.good("view_photos", ids=ids[:1], size=512)[0]
    ok("the picture shows it, sharp after the crop", after != plain[0] and max(size(after)) >= 500 and size(after)[0] / size(after)[1] != size(plain[0])[0] / size(plain[0])[1], size(after))
    ok("edited: false shows the original", m.good("view_photos", ids=ids[:1], size=512, edited=False)[0] == plain[0])
    m.bad("edit_photos", "from -100 to 100", ids=ids[:1], perspective_vertical=101)
    m.good("edit_photos", ids=ids[:1], perspective_vertical=40, perspective_horizontal=-10)
    e = json.loads(m.good("get_edits", id=ids[0]))
    ok("perspective is kept, and seen", e["perspective_vertical"] == 40 and e["perspective_horizontal"] == -10 and m.good("view_photos", ids=ids[:1], size=512)[0] != after, e)
    m.good("edit_photos", ids=ids[:1], settings={"shadow_luminance": 40, "global_luminance": -20, "blue_brightness": 10})
    e = json.loads(m.good("get_edits", id=ids[0]))
    ok("grading's luminance is kept, and the mixer's old names work", e["settings"]["shadow_luminance"] == 40 and e["settings"]["global_luminance"] == -20 and e["settings"]["blue_luminance"] == 10, e)
    m.good("edit_photos", ids=ids[:2], reset=True, preset=next(iter(opts["presets"].values()))[0], preset_strength=60)
    m.good("edit_photos", ids=ids[1:2], settings={"fog": 50})
    t = time.time()
    m.good("view_photos", ids=ids[1:2], size=512)
    print(f"      a photo with fog took {time.time() - t:.1f} s")

    # Someone who hangs up without reading, and nonsense, must not hurt the app.
    for line in [json.dumps({"app": "x", "tool": "view_photos", "args": {"ids": ids, "size": 1024}}), "nonsense", ""]:
        s = socket.socket(socket.AF_UNIX); s.connect(sock); s.sendall((line + "\n").encode()); s.close()
    time.sleep(1)
    m.good("library_overview")
    ok("the app is still running", app.poll() is None)
    second = Mcp(sock)
    ok("two at the same time", not second.call("library_overview")[0])
    second.p.stdin.close(); second.p.wait(5)

    n = db("SELECT count(*) FROM act")[0][0]
    ok("everything is on record", n >= 9 and db("SELECT count(*) FROM act WHERE text LIKE 'Looked at%'")[0][0] >= 4, db("SELECT text FROM act"))
    app.terminate(); app.wait()
    ok("a closed app is reported", m.call("library_overview")[0])
    app = start()
    time.sleep(0.5)
    ok("it answers again after a restart", wait(lambda: not m.call("library_overview")[0]))
    got = json.loads(m.good("find_photos", text="glimmering", sort="oldest"))["photos"]
    ok("and kept the changes", any(p.get("title") == "Glimmering shore" and p["albums"] and p.get("edited") for p in got), got)
    print(f"\nall {passed} checks passed")
finally:
    if app and app.poll() is None:
        app.terminate()
    m.p.kill()
    for f in os.listdir(tmp):
        os.remove(tmp + "/" + f)
    os.rmdir(tmp)
