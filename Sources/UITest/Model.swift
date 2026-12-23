import Foundation

public struct Rect: Codable, Sendable, Equatable {
    public var x, y, w, h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    public func contains(_ p: (Double, Double)) -> Bool {
        p.0 >= x && p.0 <= x + w && p.1 >= y && p.1 <= y + h
    }

    public var center: (Double, Double) { (x + w / 2, y + h / 2) }

    public func approxEquals(_ o: Rect, tolerance: Double = 1) -> Bool {
        abs(x - o.x) <= tolerance && abs(y - o.y) <= tolerance
            && abs(w - o.w) <= tolerance && abs(h - o.h) <= tolerance
    }
}

public struct AXNode: Codable, Sendable, Equatable {
    public var label: String?
    public var value: String?
    public var identifier: String?
    public var traits: UInt64
    public var frame: Rect

    public init(label: String?, value: String?, identifier: String?, traits: UInt64, frame: Rect) {
        self.label = label; self.value = value; self.identifier = identifier
        self.traits = traits; self.frame = frame
    }
}

public struct AXSnapshot: Codable, Sendable, Equatable {
    public var nodes: [AXNode]
    public var focus: Rect?

    public init(nodes: [AXNode], focus: Rect?) {
        self.nodes = nodes; self.focus = focus
    }
}

public enum RemoteKey: String, Codable, Sendable, Equatable {
    case up, down, left, right, select, menu, playPause
}

public struct StepTarget: Codable, Sendable, Equatable {
    public var identifier: String?
    public var label: String?
    public var frame: Rect

    public init(identifier: String? = nil, label: String? = nil, frame: Rect) {
        self.identifier = identifier; self.label = label; self.frame = frame
    }

    /// This target as replay finds it after the checks of the screen before its press: a text check there that
    /// expects this element's label to read otherwise (QA changed it, say in recorded data) renames it.
    public func renamed(by checks: [Check]) -> StepTarget {
        guard let label, let check = checks.last(where: {
            $0.kind == .textIs && $0.element?.label == label && !($0.text ?? "").isEmpty
        }) else { return self }
        var renamed = self
        renamed.label = check.text
        return renamed
    }

    /// Identifier when both sides have one, else label when this one has one, else frame within 4 points.
    /// Labels also match when they differ only in time text (countdowns, clock times).
    public func sameElement(as actual: StepTarget) -> Bool {
        if let a = identifier, let b = actual.identifier { return a == b }
        if let label {
            guard let other = actual.label else { return false }
            return label == other || Self.withoutTimes(label) == Self.withoutTimes(other)
        }
        return frame.approxEquals(actual.frame, tolerance: 4)
    }

    private static let clockTime = #"\d{1,2}:\d{2}(?::\d{2})?"#
    private static let duration = #"\d+(?:\.\d+)?\s*(?:ชั่วโมง|ชม\.|วินาที|นาที|วิ|น\.|(?:hrs|hr|h|mins|min|m|sec|s)\b)"#

    /// `label` with every clock time and number-with-time-unit replaced by `#`; other numbers stay.
    static func withoutTimes(_ label: String) -> String {
        label.replacingOccurrences(of: clockTime, with: "#", options: .regularExpression)
            .replacingOccurrences(of: duration, with: "#", options: .regularExpression)
    }

    public var describe: String {
        if let label { return "\"\(label)\"" }
        if let identifier { return "#\(identifier)" }
        return "(\(Int(frame.x.rounded())), \(Int(frame.y.rounded())))"
    }
}

/// Encoded as a single-key object, e.g. `{"press":"select"}`.
public enum StepAction: Codable, Sendable, Equatable {
    case press(RemoteKey)

    private enum CodingKeys: String, CodingKey { case press }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self = .press(try c.decode(RemoteKey.self, forKey: .press))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .press(let key): try c.encode(key, forKey: .press)
        }
    }
}

