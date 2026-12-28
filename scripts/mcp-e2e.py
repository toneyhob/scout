"""Calls every tool of `scout mcp` on the sample app, as an AI client does, and looks at what each one did: in the app, in
SCOUT's own API, on disk or at the server the app asks. A tool counts only once it has succeeded and its effect was seen;
one in `tools/list` that never did fails the script. Started by player-sample.sh, which also starts the SCOUT it talks to.

usage: mcp-e2e.py <udid> <port of that SCOUT> <its --test-root> <folder with the clip> <the scout program> <the sample app>
                  [part]...

The parts, each of which can run alone: start app logs answers entries background debug checks story again edit runs closed
"""
import base64
import functools
import http.server
import itertools
import json
import os
import plistlib
import re
import secrets
import signal
import socket
import subprocess
import sys
import threading
import time
import traceback
import urllib.request

UDID, PORT, ROOT, CLIP, SCOUT, BUILD = sys.argv[1:7]
if PORT == "7420":
    sys.exit("7420 is the port of the user's own SCOUT")
APP = "com.example.playersample"
WORK = os.path.dirname(ROOT) + "/mcp"  # what the clients write, and their home folder
HOME = WORK + "/home"
MODERN, LEGACY = "2026-07-28", ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
META = "io.modelcontextprotocol/"
DRIVER = "com.scout.driver"
ANSWERS_WITHIN = 50  # a tool answers after 45 s, done or not
# The checks part tries each; it compares them with what add_check offers.
KINDS = {"textIs", "textContains", "visible", "focusIs", "apiCalled", "noApiErrors", "eventSent", "apiMatchesRecording",
         "playerStatus", "playerPosition", "playerSkipped", "playerAudio", "playerSubtitles", "playerSubtitleText",
         "playerPicture", "playerLoads", "playerError", "playerNoErrors"}
# Where the app has it, a suffix tells: stored as it is, `-header`, `-query`, `-event`, and `-json` in the server's answer.
SECRET = "hush" + secrets.token_hex(8)
count = failures = 0
answers = []  # every (tool, inputs, answer)
proved = set()  # the tools whose effect was seen
held, broke = set(), set()  # the kinds of check that passed and that failed in a run
files = []  # what the tools wrote for a person


def check(name, passed, seen="", proves=None):
    """`proves`: the tool that worked if this holds."""
    global count, failures
    count += 1
    failures += not passed
    if passed and proves and any(tool == proves and not a.failed for tool, _, a in answers):
        proved.add(proves)
    print(("ok    " if passed else "FAIL  ") + name + ("" if passed else " · got: %s" % str(seen)[:1500]), flush=True)
    return passed


# MARK: The client

class Answer:
    def __init__(self, message):
        self.message = message
        result = message.get("result", {})
        content = result.get("content", [])
        self.text = "\n".join(c["text"] for c in content if c["type"] == "text") or json.dumps(message.get("error", ""))
        self.image = next((c for c in content if c["type"] == "image"), None)
        self.failed = "error" in message or result.get("isError", False)

    def __repr__(self):
        return ("isError: " if self.failed else "") + self.text


class Client:
    """One `scout mcp`. It has a home of its own, so a SCOUT that it starts can't reach the user's tests."""
    all = []

    def __init__(self, port, modern=False):
        Client.all.append(self)
        self.modern, self.ids, self.got, self.notes, self.broken = modern, itertools.count(1), {}, [], []
        self.arrived = threading.Condition()
        os.makedirs(HOME, exist_ok=True)
        path = "%s/%d" % (WORK, len(Client.all))
        self.log = open(path + ".err", "wb")
        # Foundation finds the home folder by the second.
        env = {**os.environ, "HOME": HOME, "CFFIXED_USER_HOME": HOME}
        self.process = subprocess.Popen([SCOUT, "mcp", "--port", str(port)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=self.log, env=env)
        threading.Thread(target=self.read, args=(path + ".out",), daemon=True).start()

    def read(self, path):
        with open(path, "wb") as out:
            for line in self.process.stdout:
                out.write(line)
                out.flush()
                with self.arrived:
                    try:
                        message = json.loads(line)
                        if message["jsonrpc"] != "2.0":
                            raise ValueError
                        if "id" in message:
                            self.got[message["id"]] = message
                        else:
                            message["method"]
                            self.notes.append(message)
                    except (ValueError, KeyError, TypeError):
                        self.broken.append(line)
                    self.arrived.notify_all()

    def send(self, method, params=None, id=None):
        message = {"jsonrpc": "2.0", "method": method, "params": params or {}, **({} if id is None else {"id": id})}
        self.process.stdin.write(json.dumps(message).encode() + b"\n")
        self.process.stdin.flush()

    def ask(self, method, params=None, meta=None):
        """Sends a request and returns its id, for `wait`."""
        id = next(self.ids)
        if meta is None and self.modern:
            meta = {META + "protocolVersion": MODERN, META + "clientCapabilities": {}}
        if meta is None and method == "tools/call":
            meta = {"progressToken": id}
        self.send(method, {**(params or {}), **({"_meta": meta} if meta else {})}, id)
        return id

    def wait(self, id, timeout=ANSWERS_WITHIN):
        with self.arrived:
            if not self.arrived.wait_for(lambda: id in self.got, timeout):
                raise TimeoutError("no answer in %d s" % timeout)
            return self.got.pop(id)

    def request(self, method, params=None, meta=None, timeout=ANSWERS_WITHIN):
        return self.wait(self.ask(method, params, meta), timeout)

    def initialize(self, version=LEGACY[0]):
        answer = self.request("initialize", {"protocolVersion": version, "capabilities": {},
                                             "clientInfo": {"name": "mcp-e2e", "version": "1"}})
        self.send("notifications/initialized")
        return answer

    def close(self, timeout=20):
        """As a client that quits: closes stdin. True when the process then ended by itself."""
        self.process.stdin.close()
        try:
            return self.process.wait(timeout) == 0
        except subprocess.TimeoutExpired:
            self.process.kill()
            return False


def call(tool, on=None, **inputs):
    return finish(begin(tool, on, **inputs))


def begin(tool, on=None, **inputs):
    client = on or main
    return client, tool, inputs, client.ask("tools/call", {"name": tool, "arguments": inputs})


def finish(begun):
    client, tool, inputs, id = begun
    answer = Answer(client.wait(id))
    answers.append((tool, inputs, answer))
    return answer


def refused(name, answer, *words):
    """A failure the AI can act on, with each of the words in it."""
    check("error, " + name, answer.failed and "error" not in answer.message and
          all(w.lower() in answer.text.lower() for w in words), answer)


# MARK: What the tools worked on

def api(path, method="GET", body=None, port=PORT):
    request = urllib.request.Request("http://127.0.0.1:%s/api/%s" % (port, path), method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=60) as response:
        data = response.read()
    return json.loads(data) if data else None


def simctl(*arguments, check=True):
    return subprocess.run(["xcrun", "simctl", *arguments], check=check, capture_output=True)


def wait_for(read, wanted, timeout):
    """Reads until `wanted` holds or the time is up. Returns what was read last."""
    end = time.time() + timeout
    while True:
        value = read()
        if wanted(value) or time.time() > end:
            return value
        time.sleep(0.1)


def pids(*parts):
    """The processes whose command holds all the parts."""
    lines = subprocess.run(["ps", "-axww", "-o", "pid=,command="], capture_output=True, text=True, check=True).stdout
    found = [line.split(None, 1) for line in lines.splitlines()]
    return [int(pid) for pid, command in found if all(part in command for part in parts)]


def app():
    return pids("/Devices/%s/" % UDID, "PlayerSample.app/PlayerSample")


def defaults(command, *arguments):
    """The app's own file: by the name of the app, `defaults` would use one of the Simulator."""
    data = simctl("get_app_container", UDID, APP, "data").stdout.decode().strip()
    return simctl("spawn", UDID, "defaults", command, "%s/Library/Preferences/%s.plist" % (data, APP), *arguments).stdout


def store(**values):
    """What the sample app reads when it opens next."""
    for key, value in values.items():
        defaults("write", key, value)


def stored():
    return plistlib.loads(defaults("export", "-"))


def saved(test):
    return api("tests/%s/%s" % (APP, test))


def exists(test):
    return any(t["id"] == test for t in api("tests?bundleId=" + APP)["items"])


def bodies(test):
    """The recorded answers as SCOUT keeps them, by the number of their step."""
    steps = [None] + [s["id"] for s in saved(test)["steps"]]
    entries = [api("tests/%s/%s/data/%s" % (APP, test, e["id"])) for e in api("tests/%s/%s/data" % (APP, test))["items"]]
    return {steps.index(e.get("step")): e for e in entries}


def runs(test):
    """Whole runs, the oldest first."""
    found = api("tests/%s/%s/runs" % (APP, test))["items"]
    return sorted([api("tests/%s/%s/runs/%s" % (APP, test, r["id"])) for r in found], key=lambda r: r["startedAt"])


def places(run):
    return ([run["launch"]] if "launch" in run else []) + run["steps"]


class Web(http.server.SimpleHTTPRequestHandler):
    """The clip, and the API of the app: /message, and /broken/message, which fails. `next` is what an answer of /message
    makes the app ask for too: the second part of /message, or /extra."""
    text = "Hello from the server"
    next_text = "The second part"
    next = None
    asked = []  # (path, session header)

    def do_GET(self):
        path = self.path.split("?")[0]
        is_next = self.path in ["/message?part=2", "/extra"]
        if not is_next and not path.endswith("/message"):
            return super().do_GET()
        Web.asked.append((self.path, self.headers["X-Session-Id"]))
        body = {"text": Web.text, "accessToken": SECRET + "-json", "list": [{"title": "First"}]}
        if is_next:
            body = {"text": Web.next_text}
        elif Web.next:
            body["next"] = Web.next
        body = json.dumps(body).encode()
        self.send_response(500 if path.startswith("/broken") else 200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except ConnectionError:  # the player stops reading when it closes
            pass


web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Web, directory=CLIP))
threading.Thread(target=web.serve_forever, daemon=True).start()
SERVER = "http://127.0.0.1:%d" % web.server_port


