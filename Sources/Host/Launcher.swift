import Foundation
import Hummingbird

/// Boots the simulator, installs and launches an app with the probe injected.
enum Launcher {
    static func launch(_ r: LaunchRequest, hub: Hub, firebaseLog: FirebaseLog,
                       probePath: (String) -> String?, port: Int, playerServer: PlayerServer) async throws -> LaunchResult {
        guard let sim = try await Simctl.devices().first(where: { $0.udid == r.udid }) else {
            throw HTTPError(.badRequest, message: "Couldn't find this Simulator")
        }
        guard let probe = probePath(sim.runtime) else {
            throw HTTPError(.badRequest, message: "SCOUT only supports tvOS and iOS Simulators (this one is \(sim.runtime))")
        }
        guard FileManager.default.fileExists(atPath: probe) else {
            throw HTTPError(.internalServerError, message: "Couldn't find ScoutProbe.dylib at \(probe) — run scripts/build-probe.sh")
        }
        var bundleId = r.bundleId
        try await Simctl.boot(r.udid)
        await Simctl.showWindow(r.udid)
        if let path = r.appPath, !path.isEmpty {
            guard let info = Simctl.appInfo(at: path) else {
                throw HTTPError(.badRequest, message: "Not a valid .app file: \(path)")
            }
            try await Simctl.simctl(["install", r.udid, path])
            bundleId = info.bundleId
        }
        guard let bundleId else { throw HTTPError(.badRequest, message: "An app is required") }
        if r.clear ?? false {
            await hub.clear(udid: r.udid)
            await hub.clearAnalytics(udid: r.udid)
        }
        _ = try? await Simctl.simctl(["terminate", r.udid, bundleId])
        var args = ["launch", r.udid, bundleId]
        // Debug mode sticks across launches until the app is started with -FIRDebugDisabled,
        // so an unticked launch turns it off explicitly.
        args.append(r.firebaseDebug ?? false ? "-FIRAnalyticsDebugEnabled" : "-FIRDebugDisabled")
        let env = await environment(r, probe: probe, port: port, playerServer: playerServer)
        let out = try await Simctl.simctl(args, env: env)
        // "com.example.app: 1234"
        let pid = out.split(separator: ":").last.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        // Automatic Firebase events (session_start, user_engagement) never pass the hook;
        // with debug mode on, the SDK logs them, so read that log for this run.
        if r.firebaseDebug ?? false, let pid {
            await firebaseLog.start(udid: r.udid, bundleId: bundleId, pid: pid)
        } else {
            await firebaseLog.stop(udid: r.udid)
        }
        return LaunchResult(bundleId: bundleId, pid: pid)
    }

    /// What `simctl launch` passes to the app. A launch that replaces the video starts a new count of loads.
    static func environment(_ r: LaunchRequest, probe: String, port: Int, playerServer: PlayerServer) async -> [String: String] {
        var env = [
            "SIMCTL_CHILD_DYLD_INSERT_LIBRARIES": probe,
            "SIMCTL_CHILD_SCOUT_HOST_PORT": String(port),
        ]
        if r.recordBodies == true { env["SIMCTL_CHILD_SCOUT_RECORD_BODIES"] = "1" }
        if let file = r.dataFile { env["SIMCTL_CHILD_SCOUT_DATA"] = file }
        if r.readPlayer { env["SIMCTL_CHILD_SCOUT_PLAYER"] = "1" }
        if let player = r.player, player.replaces {
            env["SIMCTL_CHILD_SCOUT_PLAYER_SWAP"] = await playerServer.begin(udid: r.udid, settings: player)
            if player.video == .app { env["SIMCTL_CHILD_SCOUT_PLAYER_OWN"] = "1" }
        }
        return env
    }
}
