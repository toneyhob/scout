"""Plays the tests of Samples/PlayerSample/tests in a SCOUT of their own and compares each run with what is expected.
Then records a test, stops one halfway and breaks the video under a baseline. Started by player-sample.sh.

usage: player-sample-test.py <udid> <port of that SCOUT> <its --test-root> <folder with the tests>
"""
import glob
import json
import os
import plistlib
import secrets
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request

from player_sample_listener import Listener

UDID, PORT, ROOT, TESTS = sys.argv[1:5]
APP = "com.example.playersample"
SETTLES_WITHIN = 5.0
# The web page's defaults (TestSettings).
SETTINGS = {"stepTimeout": 10, "quiet": 0.3, "selectGap": 0.3, "launchTimeout": 30, "focusRecheck": 15, "waitIgnore": []}
failures = 0
rows = []


def check(name, passed, seen=""):
    global failures
    failures += not passed
    print(("ok    " if passed else "FAIL  ") + name + ("" if passed else " · got: %s" % (seen,)), flush=True)
    return passed


# MARK: SCOUT's API

def call(method, path, body=None):
    request = urllib.request.Request("http://127.0.0.1:%s/api/%s" % (PORT, path), method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=60) as response:
        data = response.read()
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


def show(screen):
    """The screen the sample app opens on from now on."""
    subprocess.run(["xcrun", "simctl", "terminate", UDID, APP], stderr=subprocess.DEVNULL)
    subprocess.run(["xcrun", "simctl", "spawn", UDID, "defaults", "write", APP, "screen", screen], check=True)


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


# MARK: The test files

def play_files():
    files = [json.load(open(path)) for path in sorted(glob.glob(TESTS + "/*.json"))]
    for screen in dict.fromkeys(s for f in files for s in f["screens"]):
        show(screen)
        mine = [f for f in files if screen in f["screens"]]
        tests = [create(f["name"], f["player"], f["launchChecks"], f["steps"]) for f in mine]
        start([t for t, f in zip(tests, mine) for _ in range(f.get("plays", 1))])
        for test, f in zip(tests, mine):
            name = "%s, %s" % (screen, f["name"])
            played = runs(test, f.get("plays", 1))
            for i, run in enumerate(played):
                judge(name + (" (%d)" % (i + 1) if len(played) > 1 else ""), test, run, f["expected"])
            screens = f["expected"].get("screens")
            if screens == "match":
                check(name + ": the second play shows no screen difference",
                      {s for _, s, _ in compared(played[-1])} == {"match"}, compared(played[-1]))
            if screens == "video":
                check(name + ": every screen is skipped as `video`",
                      {c[1:] for c in compared(played[-1])} == {("skipped", "video")}, compared(played[-1]))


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
    test["settings"]["player"] = {"video": "scout", "fail": {"status": 503}}
    test["launchChecks"] = [{"id": "", "kind": "playerError", "code": 503}]
    test = save(test)
    start([test])
    after = runs(test, 2)[-1]
    judge("error page, then 503", test, after, {"status": "passed"})
    check("error page: it is compared and differs", [s for _, s, _ in compared(after)] == ["differs"] * 2, compared(after))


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
    run, took = stop(create("Stopped halfway", {"video": "scout"}, [], [
        {"focus": "play", "press": "right", "checks": [
            {"kind": "playerPosition", "compare": "atLeast", "seconds": 50, "within": 60}, {"kind": "playerNoErrors"}]},
        {"focus": "forward", "press": "right"}]))
    check("stop: the run ends as stopped", run["status"] == "stopped" and not failed_checks(run), seen(run))
    check("stop: within 3 s", took < 3, took)
    check("stop: the step was pressed, and its open checks have no result", run["steps"][0]["status"] == "skipped" and
          "pressedAt" in run["steps"][0] and not run["steps"][0]["checks"], run["steps"][0])
    check("stop: the next step was not pressed", run["steps"][1]["status"] == "skipped" and
          "pressedAt" not in run["steps"][1], run["steps"][1])
    check("stop: the opening screen, without checks, is not unjudged", "unjudged" not in run["launch"], run["launch"])

    run, took = stop(create("Stopped on the opening screen", {"video": "scout"}, [{"kind": "playerNoErrors", "within": 60}],
                            [{"focus": "play", "press": "right"}]))
    check("stop on the opening screen: the run ends as stopped within 3 s", run["status"] == "stopped" and took < 3,
          (seen(run), took))
    check("stop on the opening screen: its check is stored as left unjudged", run["launch"].get("unjudged") is True and
          not run["launch"]["checks"], run["launch"])
    check("stop on the opening screen: nothing was pressed", "pressedAt" not in run["steps"][0], run["steps"][0])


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


def recording():
    show("layer")
    test = create("Recorded", {"video": "scout"})
    remote = Remote()
    asked = time.time()
    call("POST", "record/start", {"udid": UDID, "bundleId": APP, "testId": test["id"]})
    time.sleep(8)
    pressed = []
    for key in ["right", "select", "right", "right", "right", "select"]:
        pressed.append(remote.press(key))
        time.sleep(SETTLES_WITHIN)  # a press before the screen has settled cuts it off
    recorded = call("POST", "record/stop")
    remote.close()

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


signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
play_files()
broken_video()
stopped_run()
recording()
print("\n| Test | Expected | Actual | Seconds of each step |\n|---|---|---|---|")
for row in rows:
    print("| " + " | ".join(cell.strip() for cell in row) + " |")
print("%d failed" % failures if failures else "all ok")
sys.exit(1 if failures else 0)
