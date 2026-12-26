import CryptoKit
import Foundation
import UITest

struct ReportHead: Sendable {
    var title: String
    var app: String
    var madeAt: Date
    var scoutVersion: String
    var timeZone: TimeZone
}

/// Test runs as one HTML file that loads nothing, for readers without SCOUT.
struct ReportHTML {
    typealias Image = (ReportTest, _ stepId: String, _ overlay: Bool) -> Data?

    private let head: ReportHead
    private let lang: ReportLang
    private let image: Image
    private let text: ReportText
    private let dates: DateFormatter

    init(head: ReportHead, lang: ReportLang, image: @escaping Image) {
        self.head = head; self.lang = lang; self.image = image
        text = .of(lang)
        dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.calendar = Calendar(identifier: .gregorian)
        dates.timeZone = head.timeZone
        dates.dateFormat = "d MMM yyyy HH:mm"
    }

    /// Hands the file out in pieces, so that its images are never all in memory.
    func write(_ tests: [ReportTest], to out: (String) throws -> Void) throws {
        let tests = ReportModel.sorted(tests)
        let mixed = Set(tests.map(device)).count > 1 || Set(tests.map(\.played.appVersion)).count > 1
        try out(top(tests))
        for (i, test) in tests.enumerated() {
            try out(testStart(test, number: i + 1, ownDevice: mixed))
            if let opening = opening(test) { try out(opening) }
            for row in test.rows { try out(step(test, row)) }
            try out("</section>\n")
        }
        try out("""
        <footer>\(esc(text.madeWith(head.scoutVersion, date(head.madeAt))))</footer>
        </main>
        <script>\(Self.script)</script>
        </body>
        </html>

        """)
    }

    // MARK: - Texts from outside

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// `s` without the user, password, query and fragment of the URLs and paths in it. A question mark in other text stays.
    /// Shortened first: the search takes long on long text.
    static func cut(_ s: String) -> String {
        let kept = s.prefix(2000)
        let short = kept.endIndex < s.endIndex
        // The `@` that shows a password may be in the part left out.
        let text = replace(user, in: short ? replace(lastURL, in: String(kept)) : s)
        return replace(query, in: text) + (short ? "…" : "")
    }

    private static func replace(_ regex: NSRegularExpression, in s: String) -> String {
        regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1")
    }

    private static let lastURL = try! NSRegularExpression(pattern: #"(://)[^\s"]*$"#)

    /// A password may hold `?`, `#`, `/` and `@` when nobody encoded it; what follows `:` is then no port.
    private static let user: NSRegularExpression = {
        let noPort = #"(?!\[)[^\s"/:@?#]*:(?!\d*(?:[/?#]))"#
        return try! NSRegularExpression(pattern: #"(://)(?:[^\s"/?#]*|\#(noPort)[^\s"/]*|\#(noPort)[^\s"@]*)@"#)
    }()

    private static let query: NSRegularExpression = {
        let word = #"[^\s"?#]*"#
        let name = #"[\w.\[\]%-]+="#
        let isPath = "(?=\(word)/\(word)\\?)"
        let hasName = "(?=\(word)[?#]\(name))"
        // `#` is common in app text, so otherwise only after what is surely a URL or a path.
        let hasFragment = "(?=(?:\(word)://|[(=,]*/|[\\w.-]+\\.[\\w-]+(?::\\d+)?/)\(word)#)"
        // Up to a space or a quote, but not the punctuation of the sentence around it.
        let value = #"(?:(?![,).;:]{0,3}(?:[\s"]|$))[^\s"])*"#
        // A value may hold anything: `&name=` further on, before the next query, shows that this one goes on.
        let more = "(?:(?:(?!\\?\(name))[\\s\\S])*?&\(name)\(value))*"
        let start = #"(?<![^\s"?#])"#
        return try! NSRegularExpression(
            pattern: "\(start)(?:\(isPath)|\(hasName)|\(hasFragment))(\(word))[?#](?=[^\\s\"]*[\\p{L}\\p{N}])\(value)\(more)")
    }()

    /// A request path, an endpoint or a URL: nothing after the first `?` or `#`.
    private static func cutPath(_ s: String) -> String { String(s.prefix { $0 != "?" && $0 != "#" }) }

    /// An ignored address can be any part of a URL, such as `token=abc`.
    private static func cutAddress(_ s: String) -> String {
        let kept = s.prefix { !"?#=".contains($0) }
        return kept.count == s.count ? s : kept + "…"
    }

    /// Everything that comes from the app, the test or a run goes through here.
    private func esc(_ s: String) -> String { Self.escape(Self.cut(s)) }

    // MARK: - Top

    private func top(_ tests: [ReportTest]) -> String {
        let versions = Set(tests.map(\.played.appVersion)), devices = Set(tests.map(device))
        var facts = [versions.count == 1 ? [head.app, versions.first! ?? ""].filter { !$0.isEmpty }.joined(separator: " ") : head.app]
        if devices.count == 1 { facts.append(devices.first!) }
        if let newest = tests.map(\.run.startedAt).max() { facts.append(date(newest)) }
        return """
        <!DOCTYPE html>
        <html lang="\(lang.rawValue)">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(Self.policy)">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(esc(head.title))</title>
        <style>\(Self.style)</style>
        </head>
        <body>
        <main>
        <h1>\(esc(head.title))</h1>
        <p class="muted">\(facts.map(esc).joined(separator: " · "))</p>
        <p class="counts">\(counts(tests))</p>
        <ul class="card tests">
        \(tests.enumerated().map { line($1, number: $0 + 1) }.joined(separator: "\n"))
        </ul>

        """
    }

    private func counts(_ tests: [ReportTest]) -> String {
        let c = ReportModel.counts(tests)
        let parts = [(c.passed, text.countPassed), (c.failed, text.countFailed), (c.errors, text.countErrors),
                     (c.stopped, text.countStopped)].filter { $0.0 > 0 }.map { $0.1($0.0) }
        return text.tests(c.total) + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", "))
    }

