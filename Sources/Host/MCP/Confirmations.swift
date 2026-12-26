import Foundation

/// The one-time codes of tools that ask first: work is lost only after a second call that carries the code of the first.
actor Confirmations {
    static let minutes = 10

    private struct Key: Hashable { var tool, target: String }
    private struct Ask { var code, impact: String; var expires: Date }

    /// Only the newest code of a tool and target counts, so an older one can't allow a second change.
    private var asks: [Key: Ask] = [:]
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// Nil when `code` allows it now, once. Otherwise what to answer: `impact`, a new code, and "ask the person first".
    func check(tool: String, target: String, impact: String, code: String?) -> String? {
        let key = Key(tool: tool, target: target)
        if let ask = asks.removeValue(forKey: key), ask.code == code, ask.impact == impact, now() < ask.expires { return nil }
        let new = String(UUID().uuidString.prefix(8)).lowercased()
        asks[key] = Ask(code: new, impact: impact, expires: now() + Double(Self.minutes * 60))
        return (code == nil ? "" : "That code doesn't allow this: it was used, is too old, or was for something else.\n") + """
            \(impact)
            Nothing has changed yet. Ask the person first. If they agree, call \(tool) again with the same inputs and \
            code "\(new)". It works once, for \(Self.minutes) minutes.
            """
    }
}

/// How long an answer gets, in UTF-8 bytes.
let textLimit = 20_000

/// `s`, or its start in at most `limit` UTF-8 bytes and a note. Mask before this: a cut can hide where a secret starts.
func shorten(_ s: String, limit: Int = textLimit) -> String {
    let size = s.utf8.count
    guard size > limit else { return s }
    var kept = 0
    let start = s.prefix {
        guard kept + $0.utf8.count <= limit else { return false }
        kept += $0.utf8.count
        return true
    }
    return start + "\n[cut here: this is the first \(kept) of \(size) bytes]"
}
