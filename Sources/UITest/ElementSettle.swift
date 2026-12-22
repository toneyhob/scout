/// Tells when a screen with a playing video, whose frames never match, has come to rest: by its elements.
public enum ElementSettle {
    /// The same elements in the same order, with the same one focused. Positions, values and the times in labels do not
    /// count: a progress bar moves while the video plays.
    public static func same(_ a: AXSnapshot, _ b: AXSnapshot) -> Bool {
        a.nodes.count == b.nodes.count
            && zip(a.nodes, b.nodes).allSatisfy { $0.identifier == $1.identifier && sameText($0.label, $1.label) }
            && sameFocus(a, b)
    }

    private static func sameText(_ a: String?, _ b: String?) -> Bool {
        a == b || a.map(StepTarget.withoutTimes) == b.map(StepTarget.withoutTimes)
    }

    private static func sameFocus(_ a: AXSnapshot, _ b: AXSnapshot) -> Bool {
        guard let x = a.focus, let y = b.focus else { return a.focus == nil && b.focus == nil }
        // Several elements can have the same text, so the place in the list counts too.
        func index(_ frame: Rect, _ s: AXSnapshot) -> Int? { s.nodes.firstIndex { $0.frame.approxEquals(frame) } }
        guard index(x, a) == index(y, b) else { return false }
        let from = AXMatch.target(forFocus: x, in: a.nodes), to = AXMatch.target(forFocus: y, in: b.nodes)
        return from.identifier == to.identifier && sameText(from.label, to.label)
    }
}
