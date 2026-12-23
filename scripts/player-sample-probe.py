"""Runs the sample player app with the probe and checks what the probe sends. Started by player-sample.sh.

usage: player-sample-probe.py <udid> <ScoutProbe.dylib> <folder with master.m3u8> <scout>
"""
import functools
import http.server
import json
import os
import socket
import subprocess
import sys
import threading
import time

from player_sample_listener import Listener

UDID, PROBE, WWW, SCOUT = sys.argv[1:5]
APP = "com.example.playersample"
SECRET = "secret"
failures = 0


def check(name, passed, seen=""):
    global failures
    failures += not passed
    print(("ok    " if passed else "FAIL  ") + name + ("" if passed else " · got: %s" % (seen,)), flush=True)


class Swap:
    """SCOUT's own server for replaced videos (`scout player-server`)."""

    def __init__(self):
        with socket.create_server(("127.0.0.1", 0)) as free:
            self.port = free.getsockname()[1]
        self.lines = []
        self.process = subprocess.Popen([SCOUT, "player-server", str(self.port), WWW], text=True, bufsize=1,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        threading.Thread(target=self.read, daemon=True).start()
        end = time.time() + 10
        while time.time() < end:
            try:
                return socket.create_connection(("127.0.0.1", self.port)).close()
            except OSError:
                time.sleep(0.1)
        sys.exit("scout player-server didn't start")

    def read(self):
        for line in self.process.stdout:
            if line.startswith("{"):
                self.lines.append(json.loads(line))

    def begin(self, settings):
        """Starts a launch with these player settings, and returns where the probe finds the server."""
        self.lines = []
        self.process.stdin.write(json.dumps(settings) + "\n")
        while not any("base" in line for line in self.lines):
            time.sleep(0.05)
        return self.lines[0]["base"]

    def masters(self):
        return [line["status"] for line in self.lines if line.get("request") == "master.m3u8"]

    def answers(self):
        return [line["status"] for line in self.lines if "answered" in line]


class Quiet(http.server.SimpleHTTPRequestHandler):
    """Serves the clip. Under /header/ and /cookie/ only to requests with what the sample app's asset options hold, and
    under /playlist/ the playlists only with the header."""
    paths = []
    told = []  # for each request there, whether it had it

    def do_GET(self):
        self.paths.append(self.path)
        lock = self.path.split("/")[1]
        if lock in ("header", "cookie", "playlist"):
            has = "sample=yes" in (self.headers["Cookie"] or "") if lock == "cookie" else \
                self.headers["Authorization"] == "Bearer sample" or lock == "playlist" and ".m3u8" not in self.path
            self.told.append(has)
            if not has:
                return self.send_error(401)
            self.path = self.path[len(lock) + 1:]
        super().do_GET()

    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except ConnectionError:  # the player stops reading when it skips
            pass


listener = Listener()
web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=WWW))
threading.Thread(target=web.serve_forever, daemon=True).start()


def tell(kind, data):
    listener.send({"v": 1, "udid": UDID, "type": kind, "ts": time.time(), "data": data})


def simctl(*args, env=None):
    return subprocess.run(["xcrun", "simctl", *args], check=True, stdout=subprocess.PIPE, text=True,
                          env={**os.environ, **{"SIMCTL_CHILD_" + k: v for k, v in (env or {}).items()}}).stdout


