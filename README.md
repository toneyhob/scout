<p align="center">
  <img src="assets/hero.png" width="880" alt="SCOUT: see what your Simulator app is really doing. Live network requests, Firebase events and UI tests for tvOS and iOS, with no SDK, no proxy and no code changes. The web UI shows a request list with a JSON response in dark theme, and Firebase events in light theme.">
</p>

<p align="center"><strong>SCOUT</strong>: Scenario Capture, Observation &amp; UI Testing</p>

<p align="center">
  <a href="https://www.npmjs.com/package/@toneyhob/scout"><img src="https://img.shields.io/npm/v/@toneyhob/scout?label=npm&color=cb3837&logo=npm" alt="npm version"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/platform-iOS%2017%2B%20%7C%20tvOS%2017%2B%20Simulator-0a84ff?logo=apple" alt="Platform: iOS 17+ and tvOS 17+ Simulator">
  <img src="https://img.shields.io/badge/runs%20on-macOS%2014%2B%20%C2%B7%20Apple%20silicon-555?logo=apple" alt="Runs on macOS 14+ with Apple silicon">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/web%20UI-EN%20%7C%20TH-2ea44f" alt="Web UI in English and Thai">
</p>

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
- A "UI Tests" tab where you create a test with "+ New test", press "● Record", use the app, and press "■ Stop recording"
- Each remote press (up, down, left, right, select, menu, play/pause) becomes a step, labelled from the accessibility tree, with a screenshot taken once focus has been still for 300 ms
- Tests are saved on your Mac as JSON and PNG files; only tvOS is supported for now
- Play one test or all of them with "▶ Play": SCOUT presses each step for you, checks focus before each press, waits for the app to settle and shows each step's result with a screenshot
- Recording also saves the app's API responses with the test. Set a test's "API data" to "Recorded" and it plays on those responses, so the screens look the same every run; open "API data" on a test card to see or edit a response
- "Duplicate" copies a test with its steps, settings and recorded data
- "Export" in a test's menu saves it as a `.scout` file with its steps, checks, recorded data and baselines, without run history; "Import" (or dropping the file on the tab) shows what is in it before adding it. If you already have that test, "Keep both" adds it as a copy and "Replace" puts it in place of yours, keeping your run history; Replace can't be undone. The file holds real screenshots and responses, so share it with care
- "Export report" beside a test's run history, or in the test list after a queue ended, makes one HTML file of the chosen run or of the whole queue: results, each step's screenshot and checks, and what was set up and changed in the test. Changes that can hide a failure, such as a removed check, are marked. It opens in any browser without SCOUT. A copy stays in `~/Library/Application Support/SCOUT/reports`, which SCOUT never deletes. Request and response bodies, headers and query strings are left out. The screenshots are real, and the values of a Firebase event that a check looks at are shown, so share it with care
- Screen compare: after a run or queue ends, each played screen is compared to its baseline for the same device and OS. Differing spots are boxed on the image (and named by element on tvOS), moving parts are masked, and a difference is a warning, never a failure. The recording's settled frame is the first baseline, otherwise the first settled run becomes it; "Use this as the baseline" and "Accept all differing" update baselines, and "max changed %" and "min spot %" in Advanced settings tune the comparison. The part a video covers is left out, and a screen that a video fills is not compared at all ("Video fills the screen")
- Player checks: for an app that plays with AVPlayer, check after any step, or on the opening screen, that the video plays, is paused or has ended, where it is, how far a press skipped, the audio, the subtitles and their text, the picture quality, how often the stream was loaded, and that it failed with a given error or had none. A check can wait up to a time you set. The report shows what the player did after each press
- "Video" on a test chooses what the app plays when SCOUT opens it for that test: the app's own video, a short test video that comes with SCOUT, or a stream of yours. "Make the stream fail" answers every load, or only the first ones, with an HTTP error, to see what the app does then
- When a script or an AI on your Mac controls the app through SCOUT, the page says so and has a "Stop" button
- iOS comes in a later milestone

**Storage**
- The Storage tab shows, edits and deletes an app's UserDefaults, then saves and relaunches the app

