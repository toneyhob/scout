import Foundation

public enum CheckKind: String, Codable, Sendable {
    case textIs, textContains, visible, focusIs, apiCalled, noApiErrors, eventSent, apiMatchesRecording
    case playerStatus, playerPosition, playerSkipped, playerAudio, playerSubtitles, playerSubtitleText,
         playerPicture, playerLoads, playerError, playerNoErrors
}

/// `playerPosition`: at, atLeast. `playerPicture`: atLeast, atMost. `playerLoads`: exactly, atLeast, atMost.
public enum CheckCompare: String, Codable, Sendable { case at, atLeast, atMost, exactly }

public struct Check: Codable, Sendable, Equatable, Identifiable {
    /// `c-` + 8 lowercase hex.
    public var id: String
    public var kind: CheckKind
    /// textIs, textContains, visible, focusIs.
    public var element: StepTarget?
    /// Text checks: read the focused element's text (picked while it had focus).
    public var onFocus: Bool
    /// textIs, textContains, playerSubtitleText.
    public var text: String?
    /// apiCalled: GraphQL op, or a path substring.
    public var api: String?
    /// eventSent.
    public var event: String?
    /// eventSent: each must match as text.
    public var params: [String: String]?
    /// playerStatus: playing, paused or ended.
    public var status: PlayerStatus?
    /// playerPosition: the position. playerSkipped: how far, negative for back.
    public var seconds: Double?
    /// playerPosition at, playerSkipped; nil means 2 s.
    public var tolerance: Double?
    /// playerPicture: lines. playerLoads: times.
    public var number: Int?
    public var compare: CheckCompare?
    /// playerAudio, playerSubtitles (nil = off).
    public var option: PlayerOption?
    /// playerError: error code or HTTP status; nil means any error.
    public var code: Int?
    /// Seconds from the press that the check may take.
    public var within: Double?

    public init(id: String, kind: CheckKind, element: StepTarget? = nil, onFocus: Bool = false, text: String? = nil,
                api: String? = nil, event: String? = nil, params: [String: String]? = nil,
                status: PlayerStatus? = nil, seconds: Double? = nil, tolerance: Double? = nil, number: Int? = nil,
                compare: CheckCompare? = nil, option: PlayerOption? = nil, code: Int? = nil, within: Double? = nil) {
        self.id = id; self.kind = kind; self.element = element; self.onFocus = onFocus; self.text = text
        self.api = api; self.event = event; self.params = params
        self.status = status; self.seconds = seconds; self.tolerance = tolerance; self.number = number
        self.compare = compare; self.option = option; self.code = code; self.within = within
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(CheckKind.self, forKey: .kind)
        element = try c.decodeIfPresent(StepTarget.self, forKey: .element)
        onFocus = try c.decodeIfPresent(Bool.self, forKey: .onFocus) ?? false
        text = try c.decodeIfPresent(String.self, forKey: .text)
        api = try c.decodeIfPresent(String.self, forKey: .api)
        event = try c.decodeIfPresent(String.self, forKey: .event)
        params = try c.decodeIfPresent([String: String].self, forKey: .params)
        status = try c.decodeIfPresent(PlayerStatus.self, forKey: .status)
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds)
        tolerance = try c.decodeIfPresent(Double.self, forKey: .tolerance)
        number = try c.decodeIfPresent(Int.self, forKey: .number)
        compare = try c.decodeIfPresent(CheckCompare.self, forKey: .compare)
        option = try c.decodeIfPresent(PlayerOption.self, forKey: .option)
        code = try c.decodeIfPresent(Int.self, forKey: .code)
        within = try c.decodeIfPresent(Double.self, forKey: .within)
    }

    /// Thai, ready to show.
    public var describe: String {
        switch kind {
        case .textIs: return "Text is \"\(text ?? "")\""
        case .textContains: return "Text contains \"\(text ?? "")\""
        case .visible: return "Shows \(element?.describe ?? "")"
        case .focusIs: return "Focus is on \(element?.describe ?? "")"
        case .apiCalled: return "Calls API \(api ?? "")"
        case .noApiErrors: return "No API errors"
        case .eventSent: return "Sends event \(CheckEval.eventText(event ?? "", params ?? [:]))"
        case .apiMatchesRecording: return "APIs match the recording"
        case .playerStatus: return "Player is \(status?.rawValue ?? "")"
        case .playerPosition:
            return "Position is \(compare == .atLeast ? "at least" : "at") \(PlayerCheckEval.time(seconds ?? 0))"
        case .playerSkipped: return "Skipped by \(PlayerCheckEval.signed(seconds ?? 0))"
        case .playerAudio: return "Audio is \(option?.name ?? "")"
        case .playerSubtitles: return "Subtitles are \(option?.name ?? "off")"
        case .playerSubtitleText: return "Subtitle text contains \"\(text ?? "")\""
        case .playerPicture:
            return "Picture is \(compare == .atLeast ? "at least" : "at most") \(number ?? 0) lines"
        case .playerLoads:
            return "Stream loads \(PlayerCheckEval.comparison(compare)) \(PlayerCheckEval.count(number ?? 0, "time"))"
        case .playerError: return code.map { "Player error \($0)" } ?? "Player error"
        case .playerNoErrors: return "No player errors or stalls"
        }
    }

    public var isPlayer: Bool {
        switch kind {
        case .textIs, .textContains, .visible, .focusIs, .apiCalled, .noApiErrors, .eventSent, .apiMatchesRecording:
            return false
        case .playerStatus, .playerPosition, .playerSkipped, .playerAudio, .playerSubtitles, .playerSubtitleText,
             .playerPicture, .playerLoads, .playerError, .playerNoErrors:
            return true
        }
    }

    /// Can only be judged once the step is over: more events could still make it fail.
    public var isAtEnd: Bool {
        kind == .playerNoErrors || (kind == .playerLoads && (compare == .exactly || compare == .atMost))
    }

    /// About something that happened, so it stays passed once it has passed.
    public var sticks: Bool {
        switch kind {
        case .playerSkipped, .playerSubtitleText, .playerError: return true
        case .playerPosition: return compare == .at
        case .playerLoads: return compare == .atLeast
        default: return false
        }
    }

    /// Why this check cannot run; nil when it can.
    public var validationError: String? {
        if let within, !(1...600).contains(within) { return "Within must be 1 to 600 seconds" }
        if let tolerance, !(tolerance >= 0) { return "The tolerance can't be negative" }
        switch kind {
        case .playerStatus:
            return status == .playing || status == .paused || status == .ended ? nil : "Choose playing, paused or ended"
        case .playerPosition:
            guard let seconds, seconds >= 0 else { return "Specify a position of 0 seconds or more" }
            return compare == .at || compare == .atLeast ? nil : "Choose at or at least"
        case .playerSkipped:
            return (seconds ?? 0) != 0 ? nil : "Specify how many seconds were skipped"
        case .playerAudio:
            return option != nil ? nil : "Choose the audio"
        case .playerSubtitleText:
            return text?.isEmpty ?? true ? "Specify the subtitle text" : nil
        case .playerPicture:
            guard let number, number > 0 else { return "Specify the number of lines" }
            return compare == .atLeast || compare == .atMost ? nil : "Choose at least or at most"
        case .playerLoads:
            guard let number, number >= 0 else { return "Specify the number of loads" }
            return compare == .exactly || compare == .atLeast || compare == .atMost ? nil
                : "Choose exactly, at least or at most"
        default:
            return nil
        }
    }
}