    private func line(_ test: ReportTest, number: Int) -> String {
        let place: String
        if let failed = test.failedStep {
            place = failed == 0 ? text.failedAtOpening : text.failedAtStep(failed)
        } else {
            place = goneStep(test) == nil ? text.steps(test.rows.count) : text.failedAtGoneStep
        }
        var flags: [String] = []
        if test.weakened > 0 { flags.append(tag(text.weakened(test.weakened))) }
        if test.screensDiffer > 0 { flags.append(tag(text.screensDiffer(test.screensDiffer))) }
        let unsettled = test.run.steps.filter { unsettledText($0) != nil }.count
            + (test.run.launch.flatMap(unsettledText) == nil ? 0 : 1)
        if unsettled > 0 { flags.append(tag(text.unsettled(unsettled))) }
        let missed = test.run.steps.reduce(test.run.launch?.dataMisses.count ?? 0) { $0 + $1.dataMisses.count }
        if missed > 0 { flags.append(tag(text.missed(missed))) }
        if test.checkCount == 0 { flags.append(tag(text.noChecks)) }
        return """
        <li><a href="#t\(number)">\(result(test.run.status))<span class="name">\(esc(test.played.test.name))</span>\
        <span class="muted place">\([place, duration(test.run)].compactMap { $0 }.map(esc).joined(separator: " · "))</span>\
        \(flags.isEmpty ? "" : "<span class=\"flags\">\(flags.joined())</span>")</a></li>
        """
    }

    /// The failed step of an old run that today's test does not have.
    private func goneStep(_ test: ReportTest) -> RunStep? {
        guard test.failedStep == nil else { return nil }
        return test.run.steps.first { $0.status == .failed }
    }

    // MARK: - One test

    private func testStart(_ test: ReportTest, number: Int, ownDevice: Bool) -> String {
        var facts = [date(test.run.startedAt), duration(test.run)].compactMap { $0 }
        if ownDevice { facts += [device(test), test.played.appVersion ?? text.unknownVersion] }
        var html = """
        <section id="t\(number)">
        <h2>\(result(test.run.status))<span>\(esc(test.played.test.name))</span></h2>
        <p class="muted">\(facts.map(esc).joined(separator: " · "))</p>

        """
        if let error = test.run.error { html += "<p class=\"note err\">\(esc(error))</p>\n" }
        if let warning = test.run.warning { html += "<p class=\"note warn\">\(esc(warning))</p>\n" }
        if test.mayHaveChanged { html += "<p class=\"note warn\">\(esc(text.mayHaveChanged))</p>\n" }
        if let gone = goneStep(test) {
            html += "<div class=\"note err\"><p>\(esc(text.goneStep))</p>\(failure(gone))</div>\n"
        }
        return html + setUp(test) + changes(test) + "<h3>\(esc(text.stepsHeading))</h3>\n"
    }

