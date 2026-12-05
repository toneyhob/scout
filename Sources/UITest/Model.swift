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
    public var ts: Double

    public init(id: String, action: StepAction, target: StepTarget? = nil, screenshot: Bool = false, ts: Double = 0) {
        self.id = id; self.action = action; self.target = target
        self.screenshot = screenshot; self.ts = ts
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

    public init(schema: Int = 1, id: String, name: String, bundleId: String, platform: String, device: String,
                osVersion: String, createdAt: Double, updatedAt: Double, steps: [Step]) {
        self.schema = schema; self.id = id; self.name = name; self.bundleId = bundleId
        self.platform = platform; self.device = device; self.osVersion = osVersion
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.steps = steps
    }
}

public struct TestSummary: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var bundleId: String
    public var stepCount: Int
    public var updatedAt: Double

    public init(id: String, name: String, bundleId: String, stepCount: Int, updatedAt: Double) {
        self.id = id; self.name = name; self.bundleId = bundleId
        self.stepCount = stepCount; self.updatedAt = updatedAt
    }
}
