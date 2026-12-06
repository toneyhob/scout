import Foundation
import XCTest

/// Runs inside the XCUITest runner. SCOUT's Host connects this test to /ws/driver and sends
/// remote presses; the test replays them with XCUIRemote and answers each one.
final class ScoutDriverUITests: XCTestCase {
    private struct Command: Decodable {
        var id: Int?
        var type: String
        var key: String?

        enum CodingKeys: String, CodingKey { case id, type = "cmd", key }
    }

    @MainActor
    func testDrive() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["SCOUT_HOST_PORT"], let token = env["SCOUT_DRIVER_TOKEN"],
              let url = URL(string: "ws://127.0.0.1:\(port)/ws/driver?token=\(token)") else {
            XCTFail("SCOUT_HOST_PORT and SCOUT_DRIVER_TOKEN are required")
            return
        }
        let socket = URLSession.shared.webSocketTask(with: url)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        while true {
            let message: URLSessionWebSocketTask.Message
            do { message = try await socket.receive() } catch { return }
            let data: Data
            switch message {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: continue
            }
            guard let cmd = try? JSONDecoder().decode(Command.self, from: data) else {
                try? await send(socket, ["id": NSNull(), "ok": false, "error": "bad message"])
                continue
            }
            switch cmd.type {
            case "bye":
                return
            case "press":
                let reply = press(cmd.key ?? "")
                try? await send(socket, ["id": cmd.id ?? NSNull()].merging(reply) { $1 })
            default:
                try? await send(socket, ["id": cmd.id ?? NSNull(), "ok": false, "error": "unknown type \(cmd.type)"])
            }
        }
    }

    private func send(_ socket: URLSessionWebSocketTask, _ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    @MainActor
    private func press(_ key: String) -> [String: Any] {
        #if os(tvOS)
        let buttons: [String: XCUIRemote.Button] = [
            "up": .up, "down": .down, "left": .left, "right": .right,
            "select": .select, "menu": .menu, "playPause": .playPause,
        ]
        guard let button = buttons[key] else { return ["ok": false, "error": "unknown key \(key)"] }
        let start = Date()
        XCUIRemote.shared.press(button)
        return ["ok": true, "ms": Int(Date().timeIntervalSince(start) * 1000)]
        #else
        return ["ok": false, "error": "press is tvOS only"]
        #endif
    }
}
