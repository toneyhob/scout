import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Host

final class ScreenCompareTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("screencompare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// White frame with red squares; rects are (x, y, w, h) measured from the top-left.
    @discardableResult
    private func frame(_ name: String, w: Int = 400, h: Int = 300, squares: [CGRect] = []) throws -> URL {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        for s in squares { ctx.fill(CGRect(x: s.minX, y: CGFloat(h) - s.maxY, width: s.width, height: s.height)) }
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func size(_ url: URL) -> (Int, Int) {
        let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        return (img.width, img.height)
    }

    func testIdenticalFramesHaveNoSpots() throws {
        let a = try frame("a.png", squares: [CGRect(x: 50, y: 50, width: 20, height: 20)])
        let b = try frame("b.png", squares: [CGRect(x: 50, y: 50, width: 20, height: 20)])
        let d = try ScreenCompare.diff(baseline: a, played: b, masks: [], overlay: nil)
        XCTAssertEqual(d.changedPixels, 0)
        XCTAssertTrue(d.spots.isEmpty)
        XCTAssertFalse(d.sizeMismatch)
    }

    func testSmallSquareIsOneSpot() throws {
        let a = try frame("a.png")
        let b = try frame("b.png", squares: [CGRect(x: 100, y: 100, width: 20, height: 20)])
        let d = try ScreenCompare.diff(baseline: a, played: b, masks: [], overlay: nil)
        XCTAssertEqual(d.changedPixels, 400)
        XCTAssertEqual(d.spots.count, 1)
        XCTAssertEqual(d.spots[0].changed, 400)
        XCTAssertTrue(d.spots[0].rect.contains(CGRect(x: 100, y: 100, width: 20, height: 20)))
        XCTAssertEqual(d.width, 400)
        XCTAssertEqual(d.height, 300)
    }

    func testRectsUseTopLeftOrigin() throws {
        let a = try frame("a.png")
        let b = try frame("b.png", squares: [CGRect(x: 100, y: 10, width: 20, height: 20)])
        let d = try ScreenCompare.diff(baseline: a, played: b, masks: [], overlay: nil)
        XCTAssertEqual(d.spots.count, 1)
        XCTAssertLessThan(d.spots[0].rect.minY, 30)
        XCTAssertTrue(d.spots[0].rect.contains(CGRect(x: 100, y: 10, width: 20, height: 20)))
    }

    func testTwoFarSquaresAreTwoSpots() throws {
        let a = try frame("a.png")
        let far = try frame("far.png", squares: [CGRect(x: 20, y: 100, width: 20, height: 20),
                                                  CGRect(x: 220, y: 100, width: 20, height: 20)])
        XCTAssertEqual(try ScreenCompare.diff(baseline: a, played: far, masks: [], overlay: nil).spots.count, 2)
        let near = try frame("near.png", squares: [CGRect(x: 100, y: 100, width: 20, height: 20),
                                                    CGRect(x: 126, y: 100, width: 20, height: 20)])
        XCTAssertEqual(try ScreenCompare.diff(baseline: a, played: near, masks: [], overlay: nil).spots.count, 1)
    }

    func testMaskedAreaIsNotCounted() throws {
        let a = try frame("a.png")
        let prev = try frame("prev.png")
        let b = try frame("b.png", squares: [CGRect(x: 100, y: 100, width: 20, height: 20)])
        let d = try ScreenCompare.diff(baseline: a, played: b, masks: [(frame: b, prev: prev)], overlay: nil)
        XCTAssertEqual(d.changedPixels, 0)
        XCTAssertGreaterThan(d.maskedPixels, 0)
        XCTAssertTrue(d.spots.isEmpty)
    }

    func testUnusablePairIsIgnored() throws {
        let a = try frame("a.png")
        let b = try frame("b.png", squares: [CGRect(x: 100, y: 100, width: 20, height: 20)])
        let small = try frame("small.png", w: 300, h: 200)
        let missing = dir.appendingPathComponent("missing.png")
        let d = try ScreenCompare.diff(baseline: a, played: b, masks: [(frame: b, prev: small), (frame: missing, prev: a)], overlay: nil)
        XCTAssertEqual(d.changedPixels, 400)
        XCTAssertEqual(d.maskedPixels, 0)
    }

    func testSizeMismatch() throws {
        let a = try frame("a.png")
        let b = try frame("b.png", w: 300, h: 200)
        let d = try ScreenCompare.diff(baseline: a, played: b, masks: [], overlay: nil)
        XCTAssertTrue(d.sizeMismatch)
        XCTAssertTrue(d.spots.isEmpty)
    }

    func testOverlayWritten() throws {
        let a = try frame("a.png")
        let b = try frame("b.png", squares: [CGRect(x: 100, y: 100, width: 20, height: 20)])
        let out = dir.appendingPathComponent("overlay.png")
        _ = try ScreenCompare.diff(baseline: a, played: b, masks: [], overlay: out)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
        XCTAssertTrue(size(out) == (400, 300))
    }

    func testSpeedOnFourKFrames() throws {
        let a = try frame("a.png", w: 3840, h: 2160)
        let b = try frame("b.png", w: 3840, h: 2160, squares: [CGRect(x: 1000, y: 800, width: 40, height: 40)])
        let t0 = Date()
        let d = try ScreenCompare.diff(baseline: a, played: b, masks: [], overlay: nil)
        let elapsed = Date().timeIntervalSince(t0)
        print("ScreenCompare 4K one pair: \(elapsed) s")
        XCTAssertEqual(d.changedPixels, 1600)
        XCTAssertLessThan(elapsed, 3.0)
    }
}
