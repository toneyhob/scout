# Changelog

All notable changes to SCOUT, newest first.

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
