import Foundation

public enum ScreenStatus: String, Codable, Sendable, Equatable { case match, differs, skipped, noBaseline, newBaseline }

/// Why a step's screen was not compared with its baseline.
public enum ScreenSkipReason: String, Codable, Sendable, Equatable { case editedData, renamed, notPlayed, video }

public enum SpotKind: String, Codable, Sendable, Equatable { case focusMoved, moved, missing, appeared, relabeled, changed }

/// One region of a screen that differs from its baseline.
public struct ScreenSpot: Codable, Sendable, Equatable {
    /// Fractions 0…1 of the image.
    public var x, y, w, h: Double
    public var changedPercent: Double
    public var kind: SpotKind
    public var a: String?
    public var b: String?
    /// Points, after minus before.
    public var dx: Double?
    public var dy: Double?

    public init(x: Double, y: Double, w: Double, h: Double, changedPercent: Double, kind: SpotKind,
                a: String? = nil, b: String? = nil, dx: Double? = nil, dy: Double? = nil) {
        self.x = x; self.y = y; self.w = w; self.h = h; self.changedPercent = changedPercent
        self.kind = kind; self.a = a; self.b = b; self.dx = dx; self.dy = dy
    }
}

public struct ScreenResult: Codable, Sendable, Equatable {
    public var status: ScreenStatus
    public var skip: ScreenSkipReason?
    public var diffPercent: Double?
    public var maskedPercent: Double?
    public var spots: [ScreenSpot]
    public var sizeMismatch: Bool
    public var realApi: Bool
    /// "recording", or the id of the run the baseline came from.
    public var baseline: String?

    public init(status: ScreenStatus, skip: ScreenSkipReason? = nil, diffPercent: Double? = nil,
                maskedPercent: Double? = nil, spots: [ScreenSpot] = [], sizeMismatch: Bool = false,
                realApi: Bool = false, baseline: String? = nil) {
        self.status = status; self.skip = skip; self.diffPercent = diffPercent; self.maskedPercent = maskedPercent
        self.spots = spots; self.sizeMismatch = sizeMismatch; self.realApi = realApi; self.baseline = baseline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(ScreenStatus.self, forKey: .status)
        skip = try c.decodeIfPresent(ScreenSkipReason.self, forKey: .skip)
        diffPercent = try c.decodeIfPresent(Double.self, forKey: .diffPercent)
        maskedPercent = try c.decodeIfPresent(Double.self, forKey: .maskedPercent)
        spots = try c.decodeIfPresent([ScreenSpot].self, forKey: .spots) ?? []
        sizeMismatch = try c.decodeIfPresent(Bool.self, forKey: .sizeMismatch) ?? false
        realApi = try c.decodeIfPresent(Bool.self, forKey: .realApi) ?? false
        baseline = try c.decodeIfPresent(String.self, forKey: .baseline)
    }
}

/// What a run compared its screens with, kept so a later look at the run explains its verdicts.
public struct ScreenInputs: Codable, Sendable, Equatable {
    public var editedEndpoints: [String]
    public var maxDiffPercent: Double
    public var minSpotPercent: Double

    public init(editedEndpoints: [String], maxDiffPercent: Double, minSpotPercent: Double) {
        self.editedEndpoints = editedEndpoints; self.maxDiffPercent = maxDiffPercent
        self.minSpotPercent = minSpotPercent
    }
}

/// Decides whether a step's screen is left out of the comparison with its baseline.
public enum ScreenSkip {
    /// `stepRequests` are already the step's window. `frame` is whether the step has a frame; `copied` whether that
    /// frame is not the step's own. `previous` is the recorded snapshot of the screen `checksBefore` ran on, `recorded`
    /// the step's own.
    public static func reason(stepRequests: [RunRequest], editedEndpoints: Set<String>, checksBefore: [Check],
                              ownChecks: [Check], previous: AXSnapshot?, recorded: AXSnapshot?, frame: Bool,
                              copied: Bool) -> ScreenSkipReason? {
        if !frame || copied { return .notPlayed }
        if stepRequests.contains(where: { editedEndpoints.contains($0.endpoint) }) { return .editedData }
        if checksBefore.contains(where: { c in
            guard c.kind == .textIs, let element = c.element, let label = element.label, let want = c.text,
                  !want.isEmpty else { return false }
            // The text the recording showed there (value first); without it, the element's label.
            var old = label
            if let previous, let n = node(for: element, in: previous.nodes) { old = text(of: n) ?? label }
            guard old != want else { return false }
            // A rename changes this screen only if this screen showed the old text.
            guard let recorded else { return true }
            return recorded.nodes.contains { $0.label == old || $0.value == old }
        }) { return .renamed }
        if let recorded, ownChecks.contains(where: { c in
            guard c.kind == .textIs, let want = c.text, !want.isEmpty, let element = c.element,
                  let node = node(for: element, in: recorded.nodes) else { return false }
            return text(of: node) != want
        }) { return .renamed }
        return nil
    }

