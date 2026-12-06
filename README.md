<p align="center">
  <img src="web/public/logo.svg" width="96" height="96" alt="SCOUT logo">
</p>

<h1 align="center">SCOUT</h1>

<p align="center">Scenario Capture, Observation &amp; UI Testing<br>
Watch the network requests and Firebase events of a tvOS or iOS Simulator app live, without changing the app's code.</p>

---

SCOUT is a QA tool that runs on your own Mac. Launch an app in the Simulator through SCOUT and follow what it does at `http://127.0.0.1:7420`. No proxy to set up, no certificate to install, no SDK to add to the app.

## What it does

**Network**
- Every request the app makes, live, grouped into API, images, analytics, ads, video and other
- Filter by host, method or status, or search paths and GraphQL operation names
- Headers and bodies (JSON and GraphQL, up to 1 MB per request), with Authorization and Cookie hidden by default
- Copy as cURL, and Export HAR to open in Proxyman or Charles
- Screen separators: each request sits under the screen that made it (the boundary comes from `viewWillAppear`, the name from Firebase `screen_view`)
- Pause, and show errors only
- One toolbar, then up to three columns: hosts, the request list, and the details of the selected request (shown once a request is selected)

**Firebase Events**
- A timeline of the events the app logs with `logEvent`, with their parameters
- The SDK's automatic events (`session_start`, `user_engagement`, `first_open`) when the app is launched with Firebase DebugView on
- The latest User ID, user properties and default parameters the app set
- A separator wherever the app calls `resetAnalyticsData` (for example on logout)
- Filter by event name, search, and Export JSON
- The same layout of up to three columns: event names, the timeline, and the parameters of the selected event (shown once an event is selected)

**UI Tests (recording and replay, tvOS)**
- A "UI Tests" tab (UI Tests) where you create a test with "+ Test ใหม่" (New test), press "● บันทึก" (Record), use the app, and press "■ หยุดบันทึก" (Stop recording)
- Each remote press (up, down, left, right, select, menu, play/pause) becomes a step, labelled from the accessibility tree, with a screenshot taken once focus has been still for 300 ms
- Tests are saved on your Mac as JSON and PNG files; only tvOS is supported for now
- Play one test or all of them with "▶ เล่น" (Play): SCOUT presses each step for you, checks focus before each press, waits for the app to settle and shows each step's result with a screenshot
- Recording also saves the app's API responses with the test. Set a test's "ข้อมูล API" (API data) to "ที่บันทึกไว้" (Recorded) and it plays on those responses, so the screens look the same every run; open "ข้อมูล API" on a test card to see or edit a response
- "ทำสำเนา" (Duplicate) copies a test with its steps, settings and recorded data
- Checks other than focus, export and iOS come in later milestones

**Simulators**
- Pick a Simulator (tvOS or iOS) and an installed app, or a build from DerivedData, and launch it through SCOUT in one step
- Choose whether to clear the lists on relaunch and whether to turn on Firebase DebugView

## How it works

```
App in Simulator + ScoutProbe.dylib  ──WebSocket──▶  scout (127.0.0.1:7420)      ◀──WebSocket/REST──  Web UI
  hooks: URLSession, FIRAnalytics,                    stores rows and events,
         UIViewController                             runs simctl and log stream
```

- **Probe** (`Sources/Probe`): a dylib the Host injects at launch with `DYLD_INSERT_LIBRARIES`. Its hooks only observe: the app gets the same response, byte for byte.
- **Host** (`Sources/Host`): a Hummingbird server that listens on `127.0.0.1` only. It receives data from the probe, pushes it to the web UI and drives `simctl`.
- **Web UI** (`web/`): Svelte 5 and Vite.

## Installation

### Requirements

| Requirement | Check with |
|---|---|
| A Mac with Apple silicon | `uname -m` prints `arm64` |
| Xcode with at least one tvOS or iOS Simulator runtime | `xcrun simctl list runtimes` lists a `tvOS` or `iOS` runtime |
| Node.js 18 or later (for `npx` / `npm`) | `node -v` |

### Install

Run it once without installing anything:

```bash
npx @toneyhob/scout run
```

Or install it globally, then use the `scout` command from any folder:

```bash
npm install -g @toneyhob/scout
scout --version
```

### Update and uninstall

```bash
npm install -g @toneyhob/scout@latest   # update
npm uninstall -g @toneyhob/scout        # uninstall
```

`npx @toneyhob/scout@latest run` always runs the newest version.

## Quick start

1. Start SCOUT:
   ```bash
   scout run
   ```
2. Open http://127.0.0.1:7420.
3. Pick a simulator and an app: an app already installed in the simulator, or a build found in DerivedData.
4. Open "ตัวเลือกการเปิด" (Launch options) and tick "เปิด Firebase DebugView" (Turn on Firebase DebugView) if you also want the SDK's automatic events.
5. Press **เปิดแอปผ่าน SCOUT** (Launch through SCOUT) in the device panel on the left, under the app picker. The status card at the top of the panel shows whether the app is connected. SCOUT boots the simulator if needed, installs the build if you picked one, and launches the app with the probe.
6. Use the app in Simulator.app as usual. Requests and events appear live in the Network and Firebase tabs; the tabs in the top bar show live counts.
7. Stop SCOUT with Ctrl-C.

