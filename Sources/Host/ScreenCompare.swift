import CoreImage
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ScreenDiff: Sendable {
    var width: Int
    var height: Int
    var changedPixels: Int
    var maskedPixels: Int
    /// Pixel rects with the origin at the top-left (row 0 is the top of the PNG).
    var spots: [(rect: CGRect, changed: Int)]
    var sizeMismatch: Bool
}

/// Pixel diff of a played frame against a baseline, leaving out moving parts.
/// It only reports counts; the caller decides what matches.
enum ScreenCompare {
    static let maskGrow = 4
    static let cell = 8

    /// Width in points of a tvOS screen, for turning points into pixels and back.
    static let pointsWide = 1920.0

    /// `leaveOut` are areas of the screen, in points, where a difference counts as a moving part.
    static func diff(baseline: URL, played: URL, masks: [(frame: URL, prev: URL)], leaveOut: [CGRect] = [],
                     overlay: URL?) throws -> ScreenDiff {
        guard let a = CIImage(contentsOf: baseline), let b = CIImage(contentsOf: played) else {
            throw NSError(domain: "scout", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot load images"])
        }
        let extent = a.extent
        let w = Int(extent.width), h = Int(extent.height)
        guard extent == b.extent else {
            return ScreenDiff(width: w, height: h, changedPixels: 0, maskedPixels: 0, spots: [], sizeMismatch: true)
        }

        let delta = deltaE(a, b, extent)
        var masked = [Bool](repeating: false, count: w * h)
        var anyMask = false
        for pair in masks {
            guard let f = CIImage(contentsOf: pair.frame), let p = CIImage(contentsOf: pair.prev),
                  f.extent == extent, p.extent == extent else { continue }
            let moving = deltaE(f, p, extent)
            for i in 0..<moving.count where moving[i] > Snapshot.threshold { masked[i] = true }
            anyMask = true
        }
        if anyMask { masked = grow(masked, w: w, h: h, by: maskGrow) }
        let scale = Double(w) / pointsWide
        for area in leaveOut {
            // Rounded outwards, so a pixel the video covers in part is left out.
            let px = CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale)
                .integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
            guard !px.isEmpty else { continue }
            for y in Int(px.minY)..<Int(px.maxY) {
                for x in Int(px.minX)..<Int(px.maxX) { masked[y * w + x] = true }
            }
        }

        var changed = [Bool](repeating: false, count: w * h)
        var changedCount = 0, maskedCount = 0
        for i in 0..<delta.count where delta[i] > Snapshot.threshold {
            if masked[i] { maskedCount += 1 } else { changed[i] = true; changedCount += 1 }
        }

        let spots = findSpots(changed, w: w, h: h)
        if let overlay { try writeOverlay(changed: changed, masked: masked, w: w, h: h, to: overlay) }
        return ScreenDiff(width: w, height: h, changedPixels: changedCount, maskedPixels: maskedCount, spots: spots, sizeMismatch: false)
    }

    /// How much of `screen` is left (0…1) outside `leaveOut`, for up to two rectangles.
    static func remaining(screen: CGSize, leaveOut: [CGRect]) -> Double {
        let area = { (r: CGRect) in r.isEmpty ? 0 : r.width * r.height }
        let on = leaveOut.map { $0.intersection(CGRect(origin: .zero, size: screen)) }
        let total = screen.width * screen.height
        guard total > 0 else { return 0 }
        let shared = on.count == 2 ? area(on[0].intersection(on[1])) : 0
        return (total - on.map(area).reduce(0, +) + shared) / total
    }

    /// ΔE per pixel, row 0 first (top of the image).
    private static func deltaE(_ a: CIImage, _ b: CIImage, _ extent: CGRect) -> [Float] {
        let filter = CIFilter(name: "CILabDeltaE")!
        filter.setValue(a, forKey: kCIInputImageKey)
        filter.setValue(b, forKey: "inputImage2")
        let out = filter.outputImage!.cropped(to: extent)
        let w = Int(extent.width), h = Int(extent.height)
        var buffer = [Float](repeating: 0, count: w * h)
        buffer.withUnsafeMutableBytes { raw in
            Snapshot.context.render(out, toBitmap: raw.baseAddress!, rowBytes: w * 4, bounds: extent, format: .Rf, colorSpace: nil)
        }
        return buffer
    }

    /// Square dilation by `r` pixels, as a horizontal then a vertical pass.
    private static func grow(_ m: [Bool], w: Int, h: Int, by r: Int) -> [Bool] {
        var tmp = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let row = y * w
            for x in 0..<w where m[row + x] {
                for k in max(0, x - r)...min(w - 1, x + r) { tmp[row + k] = true }
            }
        }
        var out = [Bool](repeating: false, count: w * h)
        for x in 0..<w {
            for y in 0..<h where tmp[y * w + x] {
                for k in max(0, y - r)...min(h - 1, y + r) { out[k * w + x] = true }
            }
        }
        return out
    }

    private static func findSpots(_ changed: [Bool], w: Int, h: Int) -> [(rect: CGRect, changed: Int)] {
        let cols = (w + cell - 1) / cell, rows = (h + cell - 1) / cell
        var counts = [Int](repeating: 0, count: cols * rows)
        for y in 0..<h {
            for x in 0..<w where changed[y * w + x] { counts[(y / cell) * cols + x / cell] += 1 }
        }
        // Dilate by one cell so near neighbours join; components over the dilated grid.
        var dilated = [Bool](repeating: false, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols where counts[r * cols + c] > 0 {
                for rr in max(0, r - 1)...min(rows - 1, r + 1) {
                    for cc in max(0, c - 1)...min(cols - 1, c + 1) { dilated[rr * cols + cc] = true }
                }
            }
        }
        var seen = [Bool](repeating: false, count: cols * rows)
        var spots: [(rect: CGRect, changed: Int)] = []
        for start in 0..<dilated.count where dilated[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var minC = cols, maxC = -1, minR = rows, maxR = -1, total = 0
            while let i = stack.popLast() {
                let r = i / cols, c = i % cols
                if counts[i] > 0 {
                    total += counts[i]
                    minC = min(minC, c); maxC = max(maxC, c); minR = min(minR, r); maxR = max(maxR, r)
                }
                for rr in max(0, r - 1)...min(rows - 1, r + 1) {
                    for cc in max(0, c - 1)...min(cols - 1, c + 1) {
                        let j = rr * cols + cc
                        if dilated[j] && !seen[j] { seen[j] = true; stack.append(j) }
                    }
                }
            }
            guard total > 0 else { continue }
            let x0 = minC * cell, y0 = minR * cell
            let x1 = min(w, (maxC + 1) * cell), y1 = min(h, (maxR + 1) * cell)
            spots.append((CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), total))
        }
        return spots.sorted { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
    }

    /// Changed pixels red at alpha 0.6, masked pixels grey at alpha 0.35, the rest transparent.
    private static func writeOverlay(changed: [Bool], masked: [Bool], w: Int, h: Int, to url: URL) throws {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            if changed[i] {
                px[i * 4] = 153; px[i * 4 + 3] = 153 // premultiplied: 255 * 0.6
            } else if masked[i] {
                let g = UInt8(128.0 * 0.35 + 0.5)
                px[i * 4] = g; px[i * 4 + 1] = g; px[i * 4 + 2] = g; px[i * 4 + 3] = 89
            }
        }
        let image: CGImage? = px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        guard let image, let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "scout", code: 3, userInfo: [NSLocalizedDescriptionKey: "cannot write overlay"])
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "scout", code: 3, userInfo: [NSLocalizedDescriptionKey: "cannot write overlay"])
        }
    }
}