    private static func text(of n: AXNode) -> String? {
        let value = (n.value?.isEmpty ?? true) ? nil : n.value
        return value ?? ((n.label?.isEmpty ?? true) ? nil : n.label)
    }

    private static func node(for e: StepTarget, in nodes: [AXNode]) -> AXNode? {
        if let id = e.identifier, !id.isEmpty, let n = nodes.first(where: { $0.identifier == id }) { return n }
        if let label = e.label, !label.isEmpty, let n = nodes.first(where: { $0.label == label }) { return n }
        return nodes.first { $0.frame.approxEquals(e.frame, tolerance: 4) }
    }
}

/// Names what changed inside a differing region, from the accessibility snapshots on either side.
public enum ScreenExplain {
    /// Origin or size moved by more than this many points counts as moved.
    private static let moveTolerance = 1.0

    /// `box` is in points. Priority: focus moved, moved, relabeled, missing, appeared; else `.changed`.
    /// A change wholly inside one of `leaveOut` (the video) names nothing: a clock or subtitles there change by themselves.
    public static func spot(box: Rect, before: AXSnapshot?, after: AXSnapshot?, leaveOut: [Rect] = [])
        -> (kind: SpotKind, a: String?, b: String?, dx: Double?, dy: Double?) {
        let changed: (kind: SpotKind, a: String?, b: String?, dx: Double?, dy: Double?) = (.changed, nil, nil, nil, nil)
        guard let before, let after else { return changed }

        func leftOut(_ r: Rect) -> Bool { leaveOut.contains { contains($0, r) } }
        if let bf = before.focus, let af = after.focus, overlap(bf, box) > 0 || overlap(af, box) > 0,
           !(leftOut(bf) && leftOut(af)) {
            let from = AXMatch.target(forFocus: bf, in: before.nodes)
            let to = AXMatch.target(forFocus: af, in: after.nodes)
            if (from.label != nil || to.label != nil) && !from.sameElement(as: to) {
                return (.focusMoved, from.label, to.label, nil, nil)
            }
        }

        func inBox(_ nodes: [AXNode]) -> [AXNode] {
            nodes.filter { !($0.label ?? "").isEmpty && overlap($0.frame, box) > 0 }
        }
        func target(_ n: AXNode) -> StepTarget {
            StepTarget(identifier: (n.identifier ?? "").isEmpty ? nil : n.identifier, label: n.label, frame: n.frame)
        }
        func weight(_ n: AXNode) -> Double { overlap(n.frame, box) }
        var unmatchedAfter = inBox(after.nodes)
        var unmatchedBefore: [AXNode] = []
        var moved: [(before: AXNode, after: AXNode)] = []
        for b in inBox(before.nodes) {
            if let i = unmatchedAfter.firstIndex(where: { target(b).sameElement(as: target($0)) }) {
                let a = unmatchedAfter.remove(at: i)
                if leftOut(a.frame) && leftOut(b.frame) { continue }
                let dx = a.frame.x - b.frame.x, dy = a.frame.y - b.frame.y
                if abs(dx) > moveTolerance || abs(dy) > moveTolerance
                    || abs(a.frame.w - b.frame.w) > moveTolerance || abs(a.frame.h - b.frame.h) > moveTolerance {
                    moved.append((b, a))
                }
            } else {
                unmatchedBefore.append(b)
            }
        }

        if let m = moved.max(by: { max(weight($0.before), weight($0.after)) < max(weight($1.before), weight($1.after)) }) {
            return (.moved, m.before.label, nil, m.after.frame.x - m.before.frame.x, m.after.frame.y - m.before.frame.y)
        }
        var relabeled: [(before: AXNode, after: AXNode)] = []
        var gone: [AXNode] = []
        for b in unmatchedBefore {
            if let i = unmatchedAfter.firstIndex(where: { $0.frame.approxEquals(b.frame, tolerance: 4) }) {
                let a = unmatchedAfter.remove(at: i)
                if !(leftOut(a.frame) && leftOut(b.frame)) { relabeled.append((b, a)) }
            } else if !leftOut(b.frame) {
                gone.append(b)
            }
        }
        if let r = relabeled.max(by: { weight($0.before) < weight($1.before) }) {
            return (.relabeled, r.before.label, r.after.label, nil, nil)
        }
        if let g = gone.max(by: { weight($0) < weight($1) }) { return (.missing, g.label, nil, nil, nil) }
        if let a = unmatchedAfter.filter({ !leftOut($0.frame) }).max(by: { weight($0) < weight($1) }) {
            return (.appeared, a.label, nil, nil, nil)
        }
        return changed
    }

    private static func contains(_ outer: Rect, _ r: Rect) -> Bool {
        r.x >= outer.x && r.y >= outer.y && r.x + r.w <= outer.x + outer.w && r.y + r.h <= outer.y + outer.h
    }

    private static func overlap(_ a: Rect, _ b: Rect) -> Double {
        let w = min(a.x + a.w, b.x + b.w) - max(a.x, b.x)
        let h = min(a.y + a.h, b.y + b.h) - max(a.y, b.y)
        return w > 0 && h > 0 ? w * h : 0
    }
}
