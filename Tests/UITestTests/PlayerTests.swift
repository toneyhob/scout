import XCTest
@testable import UITest

final class PlayerTests: XCTestCase {
    private func candidate(_ id: Int, area: Double = 0, played: Double? = nil,
                           hasItem: Bool = true) -> PlayerCandidate {
        PlayerCandidate(id: id, visibleArea: area, lastPlayed: played, hasItem: hasItem)
    }

    private func sample(_ ts: Double, _ position: Double, status: PlayerStatus = .playing, rate: Double = 1,
                        player: Int = 1, item: Int? = 1, audio: String? = nil,
                        subtitle: String? = nil) -> PlayerSample {
        PlayerSample(ts: ts, player: player, item: item, state: PlayerState(
            status: status, position: position, rate: rate, muted: false,
            audio: audio.map { PlayerOption(name: $0) }, subtitle: subtitle.map { PlayerOption(name: $0) }))
    }

    private func event(_ kind: PlayerEvent.Kind, player: Int = 1, main: Bool = true) -> PlayerEvent {
        PlayerEvent(ts: 1, player: player, main: main, kind: kind)
    }

    func testMainIsTheLargestVisible() {
        XCTAssertEqual(PlayerRules.main([candidate(1, area: 100, played: 9), candidate(2, area: 5000, played: 1)]), 2)
    }

    func testMainWithoutPicture() {
        XCTAssertEqual(PlayerRules.main([candidate(1, played: 2), candidate(2, played: 7), candidate(3)]), 2)
        XCTAssertEqual(PlayerRules.main([candidate(1), candidate(2, hasItem: false)]), 1)
        XCTAssertEqual(PlayerRules.main([candidate(1, hasItem: false), candidate(2)]), 2)
        let empty = PlayerRules.main([candidate(1, hasItem: false), candidate(2, hasItem: false)])
        XCTAssertTrue(empty == 1 || empty == 2)
        XCTAssertNil(PlayerRules.main([]))
    }

    func testJumpWhilePlaying() {
        XCTAssertNil(PlayerRules.jump(from: sample(0, 10), to: sample(0.25, 10.25)))
        let forward = PlayerRules.jump(from: sample(0, 10), to: sample(0.25, 20.2))
        XCTAssertEqual(forward?.from, 10)
        XCTAssertEqual(forward?.to, 20.2)
        XCTAssertNotNil(PlayerRules.jump(from: sample(0, 10), to: sample(0.25, 5)))
    }

    func testRateOfEitherSampleAllowsMovement() {
        let paused = sample(0, 10, status: .paused, rate: 0)
        XCTAssertNil(PlayerRules.jump(from: paused, to: sample(1, 14, rate: 4)))
        XCTAssertNil(PlayerRules.jump(from: sample(0, 10, rate: 4), to: sample(1, 14, status: .paused, rate: 0)))
        XCTAssertNil(PlayerRules.jump(from: paused, to: sample(1, 6, rate: -4)))
        XCTAssertNotNil(PlayerRules.jump(from: sample(0, 10, rate: -4), to: sample(1, 14, rate: -4)))
    }

    func testNoJumpWhileBufferingOrPaused() {
        XCTAssertNil(PlayerRules.jump(from: sample(0, 10), to: sample(3, 10, status: .buffering)))
        let paused = sample(0, 10, status: .paused, rate: 0)
        XCTAssertNil(PlayerRules.jump(from: paused, to: sample(0.25, 10, status: .paused, rate: 0)))
        XCTAssertNotNil(PlayerRules.jump(from: paused, to: sample(0.25, 20, status: .paused, rate: 0)))
    }

    /// A player that starts at 10:00 was never at 0:00.
    func testNoJumpFromOrToASampleWithoutAPosition() {
        for status in [PlayerStatus.loading, .none] {
            XCTAssertNil(PlayerRules.jump(from: sample(0, 0, status: status), to: sample(0.25, 600)), "\(status)")
            XCTAssertNil(PlayerRules.jump(from: sample(0, 600), to: sample(0.25, 0, status: status)), "\(status)")
        }
    }