class App:
    """One launch of the sample app."""

    def __init__(self, screen, player=True, file="master.m3u8", hold=0, start=0, swap=None, url=None):
        subprocess.run(["xcrun", "simctl", "terminate", UDID, APP], stderr=subprocess.DEVNULL)
        time.sleep(0.5)
        listener.hold = hold
        self.name = screen
        self.first = len(listener.messages)
        self.samples = {}
        self.requests = 0
        env = {"DYLD_INSERT_LIBRARIES": PROBE, "SCOUT_HOST_PORT": str(listener.port)}
        if player:
            env["SCOUT_PLAYER"] = "1"
        if swap:
            env["SCOUT_PLAYER_SWAP"] = swapper.begin(swap)
            if swap.get("video") == "app":
                env["SCOUT_PLAYER_OWN"] = "1"
        url = url or "http://127.0.0.1:%d/%s?token=%s" % (web.server_port, file, SECRET)
        simctl("launch", UDID, APP, "-screen", screen, "-url", url, "-start", str(start), env=env)
        self.until(lambda: self.of("hello"), 20)

    def check(self, name, passed, seen=""):
        check(self.name + ": " + name, passed, seen)

    def of(self, kind):
        return [m for _, m in listener.messages[self.first:] if m["type"] == kind]

    def events(self, *kinds):
        return [m["data"] for m in self.of("player.event") if not kinds or m["data"]["kind"] in kinds]

    def read(self):
        """Asks for the samples since the last answer, as the Host does. None when there is no answer."""
        self.requests += 1
        req = "%s-%d-%d" % (self.name, self.first, self.requests)
        tell("cmd.player.state", {"reqId": req, **({"after": max(self.samples)} if self.samples else {})})
        found = []

        def answered():
            found[:] = [m for m in self.of("player.state") if m["data"].get("reqId") == req]
            return found
        if not self.until(answered, 3, reading=False):
            return None
        self.samples.update({s["ts"]: s for s in found[0]["data"]["samples"]})
        return found[0]["data"]["samples"]

    def states(self, since=0):
        return [s["state"] for ts, s in sorted(self.samples.items()) if ts >= since]

    def last(self):
        return (self.states() or [{}])[-1]

    def until(self, condition, timeout, reading=True):
        end = time.time() + timeout
        while time.time() < end:
            if condition():
                return True
            if reading and listener.conn and self.of("hello") and self.of("hello")[0]["data"].get("player"):
                try:
                    self.read()
                except OSError:  # between two connections
                    pass
            time.sleep(0.1)
        return bool(condition())

    def press(self, button):
        at = time.time()
        simctl("spawn", UDID, "notifyutil", "-p", APP + "." + button)
        return at

    def new(self, since, *kinds):
        return [e for e in self.events(*kinds) if e["ts"] >= since]


def names(options):
    return [(o["name"], o.get("language")) for o in options]


# As the player shows them, in the language of the device. The playlist says ไทย.
LANGUAGES = [("English", "en"), ("Thai", "th")]
LENGTH = 60


def plays(screen):
    app = App(screen)
    hello = app.of("hello")[0]["data"] if app.of("hello") else {}
    app.check("hello says it can read players", hello.get("player") == 1, hello)
    if hello.get("player") != 1:
        sys.exit(1)
    app.check("plays", app.until(lambda: any(s["status"] == "playing" and s["position"] > 1 for s in app.states()), 30),
              app.last())
    playing = [s["position"] for s in app.states() if s["status"] == "playing"]
    app.check("the position moves", playing and playing[-1] - playing[0] >= 0.5, playing[-5:])
    app.until(lambda: any(s.get("videoRect") and s["subtitleOptions"] for s in app.states()), 5)
    last = app.last()
    app.check("one load", len(app.events("load")) == 1, app.events("load"))
    app.check("the load names host and file only",
              [e["name"] for e in app.events("load")] == ["127.0.0.1/master.m3u8"], app.events("load"))
    known = [s.get("tracksKnown") for s in app.states()]
    app.check("the tracks are unknown, then known", known and known == sorted(known, key=bool) and
              known[0] is False and known[-1] is True, known)
    app.check("audio of the stream", names(last.get("audioOptions", [])) == LANGUAGES and
              last.get("audio", {}).get("language") == "en", last)
    app.check("subtitles of the stream", names(last.get("subtitleOptions", [])) == LANGUAGES and
              "subtitle" not in last, last)
    app.check("length and picture", abs(last.get("duration", 0) - LENGTH) < 1 and
              last.get("videoHeight") in (360, 720, 1080) and last.get("maxHeight") == 1080, last)
    rect = last.get("videoRect", {})
    app.check("where the video is", rect == {"x": 240, "y": 40, "width": 1440, "height": 810}, rect)
    app.check("the main player never changes", app.samples and {(s["player"], s.get("item") is None) for s in app.samples.values()} ==
              {(e["player"], False) for e in app.events("load")}, {s["player"] for s in app.samples.values()})
    app.check("no jump, audio or subtitle event before a press", not app.events("jump", "audio", "subtitle"),
              app.events("jump", "audio", "subtitle"))
    app.check("no error or stall", not app.events("error", "stall"), app.events("error", "stall"))
    load, states = app.events("load")[:1], app.events("state")
    app.check("the load comes before the states it leads to",
              load and all(e["ts"] >= load[0]["ts"] for e in states if e["player"] == load[0]["player"]), app.events())

    at = app.press("subtitles")
    app.until(lambda: any(s.get("subtitleText") for s in app.states(at)), 10)
    texts = [(s["subtitleText"], s["position"]) for s in app.states(at) if s.get("subtitleText")]
    app.check("subtitle text of the second it is shown", texts and all(
        t.startswith("English ") and abs(int(t.split()[1]) + 0.5 - position) < 1 for t, position in texts), texts)
    app.check("one subtitle event", [e.get("name") for e in app.new(at, "subtitle")] == ["English"], app.new(at, "subtitle"))

    at = app.press("forward")
    app.until(lambda: app.new(at, "jump"), 5)
    time.sleep(1.5)
    jumps = [e["to"] - e["from"] for e in app.new(at, "jump")]
    app.check("one jump of +10", len(jumps) == 1 and 9 <= jumps[0] <= 11, app.new(at, "jump"))

    at = app.press("audio")
    app.until(lambda: app.new(at, "audio"), 5)
    time.sleep(1.5)
    app.check("one audio event", [e.get("name") for e in app.new(at, "audio")] == ["Thai"], app.new(at, "audio"))
    app.check("events are of the main player", all(e["main"] for e in app.new(at)) and app.new(at), app.new(at))
    return app


