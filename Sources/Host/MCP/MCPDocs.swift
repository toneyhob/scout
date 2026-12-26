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
        default: break
        }
        return ["\(indent)- `\(field.name)`\(notes.isEmpty ? "" : " (\(notes.joined(separator: "; ")))"): \(field.description)"]
            + inner.flatMap { lines($0, indent: indent + "  ") }
    }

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

        First [install SCOUT](https://github.com/toneyhob/scout#installation), so that the `scout` command works in Terminal. The AI app \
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

        You don't have to start SCOUT yourself. The first time the AI uses a tool, `scout mcp` looks for SCOUT on port 7420 of this Mac. If \
        it runs, it is used and stays open afterwards. If not, `scout mcp` starts it without opening the browser, and ends it when the AI app \
        closes the connection. Open http://127.0.0.1:7420 to watch. While an AI controls the app, the page says so and has a "Stop" button.

        For another port, use `scout mcp --port 7421`. If SCOUT doesn't start, the reason is in `~/Library/Logs/SCOUT/mcp.log`.

        ## What you can ask for

        - "Open com.example.app on the Apple TV and tell me what the first screen shows."
        - "Go down two rows, open the first title and take a screenshot."
        - "Did any request fail in the last five minutes? Show me what the server answered."
        - "Did the app send screen_view when the title page opened, and with which values?"
        - "Record a test called Open a title: go down once, open the first title. Then check that the title is on the screen."
        - "In that test, make the home request answer 500 and check that the error text shows."
        - "Play the test with a video that fails with 403. What does the app show?"
        - "Play all tests of com.example.app and make a report. Tell me what failed and why."
        - "Save the test Open a title as a file on my Desktop, for a colleague."

        ## What asks you first

        Some tools can lose work that can't be brought back. They are marked **Asks first** below. When something would be lost or \
        replaced, the first call changes nothing. It answers what would be lost and gives the AI a code, and the AI is told to ask you. The \
        code works once, for 10 minutes, and only for that change.

        This is a reminder for the AI, not a lock. An AI app that is set to allow everything can use the code without asking you.

        Other changes don't ask. For example, clearing a log, or putting a recorded answer back in place of an edited one, happens at once. \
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
        - **Long texts are cut** at about 20 KB. The AI can ask for one part of a JSON body.
        - **DRM video is black** in the Simulator, so also in screenshots.
        - **Two changes at once.** If you save a test on the page in the same second as an AI, one of the two changes can be lost.
        - **Only on the page:** deleting a single recorded answer, and choosing which requests count as background.

        ## Privacy

        **Everything the AI reads goes to the company that provides it**: texts on the screen, screenshots, requests, events, stored values \
        and results. Use test accounts, not real ones.

        SCOUT hides secrets in the requests, recorded answers, events and stored values that the AI reads. It goes by the name: a header, URL \
        parameter, JSON field, event parameter or storage key is shown as `[masked]` when its name contains token, password, secret, \
        session, auth, cookie, otp or api key, in any case or spelling. This can't be turned off. It also hides some harmless values, such \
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
        SCOUT's page hides only headers for signing in, such as `Authorization` and `Cookie`.
        - **Test file** (`export_test`): it is not masked this way. It holds real screenshots, texts, events and recorded answers. While \
        recording, SCOUT takes the values out of JSON fields and URL parameters of recorded answers that are named exactly `access_token`, \
        `refresh_token`, `id_token`, `password` or `otp`, and leaves out headers that carry credentials, such as `Set-Cookie`. Nothing else \
        is taken out, also not `accessToken`.
        - **Edited answers in a test file:** the file keeps the recorded answer behind each edit. If you edit an answer to remove private \
        data, that data is still in the file.
        - **Report** (`make_report`): it holds real screenshots, and the values of Firebase events that a check looks at.

        ## All tools

        There are \(count) tools. You don't have to know them: the AI picks them. The descriptions are the ones it reads.
        """
    }

    private static let end = """
        ---

        More about SCOUT, and what an app needs to work with it: https://github.com/toneyhob/scout#readme
        """
}