public struct Step: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var action: StepAction
    /// The element focused before the press.
    public var target: StepTarget?
    /// Whether `steps/<id>.png` exists.
    public var screenshot: Bool
    /// Whether `steps/<id>.json` (a `StepScreen`) exists.
    public var screen: Bool
    public var ts: Double
    public var checks: [Check]

    public init(id: String, action: StepAction, target: StepTarget? = nil, screenshot: Bool = false,
                screen: Bool = false, ts: Double = 0, checks: [Check] = []) {
        self.id = id; self.action = action; self.target = target
        self.screenshot = screenshot; self.screen = screen; self.ts = ts; self.checks = checks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        action = try c.decode(StepAction.self, forKey: .action)
        target = try c.decodeIfPresent(StepTarget.self, forKey: .target)
        screenshot = try c.decode(Bool.self, forKey: .screenshot)
        screen = try c.decodeIfPresent(Bool.self, forKey: .screen) ?? false
        ts = try c.decode(Double.self, forKey: .ts)
        checks = try c.decodeIfPresent([Check].self, forKey: .checks) ?? []
    }
}

/// What the app showed and did during one recorded step, kept so checks can be built after recording.
public struct StepScreen: Codable, Sendable, Equatable {
    public var snapshot: AXSnapshot?
    /// The node CheckEval treats as focused.
    public var focused: StepTarget?
    public var requests: [RunRequest]
    public var events: [RunEvent]
    /// Probe-clock time the screen settled; requests after it belong to a later step. Nil in recordings made before this was kept.
    public var settledAt: Double?
    /// Whether the recording frame was taken on a settled screen. Nil in recordings made before this was kept.
    public var settled: Bool?
    public var player: PlayerState?
    public var playerEvents: [PlayerEvent]?
    /// Where the video was on screen.
    public var videoRect: PlayerRect?
    /// The opening screen only: when the app was launched, on the clock of the events.
    public var launchedAt: Double?

    public init(snapshot: AXSnapshot? = nil, focused: StepTarget? = nil, requests: [RunRequest] = [],
                events: [RunEvent] = [], settledAt: Double? = nil, settled: Bool? = nil,
                player: PlayerState? = nil, playerEvents: [PlayerEvent]? = nil, videoRect: PlayerRect? = nil,
                launchedAt: Double? = nil) {
        self.snapshot = snapshot; self.focused = focused; self.requests = requests; self.events = events
        self.settledAt = settledAt; self.settled = settled
        self.player = player; self.playerEvents = playerEvents; self.videoRect = videoRect
        self.launchedAt = launchedAt
    }

    // `nil` must encode as `null`, not be left out.
    private enum CodingKeys: String, CodingKey {
        case snapshot, focused, requests, events, settledAt, settled, player, playerEvents, videoRect, launchedAt
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(snapshot, forKey: .snapshot)
        try c.encode(focused, forKey: .focused)
        try c.encode(requests, forKey: .requests)
        try c.encode(events, forKey: .events)
        try c.encodeIfPresent(settledAt, forKey: .settledAt)
        try c.encodeIfPresent(settled, forKey: .settled)
        try c.encodeIfPresent(player, forKey: .player)
        try c.encodeIfPresent(playerEvents, forKey: .playerEvents)
        try c.encodeIfPresent(videoRect, forKey: .videoRect)
        try c.encodeIfPresent(launchedAt, forKey: .launchedAt)
    }
}

/// Which video plays in a launch made for the test.
public struct PlayerSettings: Codable, Equatable, Sendable {
    /// The app's own stream, SCOUT's test clip, or the stream at `url`.
    public enum Video: String, Codable, Sendable { case app, scout, url }

    /// The stream answers `status` for the first `loads` loads, or every time when `loads` is nil.
    public struct Fail: Codable, Equatable, Sendable {
        public var status: Int
        public var loads: Int?

        public init(status: Int, loads: Int? = nil) {
            self.status = status; self.loads = loads
        }
    }

    public var video: Video
    public var url: String?
    public var fail: Fail?

    public init(video: Video, url: String? = nil, fail: Fail? = nil) {
        self.video = video; self.url = url; self.fail = fail
    }

    /// Whether the app's stream URL has to be replaced.
    public var replaces: Bool { video != .app || fail != nil }