def feed(path=""):
    """The app shows the server's text, with `again` and `play`."""
    store(screen="feed", url=SERVER + "/master.m3u8", api=SERVER + path, authToken=SECRET)


def player():
    """The app plays the clip."""
    store(screen="layer", url=SERVER + "/master.m3u8")


# MARK: The tools as a client uses them

def opened(answer, on=None):
    """The end of an opening that took longer than one call may."""
    while not answer.failed and "Still opening" in answer.text:
        answer = call("get_screen", on)
    return answer


def open_app(**inputs):
    return opened(call("open_app", app=APP, simulator=UDID, **inputs))


def press(*keys, **more):
    return call("press", steps=[{"key": k} for k in keys], **more)


def played(answer):
    while not answer.failed and "Still working" in answer.text:
        answer = call("get_run", wait=True)
    return answer


def play(*tests):
    return played(call("run_tests", tests=list(tests), app=APP, simulator=UDID))


def test_id(answer):
    found = re.search(r"\bt-[0-9a-f]{8}\b", answer.text)
    if answer.failed or not found:
        raise RuntimeError("no test in: %r" % answer)
    return found[0]


def record(name, *keys):
    """Records a test by presses and returns its id."""
    began = opened(call("start_recording", name=name, app=APP, simulator=UDID))
    test = test_id(began)
    pressed = [press(k) for k in keys]
    stopped = call("stop_recording")
    steps = [s["action"]["press"] for s in saved(test)["steps"]]
    check("record %s: each press is a step" % name, steps == list(keys) and
          all("Recording: %d step" % (i + 1) in p.text for i, p in enumerate(pressed)), (began, steps, pressed), "start_recording")
    check("record %s: it ends" % name, not stopped.failed and test in stopped.text and
          not press("left").failed and len(saved(test)["steps"]) == len(keys), stopped, "stop_recording")
    return test


def copy(test, name):
    made = re.findall(r"\bt-[0-9a-f]{8}\b", call("duplicate_test", test=test, name=name, app=APP).text)[-1]
    old, new = saved(test), saved(made)
    check("copy %s: it has the steps, and the name given" % name, made != test and new["name"] == name and
          [s["action"] for s in new["steps"]] == [s["action"] for s in old["steps"]], new, "duplicate_test")
    return made


@functools.lru_cache(None)
def feed_test():
    """Asks the server on its opening screen and in step 1."""
    feed()
    return record("Feed", "select", "right")


@functools.lru_cache(None)
def player_test():
    """Skips 10 s in step 2, and turns subtitles on in step 6."""
    player()
    return record("Player", "right", "select", "right", "right", "right", "select")


@functools.lru_cache(None)
def broken_test():
    """The player test with a video that fails."""
    test = copy(player_test(), "Broken video")
    answer = call("set_video", test=test, app=APP, video="scout", fail_status=503)
    screen = open_app(test=test)
    screen = screen if "Playback error" in screen.text else wait_for(lambda: call("get_screen"), lambda a: "Playback error" in a.text, 15)
    check("set_video: the app shows that the video fails", not answer.failed and "Playback error" in screen.text, (answer, screen),
          "set_video")
    return test


def ask_first(tool, state, done, then=lambda: None, back=None, **inputs):
    """Without a code nothing changes; with it it does; the same call once more changes nothing. `then` runs before that.
    That shows only that the code is of no use for what is there now. `back` puts the first state back, where only the code
    having been used can refuse it."""
    before, first = state(), call(tool, **inputs)
    code = re.search(r'code "([0-9a-f]{8})"', first.text)
    check(tool + " without a code: it asks, and nothing changes", not first.failed and code and state() == before, first)
    if not code:
        return first
    second = opened(call(tool, code=code[1], **inputs))
    check(tool + " with the code: it does it", not second.failed and done(), second, tool)
    then()
    if back:
        back()
        check(tool + ": the first state is back", state() == before, state())
    after, third = state(), call(tool, code=code[1], **inputs)
    asks = re.search(r'code "([0-9a-f]{8})"', third.text)
    if back:
        check(tool + " with the used code, in the first state: refused, and it asks anew", not third.failed and asks and
              asks[1] != code[1] and "code doesn't allow" in third.text and state() == after, third)
    else:
        check(tool + ", the same call again: nothing changes", (third.failed or asks and asks[1] != code[1]) and state() == after, third)
    return second


def add(test, step, kind, **inputs):
    """Adds a check, looks for it in the saved test, and returns its id."""
    answer = call("add_check", test=test, app=APP, step=step, kind=kind, **inputs)
    found = re.search(r"\bc-[0-9a-f]{8}\b", answer.text)
    now = saved(test)
    checks = now["launchChecks"] if step == 0 else now["steps"][step - 1]["checks"]
    check("add_check %s to step %d" % (kind, step), not answer.failed and found and
          any(c["id"] == found[0] and c["kind"] == kind for c in checks), answer, "add_check")
    return found and found[0]


