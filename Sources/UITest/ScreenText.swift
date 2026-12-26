import Foundation

public struct ScreenElement: Codable, Sendable, Equatable {
    /// The label; the value when there is no label.
    public var text: String
    /// Only when there is a label too, and it differs.
    public var value: String?
    public var identifier: String?
    /// "button", "image", "header", "text" or "other".
    public var kind: String
    public var focused: Bool
    public var selected: Bool
    /// What a `Check` takes as `element`.
    public var element: StepTarget

    public init(text: String, value: String? = nil, identifier: String? = nil, kind: String, focused: Bool = false,
                selected: Bool = false, element: StepTarget) {
        self.text = text; self.value = value; self.identifier = identifier; self.kind = kind
        self.focused = focused; self.selected = selected; self.element = element
    }
}

/// A snapshot as the texts a person would read off the screen, in reading order.
public enum ScreenText {
    public static let limit = 200

    public static func focus(_ s: AXSnapshot) -> StepTarget? {
        s.focus.map { AXMatch.target(forFocus: $0, in: s.nodes) }
    }

    /// `left`: how many more there were than `limit`.
    public static func elements(_ s: AXSnapshot, width: Double = 1920, height: Double = 1080)
        -> (items: [ScreenElement], left: Int) {
        let focus = focus(s)
        var source = s.focus.flatMap { AXMatch.source(forFocus: $0, in: s.nodes) }
        var nodes = s.nodes.filter { onScreen($0.frame, width, height) }
        // A focus whose source would not be listed (off screen, no text) is listed as the target itself.
        if let target = focus, let n = source, !(onScreen(n.frame, width, height)
            && (text(n.label) != nil || text(n.value) != nil || nonEmpty(n.identifier) != nil)) {
            let made = AXNode(label: target.label, value: nil, identifier: target.identifier, traits: 0,
                              frame: target.frame)
            nodes.append(made)
            source = made
        }
        var items: [ScreenElement] = []
        for n in readingOrder(nodes, tall: height / 2) {
            let label = text(n.label), value = text(n.value), identifier = nonEmpty(n.identifier)
            let focused = n == source
            guard focused || label != nil || value != nil else { continue }
            let shown = label ?? value ?? ""
            if let i = items.firstIndex(where: {
                $0.text == shown && $0.identifier == identifier && $0.element.frame == n.frame
            }) {
                if focused { items[i].focused = true }
                continue
            }
            items.append(ScreenElement(
                text: shown, value: label != nil && value != label ? value : nil, identifier: identifier,
                kind: kind(n.traits), focused: focused, selected: n.traits & 8 != 0,
                element: StepTarget(identifier: identifier, label: nonEmpty(n.label), frame: n.frame)))
        }
        // A Check saves the focus target: on a card, the card's frame, not its caption's.
        if let focus, let i = items.firstIndex(where: \.focused) { items[i].element = focus }
        guard items.count > limit else { return (items, 0) }
        var kept = Array(items.prefix(limit))
        if let cut = items.dropFirst(limit).first(where: \.focused) { kept[limit - 1] = cut }
        return (kept, items.count - limit)
    }

    /// Rows from the top, each from the left. A node is in a row while its vertical centre is inside the row's first,
    /// unless the first is taller by more than `tall`: a background is no row.
    private static func readingOrder(_ nodes: [AXNode], tall: Double) -> [AXNode] {
        var rows: [[(offset: Int, element: AXNode)]] = []
        for n in nodes.enumerated().sorted(by: { ($0.element.frame.y, $0.offset) < ($1.element.frame.y, $1.offset) }) {
            if let first = rows.last?.first?.element.frame, n.element.frame.center.1 <= first.y + first.h,
               first.h - n.element.frame.h <= tall {
                rows[rows.count - 1].append(n)
            } else {
                rows.append([n])
            }
        }
        return rows.flatMap { row in
            row.sorted { ($0.element.frame.x, $0.offset) < ($1.element.frame.x, $1.offset) }.map(\.element)
        }
    }

    private static func onScreen(_ f: Rect, _ width: Double, _ height: Double) -> Bool {
        f.w > 0 && f.h > 0 && f.x < width && f.y < height && f.x + f.w > 0 && f.y + f.h > 0
    }

    private static func kind(_ traits: UInt64) -> String {
        let kinds: [(UInt64, String)] = [(0x10000, "header"), (1, "button"), (4, "image"), (64, "text")]
        return kinds.first { traits & $0.0 != 0 }?.1 ?? "other"
    }

    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }

    /// Whitespace alone is no text.
    private static func text(_ s: String?) -> String? {
        s?.allSatisfy(\.isWhitespace) ?? true ? nil : s
    }
}