    /// Why these settings cannot run; nil when they can.
    public var validationError: String? {
        if video == .url {
            let parts = url.flatMap(URLComponents.init(string:))
            let scheme = parts?.scheme?.lowercased(), host = parts?.host?.lowercased() ?? ""
            let allowed = scheme == "https" || scheme == "http" && ["127.0.0.1", "localhost"].contains(host)
            if host.isEmpty || !allowed { return "The video URL must use https, or http on this Mac" }
        }
        if let fail {
            if ![403, 404, 500, 503].contains(fail.status) { return "The failing status must be 403, 404, 500 or 503" }
            if let loads = fail.loads, loads < 1 { return "The number of failing loads must be 1 or more" }
        }
        return nil
    }
}

/// Replay tuning, in seconds. Missing in test.json written before replay existed.
public struct TestSettings: Codable, Sendable, Equatable {
    public var stepTimeout: Double = 10
    public var quiet: Double = 0.3
    public var selectGap: Double = 0.3
    public var launchTimeout: Double = 30
    /// How long a step waits for focus to reach its recorded element before it fails.
    /// A cap, not a pace: the step goes on as soon as focus is there.
    public var focusRecheck: Double = 15
    /// How long consecutive frames must match before the screen counts as settled.
    public var stableFor: Double = 0.4
    /// App timers due within this many seconds keep the step from settling.
    public var idleHorizon: Double = 1.5
    /// URL substrings that are not counted as in flight.
    public var waitIgnore: [String] = []
    /// `Endpoint` keys answered from the recorded data; every other endpoint goes to the real API.
    public var mockEndpoints: [String] = []
    /// Set while decoding a test.json that says `"dataMode": "recorded"`; the Host turns it into `mockEndpoints`. Never encoded.
    public var legacyRecorded = false
    /// Host prefixes never recorded or answered from recorded data; empty means `DataRules.defaultExcludeHosts`.
    public var dataExcludeHosts: [String] = []
    /// Query parameters left out of matching; empty means `DataRules.defaultVolatileParams`.
    public var volatileParams: [String] = []
    /// Endpoint key -> whether it counts as background (true) or not (false), overriding the automatic rule.
    public var backgroundOverrides: [String: Bool] = [:]
    /// A screen matches its baseline when at most this percent of its pixels changed (and no spot is too large).
    public var screenMaxDiffPercent: Double = 0.1
    /// A region with at least this percent of the pixels changed is a spot, and fails the match on its own.
    public var screenMinSpotPercent: Double = 0.002
    public var player: PlayerSettings?

    public init(stepTimeout: Double = 10, quiet: Double = 0.3, selectGap: Double = 0.3,
                launchTimeout: Double = 30, focusRecheck: Double = 15, stableFor: Double = 0.4, idleHorizon: Double = 1.5,
                waitIgnore: [String] = [], mockEndpoints: [String] = [], dataExcludeHosts: [String] = [], volatileParams: [String] = [],
                backgroundOverrides: [String: Bool] = [:], screenMaxDiffPercent: Double = 0.1,
                screenMinSpotPercent: Double = 0.002, player: PlayerSettings? = nil) {
        self.stepTimeout = stepTimeout; self.quiet = quiet; self.selectGap = selectGap
        self.launchTimeout = launchTimeout; self.focusRecheck = focusRecheck
        self.stableFor = stableFor; self.idleHorizon = idleHorizon; self.waitIgnore = waitIgnore
        self.mockEndpoints = mockEndpoints; self.dataExcludeHosts = dataExcludeHosts; self.volatileParams = volatileParams
        self.backgroundOverrides = backgroundOverrides
        self.screenMaxDiffPercent = screenMaxDiffPercent; self.screenMinSpotPercent = screenMinSpotPercent
        self.player = player
    }

    private enum CodingKeys: String, CodingKey {
        case stepTimeout, quiet, selectGap, launchTimeout, focusRecheck, stableFor, idleHorizon, waitIgnore, mockEndpoints, dataExcludeHosts, volatileParams, backgroundOverrides
        case screenMaxDiffPercent, screenMinSpotPercent, player
    }