def judge(name, test, passes, fails):
    """The newest run of the test has these results, by the ids of the checks."""
    now = saved(test)
    kinds = {c["id"]: c["kind"] for c in now["launchChecks"] + [c for s in now["steps"] for c in s["checks"]]}
    results = {c["checkId"]: c for place in places(runs(test)[-1]) for c in place["checks"]}
    for ids, wanted, seen in [(passes, True, held), (fails, False, broke)]:
        for id in ids:
            result = results.get(id, {})
            if check("%s: %s %s" % (name, kinds.get(id), "passes" if wanted else "fails"), result.get("passed") is wanted, result):
                seen.add(kinds[id])


# MARK: The parts

def listens(port):
    try:
        return api("version", port=port)["name"] == "SCOUT"
    except OSError:
        return False


def free_port():
    while True:
        with socket.create_server(("127.0.0.1", 0)) as s:
            if s.getsockname()[1] != 7420:
                return s.getsockname()[1]


def start():
    """Both eras of the protocol, and the SCOUT that the command starts."""
    port = free_port()
    modern = Client(port, modern=True)
    answer = modern.request("nonsense", meta={}, timeout=5)
    check("protocol: an unknown method fails at once, before anything else", answer.get("error", {}).get("code") == -32601, answer)
    answer = modern.request("server/discover")
    result = answer.get("result", {})
    check("protocol %s: discover" % MODERN, result.get("supportedVersions") == [MODERN] and result.get("resultType") == "complete" and
          "tools" in result["capabilities"] and result["_meta"][META + "serverInfo"]["name"] == "scout", answer)
    listed = modern.request("tools/list")["result"]
    check("protocol %s: the list may be cached" % MODERN, listed["ttlMs"] > 0 and listed["cacheScope"] in ["public", "private"] and
          listed["resultType"] == "complete", {k: v for k, v in listed.items() if k != "tools"})
    check("protocol: both eras list the same tools", listed["tools"] == tools, len(listed["tools"]))
    answer = modern.request("tools/list", meta={META + "protocolVersion": "2099-01-01", META + "clientCapabilities": {}})
    check("protocol: an unknown version is refused with those it knows", answer.get("error", {}).get("code") == -32022 and
          answer["error"]["data"] == {"supported": [MODERN], "requested": "2099-01-01"}, answer)
    answer = modern.request("tools/call", {"name": "no_such_tool", "arguments": {}})
    check("protocol: an unknown tool is refused", answer.get("error", {}).get("code") == -32602, answer)

    mine = "run --no-open --port %d --exit-with-stdin" % port
    check("start: no SCOUT before the first tool call", not listens(port) and not pids(mine), pids(mine))
    answer = call("list_simulators", on=modern)
    result = answer.message.get("result", {})
    check("start: the first tool call starts SCOUT", not answer.failed and UDID in answer.text and
          result.get("resultType") == "complete" and listens(port) and len(pids(mine)) == 1, answer)
    answer = call("list_tests", on=modern, app=APP)
    check("start: that SCOUT has no tests, as it has a home of its own", not answer.failed and "no tests" in answer.text and
          os.path.exists(HOME + "/Library/Logs/SCOUT/mcp.log"), answer)
    ended = modern.close()
    left = wait_for(lambda: pids(mine), lambda p: not p, 15)
    check("end: closing stdin ends the command and the SCOUT it started", ended and not left and not listens(port), (ended, left))

    port = free_port()
    mine = "run --no-open --port %d --exit-with-stdin" % port
    killed = Client(port)
    killed.initialize()
    call("list_simulators", on=killed)
    before = pids(mine)
    killed.process.kill()
    left = wait_for(lambda: pids(mine), lambda p: not p, 15)
    check("end: so does killing the command", len(before) == 1 and not left, (before, left))

    for version in LEGACY:
        client = Client(PORT)
        answer = client.initialize(version)["result"]
        used = call("list_tests", on=client, app=APP)
        check("protocol %s: initialize, ping and a tool" % version, answer["protocolVersion"] == version and
              answer["serverInfo"]["name"] == "scout" and client.request("ping").get("result") == {} and not used.failed,
              (answer, used))
        ended = client.close()
    check("end: a SCOUT that was running stays", ended and listens(PORT), ended)


def app_part():
    simctl("terminate", UDID, APP, check=False)
    simctl("uninstall", UDID, APP)
    refused("press before open_app", press("select"), "open_app")
    refused("get_screen before open_app", call("get_screen"), "open_app")
    refused("open_app of an app that isn't installed", open_app(), "isn't installed", "list_apps")
    answer = call("list_simulators")
    line = next((l for l in answer.text.splitlines() if UDID in l), "")
    check("list_simulators: this one is running", ", running" in line, line, "list_simulators")
    # This SCOUT has the home folder of the user, so it lists their builds too: it only reads those. A home of its own would
    # take Xcode's from it, which builds the remote.
    answer = call("list_apps", simulator=UDID)
    check("list_apps: without the app", not answer.failed and APP + "," not in answer.text.split("Builds on this Mac")[0], answer)
    began = time.time()
    screen = open_app(build=BUILD)
    print("      the first opening took %.0f s" % (time.time() - began))
    check("open_app installs a build, and answers its screen and the page's address", not screen.failed and "Forward" in screen.text and
          "http://127.0.0.1:" + PORT in screen.text and len(app()) == 1, screen)
    # The first opening takes longer than any other call.
    progress = [n["params"]["progress"] for n in main.notes if n["method"] == "notifications/progress"]
    check("protocol: a long call tells of its progress", len(progress) > 0, main.notes)
    answer = call("list_apps", simulator=UDID)
    check("list_apps: with the app now", APP + ", " in answer.text.split("Builds on this Mac")[0], answer.text[:300], "list_apps")
    installed = simctl("listapps", UDID).stdout.decode()
    check("list_apps: without SCOUT's driver, which is installed too", DRIVER in installed and DRIVER not in answer.text, answer)

    feed()
    first = open_app()
    second = call("get_screen")
    check("open_app: its answer has the app's texts", '> "Again"' in first.text and Web.text in first.text, first, "open_app")
    check("open_app: so has the first get_screen after it", '> "Again"' in second.text and Web.text in second.text, second)
    Web.text = "Hello again"
    asked = len(Web.asked)
    screen = press("right", "left", "select")
    check("press: focus moves, and select reaches the app", '> "Again"' in screen.text and "Hello again" in screen.text and
          len(Web.asked) == asked + 1, (len(Web.asked) - asked, screen), "press")
    check("get_screen: the new text", '"Hello again" (message)' in call("get_screen").text, screen, "get_screen")
    # A text may come back in the quotes that the answers put around it.
    screen = call("press", steps=[{"key": "right", "times": 1, "if_focus": '"Again"'}, {"key": "select", "if_focus": "again"}])
    refused("press when focus is elsewhere", screen, "1 of 2", "Play")
    check("press: nothing was pressed after that", len(Web.asked) == asked + 1, len(Web.asked) - asked)
    refused("press of a wrong key", press("enter"), "playPause")
    refused("press of nothing", call("press", steps=[]), "steps")
    shots = [call("screenshot")]
    press("left")
    shots.append(call("screenshot"))
    images = [base64.b64decode(s.image["data"]) for s in shots if s.image]
    check("screenshot: a JPEG of what is on the screen", len(images) == 2 and images[0] != images[1] and
          all(i.startswith(b"\xff\xd8\xff") for i in images) and shots[0].image["mimeType"] == "image/jpeg", shots, "screenshot")

    answer = call("close_app")
    check("close_app: the app that is open", not answer.failed and not app() and api("live")["status"] == "idle",
          (answer, app()), "close_app")
    status = simctl("terminate", UDID, APP, check=False)
    check("simctl fails to end an installed app that isn't running", status.returncode != 0, status)
    answer = call("close_app", app=APP, simulator=UDID)
    check("close_app: says that the app wasn't running", not answer.failed and "wasn't running" in answer.text, answer)
    refused("press after close_app", press("select"), "open_app")