public struct RunEvent: Codable, Sendable, Equatable {
    public var name: String
    public var params: [String: String]

    public init(name: String, params: [String: String] = [:]) {
        self.name = name; self.params = params
    }
}

public struct CheckResult: Codable, Sendable, Equatable {
    public var checkId: String
    public var passed: Bool
    public var expected: String
    public var actual: String

    public init(checkId: String, passed: Bool, expected: String, actual: String) {
        self.checkId = checkId; self.passed = passed; self.expected = expected; self.actual = actual
    }
}

public enum CheckEval {
    /// Maximum distance (points) between frame centres for a text check to accept a node.
    private static let textReach = 24.0

    public static func evaluate(_ c: Check, snapshot: AXSnapshot?, requests: [RunRequest], events: [RunEvent],
                                baseline: StepBaseline? = nil, background: Set<String> = [],
                                player: PlayerReading = .unreadable(known: nil)) -> CheckResult {
        func result(_ passed: Bool, _ expected: String, _ actual: String) -> CheckResult {
            CheckResult(checkId: c.id, passed: passed, expected: expected, actual: actual)
        }
        switch c.kind {
        case .textIs, .textContains:
            let want = c.text ?? ""
            let expected = "\"\(want)\""
            guard let snapshot else { return result(false, expected, unreadable) }
            guard let found = textNode(for: c, in: snapshot).flatMap(text(of:)) else {
                return result(false, expected, "Couldn't find this element on screen")
            }
            let passed = c.kind == .textIs ? found == want : found.contains(want)
            return result(passed, expected, "\"\(found)\"")

        case .visible:
            let expected = "Shows \(c.element?.describe ?? "")"
            guard let snapshot else { return result(false, expected, unreadable) }
            let shown = c.element.flatMap { visibleNode($0, in: snapshot.nodes) }.map { n in
                let f = n.frame
                return f.w > 0 && f.h > 0 && f.x + f.w > 0 && f.y + f.h > 0
            } ?? false
            return result(shown, expected, shown ? "Visible" : "Not visible")

        case .focusIs:
            let expected = c.element?.describe ?? ""
            guard let snapshot else { return result(false, expected, unreadable) }
            guard let focus = snapshot.focus else { return result(false, expected, "Nothing is focused") }
            let actual = AXMatch.target(forFocus: focus, in: snapshot.nodes)
            return result(c.element?.sameElement(as: actual) ?? false, expected, actual.describe)

        case .apiCalled:
            let api = c.api ?? ""
            let passed = requests.contains { $0.op == api || ($0.path?.contains(api) ?? false) }
            let shown = requests.prefix(5).map(line).joined(separator: ", ")
            return result(passed, api, requests.isEmpty ? "No requests" : shown)

        case .noApiErrors:
            let bad = requests.filter { ($0.status ?? 0) >= 400 || $0.error != nil }
            let shown = bad.map { r in
                [line(r), r.status.map(String.init) ?? r.error].compactMap { $0 }.joined(separator: " ")
            }.joined(separator: ", ")
            return result(bad.isEmpty, "No API errors", bad.isEmpty ? "None" : shown)

        case .eventSent:
            let name = c.event ?? ""
            let want = c.params ?? [:]
            let expected = eventText(name, want)
            let named = events.filter { $0.name == name }
            let passed = named.contains { e in want.allSatisfy { e.params[$0.key] == $0.value } }
            // The closest event is the one sharing the most expected params.
            let closest = named.max { a, b in matches(a, want) < matches(b, want) }
            return result(passed, expected, closest.map { eventText($0.name, $0.params) } ?? "No such event")

        case .apiMatchesRecording:
            let expected = "Same APIs as the recording"
            guard let d = ApiCompare.diff(requests, until: nil, baseline: baseline, background: background) else {
                return result(false, expected, "No recording of this step to compare with — record it again")
            }
            if d.extra.isEmpty && d.missing.isEmpty { return result(true, expected, "Same APIs") }
            let parts = [d.extra.isEmpty ? nil : "Extra: " + d.extra.joined(separator: ", "),
                         d.missing.isEmpty ? nil : "Missing: " + d.missing.joined(separator: ", ")]
            return result(false, expected, parts.compactMap { $0 }.joined(separator: " · "))

        case .playerStatus, .playerPosition, .playerSkipped, .playerAudio, .playerSubtitles, .playerSubtitleText,
             .playerPicture, .playerLoads, .playerError, .playerNoErrors:
            return PlayerCheckEval.evaluate(c, player)
        }
    }