def ends(app):
    while app.last().get("position", LENGTH) < LENGTH - 15:
        app.press("forward")
        time.sleep(1)
        app.read()
    app.until(lambda: app.events("ended"), 20)
    time.sleep(1.5)
    app.read()
    ended = app.events("ended")
    after = app.states(ended[0]["ts"] + 0.3) if ended else []
    app.check("ends once", len(ended) == 1, ended)
    app.check("stays ended at the end", len(after) >= 4 and all(
        s["status"] == "ended" and abs(s["position"] - LENGTH) < 1 and abs(s.get("duration", 0) - LENGTH) < 1 for s in after),
        [(s["status"], s["position"], s.get("duration")) for s in after])
    app.check("never without an item on the way", not [e for e in app.events("state") if e["status"] == "none"],
              app.events("state"))
    app.check("the end changes no track and is no jump or load", not app.new(ended[0]["ts"] if ended else 0,
              "audio", "subtitle", "jump", "load"), app.events())


for screen in ["layer", "controller", "queue", "subclass"]:
    app = plays(screen)
    if screen == "layer":
        before = len(app.events())
        listener.drop()
        app.until(lambda: len(app.of("hello")) == 2, 10)
        time.sleep(1)
        app.check("no event again after a reconnect", len(app.of("hello")) == 2 and len(app.events()) == before,
                  app.events()[before:])
        ends(app)
        at = app.press("back")
        app.check("skipping back leaves the end", app.until(lambda: app.states(at + 1) and
                  app.last().get("status") != "ended", 5), app.last())
    if screen == "queue":
        ends(app)  # the player drops its last item there
        at = app.press("reuse")
        app.until(lambda: app.new(at, "ended"), 20)
        time.sleep(1.5)
        app.read()
        ended, loads = app.new(at, "ended"), app.new(at, "load")
        after = app.states(ended[0]["ts"] + 0.3) if ended else []
        app.check("an item put back stays ended too", len(ended) == 1 and len(loads) == 1 and len(after) >= 4 and
                  all(s["status"] == "ended" for s in after), (ended, loads, [s["status"] for s in after]))
    app.press("close")
    time.sleep(1)
    gone = time.time()
    time.sleep(1)
    answer = app.read()
    app.check("a closed player is let go", answer is not None and not app.states(gone), (answer, app.states(gone)))

app = App("layer", hold=3)
app.until(lambda: app.events("load"), 5)
hello = app.of("hello")[0]
order = [m["type"] for _, m in listener.messages[app.first:]]
app.check("the first load arrives although it was before hello",
          [e["ts"] < hello["ts"] for e in app.events("load")] == [True] and order[0] == "hello", (hello["ts"], app.events()))

# An ordinary seek, without tolerances: it may land at the start of a segment, so those are short.
for start in [20, 23]:
    app = App("layer", start=start)
    app.until(lambda: app.last().get("status") == "playing" and app.last()["position"] > start + 1.5, 15)
    positions = [s["position"] for s in app.states() if s["status"] not in ("none", "loading")]
    app.check("starting at 0:%d is no jump" % start, not app.events("jump"), app.events("jump"))
    app.check("the position goes on from 0:%d" % start, positions and abs(positions[0] - start) <= 2 and
              start + 1.5 < positions[-1] < start + 10, positions)
    print("      asked for %d s, began at %.2f s" % (start, positions[0] if positions else -1), flush=True)