def logs():
    feed()
    open_app()
    of_app = {"app": APP, "simulator": UDID}
    before = [call("list_requests", **of_app), call("list_events", **of_app)]
    cleared = [call("clear_log", which=w, simulator=UDID) for w in ["network", "firebase"]]
    after = [call("list_requests", **of_app), call("list_events", **of_app)]
    check("clear_log: both lists are empty", all("#" in a.text for a in before) and not any(a.failed for a in cleared) and
          not any("#" in a.text for a in after), (before, after), "clear_log")
    Web.text = "Asked once"
    press("select")
    listed = call("list_requests", text="/message", status="200", category="api", since_seconds=60, limit=5, **of_app)
    rows = re.findall(r"^#(\d+) .*$", listed.text, re.M)
    check("list_requests: the one request since", len(rows) == 1 and "/message?api_key=[masked]" in listed.text, listed, "list_requests")
    answer = call("list_requests", status="error", **of_app)
    check("list_requests: none that failed", not answer.failed and "#" not in answer.text, answer)
    whole = call("get_request", id=int(rows[0]))
    check("get_request: headers and body, secrets masked", "Asked once" in whole.text and
          re.search(r"X-Session-Id: \[masked\]", whole.text, re.I) and '"accessToken":"[masked]"' in whole.text.replace(" ", ""), whole)
    part = call("get_request", id=int(rows[0]), path="list[0].title")
    check("get_request: one part of the body", "First" in part.text and "title\":" not in part.text, part, "get_request")
    refused("get_request of an unknown id", call("get_request", id=999999), "list_requests")
    raw = json.dumps(api("analytics?udid=" + UDID))
    check("the event's secret reached SCOUT as it is", SECRET + "-event" in raw, raw)
    listed = call("list_events", text="message", **of_app)
    check("list_events: the event with its parameters, the secret masked", len(re.findall("^#", listed.text, re.M)) == 1 and
          "message_shown" in listed.text and "200" in listed.text and "[masked]" in listed.text, listed, "list_events")
    har = WORK + "/requests.har"
    answer = call("export_har", file=har, text="/message", **of_app)
    files.append(har)
    entries = json.load(open(har))["log"]["entries"] if os.path.exists(har) else []
    check("export_har: the same request, with its body", not answer.failed and len(entries) == 1 and
          "Asked once" in entries[0]["response"]["content"]["text"], (answer, entries), "export_har")
    refused("export_har over a file", call("export_har", file=har, **of_app), "already exists")

    store(old="unused")
    answer = call("read_storage", **of_app)
    check("read_storage: the app's values, the secret masked", "screen (string): feed" in answer.text and
          "authToken (string): [masked]" in answer.text, answer)
    answer = call("read_storage", key="api", **of_app)
    check("read_storage: one value", "Value:\n" + SERVER in answer.text and "screen" not in answer.text, answer, "read_storage")
    refused("write_storage of the mask", call("write_storage", set={"authToken": "[masked]"}, **of_app), "[masked]")
    refused("write_storage of an unknown key", call("write_storage", set={"nothing": "1"}, **of_app), "nothing", "read_storage")
    ask_first("write_storage", stored, lambda: stored()["screen"] == "none" and "old" not in stored() and
              stored()["authToken"] == SECRET, back=lambda: store(screen="feed", old="unused"),
              set={"screen": "none"}, delete=["old"], **of_app)
    store(screen="none")
    screen = open_app()
    check("write_storage: the app reads the new value", "Forward" in screen.text and "Again" not in screen.text, screen)


def answers_part():
    """Recorded answers, on a copy of the feed test."""
    test = copy(feed_test(), "Answers")
    of_test = {"test": test, "app": APP}
    recorded = bodies(test)
    text = json.loads(recorded[0]["body"])["text"]
    answer = call("list_responses", **of_test)
    check("list_responses: one of the opening screen and one of step 1", sorted(recorded) == [0, 1] and
          all(e["id"] in answer.text for e in recorded.values()) and "real API" in answer.text, answer)
    answer = call("list_responses", entry=recorded[0]["id"], path="text", **of_test)
    whole = call("list_responses", entry=recorded[0]["id"], **of_test)
    check("list_responses: a body and a part of it, the secret masked", text in answer.text and "accessToken" not in answer.text and "[masked]" in whole.text and
          text in whole.text, (answer, whole), "list_responses")
    change = functools.partial(call, "mock_response", endpoint="/message", action="change", **of_test)
    refused("mock_response of an unknown endpoint", call("mock_response", endpoint="/nowhere", action="recorded", **of_test),
            "/nowhere", "/message")
    refused("mock_response with the mask", change(set={"accessToken": "[masked]"}), "[masked]")
    check("mock_response: neither changed anything", bodies(test) == recorded, bodies(test))

    answer = change(set={"text": "From the test"}, step=0)
    now = bodies(test)
    check("mock_response: only the text of that step changed, and the secret behind the mask is as it was", not answer.failed and
          json.loads(now[0]["body"]) == {**json.loads(recorded[0]["body"]), "text": "From the test"} and
          SECRET + "-json" in now[0]["body"] and now[1] == recorded[1], (answer, now))
    answer = change(set=json.dumps({"text": "Sent as a string"}), step=0)
    check("mock_response: takes `set` as a string that holds an object", not answer.failed and
          json.loads(bodies(test)[0]["body"])["text"] == "Sent as a string", answer)
    feed()
    asked = len(Web.asked)
    screen = open_app(test=test)
    check("mock_response: the app shows the new text, without asking the server", "Sent as a string" in screen.text and
          len(Web.asked) == asked, (len(Web.asked) - asked, screen), "mock_response")
    answer = call("mock_response", endpoint="/message", action="restore", **of_test)
    now = bodies(test)
    check("mock_response: restore brings the recorded answer back", not answer.failed and now[0]["body"] == recorded[0]["body"] and
          not now[0]["edited"], (answer, now))
    refused("restore of an answer that is the recorded one", call("mock_response", endpoint="/message", action="restore", **of_test),
            "already")
    screen = open_app(test=test)
    check("mock_response: the app shows the recorded text again", text in screen.text and len(Web.asked) == asked, screen)
    answer = call("mock_response", endpoint="/message", action="real", **of_test)
    Web.text = "From the server"
    screen = open_app(test=test)
    check("mock_response: real asks the server", not answer.failed and "From the server" in screen.text and
          len(Web.asked) == asked + 1, (answer, screen))
    answer = call("mock_response", endpoint="/message", action="recorded", **of_test)
    asked = len(Web.asked)
    screen = open_app(test=test)
    check("mock_response: with recorded the app shows the recorded text, without asking the server", not answer.failed and
          text in screen.text and len(Web.asked) == asked, (answer, len(Web.asked) - asked, screen))


def entries(test):
    """The recorded answers in the order that SCOUT gives them."""
    return api("tests/%s/%s/data" % (APP, test))["items"]


def asked_since(count):
    return [path.split("api_key")[0] for path, _ in Web.asked[count:]]


@functools.lru_cache(None)
def extra_test():
    """Asks for /message and /extra on its opening screen, and for /message alone in step 1."""
    feed()
    Web.text, Web.next_text, Web.next = "Main", "Extra", "/extra"
    began = opened(call("start_recording", name="Extra", app=APP, simulator=UDID))
    Web.next = None
    press("select")
    call("stop_recording")
    test = test_id(began)
    recorded = [(e["path"], not e.get("step")) for e in entries(test)]
    check("record Extra: /extra belongs to the opening screen only", sorted(recorded) == [("/extra", True), ("/message", False),
          ("/message", True)], recorded)
    return test


