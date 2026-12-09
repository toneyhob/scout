import Foundation

/// What the app still has pending, as the probe counts it (`idle.report`).
struct IdleReport: Sendable, Equatable {
    var timers: Int
    var animations: Int
    var loads: Int
    /// False when the probe did not reply in time; that counts as busy.
    var answered: Bool = true

    var isIdle: Bool { answered && timers == 0 && animations == 0 && loads == 0 }

    static let noAnswer = IdleReport(timers: 0, animations: 0, loads: 0, answered: false)
}