    private enum LegacyKeys: String, CodingKey { case dataMode }

    // Settings written before recorded data have no data keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stepTimeout = try c.decode(Double.self, forKey: .stepTimeout)
        quiet = try c.decode(Double.self, forKey: .quiet)
        selectGap = try c.decode(Double.self, forKey: .selectGap)
        launchTimeout = try c.decode(Double.self, forKey: .launchTimeout)
        focusRecheck = try c.decode(Double.self, forKey: .focusRecheck)
        stableFor = try c.decodeIfPresent(Double.self, forKey: .stableFor) ?? 0.4
        idleHorizon = try c.decodeIfPresent(Double.self, forKey: .idleHorizon) ?? 1.5
        waitIgnore = try c.decode([String].self, forKey: .waitIgnore)
        mockEndpoints = try c.decodeIfPresent([String].self, forKey: .mockEndpoints) ?? []
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        legacyRecorded = try legacy.decodeIfPresent(String.self, forKey: .dataMode) == "recorded"
        dataExcludeHosts = try c.decodeIfPresent([String].self, forKey: .dataExcludeHosts) ?? []
        volatileParams = try c.decodeIfPresent([String].self, forKey: .volatileParams) ?? []
        backgroundOverrides = try c.decodeIfPresent([String: Bool].self, forKey: .backgroundOverrides) ?? [:]
        screenMaxDiffPercent = try c.decodeIfPresent(Double.self, forKey: .screenMaxDiffPercent) ?? 0.1
        screenMinSpotPercent = try c.decodeIfPresent(Double.self, forKey: .screenMinSpotPercent) ?? 0.002
        player = try c.decodeIfPresent(PlayerSettings.self, forKey: .player)
    }

    /// Thai text for the first value outside its range (or not finite); nil when all are valid.
    public var validationError: String? {
        let limits: [(label: String, value: Double, range: ClosedRange<Double>)] = [
            ("Wait for the screen to settle per step", stepTimeout, 1...120),
            ("Stillness needed to count as settled", quiet, 0.1...5),
            ("Pause before pressing select", selectGap, 0...5),
            ("Wait for the app to open", launchTimeout, 5...300),
            ("Longest wait for the screen to reach its recorded state", focusRecheck, 1...120),
            ("Time the screen must stay unchanged", stableFor, 0.1...2),
            ("Look-ahead for app timers", idleHorizon, 0.5...5),
        ]
        for l in limits where !l.value.isFinite || !l.range.contains(l.value) {
            return "\(l.label) must be between \(Self.format(l.range.lowerBound))–\(Self.format(l.range.upperBound)) seconds"
        }
        let percents: [(label: String, value: Double)] = [
            ("Most pixels that may differ", screenMaxDiffPercent),
            ("Smallest changed region that fails a screen", screenMinSpotPercent),
        ]
        for p in percents where !p.value.isFinite || !(0...100).contains(p.value) {
            return "\(p.label) must be between 0–100 percent"
        }
        return player?.validationError
    }

    private static func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(v)
    }
}

public struct UITestCase: Codable, Sendable, Equatable {
    public var schema: Int = 1
    public var id: String
    public var name: String
    public var bundleId: String
    public var platform: String
    public var device: String
    public var osVersion: String
    public var createdAt: Double
    public var updatedAt: Double
    public var steps: [Step]
    public var settings: TestSettings?
    /// Checks on the screen the app opens on, before the first step.
    public var launchChecks: [Check]
    /// Whether that screen's screenshot is kept and compared.
    public var launchScreenshot: Bool

