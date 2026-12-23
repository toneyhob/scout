import Foundation

/// What could be read of the players for a check.
public enum PlayerReading: Sendable {
    case window(PlayerWindow)
    case outOfDate
    /// The app did not answer; `known` is what had been heard of the time asked about.
    case unreadable(known: PlayerWindow?)
}

public enum PlayerCheckEval {
    /// `playerPosition` at and `playerSkipped`, when the check gives none.
    private static let defaultTolerance = 2.0

    public static func evaluate(_ c: Check, _ reading: PlayerReading) -> CheckResult {
        let expected = expected(c)
        func result(_ passed: Bool, _ actual: String) -> CheckResult {
            CheckResult(checkId: c.id, passed: passed, expected: expected, actual: actual)
        }
        let window: PlayerWindow
        switch reading {
        case .window(let w): window = w
        case .outOfDate: return result(false, "The probe in the app is out of date")
        case .unreadable: return result(false, "Couldn't read the player")
        }
        let tolerance = c.tolerance ?? defaultTolerance
        let samples = window.samples.filter { $0.ts <= window.to }
        // The window may carry one sample from before the press: it tells the current state, not what happened since.
        let sincePress = samples.filter { $0.ts >= window.from }
        let noPlayerNow = result(false, "No player now")
        guard window.hadPlayer else {
            // Closed by the press itself.
            if window.previous != nil, !c.sticks, !c.isAtEnd { return noPlayerNow }
            return result(false, "No AVPlayer found in the app")
        }
        let noTracksYet = result(false, "audio and subtitles are not loaded yet")

        switch c.kind {
        case .playerStatus:
            // Apps close the player when a video ends.
            let ended = c.status == .ended && samples.last?.state.status == .ended
            guard let last = ended ? samples.last : window.current else { return noPlayerNow }
            guard last.state.status == c.status else { return result(false, last.state.status.rawValue) }
            // A frozen picture is not playing.
            if c.status == .playing {
                // Only this player and item, and only since its last skip: a move by any other means is not playing.
                // The jump carries the time of the first sample after it, which counts.
                let jumped = window.events.filter { $0.kind == .jump && $0.player == last.player && $0.ts <= last.ts }
                let from = max(last.ts - 1.5, jumped.map(\.ts).max() ?? -.infinity)
                let positions = samples.filter { $0.ts >= from && $0.player == last.player && $0.item == last.item
                    && $0.state.hasPosition }
                    .map(\.state.position)
                guard let low = positions.min(), let high = positions.max(), high - low >= 0.5 else {
                    return result(false, "playing, but the position is not moving")
                }
            }
            return result(true, last.state.status.rawValue)

        case .playerPosition:
            guard let last = c.compare == .atLeast ? window.current : samples.last else { return noPlayerNow }
            let want = c.seconds ?? 0
            let passed = c.compare == .atLeast
                ? last.state.hasPosition && last.state.position >= want
                : sincePress.contains { $0.state.hasPosition && abs($0.state.position - want) <= tolerance }
            return result(passed, last.state.hasPosition ? time(last.state.position) : last.state.status.rawValue)

        case .playerSkipped:
            let jumps = window.counted(.jump)
            guard !jumps.isEmpty else { return result(false, "no skip") }
            let sum = jumps.reduce(0) { $0 + ($1.to ?? 0) - ($1.from ?? 0) }
            return result(abs(sum - (c.seconds ?? 0)) <= tolerance, signed(sum))

        case .playerAudio:
            guard let state = window.current?.state else { return noPlayerNow }
            guard state.hasTracks else { return noTracksYet }
            let passed = c.option.map { matches($0, state.audio, among: state.audioOptions) } ?? false
            return result(passed, chosen(state.audio, among: state.audioOptions))

        case .playerSubtitles:
            guard let state = window.current?.state else { return noPlayerNow }
            guard state.hasTracks else { return noTracksYet }
            let passed = c.option.map { matches($0, state.subtitle, among: state.subtitleOptions) }
                ?? (state.subtitle == nil)
            return result(passed, chosen(state.subtitle, among: state.subtitleOptions))

        case .playerSubtitleText:
            let shown = sincePress.compactMap(\.state.subtitleText).filter { !$0.isEmpty }
            let want = c.text ?? ""
            let found = shown.first { $0.contains(want) }
            return result(found != nil, (found ?? shown.last).map { "\"\($0)\"" } ?? "no subtitle shown")

        case .playerPicture:
            guard let state = window.current?.state else { return noPlayerNow }
            guard let height = state.videoHeight, let want = c.number else { return result(false, "no picture") }
            return result(c.compare == .atLeast ? height >= want : height <= want, "\(height) lines")

        case .playerLoads:
            let loads = window.counted(.load).count
            let want = c.number ?? 0
            let passed: Bool
            switch c.compare {
            case .exactly: passed = loads == want
            case .atLeast: passed = loads >= want
            case .atMost: passed = loads <= want
            case .at, nil: passed = false
            }
            return result(passed, count(loads, "load"))

        case .playerError:
            let errors = window.counted(.error)
            let passed = errors.contains { e in c.code.map { e.code == $0 || e.http == $0 } ?? true }
            guard errors.isEmpty else { return result(passed, errors.map(line).joined(separator: ", ")) }
            return result(false, "no error (\(window.current?.state.status.rawValue ?? "no player now"))")

        case .playerNoErrors:
            let bad = window.counted(.error) + window.counted(.stall)
            return result(bad.isEmpty, bad.isEmpty ? "none" : bad.map(line).joined(separator: ", "))

        case .textIs, .textContains, .visible, .focusIs, .apiCalled, .noApiErrors, .eventSent, .apiMatchesRecording:
            return result(false, "Not a player check")
        }
    }

