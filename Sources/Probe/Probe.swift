import Foundation
@_exported import ProbeIdle
import Shared
import UITest

@_cdecl("scout_probe_start")
public func scoutProbeStart() {
    Probe.shared.start()
}

final class Probe {
    static let shared = Probe()
    static let version = "0.0.1-poc"

    let env = ProcessInfo.processInfo.environment
    lazy var udid = env["SIMULATOR_UDID"] ?? "unknown"
    lazy var transport = Transport(port: UInt16(env["SCOUT_HOST_PORT"] ?? "") ?? 7420)
    private(set) var hookStatus: [String: String] = [:]
    private var started = false

    func start() {
        guard !started, env["SCOUT_PROBE_DISABLE"] != "1" else { return }
        started = true
        log("loaded into \(Bundle.main.bundleIdentifier ?? "?") pid \(getpid())")

        // Read before the hooks so the app's first request already sees the data.
        if let path = env["SCOUT_DATA"], !path.isEmpty {
            NetworkHook.server = DataServer.load(contentsOf: URL(fileURLWithPath: path))
            log(NetworkHook.server == nil ? "recorded data: could not read \(path)" : "recorded data: loaded")
        }
        ScoutURLProtocol.wholeBodies = env["SCOUT_RECORD_BODIES"] == "1"

        hookStatus.merge(NetworkHook.install()) { $1 }
        hookStatus.merge(FirebaseHook.install()) { $1 }
        hookStatus.merge(ScreenHook.install()) { $1 }
        hookStatus.merge(InputHook.install()) { $1 }
        hookStatus.merge(TimerHook.install()) { $1 }
        hookStatus.merge(PlayerHook.install()) { $1 }
        if let base = env["SCOUT_PLAYER_SWAP"].flatMap(URL.init(string:)) {
            hookStatus.merge(PlayerSwap.install(base: base, playsOwn: env["SCOUT_PLAYER_OWN"] == "1")) { $1 }
        }
        // On in launches made for a recording or a replay, so the first load is not missed.
        if env["SCOUT_PLAYER"] == "1" { PlayerReader.shared.start() }
        _ = AXReader.available  // resolve the symbols now so hello can report capability
        log("hooks: \(hookStatus)")

        transport.onConnect = { [unowned self] in self.helloMessage() }
        transport.onMessage = { Commands.handle($0) }
        transport.start()
    }

    func emit(_ type: String, _ data: [String: Any?]) {
        transport.send(ScoutMessage(udid: udid, type: type, data: JSONValue(any: data.compactMapValues { $0 })))
    }

    private func helloMessage() -> ScoutMessage {
        let info = Bundle.main.infoDictionary ?? [:]
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let data: [String: Any] = [
            "bundleId": Bundle.main.bundleIdentifier ?? "",
            "appVersion": info["CFBundleShortVersionString"] ?? "",
            "appBuild": info["CFBundleVersion"] ?? "",
            "osVersion": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "runtime": env["SIMULATOR_RUNTIME_VERSION"] ?? "",
            "device": env["SIMULATOR_MODEL_IDENTIFIER"] ?? "",
            "pid": Int(getpid()),
            "probeVersion": Probe.version,
            "hooks": hookStatus,
            "ax": AXReader.available ? "ok" : "unavailable",
            "replay": 1,
            "idle": 1,
            "player": 1,
        ]
        return ScoutMessage(udid: udid, type: "hello", data: JSONValue(any: data))
    }
}

func log(_ s: String) {
    NSLog("[ScoutProbe] %@", s)
}
