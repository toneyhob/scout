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
            case "cmd.ax.enable":
                Probe.shared.emit("ax.enabled", ["ok": AXReader.enable()])
            case "cmd.ax.snapshot":
                Probe.shared.emit("ax.snapshot", ["reqId": m.data["reqId"]?.string, "nodes": InputHook.json(AXReader.nodes()),
                                                  "focus": InputHook.json(AXReader.focusedFrame())])
            case "cmd.record.start":
                InputHook.recording = true
            case "cmd.record.stop":
                InputHook.recording = false
            case "cmd.watch.start":
                InputHook.watching = true
            case "cmd.watch.stop":
                InputHook.watching = false
            case "cmd.idle":
                let horizon = m.data["horizon"]?.number ?? 1.5
                // `ignore` (the test's waitIgnore) came later; a Host that sends none ignores nothing.
                var ignore: [String] = []
                if case .array(let a)? = m.data["ignore"] { ignore = a.compactMap(\.string) }
                var data = IdleProbe.report(horizon: horizon, ignoring: ignore) as [String: Any?]
                data["reqId"] = m.data["reqId"]?.string
                Probe.shared.emit("idle.report", data)
            case "cmd.data.off":
                NetworkHook.server?.off()
            case "cmd.player.start":
                PlayerReader.shared.start()
            case "cmd.player.state":
                guard let reqId = m.data["reqId"]?.string else { return }
                PlayerReader.shared.report(reqId: reqId, after: m.data["after"]?.number)
            default:
                break
            }
        }
    }
}