The web UI is in Thai and has a light and a dark theme: the button at the right of the top bar switches between them (it follows the system setting until you pick one). The button at the left of the top bar folds the device panel to a thin rail. Apps must be launched through SCOUT; an app opened from the Simulator's home screen runs without the probe.

## Commands

| Command | What it does |
|---|---|
| `scout run [options]` | Starts SCOUT (Host and Web UI) at http://127.0.0.1:7420. `scout serve` is the same command |
| `scout snapcheck <udid> [--runs 3] [--out build/snap]` | Takes `runs + 1` screenshots of the current screen and compares each with the first, to see whether the screen is stable enough for snapshot tests |
| `scout diff <a.png> <b.png>` | Compares two screenshots and prints how much differs |
| `scout stats <file.jsonl> [--from ts] [--to ts]` | Summarises network traffic from a log recorded with `scout run --log`, optionally between two Unix timestamps |
| `scout --version` | Prints the version |
| `scout help` | Prints the usage |

### `scout run` options

| Option | Default | Purpose |
|---|---|---|
| `--port <n>` | `7420` | Port for the Web UI, REST and WebSocket. SCOUT listens on 127.0.0.1 only |
| `--builds <dir>` | none (`~/Library/Developer/Xcode/DerivedData` is always searched) | Extra folder to search for simulator `.app` builds. Can be given more than once |
| `--log <file.jsonl>` | off | Records every message from the probe as JSONL, for `scout stats` |
| `--web <dir>` | the installed Web UI | Serve the Web UI from another folder (development) |
| `--probe-dir <dir>` | the installed probes | Folder with `tvos/ScoutProbe.dylib` and `ios/ScoutProbe.dylib` (development) |

Examples:

```bash
scout run --builds ~/work/MyApp/DerivedData                 # also list builds from your project's DerivedData
scout run --port 7421                                       # if 7420 is taken
scout run --log session.jsonl && scout stats session.jsonl  # record a session, then summarise it
xcrun simctl list devices booted                            # find a simulator's udid for snapcheck
```

## Troubleshooting

| Problem | What to do |
|---|---|
| The simulator list is empty | Install a tvOS or iOS Simulator runtime in Xcode (Settings → Components) |
| `scout run` fails because the port is in use | Another SCOUT is running, or use `--port` with another port |
| The app runs but a yellow warning says "แอปยังไม่เชื่อมต่อ" (App not connected yet) | The app was opened outside SCOUT. Press "เปิดแอปใหม่ผ่าน SCOUT" (Relaunch through SCOUT) |
| Some requests are missing | Requests through `URLSession.shared` or a non-URLSession library are not captured (see below) |
| `session_start` / `user_engagement` don't appear | Tick "เปิด Firebase DebugView" before launching the app |
| A local build is not in the app list | It is built for the other platform, or it is outside DerivedData: add its folder with `--builds` |

## Build from source

Requires Swift 6 and Node 22 or later as well.

```bash
scripts/build-probe.sh                            # probes for tvOS and iOS, and the scout CLI (debug)
cd web && npm install && npm run build && cd ..   # web UI → web/dist
.build/debug/scout run --builds /path/to/YourApp/DerivedData
scripts/package.sh                                # release build of the npm package → dist/*.tgz
```

## Using it with your app

- The app must be built for the Simulator (arm64). Real devices are not supported: they don't allow a dylib to be injected this way.
- Requests must go through a URLSession made from `.default` or `.ephemeral` configuration (Alamofire, Moya, Apollo and Kingfisher do). Requests through `URLSession.shared` don't show up.
- The Firebase tab works when the app uses Firebase Analytics. Without it, the tab stays empty.
- Screen names in the separators come from Firebase `screen_view`. If the app doesn't send one, the view controller's class or route name is shown instead.

## Project layout

| Folder | Contents |
|---|---|
| `Sources/Probe` | The dylib injected into the app: network, Firebase and screen hooks |
| `Sources/Host` | The `scout` CLI and Host: server, stores, `simctl`, Firebase debug log |
| `Sources/Shared` | Message format between the probe and the Host |
| `web/` | Web UI (Svelte 5) |
| `scripts/` | Build the probes, build the npm package, launch an app from the command line |
| `docs/` | How to run, known limits, and the spec |

## Status

Phase 1, the network inspector and Firebase events, is working. UI test recording and replay on tvOS work (see [docs/running.md](docs/running.md#ui-tests)); checks other than focus are not done yet. The Snapshots tab is not done yet.

## Docs

- [docs/running.md](docs/running.md): how to run, options and known limits
- [docs/handoff.md](docs/handoff.md): the full spec and plan
- [docs/phase0-results.md](docs/phase0-results.md): results of the early experiments