    public init(schema: Int = 1, id: String, name: String, bundleId: String, platform: String, device: String,
                osVersion: String, createdAt: Double, updatedAt: Double, steps: [Step], settings: TestSettings? = nil,
                launchChecks: [Check] = [], launchScreenshot: Bool = false) {
        self.schema = schema; self.id = id; self.name = name; self.bundleId = bundleId
        self.platform = platform; self.device = device; self.osVersion = osVersion
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.steps = steps
        self.settings = settings; self.launchChecks = launchChecks; self.launchScreenshot = launchScreenshot
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(Int.self, forKey: .schema)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        platform = try c.decode(String.self, forKey: .platform)
        device = try c.decode(String.self, forKey: .device)
        osVersion = try c.decode(String.self, forKey: .osVersion)
        createdAt = try c.decode(Double.self, forKey: .createdAt)
        updatedAt = try c.decode(Double.self, forKey: .updatedAt)
        steps = try c.decode([Step].self, forKey: .steps)
        settings = try c.decodeIfPresent(TestSettings.self, forKey: .settings)
        launchChecks = try c.decodeIfPresent([Check].self, forKey: .launchChecks) ?? []
        launchScreenshot = try c.decodeIfPresent(Bool.self, forKey: .launchScreenshot) ?? false
    }

    /// Whether the test has player settings or a player check, which SCOUT before player tests cannot read.
    public var usesPlayer: Bool {
        settings?.player != nil || (launchChecks + steps.flatMap(\.checks)).contains(where: \.isPlayer)
    }
}

public struct TestSummary: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var bundleId: String
    public var stepCount: Int
    public var updatedAt: Double
    public var lastRun: RunSummary?
    /// How many endpoints the test mocks, so the list can mark tests that play on recorded data.
    public var mockCount: Int?

    public init(id: String, name: String, bundleId: String, stepCount: Int, updatedAt: Double, lastRun: RunSummary? = nil,
                mockCount: Int? = nil) {
        self.id = id; self.name = name; self.bundleId = bundleId
        self.stepCount = stepCount; self.updatedAt = updatedAt; self.lastRun = lastRun; self.mockCount = mockCount
    }
}

public enum RunStatus: String, Codable, Sendable, Equatable { case running, passed, failed, error, stopped }
public enum StepStatus: String, Codable, Sendable, Equatable { case pending, passed, failed, skipped }

public struct RunRequest: Codable, Sendable, Equatable {
    public var method: String?
    public var host: String?
    public var path: String?
    public var status: Int?
    public var op: String?
    public var error: String?
    public var durationMs: Int?
    /// True when the probe answered it from recorded data.
    public var served: Bool?
    /// Probe-clock time the request started.
    public var ts: Double?

    public init(method: String? = nil, host: String? = nil, path: String? = nil, status: Int? = nil,
                op: String? = nil, error: String? = nil, durationMs: Int? = nil, served: Bool? = nil,
                ts: Double? = nil) {
        self.method = method; self.host = host; self.path = path; self.status = status
        self.op = op; self.error = error; self.durationMs = durationMs; self.served = served
        self.ts = ts
    }
}

/// How the endpoints one window called differ from the recording of it.
public struct ApiDiff: Codable, Sendable, Equatable {
    /// Called now, not in the recording.
    public var extra: [String]
    /// Called in the recording, not now.
    public var missing: [String]
    /// Background endpoint keys among this bucket's calls.
    public var background: [String]
    /// False when the recording had no `settledAt`, so its window could not be cut.
    public var cut: Bool

    public init(extra: [String], missing: [String], background: [String], cut: Bool) {
        self.extra = extra; self.missing = missing; self.background = background; self.cut = cut
    }
}

/// The reserved id of the screen the app opens on, used where a step id is expected.
public enum LaunchScreen { public static let id = "launch" }

/// What the app called between launch and the first step.
public struct RunLaunch: Codable, Sendable, Equatable {
    public var requests: [RunRequest]
    public var events: [String]
    public var dataMisses: [RunRequest]
    public var settledAt: Double?
    public var api: ApiDiff?
    public var checks: [CheckResult]
    public var screenshot: Bool
    public var settled: Bool
    /// Nil whenever `settled` is true.
    public var settleReason: SettleReason?
    public var screen: ScreenResult?
    public var player: PlayerState?
    public var playerEvents: [PlayerEvent]?
    public var videoRect: PlayerRect?
    /// When the launch began, on the clock of the events; nil in runs made before this was kept.
    public var launchedAt: Double?
    /// True when a stop left some of its checks without a result; steps say it with `skipped`.
    public var unjudged: Bool?

