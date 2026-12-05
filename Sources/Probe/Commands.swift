import Foundation
import Shared

/// Commands the Host sends to the probe (`cmd.*`). Unknown types are ignored.
enum Commands {
    /// Called on the transport queue; the work runs on the main queue.
    static func handle(_ m: ScoutMessage) {
        DispatchQueue.main.async {
            switch m.type {
            case "cmd.ping":
                Probe.shared.emit("probe.pong", [:])
            default:
                break
            }
        }
    }
}
