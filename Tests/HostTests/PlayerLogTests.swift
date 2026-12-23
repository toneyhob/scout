import XCTest
import UITest
@testable import Host

final class PlayerLogTests: XCTestCase {
    private func sample(_ ts: Double, player: Int = 1, position: Double = 0) -> PlayerSample {
        PlayerSample(ts: ts, player: player, state: PlayerState(status: .playing, position: position, rate: 1, muted: false))
    }

    private func event(_ ts: Double, _ kind: PlayerEvent.Kind = .load, http: Int? = nil) -> PlayerEvent {
        PlayerEvent(ts: ts, player: 1, main: true, kind: kind, http: http)
    }

    func testWindowEdges() {
        var log = PlayerLog()
        log.add(samples: [sample(9), sample(10), sample(20), sample(20.5)])
        for ts in [9.0, 10, 19, 20] { log.add(event: event(ts)) }
        let w = log.window(from: 10, to: 20)
        XCTAssertEqual(w.from, 10)
        XCTAssertEqual(w.to, 20)
        XCTAssertEqual(w.events.map(\.ts), [10, 19])
        XCTAssertEqual(w.samples.map(\.ts), [10, 20])
        XCTAssertEqual(w.next?.ts, 20.5)
        XCTAssertNil(log.window(from: 10, to: 21).next)
    }

    func testRecentSampleIsCarriedIntoAWindowWithoutOne() {
        var log = PlayerLog()
        log.add(samples: [sample(8.75, position: 1), sample(9, position: 2), sample(30)])
        // At most 1 s before `to`.
        let w = log.window(from: 9.5, to: 10)
        XCTAssertEqual(w.samples.map(\.ts), [9])
        XCTAssertEqual(w.state?.position, 2)
        // Older: the player may be gone.
        XCTAssertEqual(log.window(from: 9.5, to: 10.01).samples, [])
        // It did live as the window began.
        XCTAssertEqual(log.window(from: 9.5, to: 20).previous?.ts, 9)
        XCTAssertNil(log.window(from: 10.01, to: 20).previous)
    }

    func testSamplesAreNotDoubled() {
        var log = PlayerLog()
        XCTAssertNil(log.lastSample)
        log.add(samples: [sample(1), sample(2)])
        log.add(samples: [sample(2), sample(2, player: 2), sample(1.5), sample(3)])
        log.add(samples: [sample(1), sample(2, player: 2)])
        let got = log.window(from: 0, to: 10).samples
        XCTAssertEqual(got.map(\.ts), [1, 1.5, 2, 2, 3])
        XCTAssertEqual(got.map(\.player), [1, 1, 1, 2, 1])
        XCTAssertEqual(log.lastSample, 3)
    }

    func testCaps() {
        var log = PlayerLog()
        log.add(samples: (1...4810).map { sample(Double($0)) })
        for ts in 1...2005 { log.add(event: event(Double(ts))) }
        let w = log.window(from: 0, to: 10_000)
        XCTAssertEqual(w.samples.count, 4800)
        XCTAssertEqual(w.samples.first?.ts, 11)
        XCTAssertEqual(w.events.count, 2000)
        XCTAssertEqual(w.events.first?.ts, 6)
        log.clear()
        XCTAssertNil(log.lastSample)
        XCTAssertEqual(log.window(from: 0, to: 10_000), PlayerWindow(from: 0, to: 10_000))
    }

    func testErrorTakesTheStatusOfTheLastFailingAnswer() {
        func status(_ events: [PlayerEvent]) -> Int? {
            var log = PlayerLog()
            events.forEach { log.add(event: $0) }
            return log.window(from: 0, to: 100).events.first { $0.kind == .error }?.http
        }
        let notFound = event(10, .answer, http: 404)
        XCTAssertEqual(status([notFound, event(12, .error)]), 404)
        XCTAssertEqual(status([notFound, event(15, .error)]), 404)
        XCTAssertNil(status([notFound, event(16, .error)]))
        XCTAssertNil(status([notFound, event(11, .answer, http: 200), event(12, .error)]))
        XCTAssertNil(status([event(12, .error), event(13, .answer, http: 404)]))
        XCTAssertEqual(status([notFound, event(12, .error, http: 500)]), 500)
        // The answer can be older than the window.
        var log = PlayerLog()
        log.add(event: notFound)
        log.add(event: event(12, .error))
        XCTAssertEqual(log.window(from: 11, to: 13).events.map(\.http), [404])
    }
}