    public init(requests: [RunRequest] = [], events: [String] = [], dataMisses: [RunRequest] = [],
                settledAt: Double? = nil, api: ApiDiff? = nil, checks: [CheckResult] = [],
                screenshot: Bool = false, settled: Bool = true, settleReason: SettleReason? = nil,
                screen: ScreenResult? = nil, player: PlayerState? = nil, playerEvents: [PlayerEvent]? = nil,
                videoRect: PlayerRect? = nil, launchedAt: Double? = nil, unjudged: Bool? = nil) {
        self.launchedAt = launchedAt; self.unjudged = unjudged
        self.player = player; self.playerEvents = playerEvents; self.videoRect = videoRect
        self.requests = requests; self.events = events; self.dataMisses = dataMisses
        self.settledAt = settledAt; self.api = api; self.checks = checks
        self.screenshot = screenshot; self.settled = settled; self.settleReason = settleReason
        self.screen = screen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requests = try c.decode([RunRequest].self, forKey: .requests)
        events = try c.decode([String].self, forKey: .events)
        dataMisses = try c.decode([RunRequest].self, forKey: .dataMisses)
        settledAt = try c.decodeIfPresent(Double.self, forKey: .settledAt)
        api = try c.decodeIfPresent(ApiDiff.self, forKey: .api)
        checks = try c.decodeIfPresent([CheckResult].self, forKey: .checks) ?? []
        screenshot = try c.decodeIfPresent(Bool.self, forKey: .screenshot) ?? false
        settled = try c.decodeIfPresent(Bool.self, forKey: .settled) ?? true
        settleReason = try c.decodeIfPresent(SettleReason.self, forKey: .settleReason)
        screen = try c.decodeIfPresent(ScreenResult.self, forKey: .screen)
        player = try c.decodeIfPresent(PlayerState.self, forKey: .player)
        playerEvents = try c.decodeIfPresent([PlayerEvent].self, forKey: .playerEvents)
        videoRect = try c.decodeIfPresent(PlayerRect.self, forKey: .videoRect)
        launchedAt = try c.decodeIfPresent(Double.self, forKey: .launchedAt)
        unjudged = try c.decodeIfPresent(Bool.self, forKey: .unjudged)
    }
}

/// Why a step did not settle before its deadline.
public enum SettleReason: String, Codable, Sendable, Equatable {
    /// The network, focus or idle gate never cleared.
    case appBusy
    /// The gate cleared, but consecutive frames never matched.
    case screenMoving
}

public struct RunStep: Codable, Sendable, Equatable {
    public var stepId: String
    public var status: StepStatus
    public var startedAt: Double?
    public var durationMs: Int?
    public var settled: Bool
    /// Nil whenever `settled` is true.
    public var settleReason: SettleReason?
    public var screenshot: Bool
    /// Thai, ready to show.
    public var error: String?
    public var expected: String?
    public var actual: String?
    public var requests: [RunRequest]
    public var events: [String]
    public var checks: [CheckResult]
    /// Recorded mode: requests the recorded data did not answer that then failed on the real API.
    public var dataMisses: [RunRequest]
    public var settledAt: Double?
    public var api: ApiDiff?
    /// Whether the frame of this step was settled; nil means the same as `settled`.
    public var frameSettled: Bool?
    /// The frame is not this step's own: copied from another step's, or the screen its focus check or press failed on.
    public var frameCopied: Bool = false
    public var screen: ScreenResult?
    public var player: PlayerState?
    public var playerEvents: [PlayerEvent]?
    public var videoRect: PlayerRect?
    /// When the key was pressed, on the clock of the events; nil without a press, and in runs made before this was kept.
    public var pressedAt: Double?

