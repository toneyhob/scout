import Foundation

extension RunRequest {
    /// The `Endpoint` key this request is counted under.
    public var endpoint: String {
        Endpoint.key(method: method ?? "GET", host: host ?? "", path: path ?? "", op: op)
    }
}

/// The endpoints a recorded window called, and whether the recording could cut the window at its settle time.
public struct StepBaseline: Sendable, Equatable {
    public var endpoints: Set<String>
    public var cut: Bool

    public init(endpoints: Set<String>, cut: Bool) {
        self.endpoints = endpoints; self.cut = cut
    }
}

public struct ApiBaseline: Sendable, Equatable {
    public var launch: StepBaseline?
    /// Keyed by step id; a step without a screen file has no entry.
    public var steps: [String: StepBaseline]
    public var background: Set<String>

    public init(launch: StepBaseline?, steps: [String: StepBaseline], background: Set<String>) {
        self.launch = launch; self.steps = steps; self.background = background
    }
}

/// Compares the endpoints a replay called against the recording, window by window.
public enum ApiCompare {
    /// Endpoint keys of the requests that started by `until`; requests without a time are always kept.
    public static func endpoints(_ requests: [RunRequest], until: Double?) -> Set<String> {
        Set(requests.filter { r in
            guard let until, let ts = r.ts else { return true }
            return ts <= until
        }.map(\.endpoint))
    }

    /// Endpoints called in more than half of the steps, and in at least three.
    public static func autoBackground(_ steps: [[RunRequest]]) -> Set<String> {
        var count: [String: Int] = [:]
        for step in steps { for key in Set(step.map(\.endpoint)) { count[key, default: 0] += 1 } }
        return Set(count.filter { $0.value * 2 > steps.count && $0.value >= 3 }.keys)
    }

    public static func background(auto: Set<String>, overrides: [String: Bool]) -> Set<String> {
        auto.subtracting(overrides.filter { !$0.value }.keys).union(overrides.filter { $0.value }.keys)
    }

    public static func baseline(launch: StepScreen?, steps: [(id: String, screen: StepScreen)],
                                overrides: [String: Bool]) -> ApiBaseline {
        func bucket(_ s: StepScreen) -> StepBaseline {
            StepBaseline(endpoints: endpoints(s.requests, until: s.settledAt), cut: s.settledAt != nil)
        }
        let auto = autoBackground(steps.map(\.screen.requests))
        return ApiBaseline(launch: launch.map(bucket),
                           steps: Dictionary(steps.map { ($0.id, bucket($0.screen)) }, uniquingKeysWith: { _, last in last }),
                           background: background(auto: auto, overrides: overrides))
    }

    /// Nil when there is no recording to compare with.
    public static func diff(_ requests: [RunRequest], until: Double?, baseline: StepBaseline?,
                            background: Set<String>) -> ApiDiff? {
        guard let baseline else { return nil }
        let now = endpoints(requests, until: until).subtracting(background)
        let recorded = baseline.endpoints.subtracting(background)
        return ApiDiff(extra: now.subtracting(recorded).sorted(), missing: recorded.subtracting(now).sorted(),
                       background: Set(requests.map(\.endpoint)).intersection(background).sorted(), cut: baseline.cut)
    }
}