def entries_part():
    """One answer of several, and deleting them."""
    feed()
    Web.text, Web.next_text, Web.next = "The first part", "The second part", "/message?part=2"
    test = record("Two parts", "select")
    Web.next = None
    of_test = {"test": test, "app": APP}
    first, second = [e["id"] for e in entries(test) if e.get("step")]
    listed = call("list_responses", **of_test).text.splitlines()
    lines = [next((l for l in listed if id in l), "") for id in [first, second]]
    check("list_responses: tells two answers of one step apart by their queries", "part=2" in lines[1] and "part=2" not in lines[0] and
          "step 1 " in lines[0] and "step 1 " in lines[1], listed)
    before = {e["id"]: api("tests/%s/%s/data/%s" % (APP, test, e["id"])) for e in entries(test)}
    change = functools.partial(call, "mock_response", endpoint="/message", action="change", **of_test)

    def now():
        return {e["id"]: api("tests/%s/%s/data/%s" % (APP, test, e["id"])) for e in entries(test)}
    refused("mock_response with an entry and a step", change(entry=second, step=0, set={"text": "x"}), "entry", "step")
    refused("mock_response of an unknown entry", change(entry="d-00000000", set={"text": "x"}), "d-00000000", second)
    check("mock_response: neither changed anything", now() == before, now())
    answer = change(entry=second, set={"text": "Changed second"})
    changed = now()
    check("mock_response with an entry: only that answer is changed", not answer.failed and second in answer.text and
          [id for id in before if changed[id] != before[id]] == [second], (answer, changed))
    feed()
    asked = len(Web.asked)
    open_app(test=test)
    screen = press("select")
    check("mock_response with an entry: the app shows the changed answer and the unchanged one", '"The first part" (message)' in screen.text and
          '"Changed second" (next)' in screen.text and len(Web.asked) == asked, (asked_since(asked), screen))
    change(entry=first, set={"text": "Changed first"})
    answer = call("mock_response", endpoint="/message", action="restore", entry=second, **of_test)
    check("mock_response: restore of an entry leaves the other edited", not answer.failed and
          {k: v["edited"] for k, v in now().items() if v["edited"]} == {first: True}, (answer, now()))
    open_app(test=test)
    screen = press("select")
    check("mock_response: the app shows the restored answer, and the other as changed", '"Changed first" (message)' in screen.text and
          '"The second part" (next)' in screen.text and len(Web.asked) == asked, (asked_since(asked), screen))

    # Deleting: /message and /extra are mocked, and /extra has one answer.
    test = copy(extra_test(), "To delete from")
    of_test = {"test": test, "app": APP}
    extra = next(e["id"] for e in entries(test) if e["path"] == "/extra")
    for endpoint in ["/message", "/extra"]:
        call("mock_response", endpoint=endpoint, action="recorded", **of_test)
    call("mock_response", endpoint="/extra", action="change", set={"text": "Edited extra"}, status=203, **of_test)
    feed()
    asked = len(Web.asked)
    screen = open_app(test=test)
    check("delete_response, before it: the app gets the answer without the server", '"Edited extra" (next)' in screen.text and
          len(Web.asked) == asked, (asked_since(asked), screen))
    refused("delete_response of an unknown answer", call("delete_response", entry="d-00000000", **of_test), "d-00000000", "list_responses")
    first = call("delete_response", entry=extra, **of_test)
    check("delete_response: the question names what is lost", all(w in first.text for w in [extra, "/extra", "opening screen", "203",
          "edited", "last answer"]), first)
    old = re.search(r'code "([0-9a-f]{8})"', first.text)
    call("mock_response", endpoint="/extra", action="change", set={"text": "Edited again"}, **of_test)
    third = call("delete_response", entry=extra, code=old and old[1], **of_test)
    check("delete_response: the code is refused after a change in between", old and old[1] not in third.text and "code" in third.text and
          extra in [e["id"] for e in entries(test)], third)
    ask_first("delete_response", lambda: entries(test), lambda: [e["path"] for e in entries(test)] == ["/message", "/message"],
              entry=extra, **of_test)
    listed = call("list_responses", **of_test)
    check("delete_response: list_responses doesn't have it", extra not in listed.text and "/extra" not in listed.text, listed)
    Web.next_text = "Extra from the server"
    asked = len(Web.asked)
    screen = open_app(test=test)
    check("delete_response: the app asks the server for it again, and only for it", '"Extra from the server" (next)' in screen.text and
          asked_since(asked) == ["/extra"], (asked_since(asked), screen))

    test = copy(feed_test(), "Without answers")
    of_test = {"test": test, "app": APP}
    call("mock_response", endpoint="/message", action="recorded", **of_test)
    for left in [1, 0]:
        id = entries(test)[0]["id"]
        first = call("delete_response", entry=id, **of_test)
        check("delete_response, %d left: the question says whether the test will play" % left,
              ("won't play" in first.text) == (left == 0) and id in first.text, first)
        code = re.search(r'code "([0-9a-f]{8})"', first.text)
        answer = call("delete_response", entry=id, code=code and code[1], **of_test)
        check("delete_response, %d left: it is gone" % left, not answer.failed and len(entries(test)) == left, answer)
    asked = len(Web.asked)
    answer = play(test)
    check("a test whose mocked endpoint has no answers doesn't play, and says so", runs(test)[-1]["status"] == "error" and
          "No recorded data" in answer.text and len(Web.asked) == asked, answer)
    answer = call("mock_response", endpoint="/message", action="real", **of_test)
    play(test)
    check("mock_response: real lets it play again", not answer.failed and runs(test)[-1]["status"] == "passed" and
          len(Web.asked) > asked, (answer, runs(test)[-1]))


def background_part():
    """In this run the app calls /extra in step 1 too, which it didn't while the test was recorded."""
    test = copy(extra_test(), "Background")
    of_test = {"test": test, "app": APP}
    id = add(test, 1, "apiMatchesRecording")
    feed()
    Web.next = "/extra"

    def background():
        return saved(test)["settings"].get("backgroundOverrides", {})

    def listed():
        return next((l for l in call("list_responses", **of_test).text.splitlines() if "/extra" in l), "")

    answer = play(test)
    judge("background, automatic", test, [], [id])
    check("background: the failed check names the extra call", "/extra" in answer.text and "not background (automatic)" in listed(),
          (answer, listed()))
    answer = call("edit_test", settings={"background": {"/extra": True}}, **of_test)
    check("edit_test: /extra is background by choice", not answer.failed and list(background().values()) == [True] and
          "background (chosen)" in listed() and "not background" not in listed(), (answer, background(), listed()))
    play(test)
    judge("background, chosen", test, [id], [])
    answer = call("edit_test", settings={"background": {"/extra": None}}, **of_test)
    check("edit_test: null goes back to the automatic rule", not answer.failed and background() == {} and
          "not background (automatic)" in listed(), (answer, background(), listed()))
    play(test)
    judge("background, automatic again", test, [], [id])
    refused("edit_test with background of an unknown endpoint", call("edit_test", settings={"background": {"/nowhere": True}}, **of_test),
            "/nowhere", "/extra")