    public init(stepId: String, status: StepStatus = .pending, startedAt: Double? = nil, durationMs: Int? = nil,
                settled: Bool = true, settleReason: SettleReason? = nil, screenshot: Bool = false, error: String? = nil, expected: String? = nil,
                actual: String? = nil, requests: [RunRequest] = [], events: [String] = [],
                checks: [CheckResult] = [], dataMisses: [RunRequest] = [], settledAt: Double? = nil,
                api: ApiDiff? = nil, frameSettled: Bool? = nil, frameCopied: Bool = false, screen: ScreenResult? = nil,
                player: PlayerState? = nil, playerEvents: [PlayerEvent]? = nil, videoRect: PlayerRect? = nil,
                pressedAt: Double? = nil) {
        self.pressedAt = pressedAt
        self.player = player; self.playerEvents = playerEvents; self.videoRect = videoRect
        self.frameSettled = frameSettled; self.frameCopied = frameCopied; self.screen = screen
        self.stepId = stepId; self.status = status; self.startedAt = startedAt; self.durationMs = durationMs
        self.settled = settled; self.settleReason = settleReason; self.screenshot = screenshot; self.error = error; self.expected = expected
        self.actual = actual; self.requests = requests; self.events = events; self.checks = checks
        self.dataMisses = dataMisses; self.settledAt = settledAt; self.api = api
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stepId = try c.decode(String.self, forKey: .stepId)
        status = try c.decode(StepStatus.self, forKey: .status)
        startedAt = try c.decodeIfPresent(Double.self, forKey: .startedAt)
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        settled = try c.decode(Bool.self, forKey: .settled)
        settleReason = try c.decodeIfPresent(SettleReason.self, forKey: .settleReason)
        screenshot = try c.decode(Bool.self, forKey: .screenshot)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        expected = try c.decodeIfPresent(String.self, forKey: .expected)
        actual = try c.decodeIfPresent(String.self, forKey: .actual)
        requests = try c.decode([RunRequest].self, forKey: .requests)
        events = try c.decode([String].self, forKey: .events)
        checks = try c.decodeIfPresent([CheckResult].self, forKey: .checks) ?? []
        dataMisses = try c.decodeIfPresent([RunRequest].self, forKey: .dataMisses) ?? []
        settledAt = try c.decodeIfPresent(Double.self, forKey: .settledAt)
        api = try c.decodeIfPresent(ApiDiff.self, forKey: .api)
        frameSettled = try c.decodeIfPresent(Bool.self, forKey: .frameSettled)
        frameCopied = try c.decodeIfPresent(Bool.self, forKey: .frameCopied) ?? false
        screen = try c.decodeIfPresent(ScreenResult.self, forKey: .screen)
        player = try c.decodeIfPresent(PlayerState.self, forKey: .player)
        playerEvents = try c.decodeIfPresent([PlayerEvent].self, forKey: .playerEvents)
        videoRect = try c.decodeIfPresent(PlayerRect.self, forKey: .videoRect)
        pressedAt = try c.decodeIfPresent(Double.self, forKey: .pressedAt)
    }
}

public struct RunSummary: Codable, Sendable, Equatable {
    public var id: String
    public var status: RunStatus
    public var startedAt: Double
    public var finishedAt: Double?
    public var passed: Int
    public var failed: Int
    public var unsettled: Int
    /// A check on the opening screen failed; `failed` counts steps only.
    public var launchFailed: Bool
    /// Screens (steps and the opening screen) that matched / differed from their baseline.
    public var screensMatch: Int
    public var screensDiffer: Int

    public init(id: String, status: RunStatus, startedAt: Double, finishedAt: Double?,
                passed: Int, failed: Int, unsettled: Int, launchFailed: Bool = false,
                screensMatch: Int = 0, screensDiffer: Int = 0) {
        self.screensMatch = screensMatch; self.screensDiffer = screensDiffer
        self.id = id; self.status = status; self.startedAt = startedAt; self.finishedAt = finishedAt
        self.passed = passed; self.failed = failed; self.unsettled = unsettled; self.launchFailed = launchFailed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        status = try c.decode(RunStatus.self, forKey: .status)
        startedAt = try c.decode(Double.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Double.self, forKey: .finishedAt)
        passed = try c.decode(Int.self, forKey: .passed)
        failed = try c.decode(Int.self, forKey: .failed)
        unsettled = try c.decode(Int.self, forKey: .unsettled)
        launchFailed = try c.decodeIfPresent(Bool.self, forKey: .launchFailed) ?? false
        screensMatch = try c.decodeIfPresent(Int.self, forKey: .screensMatch) ?? 0
        screensDiffer = try c.decodeIfPresent(Int.self, forKey: .screensDiffer) ?? 0
    }
}

