import Foundation
import Shared

// scout-host serve [--port 7420] [--log file.jsonl]
// scout-host snapcheck <udid> [--runs 3] [--out dir]
// scout-host diff <a.png> <b.png>
// scout-host stats <file.jsonl> [--from ts] [--to ts]
setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

switch args.first {
case "serve":
    let port = UInt16(option("--port") ?? "") ?? 7420
    let server = try ProbeServer(port: port, logPath: option("--log"))
    server.start()
    dispatchMain()
case "snapcheck" where args.count >= 2:
    try Snapshot.check(udid: args[1], runs: Int(option("--runs") ?? "") ?? 3, outDir: option("--out") ?? "build/snap")
case "diff" where args.count >= 3:
    let r = try Snapshot.compare(URL(fileURLWithPath: args[1]), URL(fileURLWithPath: args[2]))
    print(r.summary)
case "stats" where args.count >= 2:
    try Stats.run(path: args[1], from: Double(option("--from") ?? ""), to: Double(option("--to") ?? ""))
default:
    print("usage: scout-host serve|snapcheck|diff|stats ...")
    exit(2)
}
