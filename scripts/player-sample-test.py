"""Plays the tests of Samples/PlayerSample/tests in a SCOUT of their own and compares each run with what is expected.
Then records a test, stops one halfway and breaks the video under a baseline. Compares the report of every queue with
its runs. Started by player-sample.sh.

usage: player-sample-test.py <udid> <port of that SCOUT> <its --test-root> <folder with the tests>
                             <folder with the clip>
"""
import copy
import functools
import glob
import html
import http.server
import json
import os
import plistlib
import re
import secrets
import signal
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request

from player_sample_listener import Listener

UDID, PORT, ROOT, TESTS, CLIP = sys.argv[1:6]
APP = "com.example.playersample"
SETTLES_WITHIN = 5.0
# The web page's defaults (TestSettings).
SETTINGS = {"stepTimeout": 10, "quiet": 0.3, "selectGap": 0.3, "launchTimeout": 30, "focusRecheck": 15, "waitIgnore": []}
STREAM = "https://example.com/video/master.m3u8"
MAX_REPORT_BYTES = 3_000_000  # for each test
failures = 0
rows = []
reported = []  # every (test as it was played, run) of the reports so far
report_rows = []


def check(name, passed, seen=""):
    global failures
    failures += not passed
    print(("ok    " if passed else "FAIL  ") + name + ("" if passed else " · got: %s" % (seen,)), flush=True)
    return passed


# MARK: SCOUT's API

