import Foundation

public enum ChangeAuthor: String, Codable, Sendable { case page, ai }

/// One edit of a test, as a report lists it.
public struct TestChange: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case checkAdded, checkChanged, checkRemoved, stepDeleted, rerecorded
        case mockOn, mockOff, answerEdited, answerRemoved
        case videoChanged, settingChanged, ignoreAdded, ignoreRemoved
        case screenAccepted
    }

    public var at: Double
    public var by: ChangeAuthor
    public var kind: Kind
    /// 1-based at the time of the change; 0 = opening screen.
    public var step: Int?
    /// screenAccepted: the step's id, which stays when its number changes.
    public var stepId: String?
    /// Label of the step's element.
    public var element: String?
    /// Endpoint, ignored address, or a `TestSettings` key such as "stepTimeout".
    public var subject: String?
    /// `Check.describe`, number or video, before.
    public var from: String?
    public var to: String?
    /// screenAccepted.
    public var run: String?
    /// Whether the change can hide a failure.
    public var weakens: Bool

    public init(at: Double, by: ChangeAuthor, kind: Kind, step: Int? = nil, stepId: String? = nil, element: String? = nil,
                subject: String? = nil, from: String? = nil, to: String? = nil, run: String? = nil, weakens: Bool) {
        self.at = at; self.by = by; self.kind = kind; self.step = step; self.stepId = stepId; self.element = element
        self.subject = subject; self.from = from; self.to = to; self.run = run; self.weakens = weakens
    }
}

/// An entry of a stored list of changes.
public struct StoredChange: Decodable, Sendable {
    /// Nil when this version can't read it: a newer SCOUT wrote it.
    public var change: TestChange?

    public init(from decoder: Decoder) throws { change = try? TestChange(from: decoder) }
}

public enum TestChanges {
    public static func diff(from old: UITestCase, to new: UITestCase, at: Double, by: ChangeAuthor) -> [TestChange] {
        var changes: [TestChange] = []
        func add(_ kind: TestChange.Kind, weakens: Bool, on screen: Screen? = nil, subject: String? = nil,
                 from: String? = nil, to: String? = nil) {
            changes.append(TestChange(at: at, by: by, kind: kind, step: screen?.number, element: screen?.element,
                                      subject: subject, from: from, to: to, weakens: weakens))
        }

        let before = screens(old), after = screens(new)
        for screen in before {
            guard let now = after.first(where: { $0.id == screen.id }) else {
                add(.stepDeleted, weakens: true, on: screen)
                continue
            }
            for check in screen.checks where !now.checks.contains(where: { $0.id == check.id }) {
                add(.checkRemoved, weakens: true, on: screen, from: check.describe)
            }
        }
        for screen in after {
            let was = before.first { $0.id == screen.id }?.checks ?? []
            // A `textIs` can rename the focus the next press looks for (`StepTarget.renamed`).
            let next = screen.number < new.steps.count ? new.steps[screen.number].target : nil
            let renames = next?.renamed(by: screen.checks).label != next?.renamed(by: was).label
            func renamesNext(_ check: Check?) -> Bool {
                renames && check?.kind == .textIs && check?.element?.label == next?.label
            }
            for check in screen.checks {
                guard let old = was.first(where: { $0.id == check.id }) else {
                    add(.checkAdded, weakens: renamesNext(check), on: screen, to: check.describe)
                    continue
                }
                if old != check {
                    let (from, to) = texts(old, check)
                    add(.checkChanged, weakens: loosens(old, check) || renamesNext(old) || renamesNext(check), on: screen,
                        from: from, to: to)
                }
            }
        }

        let a = old.settings ?? TestSettings(), b = new.settings ?? TestSettings()
        func list(_ path: KeyPath<TestSettings, [String]>, added: TestChange.Kind, removed: TestChange.Kind,
                  addedWeakens: Bool) {
            for item in b[keyPath: path] where !a[keyPath: path].contains(item) {
                add(added, weakens: addedWeakens, subject: item)
            }
            for item in a[keyPath: path] where !b[keyPath: path].contains(item) {
                add(removed, weakens: false, subject: item)
            }
        }
        func number(_ key: String, _ path: KeyPath<TestSettings, Double>, higherWeakens: Bool, anyWeakens: Bool = false) {
            let x = a[keyPath: path], y = b[keyPath: path]
            guard x != y else { return }
            add(.settingChanged, weakens: anyWeakens || higherWeakens && y > x, subject: key,
                from: TestSettings.format(x), to: TestSettings.format(y))
        }
        func text(_ key: String, _ path: KeyPath<TestSettings, [String]>) {
            let x = a[keyPath: path], y = b[keyPath: path]
            guard x != y else { return }
            // An empty list brings the defaults back.
            let weakens = y.contains { !x.contains($0) } || y.isEmpty && !x.isEmpty
            add(.settingChanged, weakens: weakens, subject: key,
                from: x.joined(separator: ", "), to: y.joined(separator: ", "))
        }

        list(\.mockEndpoints, added: .mockOn, removed: .mockOff, addedWeakens: false)
        if video(a.player) != video(b.player) {
            let from = describe(video(a.player))
            var to = describe(video(b.player))
            // Only what the text leaves out of the URL differs.
            if from == to { to += " (URL changed)" }
            add(.videoChanged, weakens: false, from: from, to: to)
        }
        number("stepTimeout", \.stepTimeout, higherWeakens: true)
        number("launchTimeout", \.launchTimeout, higherWeakens: true)
        // The time of every check without a `within`, so as `within` it weakens either way.
        number("focusRecheck", \.focusRecheck, higherWeakens: true, anyWeakens: true)
        number("screenMaxDiffPercent", \.screenMaxDiffPercent, higherWeakens: true)
        number("screenMinSpotPercent", \.screenMinSpotPercent, higherWeakens: true)
        number("quiet", \.quiet, higherWeakens: false)
        number("selectGap", \.selectGap, higherWeakens: false)
        number("stableFor", \.stableFor, higherWeakens: false)
        number("idleHorizon", \.idleHorizon, higherWeakens: false)
        list(\.waitIgnore, added: .ignoreAdded, removed: .ignoreRemoved, addedWeakens: true)
        // Not background (false), then automatic (absent), then background (true): moving up ignores more.
        func rank(_ background: Bool?) -> Int { background.map { $0 ? 1 : -1 } ?? 0 }
        for key in Set(a.backgroundOverrides.keys).union(b.backgroundOverrides.keys).sorted() {
            let x = rank(a.backgroundOverrides[key]), y = rank(b.backgroundOverrides[key])
            if x != y { add(y > x ? .ignoreAdded : .ignoreRemoved, weakens: y > x, subject: key) }
        }
        text("dataExcludeHosts", \.dataExcludeHosts)
        text("volatileParams", \.volatileParams)
        return changes
    }