def debug():
    """`firebase_debug`, by the arguments that the app was started with."""
    def arguments():
        started = [subprocess.run(["ps", "-ww", "-o", "command=", "-p", str(pid)], capture_output=True, text=True).stdout for pid in app()]
        return [command.split()[1:] for command in started if command]
    on, off = [["-FIRAnalyticsDebugEnabled"]], [["-FIRDebugDisabled"]]
    feed()
    began = opened(call("start_recording", name="Debug", app=APP, simulator=UDID, firebase_debug=True))
    test, started = test_id(began), arguments()
    press("select")
    press("right")
    call("stop_recording")
    check("start_recording with firebase_debug: the app was started with it", started == on and len(saved(test)["steps"]) == 2,
          (started, began))
    again = {"test": test, "app": APP, "simulator": UDID, "from_step": 2}
    for wanted, more in [(off, {}), (on, {"firebase_debug": True})]:
        code = re.search(r'code "([0-9a-f]{8})"', call("start_recording", **again, **more).text)
        answer = opened(call("start_recording", code=code and code[1], **again, **more))
        started, steps = arguments(), recording_now()
        call("stop_recording")
        check("start_recording from step 2 %s firebase_debug: so was the app" % ("with" if more else "without"),
              started == wanted and steps == 0, (started, steps, answer))
    for wanted, more in [(off, {}), (on, {"firebase_debug": True})]:
        call("close_app", app=APP, simulator=UDID)
        begun = begin("run_tests", tests=[test], app=APP, simulator=UDID, **more)
        started = wait_for(arguments, bool, 45)
        answer = played(finish(begun))
        check("run_tests %s firebase_debug: so was the app" % ("with" if more else "without"),
              started == wanted and runs(test)[-1]["status"] == "passed", (started, answer))


def checks():
    """Each kind of check, passing once and failing once."""
    offered = next(t for t in tools if t["name"] == "add_check")["inputSchema"]["properties"]["kind"]["enum"]
    check("add_check offers the kinds that are tried here", set(offered) == KINDS and len(offered) == len(KINDS), set(offered) ^ KINDS)
    good = copy(feed_test(), "Feed, right")
    text = json.loads(bodies(good)[1]["body"])["text"]
    bad = copy(good, "Feed, wrong")
    refused("add_check of an unknown element", call("add_check", test=good, app=APP, step=1, kind="visible", element="Nowhere"),
            "Nowhere", "message", "again")
    refused("add_check that lacks an input", call("add_check", test=good, app=APP, step=1, kind="textIs", element="message"), "text")
    refused("add_check with the mask", call("add_check", test=good, app=APP, step=1, kind="textIs", element="message", text="[masked]"),
            "[masked]")
    refused("add_check to an unknown step", call("add_check", test=good, app=APP, step=9, kind="noApiErrors"), "1 to 2")
    check("add_check: none of these was added", not any(s["checks"] for s in saved(good)["steps"]), saved(good)["steps"])
    right = [add(good, 1, "textIs", element="message", text=text),
             add(good, 1, "textContains", element='"%s"' % text, text=text[1:-1]),  # in quotes, as the lists show it
             add(good, 1, "visible", element="message"),
             add(good, 1, "focusIs", element="again"),
             add(good, 1, "apiCalled", api="/message"),
             add(good, 1, "noApiErrors"),
             add(good, 1, "eventSent", event="message_shown", params={"status": "200"}),
             add(good, 1, "apiMatchesRecording")]
    # In its run the server fails, at another path.
    wrong = [add(bad, 1, "textIs", element="message", text=text),
             add(bad, 1, "textContains", element="message", text="no such text"),
             add(bad, 1, "focusIs", element="play"),
             add(bad, 1, "apiCalled", api="/nowhere"),
             add(bad, 1, "noApiErrors"),
             add(bad, 1, "eventSent", event="message_shown", params={"status": "200"}),
             add(bad, 1, "apiMatchesRecording")]
    Web.text = text
    feed()
    answer = play(good)
    check("run_tests: the feed test passes", "passed" in answer.text and runs(good)[-1]["status"] == "passed", answer, "run_tests")
    judge("feed", good, right, [])
    feed("/broken")
    answer = play(bad)
    check("run_tests: the wrong one fails, with what was expected and found", runs(bad)[-1]["status"] == "failed" and
          "no such text" in answer.text and "Error 500" in answer.text, answer)
    judge("feed, wrong", bad, [], wrong)

    good, broken = copy(player_test(), "Player, right"), copy(broken_test(), "Broken video, checked")
    bad = copy(good, "Player, wrong")
    player()
    of_broken = [add(broken, 0, "playerError", code_number=503), add(broken, 0, "playerNoErrors")]
    # The app shows its error only when the video fails, so it isn't on any recorded screen.
    screen = open_app(test=broken)
    if "(error)" not in screen.text:
        screen = wait_for(lambda: call("get_screen"), lambda a: "(error)" in a.text, 15)
    of_broken.append(add(broken, 0, "visible", element="error"))
    wrong = [add(bad, 2, "visible", element="error"),
             add(bad, 2, "playerStatus", status="paused", within=2),
             add(bad, 2, "playerPosition", seconds=500, within=2),
             add(bad, 2, "playerSkipped", seconds=-10, within=2),
             add(bad, 2, "playerAudio", language="th", within=2),
             add(bad, 2, "playerSubtitles", language="en", within=2),
             add(bad, 2, "playerSubtitleText", text="no such text", within=2),
             add(bad, 2, "playerPicture", number=4000, within=2),
             add(bad, 2, "playerLoads", number=3, within=2),
             add(bad, 2, "playerError", within=2)]
    right = [add(good, 0, "playerLoads", number=1),
             add(good, 0, "playerStatus", status="playing"),
             add(good, 2, "playerSkipped", seconds=10),
             add(good, 6, "playerPosition", seconds=10, compare="atLeast"),
             add(good, 6, "playerAudio", text="English"),
             add(good, 6, "playerSubtitles", text="English", language="en"),
             add(good, 6, "playerSubtitleText", text="English", within=10),
             add(good, 6, "playerPicture", number=360),
             add(good, 6, "playerNoErrors")]
    answer = play(good, bad, broken)
    check("run_tests: three tests one after another", [runs(t)[-1]["status"] for t in [good, bad, broken]] ==
          ["passed", "failed", "failed"] and all(t in answer.text for t in [good, bad, broken]), answer)
    judge("player", good, right, [])
    judge("player, wrong", bad, [], wrong)
    judge("broken video", broken, [of_broken[0], of_broken[2]], [of_broken[1]])
    missing = KINDS - held, KINDS - broke
    check("all 18 kinds passed once and failed once", missing == (set(), set()), "never passed: %s, never failed: %s" % missing)


def story():
    """What QA asks for: a new test by presses, the API of its step answers 500, and the app must say so."""
    Web.text = "All is well"
    feed()
    test = record("Story", "select")
    of_test = {"test": test, "app": APP}
    asked = len(Web.asked)
    answer = call("mock_response", endpoint="/message", action="change", status=500, step=1, **of_test)
    check("story: the answer of step 1 is 500 now", not answer.failed and [bodies(test)[i]["status"] for i in [0, 1]] == [200, 500], answer)
    says_so = {"test": test, "step": 1, "kind": "textIs", "element": "Error 500", "text": "Error 500"}
    refused("add_check for a text of the mocked screen, before the app shows it", call("add_check", app=APP, **says_so),
            "All is well", "open_app with `test`", "press to the step")
    screen, after = open_app(test=test), press("select")
    check("story: the app shows the error once step 1 is pressed", "All is well" in screen.text and "Error 500" not in screen.text and
          "Error 500" in after.text, (screen, after))
    id = add(**says_so)
    answer = play(test)
    check("story: the test passes", runs(test)[-1]["status"] == "passed", answer)
    judge("story", test, [id], [])

    def report(name, *words, **inputs):
        made = call("make_report", app=APP, **inputs)
        path = re.search(r"/\S.*?\.html", made.text)
        page = open(path[0]).read() if path and os.path.exists(path[0]) else ""
        files.extend(path and [path[0]] or [])
        check("report, %s: its file holds the run" % name, not made.failed and all(w in page for w in words), made, "make_report")
    report("passed", "Story", "Error 500")
    call("mock_response", endpoint="/message", action="restore", **of_test)
    answer = play(test)
    check("story: with the recorded answer it fails, and says what was expected and found", runs(test)[-1]["status"] == "failed" and
          'expected "Error 500"' in answer.text and 'found "All is well"' in answer.text, answer)
    judge("story, restored", test, [], [id])
    check("story: none of this asked the server", len(Web.asked) == asked, asked_since(asked))
    report("failed", "Story, failed", "Error 500", "All is well", test=test, runs=[runs(test)[-1]["id"]], title="Story, failed")
    folder = WORK + "/reports"
    os.makedirs(folder)
    report("in a folder", "Story, in a folder", test=test, title="Story, in a folder", folder=folder)
    check("report, in a folder: it is there", [f for f in os.listdir(folder) if f.endswith("Story, in a folder.html")] ==
          [os.path.basename(files[-1])] and os.path.samefile(os.path.dirname(files[-1]), folder), files[-1:], "make_report")
    answer = call("get_run", test=test, run=runs(test)[0]["id"], app=APP)
    check("get_run: an older run by its id", "passed" in answer.text and runs(test)[0]["id"] in answer.text, answer, "get_run")