**With an AI**
- `scout mcp` lets Claude Code, Codex and other AI apps do all of this for you, from a request in your own words: see [Use SCOUT with an AI](#use-scout-with-an-ai)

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
2. SCOUT opens http://127.0.0.1:7420 in your default browser (open it yourself if you ran it with `--no-open`).
3. Pick a simulator and an app: an app already installed in the simulator, or a build found in DerivedData.
4. Open "Launch options" and tick "Enable Firebase DebugView" if you also want the SDK's automatic events.
5. Press **Open with SCOUT** in the device panel on the left, under the app picker. The status card at the top of the panel shows whether the app is connected. SCOUT boots the simulator if needed, installs the build if you picked one, and launches the app with the probe.
6. Use the app in Simulator.app as usual. Requests and events appear live in the Network and Firebase tabs; the tabs in the top bar show live counts.
7. Stop SCOUT with Ctrl-C.

The web UI is in English or Thai: the "EN" / "TH" button at the right of the top bar switches the language (English by default, remembered in the browser). It also has a light and a dark theme: the button next to it switches between them (it follows the system setting until you pick one). The button at the left of the top bar folds the device panel to a thin rail. Apps must be launched through SCOUT; an app opened from the Simulator's home screen runs without the probe.

## Use SCOUT with an AI

An AI app on your Mac, such as Claude Code or Codex, can use SCOUT for you. Ask in your own words, for example "Play all tests of com.example.app and tell me what failed". It can read the screen, press the remote, read requests, events and storage, record, edit and play tests, and make a report of the results. Needs SCOUT 0.6.0 or later. Connect it once:

```bash
claude mcp add scout -- scout mcp
codex mcp add scout -- scout mcp
```

- Everything the AI reads goes to the company that provides it, screenshots too. Use test accounts
- In requests, recorded answers, events and storage, values whose name contains token, password, secret, session, auth, cookie, otp or api key are shown to it as `[masked]`. Some secrets can still show: those under other names (such as `pwd` or `jwt`), in the path of a URL, in running text or on the screen
- It is told to ask you before it deletes a test, a step, a check or a recorded answer, records over steps or over the answers from the app's start, replaces a test by an import, accepts screens, or changes stored values. Other changes happen at once: edited answers (also ones you edited), a test's settings, name and video, and a cleared log

[MCP.md](MCP.md) has the setup for other apps, example requests, all tools and the limits.

## Commands

| Command | What it does |
|---|---|
| `scout run [options]` | Starts SCOUT (Host and Web UI) at http://127.0.0.1:7420 and opens it in the default browser. `scout serve` is the same command |
| `scout mcp [--port 7420]` | Lets an AI app use SCOUT. The AI app runs it, you don't have to: see [Use SCOUT with an AI](#use-scout-with-an-ai) |
| `scout snapcheck <udid> [--runs 3] [--out build/snap]` | Takes `runs + 1` screenshots of the current screen and compares each with the first, to see whether the screen is stable enough for snapshot tests |
| `scout diff <a.png> <b.png>` | Compares two screenshots and prints how much differs |
| `scout stats <file.jsonl> [--from ts] [--to ts]` | Summarises network traffic from a log recorded with `scout run --log`, optionally between two Unix timestamps |
| `scout --version` | Prints the version |
| `scout help` | Prints the usage |

### `scout run` options

| Option | Default | Purpose |
|---|---|---|
| `--port <n>` | `7420` | Port for the Web UI, REST and WebSocket. SCOUT listens on 127.0.0.1 only |
| `--no-open` | opens | Don't open the Web UI in the browser when SCOUT starts |
| `--builds <dir>` | none (`~/Library/Developer/Xcode/DerivedData` is always searched) | Extra folder to search for simulator `.app` builds. Can be given more than once |
| `--test-root <dir>` | `~/Library/Application Support/SCOUT` | Keep the UI tests and everything else SCOUT saves in another folder. Opens no Simulator window either (for scripts) |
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
| The app runs but a yellow warning says "The app is not connected" | The app was opened outside SCOUT. Press "Reopen with SCOUT" |
| Some requests are missing | Requests through `URLSession.shared` or a non-URLSession library are not captured (see below) |
| `session_start` / `user_engagement` don't appear | Tick "Enable Firebase DebugView" before launching the app |
| A local build is not in the app list | It is built for the other platform, or it is outside DerivedData: add its folder with `--builds` |

## Build from source

Requires Swift 6 and Node 22 or later as well.

```bash
scripts/build-probe.sh                            # probes for tvOS and iOS, and the scout CLI (debug)
cd web && npm install && npm run build && cd ..   # web UI → web/dist
scripts/player-sample.sh test                     # plays UI tests of a sample player app, about 20 minutes: on the newest tvOS
                                                  # and on 18.5 if installed, each on a simulator of its own
.build/debug/scout run --builds /path/to/YourApp/DerivedData
scripts/package.sh                                # release build of the npm package → dist/*.tgz
```

Releases are built by GitHub Actions: pushing a tag `vX.Y.Z` that matches `let version` in `Sources/Host/main.swift` runs [`.github/workflows/release.yml`](.github/workflows/release.yml), which builds the package, stages it on npm with provenance and creates the GitHub Release from that version's entry in [CHANGELOG.md](CHANGELOG.md). The new version goes live on npm once it is approved under Staged Packages on npmjs.com.

## Using it with your app

- The app must be built for the Simulator (arm64). Real devices are not supported: they don't allow a dylib to be injected this way.
- Requests must go through a URLSession made from `.default` or `.ephemeral` configuration (Alamofire, Moya, Apollo and Kingfisher do). Requests through `URLSession.shared` don't show up.
- The Firebase tab works when the app uses Firebase Analytics. Without it, the tab stays empty.
- Screen names in the separators come from Firebase `screen_view`. If the app doesn't send one, the view controller's class or route name is shown instead.
- Cookies an app gives `AVURLAsset` (`AVURLAssetHTTPCookiesKey`) are not sent while SCOUT is attached.

Player checks and the choice of video have limits of their own:

- They work in the Simulator only, and only with AVPlayer (AVQueuePlayer, AVPlayerViewController and your own subclasses included). Other players are not seen: a check then says "No AVPlayer found in the app".
- The picture of a DRM-protected video is black in the Simulator. An app that waits for a licence before it plays may not start the video that replaces its own.
- Only HLS streams (`.m3u8`) are replaced or made to fail. Any other video plays as it is.
- Some player SDKs give AVPlayer addresses with a scheme of their own and load the playlists themselves. Their streams are replaced and made to fail too. For "App's video" the SDK must load them through a URLSession that SCOUT sees (above), after it makes its `AVURLAsset`.
- While its video is replaced or made to fail, an app that reads `asset.url` back sees SCOUT's address (127.0.0.1) instead of its own. With "App's video", an address with a scheme of its own stays.
- With "App's video" and a stream that fails at first, SCOUT sends the loads after that on to the app's own stream. An `Authorization` header the app gave the asset is missing from the first request there; AVPlayer asks again with it after a 401 or 403.

## Project layout

| Folder | Contents |
|---|---|
| `Sources/Probe` | The dylib injected into the app: network, Firebase and screen hooks |
| `Sources/Host` | The `scout` CLI and Host: server, stores, `simctl`, Firebase debug log |
| `Sources/Shared` | Message format between the probe and the Host |
| `web/` | Web UI (Svelte 5) |
| `Samples/PlayerSample` | A small tvOS app with an AVPlayer, and the UI tests that prove the player checks on it |
| `scripts/` | Build the probes, build the npm package, launch an app from the command line, run the sample player app |
| `assets/` | Images used by this README |
| `licenses/` | Licenses of the bundled fonts and CodeMirror |

## Status

Phase 1, the network inspector and Firebase events, is working. UI tests on tvOS record, replay with checks, re-record from a step, play on recorded API data, check the video player and compare each screen to its baseline. The Storage tab shows and edits an app's UserDefaults. Tests can be exported to a file and imported on another Mac, and their results saved as an HTML report. An AI app can use all of it through `scout mcp`.

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## License

SCOUT is released under the [MIT License](LICENSE). Copyright (c) 2026 Damrongdech.

The web UI bundles the fonts [IBM Plex Sans Thai](licenses/IBM-Plex-Sans-Thai-OFL.txt) and [JetBrains Mono](licenses/JetBrains-Mono-OFL.txt), which are under the SIL Open Font License 1.1. It also bundles the [CodeMirror](licenses/CodeMirror-MIT.txt) editor and its dependencies, which are under the MIT License.
