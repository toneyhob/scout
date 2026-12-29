import Foundation
import Shared

let version = "0.6.0"  // scripts/package.sh copies this into the npm package

let usage = """
scout \(version): network and Firebase inspector for tvOS / iOS Simulator apps

usage:
  scout run [--port 7420] [--no-open] [--builds <dir>]... [--log file.jsonl] [--web <dir>]
            [--probe-dir <dir>] [--driver-dir <dir>] [--clip-dir <dir>] [--test-root <dir>]
            start SCOUT and open http://127.0.0.1:7420 in the default browser
            (--no-open leaves the browser alone; serve is the same command;
            --test-root keeps tests and everything else SCOUT saves in <dir>, and opens no Simulator window)
  scout mcp [--port 7420]
            let an AI client use SCOUT: speaks MCP on stdin and stdout
  scout snapcheck <udid> [--runs 3] [--out dir]
  scout diff <a.png> <b.png>
  scout stats <file.jsonl> [--from ts] [--to ts]
  scout --version
"""
setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func options(_ name: String) -> [String] {
    args.indices.filter { args[$0] == name && $0 + 1 < args.count }.map { args[$0 + 1] }
}

/// This program's own share/scout. Not found when running from a checkout, where web/dist, build/ and assets/player-clip are used instead.
func installedShare() -> URL? {
    Bundle.main.executableURL.flatMap(ScoutProcess.installedShare)
}

/// On stderr, as the stdout of `scout mcp` is the AI client's.
func port() -> Int {
    if let port = ServerOptions.port(args) { return port }
    FileHandle.standardError.write(Data("--port must be followed by a number from 1 to 65535\n".utf8))
    exit(2)
}

switch args.first {
case "run", "serve":
    var opt = ServerOptions()
    opt.version = version
    let share = installedShare()
    opt.port = port()
    opt.webDir = option("--web") ?? share?.appendingPathComponent("web").path ?? opt.webDir
    opt.probeDir = option("--probe-dir") ?? share?.appendingPathComponent("probes").path ?? opt.probeDir
    opt.driverDir = option("--driver-dir") ?? share?.appendingPathComponent("driver").path ?? opt.driverDir
    opt.clipDir = option("--clip-dir").map { URL(fileURLWithPath: $0) } ?? share?.appendingPathComponent("player") ?? opt.clipDir
    opt.buildRoots = options("--builds") + [NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData"]
    opt.logPath = option("--log")
    // Without its folder the option must not fall back on the user's own tests.
    guard opt.readTestRoot(args) else { print(usage); exit(2) }
    if args.contains("--test-root") {
        Settler.scratchRoot = opt.testRoot.appendingPathComponent("tmp")
        Simctl.opensWindows = false
    }
    opt.openBrowser = !args.contains("--no-open")
    // Not in the usage text: only for the SCOUT that `scout mcp` starts.
    opt.exitWithStdin = args.contains("--exit-with-stdin")
    try await Server.run(opt)
case "mcp" where args.contains("--print-docs"):
    // Not in the usage text: writes the repository's MCP.md.
    print(MCPDocs.markdown(MCPTool.all(ToolContext(scout: ScoutClient(port: ServerOptions.defaultPort, version: version)))), terminator: "")
case "mcp":
    await MCPServer.serve(port: port(), version: version)
case "snapcheck" where args.count >= 2:
    try Snapshot.check(udid: args[1], runs: Int(option("--runs") ?? "") ?? 3, outDir: option("--out") ?? "build/snap")
case "diff" where args.count >= 3:
    let r = try Snapshot.compare(URL(fileURLWithPath: args[1]), URL(fileURLWithPath: args[2]))
    print(r.summary)
case "stats" where args.count >= 2:
    try Stats.run(path: args[1], from: Double(option("--from") ?? ""), to: Double(option("--to") ?? ""))
case "player-server" where args.count >= 3:
    try await PlayerServerCheck.run(port: Int(args[1]) ?? 0, clipDir: URL(fileURLWithPath: args[2]))
case "--version", "version":
    print(version)
case "help", "--help", "-h":
    print(usage)
default:
    print(usage)
    exit(2)
}
