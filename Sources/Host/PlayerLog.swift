import UITest

/// What the players of one app process did, as far as the Host has heard. Kept in time order.
struct PlayerLog {
    static let sampleCap = 4800
    static let eventCap = 2000

    private var samples: [PlayerSample] = []
    private var events: [PlayerEvent] = []

    /// The newest sample time: the probe is asked for what came after it.
    var lastSample: Double? { samples.last?.ts }

    /// Replies can overlap, so one sample is kept per player and time.
    mutating func add(samples new: [PlayerSample]) {
        for s in new {
            var i = samples.endIndex
            while i > 0, samples[i - 1].ts > s.ts { i -= 1 }
            if samples[..<i].reversed().prefix(while: { $0.ts == s.ts }).contains(where: { $0.player == s.player }) { continue }
            samples.insert(s, at: i)
        }
        if samples.count > Self.sampleCap { samples.removeFirst(samples.count - Self.sampleCap) }
    }

    mutating func add(event: PlayerEvent) {
        var i = events.endIndex
        while i > 0, events[i - 1].ts > event.ts { i -= 1 }
        events.insert(event, at: i)
        if events.count > Self.eventCap { events.removeFirst() }
    }

    mutating func clear() {
        samples = []
        events = []
    }

    /// Events with `from <= ts < to` and samples with `from <= ts <= to`. With no such sample, the last one before
    /// `from` stands in if it is at most 1 s old at `to`: an older player may be gone.
    func window(from: Double, to: Double) -> PlayerWindow {
        var inside = samples.filter { $0.ts >= from && $0.ts <= to }
        if inside.isEmpty, let last = samples.last(where: { $0.ts < from }), to - last.ts <= 1 { inside = [last] }
        return PlayerWindow(from: from, to: to, samples: inside,
                            events: events.filter { $0.ts >= from && $0.ts < to }.map(withStatus),
                            next: samples.first { $0.ts > to })
    }

    /// A player's error often says nothing about HTTP; the server's failing answer just before it does.
    private func withStatus(_ event: PlayerEvent) -> PlayerEvent {
        guard event.kind == .error, event.http == nil,
              let answer = events.last(where: { $0.kind == .answer && $0.ts <= event.ts && event.ts - $0.ts <= 5 }),
              let status = answer.http, status >= 400
        else { return event }
        var event = event
        event.http = status
        return event
    }
}
