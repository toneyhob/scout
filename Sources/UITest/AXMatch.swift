import Foundation

public enum AXMatch {
    /// Maximum gap (points) between the focus frame's bottom and a label below it.
    private static let belowReach = 60.0
    /// Share of their joint area a node and the focus frame have in common when the node is the focused element itself,
    /// drawn a little larger or smaller than its focus frame.
    private static let sameArea = 0.8

    /// Resolves the element a focus frame belongs to. The frame is always kept; label and identifier are best effort.
    /// Visible text wins over asset names: the rules run over non-asset labels first, then over asset-like ones.
    public static func target(forFocus frame: Rect, in nodes: [AXNode]) -> StepTarget {
        guard let n = source(forFocus: frame, in: nodes) else { return StepTarget(frame: frame) }
        return StepTarget(identifier: nonEmpty(n.identifier), label: nonEmpty(n.label), frame: frame)
    }

    /// The node `target` takes its label and identifier from.
    static func source(forFocus frame: Rect, in nodes: [AXNode]) -> AXNode? {
        let plain = nodes.filter { !isAssetLike($0.label) }
        let exactPool = nodes.filter { !isAssetLike($0.label) || nonEmpty($0.identifier) != nil }
        if let hit = match(frame, exactPool: exactPool, labelPool: plain) { return hit }
        let assets = nodes.filter { isAssetLike($0.label) }
        return match(frame, exactPool: assets, labelPool: assets)
    }

    /// Lowercase snake_case with an underscore (`ic_add`) is an image asset name, not text a person reads.
    static func isAssetLike(_ label: String?) -> Bool {
        guard let label, !label.isEmpty else { return false }
        return label.range(of: "^[a-z][a-z0-9]*(_[a-z0-9]+)+$", options: .regularExpression) != nil
    }

    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }

    /// The node that takes up nearly the same area as `frame`; the closest when there are several.
    static func filling(_ frame: Rect, in nodes: [AXNode]) -> AXNode? {
        func share(_ r: Rect) -> Double {
            let w = min(r.x + r.w, frame.x + frame.w) - max(r.x, frame.x)
            let h = min(r.y + r.h, frame.y + frame.h) - max(r.y, frame.y)
            guard w > 0, h > 0 else { return 0 }
            return w * h / (r.w * r.h + frame.w * frame.h - w * h)
        }
        return nodes.filter { share($0.frame) >= sameArea }.max { share($0.frame) < share($1.frame) }
    }

    /// Rules 1-4 over the given pools; nil when none matches: the same frame, nearly the same area (a text behind the
    /// element can lie inside the frame too), the topmost inside, the nearest just below.
    private static func match(_ frame: Rect, exactPool: [AXNode], labelPool: [AXNode]) -> AXNode? {
        let labelled = labelPool.filter { nonEmpty($0.label) != nil }

        if let exact = exactPool.first(where: {
            $0.frame.approxEquals(frame) && (nonEmpty($0.label) != nil || nonEmpty($0.identifier) != nil)
        }) {
            return exact
        }
        if let filling = filling(frame, in: labelled) { return filling }
        let inside = labelled.filter { frame.contains($0.frame.center) }
            .min { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }
        if let inside { return inside }

        let bottom = frame.y + frame.h
        let below = labelled.filter {
            $0.frame.y >= bottom && $0.frame.y <= bottom + belowReach
                && $0.frame.x < frame.x + frame.w && $0.frame.x + $0.frame.w > frame.x
        }.min { $0.frame.y < $1.frame.y }
        return below
    }

    public static func describe(_ step: Step) -> String {
        guard case .press(let key) = step.action else { return "" }
        guard let target = step.target else { return key.rawValue }
        return "\(target.describe) → \(key.rawValue)"
    }
}

extension StepTarget {
    /// This target with the name of its element on the screen it was recorded on. Older recordings can hold the name of
    /// a text behind the element: one that lies inside the frame while another node fills it.
    public func corrected(by recorded: AXSnapshot?) -> StepTarget {
        guard identifier == nil, let label, let recorded,
              recorded.nodes.contains(where: { $0.label == label && frame.contains($0.frame.center) }) else { return self }
        let named = AXMatch.target(forFocus: frame, in: recorded.nodes)
        guard named.label != label, let source = AXMatch.source(forFocus: frame, in: recorded.nodes),
              AXMatch.filling(frame, in: [source]) != nil else { return self }
        return named
    }
}
