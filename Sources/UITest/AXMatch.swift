import Foundation

public enum AXMatch {
    /// Maximum gap (points) between the focus frame's bottom and a label below it.
    private static let belowReach = 60.0

    /// Resolves the element a focus frame belongs to. The frame is always kept; label and identifier are best effort.
    public static func target(forFocus frame: Rect, in nodes: [AXNode]) -> StepTarget {
        func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }
        func make(_ n: AXNode?) -> StepTarget {
            StepTarget(identifier: nonEmpty(n?.identifier), label: nonEmpty(n?.label), frame: frame)
        }
        let labelled = nodes.filter { nonEmpty($0.label) != nil }

        if let exact = nodes.first(where: {
            $0.frame.approxEquals(frame) && (nonEmpty($0.label) != nil || nonEmpty($0.identifier) != nil)
        }) {
            return make(exact)
        }
        let inside = labelled.filter { frame.contains($0.frame.center) }
            .min { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }
        if let inside { return make(inside) }

        let bottom = frame.y + frame.h
        let below = labelled.filter {
            $0.frame.y >= bottom && $0.frame.y <= bottom + belowReach
                && $0.frame.x < frame.x + frame.w && $0.frame.x + $0.frame.w > frame.x
        }.min { $0.frame.y < $1.frame.y }
        return make(below)
    }

    public static func describe(_ step: Step) -> String {
        guard case .press(let key) = step.action else { return "" }
        guard let target = step.target else { return key.rawValue }
        if let label = target.label { return "\(key.rawValue) · \"\(label)\"" }
        return "\(key.rawValue) · (\(Int(target.frame.x.rounded())), \(Int(target.frame.y.rounded())))"
    }
}