    private static func expected(_ c: Check) -> String {
        switch c.kind {
        case .playerStatus: return c.status?.rawValue ?? ""
        case .playerPosition:
            return "position \(c.compare == .atLeast ? "at least" : "at") \(time(c.seconds ?? 0))"
        case .playerSkipped: return "skipped by \(signed(c.seconds ?? 0))"
        case .playerAudio: return "audio \(c.option?.name ?? "")"
        case .playerSubtitles: return "subtitles \(c.option?.name ?? "off")"
        case .playerSubtitleText: return "subtitle text containing \"\(c.text ?? "")\""
        case .playerPicture:
            return "picture \(c.compare == .atLeast ? "at least" : "at most") \(c.number ?? 0) lines"
        case .playerLoads: return "\(comparison(c.compare)) \(count(c.number ?? 0, "load"))"
        case .playerError: return c.code.map { "player error \($0)" } ?? "player error"
        case .playerNoErrors: return "no player errors or stalls"
        case .textIs, .textContains, .visible, .focusIs, .apiCalled, .noApiErrors, .eventSent, .apiMatchesRecording:
            return ""
        }
    }

    /// The same language, and the same name too when two options share it. Without a language, the names.
    private static func matches(_ want: PlayerOption, _ got: PlayerOption?, among options: [PlayerOption]) -> Bool {
        guard let got else { return false }
        guard let language = want.language, let other = got.language else { return want.name == got.name }
        guard language == other else { return false }
        return options.filter { $0.language == language }.count < 2 || want.name == got.name
    }

    private static func chosen(_ option: PlayerOption?, among options: [PlayerOption]) -> String {
        let available = options.isEmpty ? "none" : options.map(\.name).joined(separator: ", ")
        return "\(option?.name ?? "off") (available: \(available))"
    }

    private static func line(_ e: PlayerEvent) -> String {
        if e.kind == .stall { return "stall" }
        if let http = e.http { return "HTTP \(http)" }
        let parts = [e.domain, e.code.map(String.init)].compactMap { $0 }
        return parts.isEmpty ? e.message ?? "error" : parts.joined(separator: " ")
    }

    static func comparison(_ compare: CheckCompare?) -> String {
        switch compare {
        case .atLeast: return "at least"
        case .atMost: return "at most"
        case .exactly: return "exactly"
        case .at, nil: return "at"
        }
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    /// `m:ss`, whole seconds. The value comes from the app, so it may be anything.
    static func time(_ seconds: Double) -> String {
        guard let s = Int(exactly: seconds.rounded(.down)), s >= 0 else { return "\(seconds) s" }
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }

    /// `+10 s`, `-10 s`.
    static func signed(_ seconds: Double) -> String {
        let n = Int(exactly: seconds.rounded()).map(String.init) ?? "\(seconds)"
        return "\(seconds > 0 ? "+" : "")\(n) s"
    }
}
