import UITest

/// `MCP.md`: the tools as `tools/list` gives them, with a text for people around them.
enum MCPDocs {
    static func markdown(_ tools: [MCPTool]) -> String {
        let groups = tools.map(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let list = groups.map { group in
            (["### \(group)"] + tools.filter { $0.group == group }.map(section)).joined(separator: "\n\n")
        }
        return start(count: tools.count) + "\n\n" + list.joined(separator: "\n\n") + "\n\n" + end + "\n"
    }

    private static func section(_ tool: MCPTool) -> String {
        let mark = tool.asksFirst ? "**Asks first.** " : tool.readOnly ? "*Only reads.* " : ""
        let inputs = tool.input.isEmpty ? "No inputs." : "Inputs:\n\n" + tool.input.flatMap { lines($0) }.joined(separator: "\n")
        return "#### `\(tool.name)`: \(tool.title)\n\n\(mark)\(tool.description)\n\n\(inputs)"
    }

    private static func lines(_ field: MCPField, indent: String = "") -> [String] {
        var notes = field.required ? ["required"] : [], inner: [MCPField] = []
        switch field.type {
        case .oneOf(let choices): notes.append("one of " + choices.map { "`\($0)`" }.joined(separator: ", "))
        case .list(let fields): notes.append("a list, each with"); inner = fields
        case .object(let fields): notes.append("an object with"); inner = fields
        default: break
        }
        return ["\(indent)- `\(field.name)`\(notes.isEmpty ? "" : " (\(notes.joined(separator: "; ")))"): \(field.description)"]
            + inner.flatMap { lines($0, indent: indent + "  ") }
    }

    /// `a`, `b` or `c`
    private static func list(_ names: [String], _ last: String = "or") -> String {
        let names = names.map { "`\($0)`" }
        return names.dropLast().joined(separator: ", ") + " \(last) " + names.last!
    }

    /// Names of headers as people know them, in one order.
    private static func headers(_ names: Set<String>) -> [String] { names.sorted().map(\.capitalized) }

    private static let port = ServerOptions.defaultPort

    private static func start(count: Int) -> String {
        """
        <!-- Made by `scout mcp --print-docs`. Change the texts in Sources/Host/MCP, not here. -->

        # Use SCOUT with an AI

        `scout mcp` lets an AI app, such as Claude Code or Codex, use SCOUT for you. You say what you want in your own words, in any \
        language. The AI opens your app in the Simulator, presses the remote, reads requests and events, records and plays tests, and \
        makes reports.

        - [Connect it](#connect-it)
        - [What you can ask for](#what-you-can-ask-for)
        - [What asks you first](#what-asks-you-first)
        - [Limits](#limits)
        - [Privacy](#privacy)
        - [All tools](#all-tools)

        ## Connect it

        First [install SCOUT](https://github.com/toneyhob/scout#installation) 0.6.0 or later, so that the `scout` command works in Terminal. The AI app \
        must run on the same Mac.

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

        You don't have to start SCOUT yourself. The first time the AI uses a tool, `scout mcp` looks for SCOUT on port \(port) of this Mac. If \
        it runs, it is used and stays open afterwards. If not, `scout mcp` starts it without opening the browser, and ends it when the AI app \
        closes the connection. It then ends for everyone, also while you work on the page or another AI uses it. Steps that are being \
        recorded are saved first. To keep SCOUT open, start it yourself with `scout run`. Open http://127.0.0.1:\(port) to watch. While an AI controls the app, the page says so and has a "Stop" button.

        For another port, use `scout mcp --port \(port + 1)`. If SCOUT doesn't start, the reason is in `~/Library/Logs/SCOUT/mcp.log`.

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

        The tools for this are marked **Asks first** below. For the changes above, the first call changes nothing. It answers what would be lost or \
        changed, and a code for the AI to use once you agree. The code works once, for \(Confirmations.minutes) minutes, and only for that change.

        This is a reminder for the AI, not a lock. An AI app that is set to allow everything can use the code without asking you.

        Everything else happens at once, without a code:

        - Editing a recorded answer, or putting the recorded one back. This also replaces an edit that you made yourself, and SCOUT doesn't \
        keep that edit. The recorded answer stays, unless the answer was first edited in SCOUT 0.5.0 or older, which didn't keep it.
        - Changing the settings, the name or the video of a test.
        - Clearing the list of requests or events.
        - Ending a recording or a run, also one that you started yourself (`stop_recording`, `stop_run`).

        SCOUT keeps a list of the changes to a test, and the report marks those that can hide a failure.

        ## Limits

        - **Simulator only.** SCOUT doesn't work with real devices. It sees requests and events only of apps that were opened \
        through it.
        - **tvOS for screens and tests.** Reading the screen, pressing the remote, recording and playing work on tvOS. On iOS the AI can open \
        and close an app, and use its requests, events and storage. It can't tap.
        - **One press at a time.** SCOUT presses one key of the remote, then waits until the screen is still, for up to about 10 seconds. A \
        long way through an app takes a while. The AI can't type text or swipe.
        - **Long work goes on in the background.** Opening an app, recording and playing can take longer than one answer. The AI then says \
        that it is still working and asks again. The first time on tvOS, SCOUT builds its remote, which can take minutes.
        - **Long texts are cut** at about \(textLimit / 1000) KB. The AI can ask for one part of a JSON body.
        - **DRM video is black** in the Simulator, so also in screenshots.
        - **Two changes at once.** You and an AI can both edit the steps, checks, settings and video of a test. If the AI changed a test \
        that is open on the page, your next edit there isn't saved: the page shows the latest version and asks you to make the edit again. \
        If you changed the test while the AI was editing it, the AI's change is made on your version, and what needed your yes is asked \
        again. A list that the AI sets, such as `waitIgnore`, replaces the whole list, also what you just added to it.
        - **Recorded answers are not protected like that.** The last save of an answer wins. If an AI may have changed one, open it again \
        on the page before you change it.
        - **Only on the page:** pictures of recorded steps, played steps and baselines, and the marks of what changed in them. A report also \
        holds the pictures of played steps, with the marks.

        ## Privacy

        **Everything the AI reads goes to the company that provides it**: texts on the screen, screenshots, requests, events, stored values \
        and results. Use test accounts, not real ones.

        SCOUT hides secrets in the requests, recorded answers, events and stored values that the AI reads. It goes by the name: a header, URL \
        parameter, JSON field, event parameter or storage key is shown as `\(Masking.mark)` when its name contains one of these, in any case \
        and also with dashes or underscores in it: \(Masking.secretWords.joined(separator: ", ")). This can't be turned off. It also hides \
        some harmless values, such \
        as `author`.

        These can still show:

        - secrets under other names, such as `pwd`, `pin`, `jwt` or `sid`
        - parts of the path of a URL
        - secrets written as base64
        - attributes in HTML
        - secrets in running text
        - everything that is on the screen, as text and in screenshots

        Files can hold more than the AI reads. Look at what is inside before you share one:

        - **HAR file** (`export_har`): secrets are hidden by the same rule, so the same ones can still show. A HAR file saved from \
        SCOUT's page hides only the headers \(list(headers(Masking.sensitive), "and")), and nothing \
        at all after "Show tokens" was pressed there.
        - **Test file** (`export_test`): it is not masked this way. It holds real screenshots, texts, events and recorded answers. In \
        recorded answers SCOUT takes out the values of JSON fields and URL parameters that are named exactly \
        \(list(DataRules.secretNames.sorted())), also in the variables of a GraphQL request, and it leaves out the headers \
        \(list(headers(Scrub.credentialHeaders), "and")). Other names stay in the file, such as the field `accessToken` and the headers \
        \(list(headers(Masking.sensitive.subtracting(Scrub.credentialHeaders)), "and")). Nothing else is cleaned: event parameters, the \
        address of the test's own video, and answers that aren't JSON stay as they are. This cleaning happens only while SCOUT records: \
        what you or an AI type into an edited answer stays in the file as it is.
        - **Edited answers in a test file:** the file keeps the recorded answer behind each edit. If you edit an answer to remove private \
        data, that data is still in the file.
        - **Report** (`make_report`): it holds real screenshots, the hosts and paths of requests, error texts, the names of Firebase events, what \
        checks expected and found, and the values of Firebase events that a check looks at. It has no query strings, headers or bodies of requests.

        ## All tools

        There are \(count) tools. You don't have to know them: the AI picks them. The descriptions are the ones it reads.
        """
    }

    private static let end = """
        ---

        More about SCOUT, and what an app needs to work with it: https://github.com/toneyhob/scout#readme
        """
}