def recording_now():
    return api("live/screen").get("recordedSteps") if api("live")["status"] == "ready" else None


def again():
    """Recording over steps."""
    test = copy(feed_test(), "Recorded again")
    before = saved(test)
    feed()
    of_test = {"test": test, "app": APP, "simulator": UDID, "from_step": 2}

    def end():
        press("select")
        stopped = call("stop_recording")
        steps = saved(test)["steps"]
        check("record again from step 2: step 1 stays, step 2 is new", not stopped.failed and len(steps) == 2 and
              steps[0]["id"] == before["steps"][0]["id"] and steps[1]["id"] != before["steps"][1]["id"] and
              steps[1]["action"]["press"] == "select", (stopped, steps))
    ask_first("start_recording", lambda: (saved(test), recording_now()), lambda: recording_now() == 0, end, **of_test)

    # On the other screen focus is on `play`, not on `again`.
    player()
    call("edit_test", test=test, app=APP, settings={"focusRecheck": 1})
    play(test)
    before = saved(test)
    code = re.search(r'code "([0-9a-f]{8})"', call("start_recording", **of_test).text)
    answer = opened(call("start_recording", code=code and code[1], **of_test))
    refused("record again when the steps before it can't be played", answer, "step 1", "from_step")
    now = saved(test)
    check("record again: the recording was stopped, and the test is as it was", recording_now() is None and
          {**now, "updatedAt": 0} == {**before, "updatedAt": 0}, (recording_now(), now))
    answer = call("get_run", test=test, app=APP)
    check("record again: so get_run doesn't say that the test was changed", now["updatedAt"] == before["updatedAt"] and
          "changed" not in answer.text, (before["updatedAt"], now["updatedAt"], answer))
    refused("stop_recording when nothing records", call("stop_recording"), "start_recording")


def edit():
    source = feed_test()
    test = copy(source, "To edit")
    of_test = {"test": test, "app": APP}
    listed = call("list_tests", app=APP)
    check("list_tests: every test with its id", all(t["id"] in listed.text and t["name"] in listed.text
          for t in api("tests?bundleId=" + APP)["items"]), listed, "list_tests")
    refused("unknown test", call("get_test", test="No such test", app=APP), "No such test", "list_tests")
    whole, step = call("get_test", **of_test), call("get_test", step=1, **of_test)
    check("get_test: the steps, and what one recorded", "1. select" in whole.text and "2. right" in whole.text and
          all(w in step.text for w in ["(message)", "GET /message", "200", "message_shown", "user_token=[masked]"]), (whole, step), "get_test")

    begun = [begin("add_check", test=test, app=APP, step=1, kind="apiCalled", api=part) for part in ["/mess", "/message"]]
    both = [finish(b) for b in begun]
    checks = saved(test)["steps"][0]["checks"]
    check("add_check: two at the same time are both kept", not any(a.failed for a in both) and
          sorted(c["api"] for c in checks) == ["/mess", "/message"], (both, checks))
    ask_first("remove_check", lambda: saved(test), lambda: [c["id"] for c in saved(test)["steps"][0]["checks"]] == [checks[1]["id"]],
              check=checks[0]["id"], **of_test)

    answer = call("edit_test", name="Edited", settings={"stepTimeout": 12, "waitIgnore": ["/slow"]}, **of_test)
    now = saved(test)
    check("edit_test: the name and the settings", not answer.failed and now["name"] == "Edited" and
          now["settings"]["stepTimeout"] == 12 and now["settings"]["waitIgnore"] == ["/slow"], (answer, now))
    answer = call("edit_test", settings=json.dumps({"stepTimeout": 13}), **of_test)
    check("edit_test: takes `settings` as a string that holds an object", not answer.failed and
          saved(test)["settings"] == {**now["settings"], "stepTimeout": 13}, answer)
    refused("edit_test with the mask", call("edit_test", name="[masked]", **of_test), "[masked]")
    refused("edit_test with a wrong setting", call("edit_test", settings={"speed": 1}, **of_test), "speed", "stepTimeout")
    answer = call("set_video", video="url", url="https://example.com/video/master.m3u8", fail_status=404, fail_loads=2, **of_test)
    check("set_video: a URL that fails twice", not answer.failed and saved(test)["settings"]["player"] ==
          {"video": "url", "url": "https://example.com/video/master.m3u8", "fail": {"status": 404, "loads": 2}}, answer)

    file = WORK + "/edited.scout"
    answer = call("export_test", file=file, **of_test)
    check("export_test: a file, and that it isn't masked", not answer.failed and os.path.getsize(file) > 1000 and
          "not masked" in answer.text, answer)
    refused("export_test over a file", call("export_test", file=file, **of_test), "already exists")
    exported = saved(test)
    ask_first("edit_test", lambda: saved(test), lambda: [s["id"] for s in saved(test)["steps"]] == [exported["steps"][1]["id"]],
              delete_step=1, **of_test)
    refused("import_test of a test that exists", call("import_test", file=file), "copy", "replace")
    answer = call("import_test", file=file, mode="copy")
    made = [t for t in re.findall(r"\bt-[0-9a-f]{8}\b", answer.text) if t != test]
    check("import_test: a copy, with both steps", not answer.failed and made and len(saved(made[-1])["steps"]) == 2 and
          len(saved(test)["steps"]) == 1, answer, "export_test")
    ask_first("import_test", lambda: saved(test), lambda: [s["id"] for s in saved(test)["steps"]] == [s["id"] for s in exported["steps"]],
              file=file, mode="replace")
    ask_first("delete_test", lambda: [t["id"] for t in api("tests?bundleId=" + APP)["items"]], lambda: not exists(test), **of_test)
    answer = call("import_test", file=file)
    check("import_test: a deleted test comes back", not answer.failed and exists(test), answer)


