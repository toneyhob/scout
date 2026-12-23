import Foundation

public enum PlayerStatus: String, Codable, Sendable { case none, loading, playing, paused, buffering, ended, failed }

public struct PlayerOption: Codable, Equatable, Sendable {
    public var name: String
    public var language: String?

    public init(name: String, language: String? = nil) {
        self.name = name; self.language = language
    }
}

/// In screen points.
public struct PlayerRect: Codable, Equatable, Sendable {
    public var x, y, width, height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public struct PlayerState: Codable, Equatable, Sendable {
    public var status: PlayerStatus
    public var position: Double
    public var duration: Double?
    public var rate: Double
    public var muted: Bool
    public var audio: PlayerOption?
    public var audioOptions: [PlayerOption]
    public var subtitle: PlayerOption?
    public var subtitleOptions: [PlayerOption]
    public var subtitleText: String?
    public var videoHeight: Int?
    public var maxHeight: Int?
    public var stalls: Int
    public var droppedFrames: Int
    public var bitrate: Double?
    public var videoRect: PlayerRect?
    public var players: Int
    /// False until the audio and subtitle lists are loaded. Nil in older data, which does not say.
    public var tracksKnown: Bool?

    public init(status: PlayerStatus, position: Double, duration: Double? = nil, rate: Double, muted: Bool,
                audio: PlayerOption? = nil, audioOptions: [PlayerOption] = [],
                subtitle: PlayerOption? = nil, subtitleOptions: [PlayerOption] = [], subtitleText: String? = nil,
                videoHeight: Int? = nil, maxHeight: Int? = nil,
                stalls: Int = 0, droppedFrames: Int = 0, bitrate: Double? = nil,
                videoRect: PlayerRect? = nil, players: Int = 0, tracksKnown: Bool? = nil) {
        self.status = status; self.position = position; self.duration = duration
        self.rate = rate; self.muted = muted
        self.audio = audio; self.audioOptions = audioOptions
        self.subtitle = subtitle; self.subtitleOptions = subtitleOptions; self.subtitleText = subtitleText
        self.videoHeight = videoHeight; self.maxHeight = maxHeight
        self.stalls = stalls; self.droppedFrames = droppedFrames; self.bitrate = bitrate
        self.videoRect = videoRect; self.players = players; self.tracksKnown = tracksKnown
    }

    /// Until the item has loaded, `position` says nothing: a player that starts at 10:00 was never at 0:00.
    var hasPosition: Bool { status != .loading && status != PlayerStatus.none }

    /// Until then, no audio and no subtitles means "not known", not "off".
    var hasTracks: Bool { status != .loading && tracksKnown != false }
}

public struct PlayerEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case load, state, jump, audio, subtitle, stall, ended, error, answer }

    public var ts: Double
    public var player: Int
    public var main: Bool
    public var kind: Kind
    /// `jump`
    public var from: Double?
    public var to: Double?
    /// `state`
    public var status: PlayerStatus?
    /// `audio`, `subtitle` (nil = off); `load`, `answer`, `error`: "host/last-path-component"
    public var name: String?
    /// `error`; `answer` uses `http`, and `message` for the short name of the tester's own video it stands for
    public var domain: String?
    public var code: Int?
    public var http: Int?
    public var message: String?

    public init(ts: Double, player: Int, main: Bool, kind: Kind, from: Double? = nil, to: Double? = nil,
                status: PlayerStatus? = nil, name: String? = nil, domain: String? = nil, code: Int? = nil,
                http: Int? = nil, message: String? = nil) {
        self.ts = ts; self.player = player; self.main = main; self.kind = kind
        self.from = from; self.to = to; self.status = status; self.name = name
        self.domain = domain; self.code = code; self.http = http; self.message = message
    }
}

public struct PlayerSample: Codable, Equatable, Sendable {
    public var ts: Double
    public var player: Int
    public var item: Int?
    public var state: PlayerState

    public init(ts: Double, player: Int, item: Int? = nil, state: PlayerState) {
        self.ts = ts; self.player = player; self.item = item; self.state = state
    }
}

/// What the players did between two moments, such as during one step.
public struct PlayerWindow: Codable, Equatable, Sendable {
    public var from: Double
    public var to: Double
    public var samples: [PlayerSample]
    public var events: [PlayerEvent]
    /// The last sample before `from`, when at most 1 s older: its player lived as the window began.
    public var previous: PlayerSample?
    /// The first sample after `to`, when there is one already.
    public var next: PlayerSample?