def send(method, path, body=None, timeout=60):
    request = urllib.request.Request("http://127.0.0.1:%s/api/%s" % (PORT, path), method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.status, response.read()


def call(method, path, body=None):
    data = send(method, path, body)[1]
    return json.loads(data) if data else None


def create(name, player, launch_checks=(), steps=()):
    """Makes a test in SCOUT from the short form of the test files, and returns it."""
    def checks(some):
        frame = {"x": 0, "y": 0, "w": 0, "h": 0}
        return [{"id": "", **c, **({"element": {"frame": frame, **c["element"]}} if "element" in c else {})} for c in some]
    test = call("POST", "tests", {"name": name, "bundleId": APP, "udid": UDID})
    test["settings"] = {**SETTINGS, "player": player}
    test["launchChecks"] = checks(launch_checks)
    test["steps"] = [{"id": "s-%08x" % (i + 1), "action": {"press": s["press"]}, "screenshot": False, "ts": 0,
                      "target": {"identifier": s["focus"], "frame": {"x": 0, "y": 0, "w": 0, "h": 0}},
                      "checks": checks(s.get("checks", []))} for i, s in enumerate(steps)]
    return save(test)


def save(test):
    call("PUT", "tests/%s/%s" % (APP, test["id"]), test)
    return call("GET", "tests/%s/%s" % (APP, test["id"]))


def start(tests):
    """Plays the tests as one queue, once the queue before has ended."""
    end = time.time() + 90
    while True:
        try:
            return call("POST", "run/start", {"udid": UDID, "bundleId": APP, "testIds": [t["id"] for t in tests]})
        except urllib.error.HTTPError as error:
            if error.code != 409 or time.time() > end:
                sys.exit("run/start: %s" % error.read().decode())
            time.sleep(0.5)


def runs(test, count, timeout=300):
    """The test's runs, oldest first, once there are `count` with their screens compared."""
    end = time.time() + timeout
    while time.time() < end:
        found = call("GET", "tests/%s/%s/runs" % (APP, test["id"]))["items"]
        if len(found) >= count:
            whole = [call("GET", "tests/%s/%s/runs/%s" % (APP, test["id"], r["id"])) for r in found]
            if not any(r["screensPending"] for r in whole):
                return sorted(whole, key=lambda r: r["startedAt"])
        time.sleep(0.5)
    sys.exit("%s: no %d finished run(s) in %d s" % (test["name"], count, timeout))


def show(screen, url=STREAM):
    """The screen the sample app opens on from now on, and its stream."""
    subprocess.run(["xcrun", "simctl", "terminate", UDID, APP], stderr=subprocess.DEVNULL)
    for key, value in [("screen", screen), ("url", url)]:
        subprocess.run(["xcrun", "simctl", "spawn", UDID, "defaults", "write", APP, key, value], check=True)


# MARK: What a run must look like

def places(run):
    """The opening screen and the steps, as (name, launch or step)."""
    return [("launch", run["launch"])] * ("launch" in run) + [("step %d" % (i + 1), s) for i, s in enumerate(run["steps"])]


def failed_checks(run):
    return [(name, c["expected"], c["actual"]) for name, place in places(run) for c in place["checks"] if not c["passed"]]


def settle_times(run):
    """Seconds each played step took, focus check and press included."""
    return [s["durationMs"] / 1000 for s in run["steps"] if s["status"] == "passed"]


def seen(run):
    """Why a run is not what was expected, in one line."""
    return (run["status"], run.get("error"), [(n, p["error"]) for n, p in places(run) if p.get("error")], failed_checks(run))


def unjudged(test, run):
    """The screens that lack a result for one of the test's checks. A step that was never played has none."""
    asked = [("launch", test["launchChecks"])] + [("step %d" % (i + 1), s["checks"]) for i, s in enumerate(test["steps"])]
    got = dict(places(run))
    wrong = []
    for name, checks in asked:
        place = got.get(name)
        if place and place.get("status") == "skipped" and run["status"] != "passed":
            continue
        results = [c["checkId"] for c in place["checks"]] if place else None
        if results != [c["id"] for c in checks]:
            wrong.append("%s: %s of %d checks have a result" % (name, "none" if results is None else len(results), len(checks)))
    return wrong


def judge(name, test, run, expected):
    """What holds for every run, and what this one must end as."""
    wanted = [(expected["at"] if expected["at"] == "launch" else "step %d" % expected["at"], expected["wanted"],
               expected["got"])] if "at" in expected else []
    passed = run["status"] == expected["status"] and not run.get("error") and failed_checks(run) == wanted
    check(name + ": " + (" · ".join(wanted[0]) if wanted else expected["status"]), passed, seen(run))
    check(name + ": every check has a result", not unjudged(test, run), unjudged(test, run))
    if "waited" in expected:
        place = dict(places(run))[wanted[0][0]]
        waited = place["settledAt"] - place.get("launchedAt", place.get("pressedAt", 0))
        check(name + ": judged %d s after the start of its screen" % expected["waited"],
              expected["waited"] <= waited < expected["waited"] + 3, waited)
    times = settle_times(run)
    rows.append((name, "%s %s" % (expected["status"], " · ".join(wanted[0]) if wanted else ""),
                 "%s %s" % (run["status"], "; ".join(" · ".join(f) for f in failed_checks(run))),
                 " ".join("%.1f" % t for t in times)))
    if wanted:
        after = 0 if expected["at"] == "launch" else expected["at"]
        check(name + ": nothing is pressed after the failure", all(
            s["status"] == "skipped" and "pressedAt" not in s for s in run["steps"][after:]),
            [(s["status"], s.get("pressedAt")) for s in run["steps"]])
    problems = []
    if "warning" in run:
        problems.append(run["warning"])
    problems += ["%s didn't settle: %s" % (n, p.get("settleReason")) for n, p in places(run) if not p["settled"]]
    problems += ["%s: the screen moved before its screenshot" % n for n, p in places(run) if p.get("frameSettled") is False]
    problems += ["%.1f s to settle" % t for t in times if t >= SETTLES_WITHIN]
    # The launch, the presses and what the player did are on one clock.
    launched = run.get("launch", {}).get("launchedAt", 0)
    loads = [e["ts"] - launched for e in run.get("launch", {}).get("playerEvents", []) if e["kind"] == "load"]
    if expected.get("got") != "No AVPlayer found in the app" and not (loads and 0 < loads[0] < 10):
        problems.append("first load after the launch: %s" % loads)
    jumps = [e["ts"] - s["pressedAt"] for s in run["steps"] for e in s.get("playerEvents", []) if e["kind"] == "jump"]
    skips = [c for _, p in places(run) for c in p["checks"] if c["expected"].startswith("skipped")]
    if len(jumps) != len(skips) or not all(0 < t < 3 for t in jumps):
        problems.append("skips after their press: %s" % jumps)
    check(name + ": video replaced, every screen settled, each step in under %d s, times on one clock" % SETTLES_WITHIN,
          not problems, "; ".join(problems))
    return passed


def compared(run):
    return [(n, p.get("screen", {}).get("status"), p.get("screen", {}).get("skip")) for n, p in places(run)]


# MARK: Reports

def make_report(body):
    """Posts it once no queue plays any more. Returns the answer and the seconds it took."""
    end = time.time() + 90
    while True:
        asked = time.time()
        try:
            status, data = send("POST", "reports", body, timeout=600)
            return status, json.loads(data), time.time() - asked
        except urllib.error.HTTPError as error:
            if error.code != 409 or time.time() > end:
                sys.exit("reports: %d %s" % (error.code, error.read().decode()))
            time.sleep(0.5)


def set_up(player):
    """What a report says of the stream a test plays; nothing for the app's own."""
    fail = player.get("fail")
    if player["video"] == "app" and not fail:
        return ""
    line = {"app": "App's own video", "scout": "SCOUT test video",
            "url": "Video at " + player.get("url", "").split("?")[0]}[player["video"]]
    if fail:
        loads = fail.get("loads")
        line += ", HTTP %d for %s" % (fail["status"], "every load" if loads is None else
                                      "the first %d load%s" % (loads, "" if loads == 1 else "s"))
    return line


def video_set_up(section):
    """The video in the set-up block of a test's section; nothing without the block or without a video in it."""
    block = re.search(r'<h3>Set up for this test</h3>\n<dl class="card pad">(.*?)</dl>', section, re.S)
    video = block and re.search(r"<dt>Video</dt><dd>(.*?)</dd>", block[1])
    return html.unescape(video[1]) if video else ""


def report(name, played):
    """Makes one report of the runs, each with its test as it was played, and compares it with them. Returns its HTML."""
    name = "report, " + name
    body = {"bundleId": APP, "title": name, "runs": [{"testId": t["id"], "runId": r["id"]} for t, r in played]}
    status, made, took = make_report(body)
    check(name + ": answers 200", status == 200, status)
    status, data = send("GET", "reports/" + made["id"])
    check(name + ": the download is the file in SCOUT's folder", status == 200 and
          os.path.realpath(made["path"]) == os.path.realpath("%s/reports/%s" % (ROOT, made["name"])) and
          open(made["path"], "rb").read() == data and made["size"] == len(data), (status, made, len(data)))
    page = data.decode()
    sections = page.split('<section id="')[1:]

    order = {"failed": 0, "error": 1, "stopped": 2, "passed": 3}
    played = sorted(played, key=lambda p: order[p[1]["status"]])
    heads = [re.search(r'<h2><span class="pill \w+"><span aria-hidden="true">.</span> (\w+)</span><span>(.*?)</span></h2>', s)
             for s in sections]
    heads = [h and (h[1].lower(), html.unescape(h[2])) for h in heads]
    check(name + ": one section per test, those that failed first", heads == [(r["status"], t["name"]) for t, r in played], heads)
    counts = {s: sum(r["status"] == s for _, r in played) for s in ["passed", "failed", "error", "stopped"]}
    words = ["%d %s%s" % (n, s, "s" if s == "error" and n > 1 else "") for s, n in counts.items() if n]
    line = "%d test%s: %s" % (len(played), "" if len(played) == 1 else "s", ", ".join(words))
    found = re.search(r'<p class="counts">(.*?)</p>', page)
    check(name + ": its counts are those of the runs", found and found[1] == line, (found and found[1], line))
    screens = [s.count('<div class="card step">') for s in sections]
    check(name + ": every screen is there", screens == [len(places(r)) for _, r in played], screens)
    wrong = [(t["name"], set_up(t["settings"]["player"]), video_set_up(s)) for (t, _), s in zip(played, sections)
             if set_up(t["settings"]["player"]) != video_set_up(s)]
    check(name + ": replaced and failing streams are in the set-up", not wrong, wrong)

    images = page.count("<img ")
    check(name + ": it holds its pictures", images > 0 and images == page.count('src="data:image/jpeg;base64,') and
          not any("No image" in s for (_, r), s in zip(played, sections) if r["status"] != "stopped"), images)
    links = re.findall(r"""\s(?:src|href)\s*=\s*["']?([^"'\s>]{0,60})""", page)
    check(name + ": nothing in it is loaded from outside", all(l.startswith(("data:image/jpeg;base64,", "#")) for l in links),
          [l for l in links if not l.startswith(("data:", "#"))])
    check(name + ": under 3 MB per test", max(map(len, sections)) < MAX_REPORT_BYTES, max(map(len, sections)))
    report_rows.append((name, len(played), images, len(data), took))
    return page


def report_all():
    """One report of every run so far, and how long larger ones would take."""
    report("everything", reported)
    print("\n| Report | Tests | Images | MB | Seconds | Per test | Per image |\n|---|---|---|---|---|---|---|")
    for name, tests, images, size, took in report_rows:
        print("| %s | %d | %d | %.1f | %.2f | %.3f | %.3f |"
              % (name, tests, images, size / 1e6, took, took / tests, took / images))
    _, _, images, _, took = report_rows[-1]
    for tests in [20, 50]:
        print("%d tests of 15 steps, with their opening screens: about %.0f s" % (tests, tests * 16 * took / images))


def report_queue(name, played):
    reported.extend(played)
    return report(name, played)


# MARK: The test files

def play_files():
    files = [json.load(open(path)) for path in sorted(glob.glob(TESTS + "/*.json"))]
    for screen in dict.fromkeys(s for f in files for s in f["screens"]):
        show(screen)
        mine = [f for f in files if screen in f["screens"]]
        tests = [create(f["name"], f["player"], f["launchChecks"], f["steps"]) for f in mine]
        start([t for t, f in zip(tests, mine) for _ in range(f.get("plays", 1))])
        queue = []
        for test, f in zip(tests, mine):
            name = "%s, %s" % (screen, f["name"])
            played = runs(test, f.get("plays", 1))
            queue += [(test, run) for run in played]
            for i, run in enumerate(played):
                judge(name + (" (%d)" % (i + 1) if len(played) > 1 else ""), test, run, f["expected"])
            screens = f["expected"].get("screens")
            if screens == "match":
                check(name + ": the second play shows no screen difference",
                      {s for _, s, _ in compared(played[-1])} == {"match"}, compared(played[-1]))
            if screens == "video":
                check(name + ": every screen is skipped as `video`",
                      {c[1:] for c in compared(played[-1])} == {("skipped", "video")}, compared(played[-1]))
        report_queue(screen, queue)


# MARK: Beyond one run

def broken_video():
    """An error page where the baseline has a video is compared, not left out."""
    show("layer")
    steps = [{"focus": "play", "press": "right"}]
    test = create("An error page over a video", {"video": "scout"}, [{"kind": "playerStatus", "status": "playing"}], steps)
    start([test])
    before = runs(test, 1)[0]
    judge("error page, the video first", test, before, {"status": "passed"})
    check("error page: the baseline has a video", bool(before["launch"].get("videoRect")), before["launch"].get("videoRect"))
    with_video = copy.deepcopy(test)
    test["settings"]["player"] = {"video": "scout", "fail": {"status": 503}}
    test["launchChecks"] = [{"id": "", "kind": "playerError", "code": 503}]
    test = save(test)
    start([test])
    after = runs(test, 2)[-1]
    judge("error page, then 503", test, after, {"status": "passed"})
    check("error page: it is compared and differs", [s for _, s, _ in compared(after)] == ["differs"] * 2, compared(after))
    page = report_queue("error page", [(with_video, before), (test, after)])
    check("report, error page: both screens that differ are marked", "2 screens differ<" in page and
          page.count(", differences marked in red") == 2, page.count(", differences marked in red"))


def stop(test):
    """Plays the test, stops it 8 s after the app is open, and returns the run and how long the stop took."""
    start([test])
    end = time.time() + 120
    while time.time() < end and not call("GET", "simulators/%s/status?bundleId=%s" % (UDID, APP))["probeConnected"]:
        time.sleep(0.2)
    time.sleep(8)
    asked = time.time()
    call("POST", "run/stop")
    run = runs(test, 1)[0]
    rows.append((test["name"], "stopped", run["status"], ""))
    return run, run["finishedAt"] - asked


def stopped_run():
    show("layer")
    halfway = create("Stopped halfway", {"video": "scout"}, [], [
        {"focus": "play", "press": "right", "checks": [
            {"kind": "playerPosition", "compare": "atLeast", "seconds": 50, "within": 60}, {"kind": "playerNoErrors"}]},
        {"focus": "forward", "press": "right"}])
    run, took = stop(halfway)
    played = [(halfway, run)]
    check("stop: the run ends as stopped", run["status"] == "stopped" and not failed_checks(run), seen(run))
    check("stop: within 3 s", took < 3, took)
    check("stop: the step was pressed, and its open checks have no result", run["steps"][0]["status"] == "skipped" and
          "pressedAt" in run["steps"][0] and not run["steps"][0]["checks"], run["steps"][0])
    check("stop: the next step was not pressed", run["steps"][1]["status"] == "skipped" and
          "pressedAt" not in run["steps"][1], run["steps"][1])
    check("stop: the opening screen, without checks, is not unjudged", "unjudged" not in run["launch"], run["launch"])

    opening = create("Stopped on the opening screen", {"video": "scout"}, [{"kind": "playerNoErrors", "within": 60}],
                     [{"focus": "play", "press": "right"}])
    run, took = stop(opening)
    played.append((opening, run))
    check("stop on the opening screen: the run ends as stopped within 3 s", run["status"] == "stopped" and took < 3,
          (seen(run), took))
    check("stop on the opening screen: its check is stored as left unjudged", run["launch"].get("unjudged") is True and
          not run["launch"]["checks"], run["launch"])
    check("stop on the opening screen: nothing was pressed", "pressedAt" not in run["steps"][0], run["steps"][0])
    report_queue("stopped", played)


class Remote:
    """Presses the remote's buttons as a person would while SCOUT records: SCOUT's own driver, connected to this script."""

    def __init__(self):
        self.listener = Listener()
        with open("%s/driver/runs/%s.xctestrun" % (ROOT, UDID), "rb") as f:
            run = plistlib.load(f)
        for key in ["EnvironmentVariables", "TestingEnvironmentVariables"]:
            run["ScoutDriverUITests"][key] = {"SCOUT_HOST_PORT": str(self.listener.port),
                                              "SCOUT_DRIVER_TOKEN": secrets.token_hex(8)}
        path = ROOT + "/remote.xctestrun"
        with open(path, "wb") as f:
            plistlib.dump(run, f)
        self.log = open(ROOT + "/remote.log", "w")
        self.process = subprocess.Popen(["xcrun", "xcodebuild", "test-without-building", "-xctestrun", path,
                                         "-destination", "id=" + UDID, "-derivedDataPath", ROOT + "/remote"],
                                        stdout=self.log, stderr=self.log)
        self.wait(lambda: self.listener.conn, 120)
        self.count = 0

    def wait(self, condition, timeout):
        end = time.time() + timeout
        while not condition():
            if time.time() > end or self.process.poll() is not None:
                sys.exit("The remote doesn't answer:\n" + open(ROOT + "/remote.log").read()[-2000:])
            time.sleep(0.05)

    def press(self, key):
        self.count += 1
        at = time.time()
        self.listener.send({"id": self.count, "cmd": "press", "key": key})
        self.wait(lambda: any(m.get("id") == self.count for _, m in self.listener.messages), 20)
        return at

    def close(self):
        self.listener.send({"id": 0, "cmd": "bye"})
        try:
            self.process.wait(60)
        except subprocess.TimeoutExpired:
            self.process.terminate()


def record(test, keys):
    """Records the presses. Returns the test, when the recording was asked for and when each key was pressed."""
    remote = Remote()
    asked = time.time()
    call("POST", "record/start", {"udid": UDID, "bundleId": APP, "testId": test["id"]})
    time.sleep(8)
    pressed = []
    for key in keys:
        pressed.append(remote.press(key))
        time.sleep(SETTLES_WITHIN)  # a press before the screen has settled cuts it off
    recorded = call("POST", "record/stop")
    remote.close()
    return recorded, asked, pressed


def recording():
    show("layer")
    test = create("Recorded", {"video": "scout"})
    recorded, asked, pressed = record(test, ["right", "select", "right", "right", "right", "select"])

    check("recording: six steps", [s["action"]["press"] for s in recorded["steps"]] ==
          ["right", "select", "right", "right", "right", "select"], recorded["steps"])
    check("recording: the focused elements", [s.get("target", {}).get("identifier") for s in recorded["steps"]] ==
          ["play", "forward", "forward", "back", "audio", "subtitles"], [s.get("target") for s in recorded["steps"]])
    late = [s["ts"] - at for s, at in zip(recorded["steps"], pressed)]
    check("recording: each step has the time of its press", late and all(0 < t < 3 for t in late), late)

    def screen(step):
        return call("GET", "tests/%s/%s/steps/%s/screen" % (APP, test["id"], step))
    opening = screen("launch")
    events = opening.get("playerEvents", [])
    check("recording: the opening screen holds the player", opening.get("player", {}).get("status") == "playing" and
          [e["kind"] for e in events].count("load") == 1 and bool(opening.get("videoRect")) and opening["settled"], opening)
    check("recording: launch and first load are on one clock", asked < opening["launchedAt"] <
          min([e["ts"] for e in events if e["kind"] == "load"] or [0]) < pressed[0], (asked, opening.get("launchedAt"), events))
    steps = [screen(s["id"]) for s in recorded["steps"]]
    check("recording: every step holds the player", all(s.get("player", {}).get("status") == "playing" and s.get("videoRect")
          for s in steps), [s.get("player") for s in steps])
    check("recording: every screen settled", all(s["settled"] for s in steps), [s["settled"] for s in steps])
    jumps = [(i + 1, e["ts"] - recorded["steps"][i]["ts"], e["to"] - e["from"]) for i, s in enumerate(steps)
             for e in s.get("playerEvents", []) if e["kind"] == "jump"]
    check("recording: the skip is in step 2, 0-3 s after the press", len(jumps) == 1 and jumps[0][0] == 2 and
          0 < jumps[0][1] < 3 and 9 <= jumps[0][2] <= 11, jumps)
    check("recording: the subtitles are in step 6", steps[5]["player"].get("subtitle", {}).get("language") == "en",
          steps[5]["player"])

    # As Add check fills them in, from what was recorded.
    recorded["launchChecks"] = [{"id": "", "kind": "playerStatus", "status": "playing"},
                                {"id": "", "kind": "playerLoads", "compare": "exactly", "number": 1}]
    recorded["steps"][1]["checks"] = [{"id": "", "kind": "playerSkipped", "seconds": round(jumps[0][2]) if jumps else 0}]
    recorded["steps"][5]["checks"] = [{"id": "", "kind": "playerSubtitles", "option": steps[5]["player"].get("subtitle")}]
    recorded = save(recorded)
    start([recorded])
    run = runs(recorded, 1)[0]
    judge("recording, played back", recorded, run, {"status": "passed"})
    check("recording: its screens are the baselines, and match", {s for _, s, _ in compared(run)} == {"match"} and
          {p["screen"]["baseline"] for _, p in places(run)} == {"recording"}, compared(run))
    report_queue("recording", [(recorded, run)])


def stored(test):
    """What SCOUT keeps of a test and its runs, without the pictures."""
    files = glob.glob("%s/tests/%s/%s/**" % (ROOT, APP, test["id"]), recursive=True)
    return b"".join(open(f, "rb").read() for f in files if os.path.isfile(f) and not f.endswith(".png"))


class Clip(http.server.SimpleHTTPRequestHandler):
    """Serves the clip, and keeps what each playlist was asked for with."""
    asked = []  # (path with its query, Authorization header)

    def do_GET(self):
        if ".m3u8" in self.path:
            self.asked.append((self.path, self.headers["Authorization"]))
        super().do_GET()

    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except ConnectionError:  # the player stops reading when it closes
            pass


def loosened():
    """A test made easier to pass after its recording says so in its report, which holds none of the secrets it used."""
    web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Clip, directory=CLIP))
    threading.Thread(target=web.serve_forever, daemon=True).start()
    of_app, of_test = "app" + secrets.token_hex(8), "test" + secrets.token_hex(8)
    stream = "http://127.0.0.1:%d/master.m3u8" % web.server_port

    # This screen asks for its playlists itself, with a header.
    show("loader", "%s?token=%s" % (stream, of_app))
    test, _, _ = record(create("Recorded, then loosened", {"video": "app"}), ["right", "right"])
    check("loosened: the app sent its token and its header",
          ("/master.m3u8?token=" + of_app, "Bearer sample") in Clip.asked, Clip.asked)
    test["launchChecks"] = [{"id": "", "kind": "playerStatus", "status": "playing"}]
    test["steps"][0]["checks"] = [{"id": "", "kind": "playerStatus", "status": "paused"}, {"id": "", "kind": "playerNoErrors"}]
    test = save(test)
    test["steps"][0]["checks"].pop(0)
    test["settings"]["stepTimeout"] = 20
    test["settings"]["player"] = {"video": "url", "url": "%s?token=%s" % (stream, of_test)}
    test = save(test)
    start([test])
    run = runs(test, 1)[0]
    judge("loosened", test, run, {"status": "passed"})
    check("loosened: the test's stream was played with its token", any(of_test in path for path, _ in Clip.asked), Clip.asked)
    with open("%s/tests/%s/%s/runs/%s/test.json" % (ROOT, APP, test["id"], run["id"])) as f:
        check("loosened: SCOUT keeps that token with the run", of_test in f.read())

    page = report_queue("loosened", [(test, run)])
    marked = [html.unescape(re.sub(r"<[^>]+>", " ", item)) for item in re.findall(r"<li><strong>.*?</li>", page, re.S)
              if "Can hide a failure" in item]
    check("report, loosened: the removed check and the longer wait are marked, and only those", len(marked) == 2 and
          "Check removed" in marked[0] and "Player is paused" in marked[0] and
          "Setting changed" in marked[1] and "10 s → 20 s" in marked[1], marked)
    check("report, loosened: the top says so", "2 changes can hide a failure" in page.split("<section")[0])
    found = [s for s in [of_test, "token="] if s in page]
    check("report, loosened: the token SCOUT keeps is not in it", not found, found)
    # Weaker: SCOUT never stores these, so their absence says nothing of how a report leaves things out.
    unstored = [of_app, "Bearer sample", "#EXTM3U"]
    kept = [s for s in unstored if s.encode() in stored(test)]
    check("loosened: SCOUT stores no token or header of the app, and no playlist", not kept, kept)
    found = [s for s in unstored if s in page]
    check("report, loosened: nor are those, which it never had", not found, found)


signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
play_files()
broken_video()
stopped_run()
recording()
loosened()
report_all()
print("\n| Test | Expected | Actual | Seconds of each step |\n|---|---|---|---|")
for row in rows:
    print("| " + " | ".join(cell.strip() for cell in row) + " |")
print("%d failed" % failures if failures else "all ok")
sys.exit(1 if failures else 0)