    func testNoJumpAcrossItems() {
        XCTAssertNil(PlayerRules.jump(from: sample(0, 10, item: 1), to: sample(0.25, 90, item: 2)))
        XCTAssertNil(PlayerRules.jump(from: sample(0, 10, item: nil), to: sample(0.25, 90, item: nil)))
    }

    /// This runs inside the tested app: bad input gives no jump, never a trap.
    func testNoJumpFromBadInput() {
        XCTAssertNil(PlayerRules.jump(from: sample(3, 10), to: sample(0, 90)))
        XCTAssertNil(PlayerRules.jump(from: sample(1, 10), to: sample(1, 90)))
        XCTAssertNil(PlayerRules.jump(from: sample(0, .nan), to: sample(0.25, 90)))
        XCTAssertNil(PlayerRules.jump(from: sample(0, 10), to: sample(0.25, .nan)))
        XCTAssertNil(PlayerRules.jump(from: sample(0, 10), to: sample(0.25, .infinity)))
        XCTAssertNil(PlayerRules.jump(from: sample(.nan, 10), to: sample(0.25, 90)))
        // A rate that is not a number only has to not trap.
        _ = PlayerRules.jump(from: sample(0, 10, rate: .nan), to: sample(0.25, 90, rate: .nan))
    }

    func testChanges() {
        let before = sample(0, 10, audio: "English", subtitle: "Thai")
        let after = sample(0.25, 10.25, audio: "Thai")
        let events = PlayerRules.changes(from: before, to: after)
        XCTAssertEqual(events.map(\.kind), [.audio, .subtitle])
        XCTAssertEqual(events.map(\.name), ["Thai", nil])
        XCTAssertEqual(PlayerRules.changes(from: before, to: before), [])
        let first = PlayerRules.changes(from: nil, to: before)
        XCTAssertEqual(first.map(\.kind), [.state])
        XCTAssertEqual(first.first?.status, .playing)
    }

    func testChangesReportStateAndJump() {
        let events = PlayerRules.changes(from: sample(0, 10), to: sample(0.25, 90, status: .paused, rate: 0))
        XCTAssertEqual(events.map(\.kind), [.state, .jump])
        XCTAssertEqual(events.last?.from, 10)
        XCTAssertEqual(events.last?.to, 90)
        XCTAssertEqual(events.last?.ts, 0.25)
    }

    func testWindowOutlivesItsPlayer() {
        let window = PlayerWindow(from: 0, to: 5, events: [event(.load), event(.error)])
        XCTAssertTrue(window.hadPlayer)
        XCTAssertEqual(window.counted(.load).count, 1)
        XCTAssertEqual(window.counted(.error).count, 1)
        XCTAssertNil(window.state)
        let answered = PlayerWindow(from: 0, to: 5, events: [event(.answer, main: false)])
        XCTAssertFalse(answered.hadPlayer)
        XCTAssertEqual(answered.counted(.answer).count, 1)
    }

    func testWindowCountsEveryMainPlayer() {
        let window = PlayerWindow(
            from: 0, to: 5, samples: [sample(1, 0, player: 1), sample(2, 0, player: 2)],
            events: [1, 2, 3].map { event(.load, player: $0, main: false) })
        XCTAssertEqual(window.mainPlayers, [1, 2])
        XCTAssertEqual(window.counted(.load).map(\.player), [1, 2])
    }

    func testWindowStateIsTheLastSampleInside() {
        let window = PlayerWindow(from: 0, to: 5, samples: [sample(1, 1), sample(5, 5), sample(6, 6)])
        XCTAssertEqual(window.state?.position, 5)
    }

    func testHTTPStatus() {
        XCTAssertEqual(PlayerRules.httpStatus(in: "HTTP 404: File Not Found"), 404)
        XCTAssertNil(PlayerRules.httpStatus(in: "error 1404"))
    }

    func testShortURL() throws {
        let url = try XCTUnwrap(URL(string: "https://cdn.example.com/a/b/master.m3u8?token=x"))
        XCTAssertEqual(PlayerRules.shortURL(url), "cdn.example.com/master.m3u8")
        let bare = try XCTUnwrap(URL(string: "https://cdn.example.com/?token=x"))
        XCTAssertEqual(PlayerRules.shortURL(bare), "cdn.example.com")
    }
}