    private func setUp(_ test: ReportTest) -> String {
        var rows: [(String, [String])] = []
        if !test.played.mocked.isEmpty {
            rows.append((text.mocked, test.played.mocked.map {
                "<span class=\"mono\">\(esc(Self.cutPath($0.endpoint))) → \($0.statuses.map(String.init).joined(separator: ", "))</span>"
            }))
        }
        if let player = test.played.test.settings?.player, player.replaces { rows.append((text.video, [esc(video(player))])) }
        guard !rows.isEmpty else { return "" }
        let list = rows.map { name, values in "<dt>\(esc(name))</dt>" + values.map { "<dd>\($0)</dd>" }.joined() }
        return "<h3>\(esc(text.setUp))</h3>\n<dl class=\"card pad\">\(list.joined())</dl>\n"
    }

    private func video(_ player: PlayerSettings) -> String {
        var line = text.video(player.video)
        if player.video == .url, var url = player.url.flatMap(URLComponents.init(string:)) {
            url.user = nil; url.password = nil; url.query = nil; url.fragment = nil
            line += " \(url.string ?? "")"
        }
        if let fail = player.fail {
            let status = String(fail.status)
            line += ", " + (fail.loads.map { text.failsFirst(status, $0) } ?? text.failsAlways(status))
        }
        return line
    }

    // MARK: - Changes

    private func changes(_ test: ReportTest) -> String {
        guard !test.changes.isEmpty else { return "" }
        let marked = test.changes.filter(\.weakens), plain = test.changes.filter { !$0.weakens }
        func list(_ changes: [TestChange]) -> String {
            "<ul class=\"changes\">\(changes.map(change).joined(separator: "\n"))</ul>"
        }
        var html = "<h3>\(esc(text.changes))</h3>\n<div class=\"card pad\">\n"
        if marked.isEmpty {
            html += list(plain)
        } else {
            html += list(marked)
            if !plain.isEmpty {
                html += "<details><summary>\(esc(text.otherChanges(plain.count)))</summary>\(list(plain))</details>"
            }
        }
        return html + "\n</div>\n"
    }

    private func change(_ c: TestChange) -> String {
        var place = c.step.map { $0 == 0 ? text.openingScreen : text.step($0) } ?? ""
        if let element = c.element { place += " “\(element)”" }
        var subject = c.subject ?? "", from = c.from, to = c.to
        switch c.kind {
        case .settingChanged:
            let setting = text.setting(subject)
            subject = setting.name; from = from.map(setting.value); to = to.map(setting.value)
        case .videoChanged:
            from = from.map(videoName); to = to.map(videoName)
        case .answerEdited where from == to:
            // Its body changed.
            from = nil; to = to.map(text.sameStatus)
        case .ignoreAdded, .ignoreRemoved:
            subject = Self.cutAddress(subject)
        case .mockOn, .mockOff, .answerEdited, .answerRemoved:
            subject = Self.cutPath(subject)
        default: break
        }
        let values = [from, to].compactMap { $0 }.joined(separator: " → ")
        let what = [place, subject, values].filter { !$0.isEmpty }.map(esc).joined(separator: " · ")
        let who = c.by == .ai ? text.ai : text.page
        return """
        <li><strong>\(esc(text.change(c.kind)))</strong>\(c.weakens ? " " + tag(text.hides) : "")\
        \(what.isEmpty ? "" : "<div>\(what)</div>")<div class="muted small">\(esc(date(c.at))) · \(esc(who))</div></li>
        """
    }

    /// A video as `TestChanges` wrote it, `scout, HTTP 500 every load`, with its first word made readable.
    private func videoName(_ s: String) -> String {
        let word = s.prefix { $0.isLetter }
        return PlayerSettings.Video(rawValue: String(word)).map { text.video($0) + s.dropFirst(word.count) } ?? s
    }

    // MARK: - Steps