    private static let unreadable = "Couldn't read the screen"

    /// `name`, plus ` (k=v, …)` with params sorted by key.
    static func eventText(_ name: String, _ params: [String: String]) -> String {
        guard !params.isEmpty else { return name }
        return "\(name) (\(params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")))"
    }

    private static func matches(_ e: RunEvent, _ want: [String: String]) -> Int {
        want.filter { e.params[$0.key] == $0.value }.count
    }

    private static func line(_ r: RunRequest) -> String {
        [r.method, r.op ?? r.path].compactMap { $0 }.joined(separator: " ")
    }

    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }

    private static func text(of n: AXNode) -> String? { nonEmpty(n.label) ?? nonEmpty(n.value) }

    /// The node a text check reads. Never searches by the text being checked.
    private static func textNode(for c: Check, in snapshot: AXSnapshot) -> AXNode? {
        let withText = snapshot.nodes.filter { text(of: $0) != nil }
        if let id = nonEmpty(c.element?.identifier) {
            return withText.first { $0.identifier == id }
        }
        if c.onFocus {
            guard let focus = snapshot.focus else { return nil }
            let resolved = AXMatch.target(forFocus: focus, in: snapshot.nodes)
            if let id = nonEmpty(resolved.identifier), let n = withText.first(where: { $0.identifier == id }) { return n }
            if let label = nonEmpty(resolved.label), let n = withText.first(where: { $0.label == label }) { return n }
            return withText.filter { focus.contains($0.frame.center) }
                .min { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }
        }
        guard let frame = c.element?.frame else { return nil }
        func distance(_ n: AXNode) -> Double {
            hypot(n.frame.center.0 - frame.center.0, n.frame.center.1 - frame.center.1)
        }
        return withText.min { distance($0) < distance($1) }.flatMap { distance($0) <= textReach ? $0 : nil }
    }

    private static func visibleNode(_ e: StepTarget, in nodes: [AXNode]) -> AXNode? {
        if let id = nonEmpty(e.identifier), let n = nodes.first(where: { $0.identifier == id }) { return n }
        if let label = nonEmpty(e.label), let n = nodes.first(where: { $0.label == label }) { return n }
        return nodes.first { $0.frame.approxEquals(e.frame, tolerance: 4) }
    }
}
