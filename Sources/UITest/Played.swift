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

    public init(test: UITestCase, mocked: [MockedAnswer], appVersion: String?, changes: [TestChange] = []) {
        self.test = test; self.mocked = mocked; self.appVersion = appVersion; self.changes = changes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        test = try c.decode(UITestCase.self, forKey: .test)
        mocked = try c.decode([MockedAnswer].self, forKey: .mocked)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion)
        changes = try c.decodeIfPresent([TestChange].self, forKey: .changes) ?? []
    }
}