    /// What the opening screen and a step have in common.
    private struct Screen {
        var title: String
        /// Names the images.
        var alt: String
        var id: String
        var state: State
        /// Why it passed without settling; nil when it settled.
        var unsettled: String?
        /// The picture is from another moment: the screen before a press that failed, or the one a later step ended on.
        var frameCopied = false
        var misses: [RunRequest] = []
        var durationMs: Int?
        var failure = ""
        var checks: [Check]
        var results: [CheckResult] = []
        var screen: ScreenResult?
        var player: PlayerState?
        var playerEvents: [PlayerEvent] = []
        /// When the times of the player count from; nil when not known.
        var zero: Double?
        var requests: [RunRequest] = []
        var events: [String] = []
    }

    private enum State { case passed, failed, stopped, notPlayed }

    private func unsettledText(_ r: RunStep) -> String? {
        r.status == .passed && !r.settled ? text.unsettled(r.settleReason) : nil
    }

    private func unsettledText(_ l: RunLaunch) -> String? {
        state(l) == .passed && !l.settled ? text.unsettled(l.settleReason) : nil
    }

    private func state(_ l: RunLaunch) -> State {
        l.checks.contains { !$0.passed } ? .failed : l.unjudged == true ? .stopped : .passed
    }

    /// Nil when the test neither checks nor keeps its opening screen and the run says nothing of it.
    private func opening(_ test: ReportTest) -> String? {
        let played = test.played.test
        var s = Screen(title: "<span>\(esc(text.openingScreen))</span>", alt: text.openingScreen, id: LaunchScreen.id,
                       state: .notPlayed, checks: played.launchChecks)
        guard let launch = test.run.launch else {
            return played.launchChecks.isEmpty && !played.launchScreenshot ? nil : block(test, s, fromLaunch: true)
        }
        s.state = state(launch); s.unsettled = unsettledText(launch); s.misses = launch.dataMisses
        s.results = launch.checks; s.screen = launch.screen
        s.player = launch.player; s.playerEvents = launch.playerEvents ?? []; s.zero = launch.launchedAt
        s.requests = launch.requests; s.events = launch.events
        return block(test, s, fromLaunch: true)
    }

    private func step(_ test: ReportTest, _ row: ReportTest.Row) -> String {
        guard case .press(let key) = row.step.action else { return "" }
        let press = row.step.target.map { text.pressOn(text.key(key), $0.describe) } ?? text.press(text.key(key))
        var s = Screen(title: "<span class=\"press\"><span class=\"number\">\(row.number)</span><span>\(esc(press))</span></span>",
                       alt: "\(text.step(row.number)): \(press)", id: row.step.id, state: .notPlayed, checks: row.step.checks)
        if let r = row.result {
            switch r.status {
            case .passed: s.state = .passed
            case .failed: s.state = .failed
            case .pending: s.state = .notPlayed
            // A stop skips the step being played and every one after it.
            case .skipped: s.state = r.startedAt == nil ? .notPlayed : .stopped
            }
            s.unsettled = unsettledText(r); s.frameCopied = r.frameCopied; s.misses = r.dataMisses
            s.durationMs = r.durationMs; s.failure = failure(r); s.results = r.checks; s.screen = r.screen
            s.player = r.player; s.playerEvents = r.playerEvents ?? []; s.zero = r.pressedAt
            s.requests = r.requests; s.events = r.events
        }
        return block(test, s, fromLaunch: false)
    }

    private func block(_ test: ReportTest, _ s: Screen, fromLaunch: Bool) -> String {
        var html = "<div class=\"card step\">\n<h4>\(s.title)\(s.unsettled.map(tag) ?? result(s.state))"
        if s.screen?.status == .differs { html += tag(text.screenDiffers) }
        if let ms = s.durationMs { html += "<span class=\"muted small time\">\(esc(text.seconds(decimal(Double(ms) / 1000))))</span>" }
        html += "</h4>\n"
        if !s.misses.isEmpty {
            html += "<div class=\"note warn\"><strong>\(esc(text.dataMiss))</strong><ul>\(s.misses.map(call).joined())</ul></div>\n"
        }
        if s.state != .notPlayed {
            html += shot(test, s.id, overlay: false, alt: s.alt, caption: s.frameCopied ? text.otherMoment : nil)
        }

        let parts = [s.failure, checks(s), comparison(test, s), player(s, fromLaunch: fromLaunch), calls(s.requests), events(s.events)]
            .filter { !$0.isEmpty }
        if !parts.isEmpty {
            let open = s.state == .failed || s.results.contains { !$0.passed }
            html += "<details\(open ? " open" : "")><summary>\(esc(text.details))</summary>\n\(parts.joined(separator: "\n"))\n</details>\n"
        }
        return html + "</div>\n"
    }