    /// False only when `new` cannot pass where `old` failed: every difference is one known to be stricter.
    public static func loosens(_ old: Check, _ new: Check) -> Bool {
        // `old` with each stricter value of `new` taken over; whatever still differs is not known to be stricter.
        var strict = old
        if old.kind == .textContains, new.kind == .textIs || new.kind == .textContains,
           (new.text ?? "").contains(old.text ?? "") {
            strict.kind = new.kind
            strict.text = new.text
        }
        let usual = PlayerCheckEval.defaultTolerance
        if (new.tolerance ?? usual) < (old.tolerance ?? usual) { strict.tolerance = new.tolerance }
        if old.compare == .atLeast, new.compare == .atLeast {
            if let a = old.number, let b = new.number, b > a { strict.number = b }
            if let a = old.seconds, let b = new.seconds, b > a { strict.seconds = b }
        }
        if old.compare == .atMost, new.compare == .atMost, let a = old.number, let b = new.number, b < a {
            strict.number = b
        }
        // Only loads can be counted exactly; `at` a position also passes short of it. Not from `atLeast`: `exactly` is
        // not polled, which can shorten what `noApiErrors` sees. No `within` is stricter: a check is dropped at its limit
        // with the result it had, and an at-end one sees less.
        if old.kind == .playerLoads, old.compare == .atMost, new.compare == .exactly {
            strict.compare = .exactly
        }
        let had = old.params ?? [:], has = new.params ?? [:]
        if has.count > had.count, had.allSatisfy({ has[$0.key] == $0.value }) { strict.params = new.params }
        if old.code == nil { strict.code = new.code }
        return strict != new
    }

    /// `describe` of both; when those are equal, with what differs appended.
    private static func texts(_ old: Check, _ new: Check) -> (String, String) {
        var from: [String] = [], to: [String] = []
        func note<T: Equatable>(_ a: T, _ b: T, _ text: (T) -> String) {
            if a != b { from.append(text(a)); to.append(text(b)) }
        }
        func seconds(_ value: Double?) -> String {
            value.map { (Int(exactly: $0).map(String.init) ?? "\($0)") + " s" } ?? "default"
        }
        guard old.describe == new.describe else { return (old.describe, new.describe) }
        note(old.within, new.within) { "within \(seconds($0))" }
        note(old.tolerance, new.tolerance) { "tolerance \(seconds($0))" }
        note(old.seconds, new.seconds) { "seconds \(seconds($0))" }
        note(old.option?.language, new.option?.language) { "language \($0 ?? "default")" }
        note(old.onFocus, new.onFocus) { $0 ? "on focus" : "not on focus" }
        // Two elements can read the same and be found in different places.
        let sameName = old.element?.describe == new.element?.describe
        note(old.element, new.element) { element in
            guard let element else { return "any element" }
            guard sameName else { return "element \(element.describe)" }
            let f = element.frame
            let id = element.identifier.map { " #\($0)" } ?? ""
            return "element \(element.describe)\(id) at \(TestSettings.format(f.x)), \(TestSettings.format(f.y)), "
                + "\(TestSettings.format(f.w))×\(TestSettings.format(f.h))"
        }
        guard !from.isEmpty else { return (old.describe, new.describe) }
        return ("\(old.describe) (\(from.joined(separator: ", ")))", "\(new.describe) (\(to.joined(separator: ", ")))")
    }

    private struct Screen {
        /// Nil for the opening screen.
        var id: String?
        var number: Int
        var element: String?
        var checks: [Check]
    }

    private static func screens(_ test: UITestCase) -> [Screen] {
        [Screen(number: 0, checks: test.launchChecks)] + test.steps.enumerated().map {
            Screen(id: $1.id, number: $0 + 1, element: $1.target?.label, checks: $1.checks)
        }
    }

    /// What of `player` makes a difference to a run.
    private static func video(_ player: PlayerSettings?) -> PlayerSettings {
        let video = player?.video ?? .app
        return PlayerSettings(video: video, url: video == .url ? player?.url : nil, fail: player?.fail)
    }

    private static func describe(_ player: PlayerSettings) -> String {
        var text = player.video.rawValue
        // Stream URLs often carry tokens.
        if var parts = player.url.flatMap(URLComponents.init(string:)) {
            parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
            text += parts.string.map { " \($0)" } ?? ""
        }
        if let fail = player.fail {
            text += ", HTTP \(fail.status) "
                + (fail.loads.map { "for \(PlayerCheckEval.count($0, "load"))" } ?? "every load")
        }
        return text
    }
}