def runs_part():
    """Results, screens and stopping."""
    test = copy(feed_test(), "Screens")
    refused("get_run of a test that wasn't played", call("get_run", test=test, app=APP), "run_tests")
    feed()
    # The first run on a Simulator is what the next ones are compared with.
    for Web.text in ["As before", "Something else", "Something else"]:
        play(test)
    older, newer = runs(test)[-2:]

    def screens(run):
        now = api("tests/%s/%s/runs/%s" % (APP, test, run["id"]))
        return [(p.get("screen") or {}).get("status") for p in places(now)]
    wait_for(lambda: [r["screensPending"] for r in runs(test)], lambda p: not any(p), 30)
    check("get_run: says that the screens differ", "differs" in screens(newer) and "differ" in call("get_run", test=test, app=APP).text,
          screens(newer))
    ask_first("accept_screens", lambda: (screens(newer), screens(older)), lambda: "differs" not in screens(newer) and "match" in screens(newer),
              test=test, run=newer["id"], app=APP)
    before = screens(older)
    answer = call("compare_screens", test=test, run=older["id"], app=APP)
    check("compare_screens: the older run matches the accepted screens too", "differs" in before and not answer.failed and
          "differs" not in screens(older), (before, screens(older), answer), "compare_screens")

    test, broken = player_test(), broken_test()
    player()
    began = call("run_tests", tests=[test, broken], app=APP, simulator=UDID, wait=False)
    now = call("get_run")
    check("run_tests: without waiting", not began.failed and "Playing" in now.text and api("run")["run"], (began, now))
    refused("run_tests while tests play", call("run_tests", tests=[test], app=APP, simulator=UDID), "stop_run")
    refused("make_report while tests play", call("make_report", app=APP), "get_run")
    # Once the first test has a run to stop.
    wait_for(lambda: (api("run")["run"] or {}).get("current"), bool, 60)
    count = len(runs(broken))
    stopped = call("stop_run")
    answer = played(call("get_run", wait=True))
    check("stop_run: the run is stopped, and the next test isn't played", not stopped.failed and "stopped" in answer.text and
          api("run")["run"] is None and runs(test)[-1]["status"] == "stopped" and len(runs(broken)) == count, (stopped, answer), "stop_run")
    refused("stop_run when nothing plays", call("stop_run"), "get_run")

    # Stopped before the first test has a run: one queue of this client, and one that a person starts on the page. Without an
    # open app each builds its remote first.
    numbers = [len(runs(t)) for t in [test, broken]]
    call("close_app", app=APP, simulator=UDID)
    call("run_tests", tests=[test, broken], app=APP, simulator=UDID, wait=False)
    call("stop_run")
    answer = played(call("get_run", wait=True))
    check("get_run: a queue stopped before its first test played nothing", not answer.failed and answer.text.count("not played") == 2 and
          "stopped" in answer.text and [len(runs(t)) for t in [test, broken]] == numbers, (numbers, answer))
    call("close_app", app=APP, simulator=UDID)
    api("run/start", "POST", {"udid": UDID, "bundleId": APP, "testIds": [test]})
    seen = call("get_run")
    api("run/stop", "POST")
    wait_for(lambda: api("run")["run"], lambda r: r is None, 60)
    for name, more in [("", {}), (" of the test", {"test": test, "app": APP})]:
        answer = call("get_run", **more)
        check("get_run%s: so did one that was started on the page" % name, "Playing" in seen.text and not answer.failed and
              "played no test" in answer.text and len(runs(test)) == numbers[0], (seen, answer))


def closed():
    """The client quits while it records, with a SCOUT that it started itself."""
    feed()
    call("close_app", app=APP, simulator=UDID)
    port = free_port()
    mine = "run --no-open --port %d --exit-with-stdin" % port
    first = Client(port)
    first.initialize()
    began = opened(call("start_recording", first, name="Left open", app=APP, simulator=UDID), first)
    test = test_id(began)
    screen = press("select", "right", on=first)
    path = "tests/%s/%s" % (APP, test)
    check("closed while recording: nothing is saved before", "Recording: 2 steps" in screen.text and
          api(path, port=port)["steps"] == [], (began, screen))
    ended = first.close(60)
    left = wait_for(lambda: pids(mine) + pids("xcodebuild", HOME), lambda p: not p, 60)
    check("closed while recording: the command, its SCOUT and the remote end", ended and not left, (ended, left))
    second = Client(port)
    second.initialize()
    listed, whole = call("list_tests", second, app=APP), call("get_test", second, test=test, app=APP)
    steps = api(path, port=port)["steps"]
    check("closed while recording: the next client finds the test with its steps", "Left open" in listed.text and
          [s["action"]["press"] for s in steps] == ["select", "right"] and "1. select" in whole.text and "2. right" in whole.text,
          (listed, whole))
    # press answers once the screen has settled, so both were.
    settled = [api("%s/steps/%s/screen" % (path, s["id"]), port=port).get("settled") for s in steps]
    check("closed while recording: their screens are kept as settled ones", settled == [True, True], settled)
    second.close()
    left = wait_for(lambda: pids(mine), lambda p: not p, 15)
    check("closed while recording: nothing is left of the next one", not left, left)


# MARK: Playing the parts

PARTS = {"start": start, "app": app_part, "logs": logs, "answers": answers_part, "entries": entries_part,
         "background": background_part, "debug": debug, "checks": checks, "story": story, "again": again,
         "edit": edit, "runs": runs_part, "closed": closed}
wanted = sys.argv[7:] or list(PARTS)
if not set(wanted) <= set(PARTS):
    sys.exit("The parts are: " + " ".join(PARTS))
signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
os.makedirs(WORK)
main = Client(PORT)
main.initialize()
tools = main.request("tools/list")["result"]["tools"]
names = [t["name"] for t in tools]
print("%d tools" % len(names))
for part in wanted:
    began = time.time()
    print("-- " + part)
    Web.next = None
    try:
        PARTS[part]()
    except Exception:
        # The next parts don't need what this one left.
        check("%s: played to its end" % part, False, traceback.format_exc())
        try:
            for tool in ["stop_recording", "stop_run"]:
                call(tool)
        except Exception as error:
            print("      the client is gone: %r" % error)
    print("      %.0f s" % (time.time() - began))

try:
    ended = main.close()
except OSError as error:  # it had ended before
    ended = False
check("end: the client ends, and SCOUT goes on", ended and listens(PORT), ended)
broken = [(i + 1, line) for i, client in enumerate(Client.all) for line in client.broken]
check("stdout of all %d clients holds protocol messages only" % len(Client.all), not broken, broken)

# A part of the secret would tell too much as well, and so would base64, which depends on where the secret starts in it.
FORMS = [SECRET[:12]] + [base64.b64encode(b"x" * i + SECRET.encode()).decode()[4 if i else 0:24] for i in range(3)]


def leak(text):
    at = min([text.index(f) for f in FORMS if f in text], default=None)
    return None if at is None else "…" + text[max(0, at - 60):][:120]


leaks = ["%s %s: %s" % (tool, inputs, leak(a.text)) for tool, inputs, a in answers if leak(a.text)]
# Left out are the .scout file, a copy of the test for another SCOUT, and the tests of the SCOUT that `closed` starts: both
# hold the answers as they were, because the app gets them.
written = [os.path.join(folder, f) for folder, _, all in os.walk(WORK) for f in all
           if not f.endswith(".scout") and not folder.startswith(HOME + "/Library/Application Support/SCOUT/tests/")]
written += [f for f in files if os.path.exists(f)] + [os.path.dirname(ROOT) + "/host.log"]
leaks += ["%s: %s" % (f, leak(text)) for f in written for text in [open(f, errors="replace").read()] if leak(text)]
sent = {part for path, header in Web.asked for part in ["-query", "-header"] if SECRET + part in path + (header or "")}
if set(wanted) - {"start"}:
    check("secrets: the app used them", sent == {"-query", "-header"}, sent)
check("secrets: none is in an answer, a log, a HAR file or a report", not leaks, "\n".join(leaks))
if set(wanted) == set(PARTS):
    check("every tool succeeded, and its effect was seen", not set(names) - proved, sorted(set(names) - proved))
else:
    print("skip  every tool succeeded, and its effect was seen: only with all parts")
print("%d checks, %d FAIL" % (count, failures))
sys.exit(1 if failures else 0)