public struct TestRun: Codable, Sendable, Equatable {
    public var schema: Int = 1
    /// `r-` + 8 hex.
    public var id: String
    public var testId: String
    public var bundleId: String
    public var udid: String
    public var device: String
    public var osVersion: String
    public var startedAt: Double
    public var finishedAt: Double?
    public var status: RunStatus
    public var error: String?
    public var steps: [RunStep]
    /// Calls made between launch and the first step.
    public var launch: RunLaunch?
    /// What the screens of this run were compared under.
    public var screenInputs: ScreenInputs?
    /// Screen comparison is still running after the steps finished.
    public var screensPending: Bool = false
    /// Something about the run QA should know, though it did not fail it.
    public var warning: String?

    public init(schema: Int = 1, id: String, testId: String, bundleId: String, udid: String, device: String,
                osVersion: String, startedAt: Double, finishedAt: Double? = nil, status: RunStatus,
                error: String? = nil, steps: [RunStep], launch: RunLaunch? = nil,
                screenInputs: ScreenInputs? = nil, screensPending: Bool = false,
                warning: String? = nil) {
        self.warning = warning
        self.screenInputs = screenInputs; self.screensPending = screensPending
        self.schema = schema; self.id = id; self.testId = testId; self.bundleId = bundleId; self.udid = udid
        self.device = device; self.osVersion = osVersion; self.startedAt = startedAt
        self.finishedAt = finishedAt; self.status = status; self.error = error; self.steps = steps; self.launch = launch
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(Int.self, forKey: .schema)
        id = try c.decode(String.self, forKey: .id)
        testId = try c.decode(String.self, forKey: .testId)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        udid = try c.decode(String.self, forKey: .udid)
        device = try c.decode(String.self, forKey: .device)
        osVersion = try c.decode(String.self, forKey: .osVersion)
        startedAt = try c.decode(Double.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Double.self, forKey: .finishedAt)
        status = try c.decode(RunStatus.self, forKey: .status)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        steps = try c.decode([RunStep].self, forKey: .steps)
        launch = try c.decodeIfPresent(RunLaunch.self, forKey: .launch)
        screenInputs = try c.decodeIfPresent(ScreenInputs.self, forKey: .screenInputs)
        screensPending = try c.decodeIfPresent(Bool.self, forKey: .screensPending) ?? false
        warning = try c.decodeIfPresent(String.self, forKey: .warning)
    }

    public var summary: RunSummary {
        let screens = steps.compactMap(\.screen) + [launch?.screen].compactMap { $0 }
        return RunSummary(id: id, status: status, startedAt: startedAt, finishedAt: finishedAt,
                   passed: steps.filter { $0.status == .passed }.count,
                   failed: steps.filter { $0.status == .failed }.count,
                   unsettled: steps.filter { $0.status == .passed && !$0.settled }.count,
                   launchFailed: launch?.checks.contains { !$0.passed } ?? false,
                   screensMatch: screens.filter { $0.status == .match }.count,
                   screensDiffer: screens.filter { $0.status == .differs }.count)
    }
}

public enum RunPhase: String, Codable, Sendable, Equatable { case preparing, launching, playing }

public struct RunProgress: Codable, Sendable, Equatable {
    public var udid: String
    public var bundleId: String
    /// Test ids.
    public var queue: [String]
    public var index: Int
    public var phase: RunPhase
    public var current: TestRun?
    /// Keyed by test id.
    public var finished: [String: RunSummary]

    public init(udid: String, bundleId: String, queue: [String], index: Int = 0, phase: RunPhase = .preparing,
                current: TestRun? = nil, finished: [String: RunSummary] = [:]) {
        self.udid = udid; self.bundleId = bundleId; self.queue = queue; self.index = index
        self.phase = phase; self.current = current; self.finished = finished
    }
}
