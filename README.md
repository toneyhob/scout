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

**Firebase Events**
- A timeline of the events the app logs with `logEvent`, with their parameters
- The SDK's automatic events (`session_start`, `user_engagement`, `first_open`) when the app is launched with Firebase DebugView on
- The latest User ID, user properties and default parameters the app set
- A separator wherever the app calls `resetAnalyticsData` (for example on logout)
- Filter by event name, search, and Export JSON

**Simulators**
- Pick a Simulator (tvOS or iOS) and an installed app, or a build from DerivedData, and launch it through SCOUT in one step
- Choose whether to clear the lists on relaunch and whether to turn on Firebase DebugView

## How it works

```
App in Simulator + ScoutProbe.dylib  ──WebSocket──▶  scout-host (127.0.0.1:7420)  ◀──WebSocket/REST──  Web UI
  hooks: URLSession, FIRAnalytics,                    stores rows and events,
         UIViewController                             runs simctl and log stream
```

- **Probe** (`Sources/Probe`): a dylib the Host injects at launch with `DYLD_INSERT_LIBRARIES`. Its hooks only observe: the app gets the same response, byte for byte.
- **Host** (`Sources/Host`): a Hummingbird server that listens on `127.0.0.1` only. It receives data from the probe, pushes it to the web UI and drives `simctl`.
- **Web UI** (`web/`): Svelte 5 and Vite.

## Getting started

Requires macOS on Apple silicon, Xcode with the tvOS and iOS Simulator SDKs, Swift 6 and Node 22 or later.

```bash
scripts/build-probe.sh                            # probes for tvOS and iOS, and scout-host
cd web && npm install && npm run build && cd ..   # web UI → web/dist
.build/debug/scout-host serve --builds /path/to/YourApp/DerivedData
```

Open http://127.0.0.1:7420, pick a Simulator and an app, and press **เปิดแอปผ่าน SCOUT** (launch through SCOUT). Then use the app in Simulator.app as usual. The web UI is in Thai.

`serve` options and more details are in [docs/running.md](docs/running.md) (Thai).

## Using it with your app

- The app must be built for the Simulator (arm64). Real devices are not supported: they don't allow a dylib to be injected this way.
- Requests must go through a URLSession made from `.default` or `.ephemeral` configuration (Alamofire, Moya, Apollo and Kingfisher do). Requests through `URLSession.shared` don't show up.
- The Firebase tab works when the app uses Firebase Analytics. Without it, the tab stays empty.
- Screen names in the separators come from Firebase `screen_view`. If the app doesn't send one, the view controller's class or route name is shown instead.

## Command line tools

```bash
scout-host snapcheck <udid> [--runs 3]   # take repeated screenshots to see if the screen is stable enough to compare
scout-host diff a.png b.png              # compare two images
scout-host stats file.jsonl              # summarise a file recorded with serve --log
```

## Project layout

| Folder | Contents |
|---|---|
| `Sources/Probe` | The dylib injected into the app: network, Firebase and screen hooks |
| `Sources/Host` | `scout-host`: server, stores, `simctl`, Firebase debug log |
| `Sources/Shared` | Message format between the probe and the Host |
| `web/` | Web UI (Svelte 5) |
| `scripts/` | Build the probes; launch an app from the command line |
| `docs/` | How to run, known limits, and the spec |

## Status

Phase 1, the network inspector and Firebase events, is working. The Snapshots tab is not done yet.

## Docs

The docs are in Thai.

- [docs/running.md](docs/running.md): how to run, options and known limits
- [docs/handoff.md](docs/handoff.md): the full spec and plan
- [docs/phase0-results.md](docs/phase0-results.md): results of the early experiments
