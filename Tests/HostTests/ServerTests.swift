import XCTest
import Hummingbird
import UITest
@testable import Host

final class ServerTests: XCTestCase {
    /// A recorded homepage response can be several MB; the editor must be able to save it back.
    func testEntryEditDecodesBodyPastDefaultUploadLimit() async throws {
        let big = String(repeating: "a", count: 5 * 1024 * 1024)
        let json = Data(#"{"status":200,"body":"\#(big)"}"#.utf8)
        let req = Request(head: HTTPRequest(method: .put, scheme: "http", authority: "127.0.0.1", path: "/"),
                          body: RequestBody(buffer: ByteBuffer(data: json)))
        let edit = try await decodeEntryEdit(req)
        XCTAssertEqual(edit.status, 200)
        XCTAssertEqual(edit.body.count, big.count)
    }

    private func lead(_ steps: [RunStep], status: RunStatus, launchChecks: [CheckResult] = []) -> TestRun {
        TestRun(id: "r-00000001", testId: "t-00000001", bundleId: "com.example.app", udid: "SIM-1", device: "Apple TV",
                osVersion: "27.0", startedAt: 1, status: status, steps: steps,
                launch: RunLaunch(checks: launchChecks))
    }

    /// A lead-in stopped on the opening screen still tells QA that recording replaces the steps from step 1.
    func testLeadFailedOnOpeningScreenAnswersFromStepOne() throws {
        var a = RunStep(stepId: "a"); a.status = .skipped
        var b = RunStep(stepId: "b"); b.status = .skipped
        let run = lead([a, b], status: .failed,
                       launchChecks: [CheckResult(checkId: "c-00000001", passed: false, expected: "x", actual: "y")])
        let answer = try XCTUnwrap(LeadFailedAnswer(lead: run, keep: Runner.keep(after: run)))
        XCTAssertEqual(answer.from, 1)
        XCTAssertEqual(answer.leadFailed, "the opening screen: A check failed")
    }

    func testLeadFailedAtStepAnswersThatStep() throws {
        var a = RunStep(stepId: "a"); a.status = .passed
        var b = RunStep(stepId: "b"); b.status = .failed; b.error = "Focus isn't on the recorded element"
        let run = lead([a, b], status: .failed)
        let answer = try XCTUnwrap(LeadFailedAnswer(lead: run, keep: Runner.keep(after: run)))
        XCTAssertEqual(answer.from, 2)
        XCTAssertEqual(answer.leadFailed, "step 2: Focus isn't on the recorded element")
    }

    /// A re-record from step 1 captures the opening screen, from when the lead-in launched the app.
    func testReRecordFromStepOneCapturesOpeningScreen() {
        var a = RunStep(stepId: "a"); a.status = .skipped
        let failedAtLaunch = lead([a], status: .failed,
                                  launchChecks: [CheckResult(checkId: "c-00000001", passed: false, expected: "x", actual: "y")])
        XCTAssertEqual(openingScreenStart(lead: failedAtLaunch, keep: Runner.keep(after: failedAtLaunch)), 1)
        let fromStepOne = lead([], status: .passed)
        XCTAssertEqual(openingScreenStart(lead: fromStepOne, keep: Runner.keep(after: fromStepOne)), 1)
    }

    /// A take-over from a later step keeps the test's opening screen.
    func testReRecordFromLaterStepKeepsOpeningScreen() {
        var a = RunStep(stepId: "a"); a.status = .passed
        let run = lead([a], status: .passed)
        XCTAssertNil(openingScreenStart(lead: run, keep: Runner.keep(after: run)))
    }

    func testPassedLeadHasNoFailedAnswer() {
        var a = RunStep(stepId: "a"); a.status = .passed
        let run = lead([a], status: .passed)
        XCTAssertNil(LeadFailedAnswer(lead: run, keep: Runner.keep(after: run)))
    }
}