    public init(from: Double, to: Double, samples: [PlayerSample] = [], events: [PlayerEvent] = [],
                previous: PlayerSample? = nil, next: PlayerSample? = nil) {
        self.from = from; self.to = to; self.samples = samples; self.events = events
        self.previous = previous; self.next = next
    }

    public var state: PlayerState? { samples.last { $0.ts <= to }?.state }

    /// The last sample, when its player still lived at `to`. The probe samples a living one 4 times a second, unless
    /// the app's main thread is blocked: then the same player's next sample shows that it lived.
    public var current: PlayerSample? {
        guard let last = samples.last(where: { $0.ts <= to }) else { return nil }
        return to - last.ts <= 1 || next?.player == last.player ? last : nil
    }

    /// An `answer` is the server's, so it does not show that there was a player.
    public var hadPlayer: Bool { !samples.isEmpty || events.contains { $0.kind != .answer } }

    /// Every player that was main at some time in the window.
    public var mainPlayers: Set<Int> {
        Set(samples.map(\.player)).union(events.filter(\.main).map(\.player))
    }

    public func counted(_ kind: PlayerEvent.Kind) -> [PlayerEvent] {
        let main = mainPlayers
        return events.filter { $0.kind == kind && (kind == .answer || main.contains($0.player)) }
    }
}

public struct PlayerCandidate: Sendable {
    public var id: Int
    public var visibleArea: Double
    public var lastPlayed: Double?
    public var hasItem: Bool

    public init(id: Int, visibleArea: Double, lastPlayed: Double? = nil, hasItem: Bool) {
        self.id = id; self.visibleArea = visibleArea; self.lastPlayed = lastPlayed; self.hasItem = hasItem
    }
}

public enum PlayerRules {
    /// The largest visible one; with none visible, the one that played last, then one with an item.
    public static func main(_ all: [PlayerCandidate]) -> Int? {
        func rank(_ c: PlayerCandidate) -> (Double, Double, Int, Int) {
            (max(c.visibleArea, 0), c.lastPlayed ?? -.infinity, c.hasItem ? 1 : 0, c.id)
        }
        return all.max { rank($0) < rank($1) }?.id
    }

    /// The position moved more than 1 s away from where playback would have put it. The rate may have changed
    /// between the samples, so both count. Bad input (time not increasing, a position that is not finite) is no
    /// jump: this runs inside the tested app, so it must never trap.
    public static func jump(from a: PlayerSample, to b: PlayerSample) -> (from: Double, to: Double)? {
        guard a.player == b.player, let item = a.item, item == b.item,
              a.state.hasPosition, b.state.hasPosition else { return nil }
        let p0 = a.state.position, p1 = b.state.position, dt = b.ts - a.ts
        let lowest = p0 + min(0, a.state.rate, b.state.rate) * dt - 1
        let highest = p0 + max(0, a.state.rate, b.state.rate) * dt + 1
        guard dt > 0, p0.isFinite, p1.isFinite else { return nil }
        return p1 < lowest || p1 > highest ? (p0, p1) : nil
    }

    /// The events between two samples of one player. A sample does not say whether its player is the main one,
    /// so `main` is false for the caller to set.
    public static func changes(from a: PlayerSample?, to b: PlayerSample) -> [PlayerEvent] {
        func event(_ kind: PlayerEvent.Kind, from: Double? = nil, to: Double? = nil,
                   status: PlayerStatus? = nil, name: String? = nil) -> PlayerEvent {
            PlayerEvent(ts: b.ts, player: b.player, main: false, kind: kind,
                        from: from, to: to, status: status, name: name)
        }
        guard let a else { return [event(.state, status: b.state.status)] }
        var events: [PlayerEvent] = []
        if a.state.status != b.state.status { events.append(event(.state, status: b.state.status)) }
        if let jump = jump(from: a, to: b) { events.append(event(.jump, from: jump.from, to: jump.to)) }
        if a.state.audio != b.state.audio { events.append(event(.audio, name: b.state.audio?.name)) }
        if a.state.subtitle != b.state.subtitle { events.append(event(.subtitle, name: b.state.subtitle?.name)) }
        return events
    }

    public static func httpStatus(in text: String) -> Int? {
        text.range(of: #"\bHTTP \d{3}\b"#, options: .regularExpression).flatMap { Int(text[$0].suffix(3)) }
    }

    /// Host and last path component only: stream URLs often carry tokens.
    public static func shortURL(_ url: URL) -> String {
        [url.host ?? "", url.lastPathComponent].filter { !$0.isEmpty && $0 != "/" }.joined(separator: "/")
    }
}