app = App("layer", file="missing.m3u8")
app.until(lambda: app.last().get("status") == "failed" and app.events("error"), 20)
time.sleep(1)
app.read()
last = app.last()
app.check("a missing stream is one error", len(app.events("error")) == 1 and app.events("error")[0].get("code") and
          app.events("error")[0]["main"], app.events())
app.check("the error names host and file only", [e.get("name") for e in app.events("error")] == ["127.0.0.1/missing.m3u8"],
          app.events("error"))
app.check("a failed player has no picture", last.get("status") == "failed" and "videoRect" not in last, last)

app = App("none")
time.sleep(4)
samples = app.read()
app.check("no samples and no events", samples == [] and not app.events(), (samples, app.events()))

app = App("layer", player=False)
time.sleep(4)
app.check("nothing is read without SCOUT_PLAYER", app.read() == [] and not app.events(), app.events())
tell("cmd.player.start", {})
app.check("reading starts when asked", app.until(lambda: len(app.events("load")) == 1 and
          any(s["status"] == "playing" for s in app.states()), 10), app.events())


# Another video, or a failure on purpose. The app's own stream is never asked for: example.com has none.
swapper = Swap()
STREAM = "https://example.com/video/main.m3u8?token=" + SECRET
NAME = "example.com/main.m3u8"


def playing(app):
    return lambda: any(s["status"] == "playing" and s["position"] > 1 for s in app.states())


for status in [403, 404, 500, 503]:
    app = App("layer", url=STREAM, swap={"video": "scout", "fail": {"status": status}})
    app.name = "fail %d" % status
    app.until(lambda: app.events("error"), 15)
    time.sleep(2)
    app.read()
    app.check("one load, reported once", swapper.answers() == [status] and len(app.events("load")) == 1,
              (swapper.answers(), app.events()))
    # AVPlayer repeats a 403 by itself. SCOUT depends on these numbers.
    app.check("%d request(s) for it" % (2 if status == 403 else 1),
              swapper.masters() == [status] * (2 if status == 403 else 1), swapper.masters())
    app.check("the app sees the failure", app.last().get("status") == "failed", app.last())
    app.check("the error names the app's stream", [e.get("name") for e in app.events("error")] == [NAME],
              app.events("error"))

for screen in ["retry-asset", "retry-item", "retry-player"]:
    for status in [404, 403]:
        app = App(screen, url=STREAM, swap={"video": "scout", "fail": {"status": status, "loads": 2}})
        app.name = "%s, %d twice" % (screen, status)
        app.check("then plays the clip", app.until(playing(app), 20), app.last())
        time.sleep(1)
        app.check("three loads", swapper.answers() == [status, status, 200], swapper.answers())
        app.check("requests", swapper.masters() == [status] * (4 if status == 403 else 2) + [200], swapper.masters())
        names_told = {e["name"] for e in app.events("load")} | {l["answered"] for l in swapper.lines if "answered" in l}
        app.check("the app's own stream is named, on both sides", names_told == {NAME}, names_told)
        if screen == "retry-asset":
            app.check("the asset keeps its options", {l.get("sample") for l in swapper.lines
                      if l.get("request") == "master.m3u8"} == {"kept"}, swapper.lines[:5])

for file in ["master.m3u8", "MASTER.M3U8"]:  # the disk of a Mac ignores case
    Quiet.paths.clear()
    app = App("retry-item", file=file, swap={"video": "app", "fail": {"status": 500, "loads": 1}})
    app.name = "the app's own " + file
    app.check("plays after one failure", app.until(playing(app), 20), app.last())
    time.sleep(1)
    app.check("two requests to SCOUT, no loop", swapper.masters() == [500, 302] == swapper.answers(),
              (swapper.masters(), swapper.answers()))
    own = [p for p in Quiet.paths if p.split("?")[0] == "/" + file]
    app.check("the original is asked for once, with its query", own == ["/%s?token=%s" % (file, SECRET)], own)
    app.check("the segments come from the original", any(".m4s" in p for p in Quiet.paths) and
              not any(".m4s" in l.get("request", "") for l in swapper.lines), swapper.lines[-3:])

# An app that gives its assets a scheme of its own and loads the playlists itself, as some player SDKs do.
app = App("loader")
app.check("plays", app.until(playing(app), 20), app.last())

