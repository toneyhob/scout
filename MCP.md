<!-- Made by `scout mcp --print-docs`. Change the texts in Sources/Host/MCP, not here. -->

# Use SCOUT with an AI

`scout mcp` lets an AI app, such as Claude Code or Codex, use SCOUT for you. You say what you want in your own words, in any language. The AI opens your app in the Simulator, presses the remote, reads requests and events, records and plays tests, and makes reports.

- [Connect it](#connect-it)
- [What you can ask for](#what-you-can-ask-for)
- [What asks you first](#what-asks-you-first)
- [Limits](#limits)
- [Privacy](#privacy)
- [All tools](#all-tools)

## Connect it

First [install SCOUT](https://github.com/toneyhob/scout#installation) 0.6.0 or later, so that the `scout` command works in Terminal. The AI app must run on the same Mac.

Claude Code:

```bash
claude mcp add scout -- scout mcp
```

Codex:

```bash
codex mcp add scout -- scout mcp
```

Many other apps take a JSON setting like this one:

```json
{
  "mcpServers": {
    "scout": {
      "command": "scout",
      "args": ["mcp"]
    }
  }
}
```

If the app can't find `scout`, use the full path that `which scout` prints.

You don't have to start SCOUT yourself. The first time the AI uses a tool, `scout mcp` looks for SCOUT on port 7420 of this Mac. If it runs, it is used and stays open afterwards. If not, `scout mcp` starts it without opening the browser, and ends it when the AI app closes the connection. It then ends for everyone, also while you work on the page or another AI uses it. Steps that are being recorded are saved first. To keep SCOUT open, start it yourself with `scout run`. Open http://127.0.0.1:7420 to watch. While an AI controls the app, the page says so and has a "Stop" button.

For another port, use `scout mcp --port 7421`. If SCOUT doesn't start, the reason is in `~/Library/Logs/SCOUT/mcp.log`.

## What you can ask for

- "Open com.example.app on the Apple TV and tell me what the first screen shows."
- "Go down two rows, open the first title and take a screenshot."
- "Did any request fail in the last five minutes? Show me what the server answered."
- "Did the app send screen_view when the title page opened, and with which values?"
- "Record a test called Open a title: go down once, open the first title. Then check that the title is on the screen."
- "In that test, make the home request answer 500 and check that the error text shows."
- "Play the test with a video that fails with 403. What does the app show?"
- "Play all tests of com.example.app and make a report on my Desktop. Tell me what failed and why."
- "Save the test Open a title as a file on my Desktop, for a colleague."

## What asks you first

The AI is told to ask you before it:

- deletes a test, a step, a check or a recorded answer
- records over steps of a test, or over the answers that the app got while it opened
- replaces a test by one from a file
- accepts screens as the new baseline
- changes or deletes stored values

The tools for this are marked **Asks first** below. For the changes above, the first call changes nothing. It answers what would be lost or changed, and a code for the AI to use once you agree. The code works once, for 10 minutes, and only for that change.

This is a reminder for the AI, not a lock. An AI app that is set to allow everything can use the code without asking you.

Everything else happens at once, without a code:

- Editing a recorded answer, or putting the recorded one back. This also replaces an edit that you made yourself, and SCOUT doesn't keep that edit. The recorded answer stays, unless the answer was first edited in SCOUT 0.5.0 or older, which didn't keep it.
- Changing the settings, the name or the video of a test.
- Clearing the list of requests or events.
- Ending a recording or a run, also one that you started yourself (`stop_recording`, `stop_run`).

SCOUT keeps a list of the changes to a test, and the report marks those that can hide a failure.

## Limits

- **Simulator only.** SCOUT doesn't work with real devices. It sees requests and events only of apps that were opened through it.
- **tvOS for screens and tests.** Reading the screen, pressing the remote, recording and playing work on tvOS. On iOS the AI can open and close an app, and use its requests, events and storage. It can't tap.
- **One press at a time.** SCOUT presses one key of the remote, then waits until the screen is still, for up to about 10 seconds. A long way through an app takes a while. The AI can't type text or swipe.
- **Long work goes on in the background.** Opening an app, recording and playing can take longer than one answer. The AI then says that it is still working and asks again. The first time on tvOS, SCOUT builds its remote, which can take minutes.
- **Long texts are cut** at about 20 KB. The AI can ask for one part of a JSON body.
- **DRM video is black** in the Simulator, so also in screenshots.
- **Two changes at once.** You and an AI can both edit the steps, checks, settings and video of a test. If the AI changed a test that is open on the page, your next edit there isn't saved: the page shows the latest version and asks you to make the edit again. If you changed the test while the AI was editing it, the AI's change is made on your version, and what needed your yes is asked again. A list that the AI sets, such as `waitIgnore`, replaces the whole list, also what you just added to it.
- **Recorded answers are not protected like that.** The last save of an answer wins. If an AI may have changed one, open it again on the page before you change it.
- **Only on the page:** pictures of recorded steps, played steps and baselines, and the marks of what changed in them. A report also holds the pictures of played steps, with the marks.

## Privacy

**Everything the AI reads goes to the company that provides it**: texts on the screen, screenshots, requests, events, stored values and results. Use test accounts, not real ones.

SCOUT hides secrets in the requests, recorded answers, events and stored values that the AI reads. It goes by the name: a header, URL parameter, JSON field, event parameter or storage key is shown as `[masked]` when its name contains one of these, in any case and also with dashes or underscores in it: token, password, secret, session, auth, cookie, api key, otp. This can't be turned off. It also hides some harmless values, such as `author`.

These can still show:

- secrets under other names, such as `pwd`, `pin`, `jwt` or `sid`
- parts of the path of a URL
- secrets written as base64
- attributes in HTML
- secrets in running text
- everything that is on the screen, as text and in screenshots

Files can hold more than the AI reads. Look at what is inside before you share one:

- **HAR file** (`export_har`): secrets are hidden by the same rule, so the same ones can still show. A HAR file saved from SCOUT's page hides only the headers `Authorization`, `Cookie`, `Proxy-Authorization`, `Set-Cookie`, `X-Access-Token`, `X-Api-Key` and `X-Auth-Token`, and nothing at all after "Show tokens" was pressed there.
- **Test file** (`export_test`): it is not masked this way. It holds real screenshots, texts, events and recorded answers. In recorded answers SCOUT takes out the values of JSON fields and URL parameters that are named exactly `access_token`, `id_token`, `otp`, `password` or `refresh_token`, also in the variables of a GraphQL request, and it leaves out the headers `Authorization`, `Cookie`, `Proxy-Authorization` and `Set-Cookie`. Other names stay in the file, such as the field `accessToken` and the headers `X-Access-Token`, `X-Api-Key` and `X-Auth-Token`. Nothing else is cleaned: event parameters, the address of the test's own video, and answers that aren't JSON stay as they are. This cleaning happens only while SCOUT records: what you or an AI type into an edited answer stays in the file as it is.
- **Edited answers in a test file:** the file keeps the recorded answer behind each edit. If you edit an answer to remove private data, that data is still in the file.
- **Report** (`make_report`): it holds real screenshots, the hosts and paths of requests, error texts, the names of Firebase events, what checks expected and found, and the values of Firebase events that a check looks at. It has no query strings, headers or bodies of requests.

## All tools

There are 35 tools. You don't have to know them: the AI picks them. The descriptions are the ones it reads.

### Simulators and the app

#### `list_simulators`: List Simulators

*Only reads.* Lists the tvOS and iOS Simulators on this Mac, running ones first, with their udids. Start here, then call list_apps.

No inputs.

#### `list_apps`: List apps

*Only reads.* Lists the apps installed on a Simulator, then the builds for it found on this Mac, newest first. Use it to get the bundle id, or the path of a build, that open_app needs.

Inputs:

- `simulator`: A Simulator's udid or name. Can be left out while only one is running.

#### `open_app`: Open an app

Opens an app through SCOUT, or opens it again from its start, so that its screen, requests and events can be read. Answers its first screen and the address of SCOUT's page; then call press or get_screen. On iOS only requests, events and storage are available.

Inputs:

- `app` (required): The app's bundle id, from list_apps.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.
- `build`: Full path of a build from list_apps, which is installed first.
- `test`: Id or exact name of a test of this app: opens it with the test's mocked answers and video. tvOS only.
- `firebase_debug`: Also log Firebase's automatic events, such as session_start.

#### `close_app`: Close an app

Closes an app and SCOUT's remote for it; without inputs, the one that open_app opened. open_app opens it again.

Inputs:

- `app`: Its bundle id. Can be left out for the app that is open in SCOUT.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.

#### `get_screen`: Read the screen

*Only reads.* Answers what the open tvOS app shows, as text: one line an element in reading order, its text in quotes, `> ` before the focused one, its kind in [ ], its identifier in ( ), then the player. Also waits for an app that open_app is still opening.

No inputs.

#### `screenshot`: Take a screenshot

*Only reads.* Answers an image of the open tvOS app. Use it for what text can't tell, such as layout and pictures; get_screen is quicker for everything else.

No inputs.

#### `press`: Press the remote

Presses keys of the Apple TV remote in the app that open_app opened, waits for the screen after each, and answers the last screen. It stops early when the screen doesn't settle, the app is gone or focus isn't where `if_focus` expects, and says after how many presses.

Inputs:

- `steps` (required; a list, each with): The keys in order, at most 50 presses in all.
  - `key` (required; one of `up`, `down`, `left`, `right`, `select`, `menu`, `playPause`): The key of the Apple TV remote. menu goes back.
  - `times`: How many times, 1 if left out.
  - `if_focus`: Text or identifier that the focused element must contain, in any case, before the first of these presses. Otherwise nothing more is pressed.

### Requests, events and storage

#### `list_requests`: List network requests

*Only reads.* Lists the network requests of apps opened through SCOUT, newest first, with ids. Use it to see what a screen loaded or what failed, then get_request for one request's headers and bodies.

Inputs:

- `app`: Only this bundle id.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.
- `text`: Only those with this in the URL, the GraphQL operation or the error.
- `category` (one of `api`, `image`, `analytics`, `ads`, `media`, `other`): Only this kind.
- `status`: A code such as 404, or 4xx, 5xx, or error for everything that failed.
- `since_seconds`: Only those of the last so many seconds.
- `before`: Only those older than this id, to go on from an earlier answer.
- `limit`: At most this many, 1 to 100; 30 if left out.

#### `get_request`: Read a network request

*Only reads.* Answers one request of list_requests with its headers and bodies. Secrets are shown as [masked]. A long body is cut; `path` reads one part of it.

Inputs:

- `id` (required): The id from list_requests.
- `part` (one of `request`, `response`, `both`): Both if left out.
- `path`: One part of the JSON body, like data.items[0].title: of the response, or of the request with part request.

#### `export_har`: Export requests as HAR

Writes the requests that match to a new HAR file, secrets masked, for a person to open in other tools. Takes the filters of list_requests, but all that match, not a page of them.

Inputs:

- `file` (required): Full path of the file to make. An existing file is never replaced.
- `app`: Only this bundle id.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.
- `text`: Only those with this in the URL, the GraphQL operation or the error.
- `category` (one of `api`, `image`, `analytics`, `ads`, `media`, `other`): Only this kind.
- `status`: A code such as 404, or 4xx, 5xx, or error for everything that failed.
- `since_seconds`: Only those of the last so many seconds.

#### `list_events`: List Firebase events

*Only reads.* Lists the Firebase Analytics events of apps opened through SCOUT, newest first, with their parameters. Use it to see whether the app logged what it should; open_app with firebase_debug also shows Firebase's automatic events.

Inputs:

- `app`: Only this bundle id.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.
- `text`: Only those with this in the name or the parameters.
- `since_seconds`: Only those of the last so many seconds.
- `before`: Only those older than this id, to go on from an earlier answer.
- `limit`: At most this many, 1 to 100; 30 if left out.

#### `clear_log`: Clear a log

Empties SCOUT's list of requests or of Firebase events for a Simulator, so that the next list_requests or list_events shows only what happens from now on.

Inputs:

- `which` (required; one of `network`, `firebase`): Which list.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.

#### `read_storage`: Read stored values

*Only reads.* Answers what an app stores in UserDefaults: each key with its type and value, and the names of its other preferences files. Secrets are shown as [masked]. Long values are cut; `key` reads one whole.

Inputs:

- `app` (required): The app's bundle id.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.
- `file`: A preferences file, as read_storage names it. The app's own if left out.
- `key`: Only this key.

#### `write_storage`: Change stored values

**Asks first.** Changes or deletes keys that an app already stores in UserDefaults, and closes the app if it runs. The first call changes nothing: it answers what would change and a code to use once a person agrees. Then open_app.

Inputs:

- `app` (required): The app's bundle id.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.
- `file`: A preferences file, as read_storage names it. The app's own if left out.
- `set`: New values by key, as text: "true", "7", an ISO 8601 date, or JSON for a list or dictionary. A key keeps its type.
- `delete`: Keys to delete.
- `code`: The code of the first call, once the person agreed.

### Tests

#### `list_tests`: List tests

*Only reads.* Lists the UI tests of an app with their ids, steps and last result; without `app`, those of the apps that are open in SCOUT or installed on running Simulators. Then get_test shows one, and start_recording makes a new one.

Inputs:

- `app`: Only this app's tests, by its bundle id.

#### `get_test`: Read a test

*Only reads.* Answers a test's steps, each with its key, the element that had focus and its checks with their ids, then its settings. With `step`, answers what that step recorded: texts, requests, events and player. Read it before add_check.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `step`: Show this step, from 1; 0 is the opening screen.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `start_recording`: Record a test

**Asks first.** Starts recording a new test (`name`), or an existing one again from one of its steps (`test` and `from_step`), and opens the app from its start. Then each press becomes a step, until stop_recording. Recording over steps first answers what would be lost and a code to use once a person agrees. tvOS only.

Inputs:

- `name`: The name of a new test.
- `test`: Instead of `name`: id or exact name of the test to record again.
- `from_step`: With `test`: SCOUT plays the steps before this one, then records in place of it and all after it. 1 records all again.
- `app`: The app's bundle id. Can be left out for the app that is open in SCOUT, or when `test` is found without it.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.
- `keep_mocks`: With `test`: its mocked answers stay and are used while recording. Otherwise they are recorded afresh.
- `firebase_debug`: Also log Firebase's automatic events, such as session_start.
- `code`: The code of the first call, once the person agreed.

#### `stop_recording`: Stop recording

Ends the recording that start_recording began, saves it, and answers the test's steps. Then add_check says what each step must show.

No inputs.

#### `edit_test`: Edit a test

**Asks first.** Renames a test, changes its settings or deletes one step; what isn't given stays. Deleting a step first answers what would be lost and a code to use once a person agrees. For checks use add_check and remove_check, for the video set_video.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `name`: A new name.
- `delete_step`: Delete this step, from 1. Those after it move up.
- `settings` (an object with): Only the settings to change.
  - `stepTimeout`: seconds a step may take to settle, 1–120
  - `quiet`: seconds of stillness that count as settled, 0.1–5
  - `stableFor`: seconds the screen must stay unchanged, 0.1–2
  - `idleHorizon`: app timers due within these seconds are waited for, 0.5–5
  - `selectGap`: seconds before select is pressed, 0–5
  - `launchTimeout`: seconds the app may take to open, 5–300
  - `focusRecheck`: seconds to wait for focus to reach the recorded element, 1–120
  - `screenMaxDiffPercent`: percent of a screen that may differ, 0–100
  - `screenMinSpotPercent`: percent of a screen that one changed spot needs to fail it, 0–100
  - `waitIgnore`: parts of URLs that are not waited for; replaces the whole list
  - `dataExcludeHosts`: hosts that are never recorded or mocked; replaces the whole list
  - `volatileParams`: query parameters left out when requests are matched; replaces the whole list
  - `background`: an object like {"/home": true} of endpoints, named as for mock_response; those not in it stay. Checks of the kind apiMatchesRecording leave out an endpoint that is true and look at one that is false; null goes back to SCOUT's automatic rule
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.
- `code`: The code of the first call, once the person agreed.

#### `add_check`: Add a check

Adds a check to a step of a test: what must be true after its key was pressed. Answers the check in words and whether it holds on the recorded screen. get_test with `step` shows what the step recorded; remove_check takes a check away.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `step` (required): The step, from 1; 0 is the opening screen.
- `kind` (required; one of `textIs`, `textContains`, `visible`, `focusIs`, `apiCalled`, `noApiErrors`, `eventSent`, `apiMatchesRecording`, `playerStatus`, `playerPosition`, `playerSkipped`, `playerAudio`, `playerSubtitles`, `playerSubtitleText`, `playerPicture`, `playerLoads`, `playerError`, `playerNoErrors`): textIs, textContains: the text of `element` is or contains `text`. visible, focusIs: `element`. apiCalled: `api`. noApiErrors, apiMatchesRecording. eventSent: `event`, `params`. playerStatus: `status`. playerPosition: `seconds`, `compare` at or atLeast. playerSkipped: `seconds`, negative for back. playerAudio: `text` or `language`. playerSubtitles: `text`, `language` or `off`. playerSubtitleText: `text`. playerPicture: `number` of lines, `compare` atLeast or atMost. playerLoads: `number`, `compare` exactly, atLeast or atMost. playerError: `code_number`. playerNoErrors.
- `text`: The text to expect; for audio and subtitles, the name of the track.
- `element`: Identifier or whole text of an element on the step's recorded screen or, if it isn't there, on the screen now.
- `api`: Part of a request's path, or a GraphQL operation.
- `event`: The name of a Firebase event that the step recorded.
- `params`: Parameters the event must have; others are not compared.
- `status` (one of `playing`, `paused`, `ended`): The player's status.
- `seconds`: A position, or how far was skipped.
- `tolerance`: How many seconds `seconds` may be off, 2 if left out.
- `number`: Lines of the picture, or times the stream loads.
- `compare` (one of `at`, `atLeast`, `atMost`, `exactly`): Left out: at for a position, atLeast for the picture, exactly for loads.
- `language`: The language of the audio or subtitles, like en.
- `off`: true: no subtitles.
- `code_number`: The player's error code or HTTP status. Any error if left out.
- `within`: Player kinds: seconds from the press that it may take, 1 to 600.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `remove_check`: Remove a check

**Asks first.** Removes a check from a test. The first call changes nothing: it answers which check it is and a code to use once a person agrees. get_test shows the ids.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `check` (required): The check's id.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.
- `code`: The code of the first call, once the person agreed.

#### `set_video`: Choose the video

Chooses which video the app plays in a test, and whether loading it fails, to test error screens and retries. What isn't given stays. It counts from the next time the test plays or open_app opens the app with it.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `video` (required; one of `app`, `scout`, `url`): app: the app's own. scout: SCOUT's test video. url: the stream at `url`.
- `url`: With video url: an https address, or http on this Mac.
- `fail_status`: The stream answers with this error: 403, 404, 500 or 503. 0 stops it failing.
- `fail_loads`: Only the first so many loads fail. 0 means every load.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `duplicate_test`: Copy a test

Makes a copy of a test with its checks, settings and recorded answers, and answers the copy's id. Use it to try a change without touching the original.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `name`: The copy's name. SCOUT makes one if left out.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `delete_test`: Delete a test

**Asks first.** Deletes a test with its recordings and runs, for good. The first call changes nothing: it answers what would be lost and a code to use once a person agrees. export_test can keep a copy.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.
- `code`: The code of the first call, once the person agreed.

#### `export_test`: Export a test

Writes a test with its recorded screens and answers to a new .scout file, which import_test or SCOUT's page on another Mac can read. The file is not masked: it can hold secrets and private data.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `file` (required): Full path of the new .scout file. A file that exists is never replaced.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `import_test`: Import a test

**Asks first.** Adds the test in a .scout file and answers what is inside. If the test exists already, `mode` must say whether to add a copy or replace it; replacing first answers what would be lost and a code to use once a person agrees.

Inputs:

- `file` (required): Full path of the .scout file.
- `mode` (one of `copy`, `replace`): What to do when the test exists already.
- `code`: The code of the first call, once the person agreed.

### Mocked answers

#### `list_responses`: List recorded answers

*Only reads.* Lists the API answers a test recorded, by endpoint: whether the endpoint is mocked or uses the real API, and each answer's id, step and status, and whether it was edited. Also whether the endpoint counts as background, which apiMatchesRecording leaves out, by SCOUT's automatic rule or as chosen with edit_test. With `entry`, answers one body. Read it before mock_response.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `endpoint`: Only endpoints with this text in them, such as /home.
- `entry`: Show the body of the answer with this id.
- `path`: With `entry`: only this part of a JSON body, like data.items[0].title.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `mock_response`: Mock an endpoint

Sets what an endpoint answers while a test plays: `recorded` its recorded answers, `change` those with a new status or body, `real` the real API again, `restore` puts the recorded answers in place of edited ones. To change one value of a body, `set` names it by its path, like {"data.items[0].title": "Hello"}. Answers what was changed; then call run_tests, or open_app with `test`, to see it.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `endpoint` (required): An endpoint from list_responses, or a part of its name that no other has.
- `action` (required; one of `recorded`, `change`, `real`, `restore`): recorded and change turn the endpoint's mock on, real turns it off, restore leaves it as it is.
- `status`: With change: the new HTTP status, 100 to 599.
- `set`: With change: an object of new JSON values by path, like {"data.items[0].title": "Hello"}. The rest of the body stays.
- `body`: With change, instead of `set`: the whole new body.
- `step`: With change or restore: only the answers recorded in this step, from 1; 0 is the opening screen. All if left out.
- `entry`: With change or restore, instead of `step`: only the answer with this id, from list_responses.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `delete_response`: Delete a recorded answer

**Asks first.** Deletes one recorded answer of a test, for good. The first call changes nothing: it answers which one it is, what the test then plays with, and a code to use once a person agrees. To use the real API again, mock_response with `real` is enough and keeps the answers.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `entry` (required): The answer's id, from list_responses.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.
- `code`: The code of the first call, once the person agreed.

### Runs and reports

#### `run_tests`: Play tests

Plays UI tests of an app one after another on a tvOS Simulator and answers their results, as get_run does. After 45 seconds it answers how far it is instead, and get_run with `wait` goes on waiting. Report a failing check to the person; don't change the check to make it pass.

Inputs:

- `tests`: Ids or exact names, in the order to play. All of the app if left out.
- `app`: The app's bundle id. Can be left out for the app that is open in SCOUT, or when `tests` are found without it.
- `simulator`: A Simulator's udid or name. Can be left out while only one is running.
- `wait`: false answers as soon as they started. true if left out.
- `firebase_debug`: Also log Firebase's automatic events, such as session_start.

#### `get_run`: Read results

*Only reads.* Answers what is playing; otherwise the results of the tests played last or of one test: each step, failing checks with what was expected and found, and screens that differ from the baseline. Report failures to the person; make_report makes a file of them.

Inputs:

- `test`: The test's id or exact name. Without it: the tests played last.
- `run`: The id of one of the test's last 10 runs. The newest if left out.
- `wait`: true waits up to 45 seconds for tests that are playing to end.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `stop_run`: Stop playing

Stops the tests that are playing: the step under way ends first and the tests after it are not played. Then get_run with `wait` answers what was played.

No inputs.

#### `accept_screens`: Accept screens

**Asks first.** Makes the screens of a run that differ or have no baseline yet the new baseline that later runs are compared with. Use it only when the person says that the new look is right. The first call changes nothing: it answers which screens and a code to use once the person agrees.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `run`: The id of one of the test's last 10 runs. The newest if left out.
- `step`: Only the screen of this step, from 1; 0 is the opening screen.
- `code`: The code of the first call, once the person agreed.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `compare_screens`: Compare screens again

Compares the screens of a run again with the baselines as they are now, without playing the test, and answers which differ and where. Use it after a baseline changed; a run is compared by itself when it ends. A screen that has no baseline yet can become its first one, also when the run is old.

Inputs:

- `test` (required): The test's id or exact name, from list_tests.
- `run`: The id of one of the test's last 10 runs. The newest if left out.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

#### `make_report`: Make a report

Writes a report of runs for QA, one HTML file with results, screens and API calls, and answers its path to give to the person; `folder` saves it where the person wants it. Without inputs it is about the tests played last with run_tests.

Inputs:

- `runs`: Ids of runs of one app, from get_run. The tests played last if left out.
- `test`: Id or exact name of a test: its `runs`, or its newest run without them.
- `title`: The title. The test's or the app's name if left out.
- `language` (one of `en`, `th`): Of the report. en if left out.
- `folder`: Full path of a folder to also save the report in. SCOUT's own folder only, if left out.
- `app`: The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.

---

More about SCOUT, and what an app needs to work with it: https://github.com/toneyhob/scout#readme
