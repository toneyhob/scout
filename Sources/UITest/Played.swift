/// An endpoint a run answered from recorded data.
public struct MockedAnswer: Codable, Sendable, Equatable {
    /// `Endpoint.key(...)`.
    public var endpoint: String
    /// Distinct, in recorded order.
    public var statuses: [Int]

    public init(endpoint: String, statuses: [Int]) {
        self.endpoint = endpoint; self.statuses = statuses
    }
}

/// The test as a run played it (`runs/<id>/test.json`), which later edits of the test do not change.
public struct PlayedTest: Codable, Sendable, Equatable {
    public var test: UITestCase
    public var mocked: [MockedAnswer]
    /// "4.2 (118)".
    public var appVersion: String?
    /// What changed in the test, oldest first.
    public var changes: [TestChange]
    /// Screens accepted since, on this run or on another one whose screens this run was then compared with.
    public var accepted: [TestChange]

    public init(test: UITestCase, mocked: [MockedAnswer], appVersion: String?, changes: [TestChange] = [],
                accepted: [TestChange] = []) {
        self.test = test; self.mocked = mocked; self.appVersion = appVersion; self.changes = changes
        self.accepted = accepted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        test = try c.decode(UITestCase.self, forKey: .test)
        mocked = try c.decode([MockedAnswer].self, forKey: .mocked)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion)
        changes = (try c.decodeIfPresent([StoredChange].self, forKey: .changes) ?? []).compactMap(\.change)
        accepted = (try c.decodeIfPresent([StoredChange].self, forKey: .accepted) ?? []).compactMap(\.change)
    }
}