app = App("loader", url=STREAM, swap={"video": "app", "fail": {"status": 403}})
app.name = "own scheme, always 403"
app.check("each try fails", app.until(lambda: len(app.events("error")) == 4, 30), app.events())
app.check("four loads", swapper.answers() == swapper.masters() == [403] * 4, (swapper.answers(), swapper.masters()))
names_told = {e["name"] for e in app.events("load")} | {l["answered"] for l in swapper.lines if "answered" in l}
app.check("the app's own stream is named, on both sides", names_told == {NAME}, names_told)

Quiet.paths.clear()
Quiet.told.clear()
# On another host than SCOUT, as a real one is.
app = App("loader", url="http://localhost:%d/playlist/master.m3u8?token=%s" % (web.server_port, SECRET), swap={"video": "app", "fail": {"status": 503, "loads": 2}})
app.name = "own scheme, 503 twice"
app.check("then plays the app's own stream", app.until(playing(app), 20), app.last())
time.sleep(1)
app.check("three loads", swapper.answers() == [503, 503, 302], swapper.answers())
own = [p for p in Quiet.paths if "master.m3u8" in p]
app.check("the original is asked for once, with its query", own == ["/playlist/master.m3u8?token=" + SECRET], own)
app.check("and with the header the app gave it", Quiet.told[:1] == [True], Quiet.told[:4])

for swap, status, answer in [({"video": "scout"}, 404, 200), ({"video": "scout"}, 403, 200),
                             ({"video": "url", "url": "http://127.0.0.1:%d/master.m3u8" % web.server_port}, 404, 302)]:
    app = App("loader", url=STREAM, swap={**swap, "fail": {"status": status, "loads": 1}})
    app.name = "own scheme, video %s after a %d" % (swap["video"], status)
    app.check("plays", app.until(playing(app), 20), app.last())
    time.sleep(1)
    app.check("two loads", swapper.answers() == [status, answer], swapper.answers())
    app.check("the app's own stream is named", {e["name"] for e in app.events("load")} == {NAME}, app.events("load"))

# What the app gives its asset, on the way to its own stream. That is on another host than SCOUT, as a real one is.
for swap in [None, {"video": "app"}]:
    Quiet.told.clear()
    app = App("header", url="http://localhost:%d/header/master.m3u8" % web.server_port, swap=swap)
    app.name = "an asset with an Authorization header, %s SCOUT's redirect" % ("through" if swap else "without")
    app.check("plays", app.until(playing(app), 15), Quiet.told[:4])
    # A redirect to another host drops the header. AVPlayer asks again with it after a 401 or 403.
    app.check("the header is there on request %d" % (2 if swap else 1),
              Quiet.told[:2] == ([False, True] if swap else [True, True]), Quiet.told[:4])
Quiet.told.clear()
app = App("cookie", url="http://localhost:%d/cookie/master.m3u8" % web.server_port)
app.name = "an asset with cookies"
app.until(lambda: app.events("error"), 15)
# A known limit, also without another video: the probe forwards each request in a session of its own.
app.check("they don't reach the server", Quiet.told and not any(Quiet.told), Quiet.told[:4])

app = App("layer", swap={"video": "url", "url": "http://127.0.0.1:%d/master.m3u8" % web.server_port}, url=STREAM)
app.name = "a video of the tester"
app.check("plays", app.until(playing(app), 20), app.last())
app.check("one redirect", swapper.masters() == [302], swapper.masters())

app = App("layer", file="v360-init.mp4", swap={"video": "scout"})
app.name = "a direct file"
app.until(lambda: app.events("load"), 10)
time.sleep(1)
app.check("is not replaced", not swapper.masters() and
          [e["name"] for e in app.events("load")] == ["127.0.0.1/v360-init.mp4"], (swapper.lines, app.events("load")))

app = App("preview", url=STREAM, swap={"video": "scout", "fail": {"status": 404, "loads": 2}})
app.name = "preview and player"
app.until(lambda: swapper.answers() == [404], 10)
at = app.press("play")
app.until(lambda: len(swapper.answers()) == 2 and len(app.events("error")) == 2, 10)
app.check("both use up failing loads", swapper.answers() == [404, 404] and
          len({e["player"] for e in app.events("error")}) == 2, (swapper.answers(), app.events()))

# The network messages (`net.*`) are apart: SCOUT's request list shows whole URLs.
told = [m for m in listener.raw if json.loads(m)["type"].startswith("player.")]
leaks = [m[:300] for m in told if SECRET in m]
check("the token of the stream is in no player message", told and not leaks, leaks[:3])

swapper.process.terminate()
print("%d failed" % failures if failures else "all ok")
sys.exit(1 if failures else 0)