    private func shot(_ test: ReportTest, _ id: String, overlay: Bool, alt: String, caption: String? = nil) -> String {
        guard let data = image(test, id, overlay) else { return "<p class=\"shot muted\">\(esc(text.noImage))</p>\n" }
        return """
        <label class="shot"><input type="checkbox"><img alt="\(esc(alt))" src="data:image/jpeg;base64,\(data.base64EncodedString())">\(caption.map { "<span class=\"caption\">\(esc($0))</span>" } ?? "")</label>

        """
    }

    private func failure(_ r: RunStep) -> String {
        (r.error.map { "<p class=\"why\">\(esc($0))</p>" } ?? "") + values(expected: r.expected, found: r.actual)
    }

    private func values(expected: String?, found: String?) -> String {
        let rows = [(text.expected, expected), (text.found, found)].compactMap { name, value in
            value.map { "<dt>\(esc(name))</dt><dd>\(esc($0))</dd>" }
        }
        return rows.isEmpty ? "" : "<dl>\(rows.joined())</dl>"
    }

    private func checks(_ s: Screen) -> String {
        var rows = s.checks.map { check in
            guard let r = s.results.first(where: { $0.checkId == check.id }) else {
                return "<li>\(pill("neutral", "–", text.notJudged)) \(esc(check.describe))</li>"
            }
            return checkRow(r, check.describe)
        }
        rows += s.results.filter { r in !s.checks.contains { $0.id == r.checkId } }.map { checkRow($0, text.goneCheck) }
        return rows.isEmpty ? "" : "<h5>\(esc(text.checks))</h5><ul>\(rows.joined())</ul>"
    }

    private func checkRow(_ r: CheckResult, _ name: String) -> String {
        "<li>\(result(r.passed ? State.passed : .failed)) \(esc(name))\(values(expected: r.expected, found: r.actual))</li>"
    }

    private func comparison(_ test: ReportTest, _ s: Screen) -> String {
        guard let r = s.screen else { return "" }
        let line: String
        var marks = ""
        switch r.status {
        case .match: line = text.screenMatches
        case .differs where r.sizeMismatch: line = text.differsInSize
        case .differs:
            line = r.diffPercent.map { text.differsBy(percent($0)) } ?? text.screenDiffers
            marks = shot(test, s.id, overlay: true, alt: text.marked(s.alt))
        case .skipped:
            let reason = r.skip ?? .notPlayed
            line = reason == .notPlayed && s.frameCopied ? text.skipOtherMoment : text.skipped(reason)
        case .noBaseline: line = text.noBaseline
        case .newBaseline: line = text.newBaseline
        }
        let note = r.status == .differs && r.realApi ? "<p class=\"muted\">\(esc(text.realApi))</p>" : ""
        return "<h5>\(esc(text.screen))</h5><p>\(esc(line))</p>\(note)\(marks)"
    }

    private func calls(_ requests: [RunRequest]) -> String {
        guard !requests.isEmpty else { return "" }
        return "<h5>\(esc(text.calls))</h5><ul>\(requests.map(call).joined())</ul>"
    }

    private func call(_ r: RunRequest) -> String {
        let bad = r.error != nil || (r.status ?? 0) >= 400
        let answer = [r.status.map(String.init), r.error].compactMap { $0 }.joined(separator: " ")
        var row = "<li class=\"call\"><span class=\"mono\"><b>\(esc(r.method ?? ""))</b> \(esc((r.host ?? "") + Self.cutPath(r.path ?? "")))</span>"
        if let op = r.op { row += " <span class=\"mono\">\(esc(op))</span>" }
        if !answer.isEmpty { row += " <span class=\"pill \(bad ? "err" : "ok")\">\(esc(answer))</span>" }
        if let ms = r.durationMs { row += " <span class=\"muted small\">\(ms) ms</span>" }
        if r.served == true { row += " <span class=\"pill neutral\">\(esc(text.mockedCall))</span>" }
        return row + "</li>"
    }

