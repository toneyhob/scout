import CoreImage
import Foundation

enum Snapshot {
    struct Result {
        let width: Int, height: Int
        let diffPixels: Int
        let maxDeltaE: Float
        let compareMs: Double
        var diffPercent: Double { Double(diffPixels) / Double(width * height) * 100 }
        var summary: String {
            String(format: "%dx%d diff=%.4f%% (%d px with ΔE>%.1f) maxΔE=%.2f compare=%.0fms",
                   width, height, diffPercent, diffPixels, Snapshot.threshold, maxDeltaE, compareMs)
        }
    }

    /// ΔE above this counts as a changed pixel (2.3 ≈ just-noticeable difference).
    static let threshold: Float = 2.3
    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])

    /// Capture `runs + 1` screenshots of the same screen and compare each to the first.
    static func check(udid: String, runs: Int, outDir: String) throws {
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        var shots: [URL] = []
        for i in 0...runs {
            let url = URL(fileURLWithPath: outDir).appendingPathComponent("shot-\(i).png")
            let t0 = Date()
            let mode = try capture(udid: udid, to: url)
            print(String(format: "capture %d: %.0fms via %@ (%d bytes)", i, Date().timeIntervalSince(t0) * 1000, mode,
                         (try? Data(contentsOf: url).count) ?? 0))
            shots.append(url)
        }
        for i in 1..<shots.count {
            print("compare 0 vs \(i): \(try compare(shots[0], shots[i]).summary)")
        }
    }

    /// `simctl io screenshot` cannot write to stdout: `-` creates a file literally
    /// named "-" and `/dev/stdout` yields 0 bytes (Xcode 27.0), so write to a file.
    static func capture(udid: String, to url: URL) throws -> String {
        _ = try run(["simctl", "io", udid, "screenshot", "--type=png", url.path])
        return "file"
    }

    static func run(_ arguments: [String]) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return data
    }

    static func compare(_ a: URL, _ b: URL) throws -> Result {
        let t0 = Date()
        guard let imgA = CIImage(contentsOf: a), let imgB = CIImage(contentsOf: b) else {
            throw NSError(domain: "scout", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot load images"])
        }
        let extent = imgA.extent
        guard extent == imgB.extent else {
            throw NSError(domain: "scout", code: 2, userInfo: [NSLocalizedDescriptionKey: "size mismatch \(extent) vs \(imgB.extent)"])
        }
        let filter = CIFilter(name: "CILabDeltaE")!
        filter.setValue(imgA, forKey: kCIInputImageKey)
        filter.setValue(imgB, forKey: "inputImage2")
        let delta = filter.outputImage!.cropped(to: extent)

        let w = Int(extent.width), h = Int(extent.height)
        var buffer = [Float](repeating: 0, count: w * h)
        buffer.withUnsafeMutableBytes { raw in
            context.render(delta, toBitmap: raw.baseAddress!, rowBytes: w * 4, bounds: extent, format: .Rf, colorSpace: nil)
        }
        var diff = 0
        var maxE: Float = 0
        for v in buffer {
            if v > threshold { diff += 1 }
            if v > maxE { maxE = v }
        }
        return Result(width: w, height: h, diffPixels: diff, maxDeltaE: maxE, compareMs: Date().timeIntervalSince(t0) * 1000)
    }

    /// Whether two frames show the same screen: fewer than 0.01 % of pixels differ. Anything
    /// unreadable or of a different size is not a match.
    static func framesMatch(_ a: URL, _ b: URL) -> Bool {
        guard let r = try? compare(a, b) else { return false }
        return r.diffPercent < 0.01
    }
}
