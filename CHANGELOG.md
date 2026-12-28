# Changelog

All notable changes to SCOUT, newest first.

## Unreleased

- UI Tests: "Export report" makes one HTML file of a test's run, or of every test in a queue that just ended, to read in any browser without SCOUT. Copies stay in SCOUT's `reports` folder and are never deleted. Bodies, headers and query strings are left out. The screenshots are real, and the values of a Firebase event that a check looks at are shown, so share it with care
- UI Tests: SCOUT keeps a list of what was changed in a test since its recording. The report shows it and marks changes that can hide a failure
- A test exported with changes needs this version or later to import
- UI Tests: a script or an AI on this Mac can open a tvOS app through SCOUT, read its screen as text, press the remote's buttons and record tests, with recorded answers kept on if wanted. The page says when that happens and has a Stop button. The app stays under control until it is stopped, or for 10 minutes without a press
- While an app is open this way, playing and recording its tests start sooner: they use the remote that is already connected
- `scout mcp` lets an AI app such as Claude Code or Codex use SCOUT: open an app, read the screen, press the remote, read requests, events and storage, record, edit and play tests, and make reports. It starts SCOUT if it isn't running. [MCP.md](MCP.md) says how to connect it and lists its 35 tools
- What an AI reads through `scout mcp` goes to its provider. Values whose name contains token, password, secret, session, auth, cookie, otp or api key are shown as `[masked]`; secrets under other names, in running text or on the screen can still show
- `scout mcp` tells an AI to ask you before it deletes a test, a step, a check or a recorded answer, records over steps or over the answers from the app's start, replaces a test by an import, accepts screens, or changes stored values. Other changes, such as edited answers and a test's settings, name and video, happen at once
- UI Tests: an edit of a test's steps, checks, settings or video no longer undoes one made elsewhere, by an AI or in another tab: the page shows the latest version of the test and asks to make the edit again. Recorded answers are not covered: the last save of an answer wins
- Reload a SCOUT page that stayed open during the update. Edits of a test on the old page can be refused
- A script that saves a test with `PUT /api/tests/<app>/<id>` must send the test's current `updatedAt`, or gets 409. It is answered 200 with the new `updatedAt`, for the next save
- `scout run` and `scout mcp` refuse a `--port` that isn't a number from 1 to 65535, instead of using 7420
- UI Tests: the focused element is no longer named after a text behind it, such as a banner under an open menu. Tests recorded with such a name play as they are

## 0.5.0

- UI Tests: export a test to a `.scout` file and import it on another Mac, as a new test, a copy, or in place of the existing one
- UI Tests: check the video player after a step or on the opening screen: playing, position, skip, audio, subtitles, picture quality, stream loads and errors. The report shows what the player did after each press. For apps that play with AVPlayer
- UI Tests: choose the video a test plays (the app's own, a test video that comes with SCOUT, or your own stream) and make the stream fail with an HTTP error, always or for the first loads only. Only HLS streams (`.m3u8`) are replaced, also for most player SDKs that give AVPlayer a URL scheme of their own; an app that reads `asset.url` back then sees SCOUT's address
- Screens settle while a video plays. The part a video covers is left out of screen compare, and a screen that a video fills is not compared
- On tvOS 26 and later, a focused system button no longer keeps every step waiting until its timeout
- xcodebuild's results stay in SCOUT's own folder, those of each simulator's last start only, instead of piling up in the Mac's temporary folder
- `scout run --test-root <dir>` keeps everything SCOUT saves in another folder
- SCOUT refuses requests and WebSocket connections from other web pages open in your browser

## 0.4.2

- Simulator window opens through the active Xcode: DeviceHub on Xcode 27, that Xcode's own Simulator.app on older ones, so no second window of the same device appears

## 0.4.1

- The npm package now includes the license notices of the bundled CodeMirror editor and its dependencies (MIT)
- README status lists screen compare and the Storage tab

## 0.4.0

- Screens are compared to the recording after every run: differences are boxed and explained, moving parts are left out, and a played screen can become the new baseline
- Each played screen (the opening screen and every step) is compared to its baseline for the same device and OS after a run or queue ends; steps with edited recorded data, a renaming text check, or a copied or missing frame are skipped
- Frames that did not settle are masked, and differences are a warning, never a failure
- Differing spots are boxed on the image, and on tvOS named by the element they cover
- The recording's settled frame is the first baseline; without one, the first settled run becomes it. "Use this as the baseline" and "Accept all differing" update baselines
- Advanced settings "max changed %" (0.1) and "min spot %" (0.002) tune the comparison
- Storage tab: see the app's UserDefaults (its own file, other files and App Group suites), edit strings, numbers, booleans, dates and JSON-encoded values (JSON in a foldable in-place editor), delete keys, then save and relaunch

## 0.3.0

- UI Tests wait for the screen to settle before each screenshot: the app reports pending timers, animations and loads, and two matching frames confirm it. A step that never settles gets a "not settled" warning instead of a wrong screenshot
- The opening screen is captured like a step: it has its own screenshot and checks, played before step 1
- API calls are split by step, and each step can be compared with the recording ("APIs match the recording"); endpoints the app calls on its own are grouped as background
- Add check picks the check type from a list and lists the elements on the step's screen
- Recorded API data can be switched between recorded and real responses for each endpoint
- When a press comes before a screen settles, the step keeps the elements of the screen on show

## 0.2.2

- The npm page links to this GitHub repository (source, docs and issues)
- Published from GitHub Actions with npm provenance

## 0.2.1

- The package now includes the SIL Open Font License for the bundled fonts (IBM Plex Sans Thai and JetBrains Mono), in `licenses/`

## 0.2.0

- UI Tests on tvOS: record remote presses, replay them with checks (text, visibility, focus, API calls, API errors, Firebase events), re-record from any step, and see each run's report with screenshots
- Recorded API data: a test can play on the responses captured while recording, and each response can be edited
- The web UI switches between English and Thai (English by default)
- `scout run` opens the web UI in your browser (`--no-open` to skip)
- MIT license

## 0.1.0

- First release: live network inspector and Firebase events for tvOS and iOS Simulator apps