    private func events(_ names: [String]) -> String {
        guard !names.isEmpty else { return "" }
        return "<h5>\(esc(text.events))</h5><ul>\(names.map { "<li class=\"mono\">\(esc($0))</li>" }.joined())</ul>"
    }

    // MARK: - Player

    private func player(_ s: Screen, fromLaunch: Bool) -> String {
        guard s.player != nil || !s.playerEvents.isEmpty else { return "" }
        var html = "<h5>\(esc(text.player))</h5>"
        if let state = s.player { html += "<p>\(esc(playerLine(state)))</p>" }
        let events = s.playerEvents.sorted { $0.ts < $1.ts }
        guard let first = events.first else { return html }
        // As on the page: with only one player, it is the one meant.
        let several = Set(events.filter { $0.kind != .answer }.map(\.player)).count > 1
        let rows = events.map { e in
            let line = playerEvent(e)
            let at = e.ts - (s.zero ?? first.ts)
            return "<li><span class=\"muted at\">\(at < 0 ? "-" : "+")\(decimal(abs(at))) s</span> "
                + "\(esc(several && !e.main && e.kind != .answer ? text.otherPlayer(line) : line))</li>"
        }
        if s.zero != nil { html += "<p class=\"muted small\">\(esc(fromLaunch ? text.fromLaunch : text.fromPress))</p>" }
        return html + "<ul>\(rows.joined())</ul>"
    }

    private func playerLine(_ s: PlayerState) -> String {
        var line = text.player(s.status)
        // Until the item has loaded, the position and the tracks say nothing.
        let loaded = s.status != .loading && s.status != PlayerStatus.none
        if loaded { line += " " + clock(s.position) + (s.duration.map { " / " + clock($0) } ?? "") }
        var parts = [line]
        if s.status != .loading, s.tracksKnown != false {
            if let audio = s.audio, !s.audioOptions.isEmpty { parts.append(text.audio(audio.name)) }
            if let subtitle = s.subtitle {
                parts.append(text.subtitles(subtitle.name))
            } else if !s.subtitleOptions.isEmpty {
                parts.append(text.subtitlesOff)
            }
        }
        if s.players > 1 { parts.append(text.players(s.players)) }
        return parts.joined(separator: " · ")
    }

    private func playerEvent(_ e: PlayerEvent) -> String {
        switch e.kind {
        case .load: return text.load(e.name ?? "")
        case .answer: return text.answered(e.name ?? "", e.http.map(String.init) ?? "")
        case .state: return e.status.map(text.player) ?? ""
        case .jump:
            let from = e.from ?? 0, to = e.to ?? 0, by = (to - from).rounded()
            return text.skippedBy((by > 0 ? "+" : "") + String(format: "%.0f", by), "\(clock(from)) → \(clock(to))")
        case .audio: return text.audio(e.name ?? "")
        case .subtitle: return e.name.map(text.subtitles) ?? text.subtitlesOff
        case .stall: return text.stalled
        case .ended: return text.playedToEnd
        case .error:
            let code = [text.playerError, e.domain, e.code.map(String.init)].compactMap { $0 }.joined(separator: " ")
            return [code, e.http.map { "HTTP \($0)" }, e.name, e.message].compactMap { $0 }.joined(separator: " · ")
        }
    }

    // MARK: - Results and numbers

    private func pill(_ tone: String, _ sign: String, _ word: String) -> String {
        "<span class=\"pill \(tone)\"><span aria-hidden=\"true\">\(sign)</span> \(esc(word))</span>"
    }

    private func tag(_ line: String) -> String { "<span class=\"pill warn\">\(esc(line))</span>" }

    private func result(_ status: RunStatus) -> String {
        let word = text.result(status)
        switch status {
        case .passed: return pill("ok", "✓", word)
        case .failed: return pill("err", "✗", word)
        case .error: return pill("err", "!", word)
        case .stopped, .running: return pill("neutral", "–", word)
        }
    }

    private func result(_ state: State) -> String {
        switch state {
        case .passed: return result(RunStatus.passed)
        case .failed: return result(RunStatus.failed)
        case .stopped: return result(RunStatus.stopped)
        case .notPlayed: return pill("neutral", "–", text.notPlayed)
        }
    }

    private func device(_ test: ReportTest) -> String {
        "\(test.run.device), \(test.played.test.platform) \(test.run.osVersion)"
    }

    private func date(_ date: Date) -> String { dates.string(from: date) }
    private func date(_ seconds: Double) -> String { date(Date(timeIntervalSince1970: seconds)) }

    /// `14 s`, `2 min 5 s`.
    private func duration(_ run: TestRun) -> String? {
        guard let end = run.finishedAt, let s = Int(exactly: (end - run.startedAt).rounded()), s >= 0 else { return nil }
        return s < 60 ? text.seconds("\(s)") : "\(text.minutes("\(s / 60)")) \(text.seconds("\(s % 60)"))"
    }

    private func decimal(_ v: Double) -> String { String(format: "%.1f", v) }

    /// Two decimals, or two digits when it is smaller: a tiny spot can fail a screen.
    private func percent(_ v: Double) -> String {
        v >= 0.01 || v <= 0 ? String(format: "%.2f", v) : String(format: "%.2g", v)
    }

    /// `0:30`, `1:02:03`. The value comes from the app, so it may be anything.
    private func clock(_ seconds: Double) -> String {
        guard let s = Int(exactly: seconds.rounded(.down)), s >= 0 else { return "\(seconds) s" }
        let rest = String(format: "%02d", s % 60)
        return s < 3600 ? "\(s / 60):\(rest)" : "\(s / 3600):\(String(format: "%02d", s / 60 % 60)):\(rest)"
    }

    // MARK: - Fixed parts

    /// Print shows everything; what was closed closes again after it.
    private static let script = """
    let shut=[];\
    addEventListener("beforeprint",()=>{for(const d of document.querySelectorAll("details:not([open])")){d.open=true;shut.push(d)}});\
    addEventListener("afterprint",()=>{for(const d of shut)d.open=false;shut=[]});
    """

    private static let policy: String = {
        let hash = Data(SHA256.hash(data: Data(script.utf8))).base64EncodedString()
        return "default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'sha256-\(hash)'"
    }()

    /// Colours are the values of `web/src/app.css`. Dark is for the screen only, so print is light.
    private static let style = """

    :root {
      color-scheme: light;
      --bg-page: #f8f9fc; --surface: #ffffff; --surface-raised: #f2f4fa; --border: #e3e6f0;
      --text-1: #00103c; --text-2: #4a5680; --accent-fg: #1737c8; --focus: #0090ff;
      --ok-bg: #ddf7e9; --ok-fg: #0b5b36; --warn-bg: #fff4e5; --warn-fg: #7a4a00; --err-bg: #fdecec; --err-fg: #b42328;
    }
    @media screen and (prefers-color-scheme: dark) {
      :root {
        color-scheme: dark;
        --bg-page: #0b1020; --surface: #10172b; --surface-raised: #151d33; --border: #1e2742;
        --text-1: #e6e9f2; --text-2: #a3abc8; --accent-fg: #8aa2ff; --focus: #6684ff;
        --ok-bg: #12382a; --ok-fg: #9be8be; --warn-bg: #3d2c0c; --warn-fg: #ffc96b; --err-bg: #45161a; --err-fg: #ff9ea2;
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0; background: var(--bg-page); color: var(--text-1); overflow-wrap: anywhere;
      font: 14px/1.5 system-ui, -apple-system, "Segoe UI", Roboto, "Noto Sans Thai", sans-serif;
    }
    main { max-width: 1080px; margin: 0 auto; padding: 32px 24px; }
    h1, h2, h3, h4, h5, p, ul, dl, dd { margin: 0; padding: 0; }
    ul { list-style: none; }
    h1 { font-size: 24px; line-height: 1.3; }
    h2 { display: flex; align-items: baseline; gap: 10px; font-size: 20px; line-height: 1.3; }
    h2 .pill { flex: none; font-size: 13px; }
    h3 { margin: 24px 0 8px; font-size: 14px; }
    h4 { display: flex; flex-wrap: wrap; align-items: baseline; gap: 4px 8px; font-size: 14px; }
    h5 { margin: 14px 0 4px; font-size: 12px; color: var(--text-2); }
    a { color: inherit; text-decoration: none; }
    :focus-visible { outline: 2px solid var(--focus); outline-offset: 2px; }
    .muted { color: var(--text-2); }
    .small { font-size: 12px; font-weight: 400; }
    .mono { font: 12px/1.6 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
    .card { background: var(--surface); border: 1px solid var(--border); border-radius: 10px; }
    .pad { padding: 12px 16px; }
    .pill { display: inline-block; padding: 1px 6px; border-radius: 6px; font-size: 12px; font-weight: 500; }
    .pill.ok { background: var(--ok-bg); color: var(--ok-fg); }
    .pill.err { background: var(--err-bg); color: var(--err-fg); }
    .pill.warn { background: var(--warn-bg); color: var(--warn-fg); }
    .pill.neutral { background: var(--surface-raised); color: var(--text-2); }
    .note { margin-top: 12px; padding: 10px 12px; border-radius: 10px; }
    .note.warn { background: var(--warn-bg); color: var(--warn-fg); }
    .note.err { background: var(--err-bg); color: var(--err-fg); }
    .counts { margin: 16px 0 8px; font-size: 16px; font-weight: 600; }
    .tests li + li { border-top: 1px solid var(--border); }
    .tests a { display: grid; grid-template-columns: 92px minmax(0, 1fr) auto; gap: 4px 12px; align-items: baseline; padding: 12px 16px; }
    .tests a:hover .name { color: var(--accent-fg); text-decoration: underline; }
    .tests .pill { justify-self: start; }
    .name { font-weight: 600; }
    .flags { grid-column: 2 / -1; display: flex; flex-wrap: wrap; gap: 4px 8px; }
    section { margin-top: 48px; scroll-margin-top: 16px; }
    dl { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 2px 12px; }
    dt { grid-column: 1; color: var(--text-2); }
    dd { grid-column: 2; }
    .note dt { color: inherit; }
    .changes li + li, .changes + details { margin-top: 12px; }
    .step { display: grid; grid-template: auto auto 1fr / minmax(0, 1fr) 320px; gap: 8px 20px; padding: 14px 16px; }
    .step + .step { margin-top: 8px; }
    .step > h4, .step > .note, .step > details { grid-column: 1; }
    .step > .note { margin-top: 0; }
    .step > .shot { grid-column: 2; grid-row: 1 / span 3; }
    .step:not(:has(> .shot)) { grid-template: none / minmax(0, 1fr); }
    .press { display: flex; gap: 8px; }
    .number { flex: none; min-width: 20px; color: var(--text-2); font-variant-numeric: tabular-nums; }
    .time { margin-left: auto; }
    .step li + li { margin-top: 6px; }
    .step li dl { margin-top: 2px; }
    .why { margin-top: 8px; font-weight: 600; color: var(--err-fg); }
    .note .why { color: inherit; }
    .at { display: inline-block; min-width: 56px; font-variant-numeric: tabular-nums; }
    summary { width: fit-content; cursor: pointer; color: var(--accent-fg); }
    details .changes { margin-top: 8px; }
    .shot { display: block; position: relative; max-width: 100%; }
    .shot input { position: absolute; opacity: 0; }
    .shot img { display: block; width: 320px; max-width: 100%; height: auto; border: 1px solid var(--border); border-radius: 6px; cursor: zoom-in; }
    .shot input:checked + img { width: 100%; cursor: zoom-out; }
    .caption { display: block; margin-top: 4px; color: var(--text-2); font-size: 12px; }
    .shot input:focus-visible + img { outline: 2px solid var(--focus); outline-offset: 2px; }
    details .shot { margin-top: 6px; }
    .step:has(input:checked) { grid-template: none / minmax(0, 1fr); }
    .step:has(input:checked) > * { grid-column: 1; grid-row: auto; }
    footer { margin-top: 48px; color: var(--text-2); font-size: 12px; }
    @media (max-width: 720px) {
      main { padding: 20px 12px; }
      .tests a { grid-template-columns: minmax(0, 1fr) auto; }
      .tests .name { grid-column: 1 / -1; grid-row: 2; }
      .tests .place { grid-column: 2; grid-row: 1; }
      .flags { grid-column: 1 / -1; }
      .step { grid-template: none / minmax(0, 1fr); }
      .step > .shot { grid-column: 1; grid-row: auto; }
    }
    @media print {
      body { background: none; print-color-adjust: exact; -webkit-print-color-adjust: exact; }
      main { max-width: none; padding: 0; }
      section { margin-top: 32px; }
      h2, h3, h4, h5 { break-after: avoid; }
      li, .shot, .step { break-inside: avoid; }
    }

    """
}
