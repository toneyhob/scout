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

    // The 400×300 frames show a 1920×1440 screen, so one pixel is 4.8 points.
    private func points(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * 4.8, y: r.minY * 4.8, width: r.width * 4.8, height: r.height * 4.8)
    }

    func testVideoAreaIsLeftOut() throws {
        let video = CGRect(x: 40, y: 10, width: 200, height: 80)
        let a = try frame("a.png")
        let inside = try frame("inside.png", squares: [video])
        let d = try ScreenCompare.diff(baseline: a, played: inside, masks: [], leaveOut: [points(video)], overlay: nil)
        XCTAssertEqual(d.changedPixels, 0)
        XCTAssertEqual(d.maskedPixels, 200 * 80)
        XCTAssertTrue(d.spots.isEmpty)

        // The same area counted from the bottom of the screen is not left out.
        let block = CGRect(x: 100, y: 220, width: 16, height: 16)
        let outside = try frame("outside.png", squares: [video, block])
        let o = try ScreenCompare.diff(baseline: a, played: outside, masks: [], leaveOut: [points(video)], overlay: nil)
        XCTAssertEqual(o.changedPixels, 256)
        XCTAssertEqual(o.spots.count, 1)
        XCTAssertTrue(o.spots[0].rect.contains(block))
    }

    func testBothSidesAreLeftOut() throws {
        let one = CGRect(x: 20, y: 10, width: 80, height: 60), two = CGRect(x: 200, y: 150, width: 80, height: 60)
        let a = try frame("a.png", squares: [one])
        let b = try frame("b.png", squares: [two])
        let d = try ScreenCompare.diff(baseline: a, played: b, masks: [], leaveOut: [points(one), points(two)], overlay: nil)
        XCTAssertEqual(d.changedPixels, 0)
        XCTAssertTrue(d.spots.isEmpty)
        XCTAssertEqual(try ScreenCompare.diff(baseline: a, played: b, masks: [], leaveOut: [points(one)], overlay: nil).spots.count, 1)
    }

    func testVideoPartlyOrWhollyOffScreen() throws {
        let a = try frame("a.png")
        let b = try frame("b.png", squares: [CGRect(x: 0, y: 0, width: 30, height: 30)])
        let partly = points(CGRect(x: -50, y: -50, width: 80, height: 80))
        XCTAssertEqual(try ScreenCompare.diff(baseline: a, played: b, masks: [], leaveOut: [partly], overlay: nil).changedPixels, 0)
        let off = points(CGRect(x: 500, y: 400, width: 80, height: 80))
        XCTAssertEqual(try ScreenCompare.diff(baseline: a, played: b, masks: [], leaveOut: [off], overlay: nil).changedPixels, 900)
    }

    func testRemaining() {
        let screen = CGSize(width: 1920, height: 1080)
        let rect = { (x: Double, y: Double, w: Double, h: Double) in CGRect(x: x, y: y, width: w, height: h) }
        XCTAssertEqual(ScreenCompare.remaining(screen: screen, leaveOut: []), 1)
        XCTAssertEqual(ScreenCompare.remaining(screen: screen, leaveOut: [rect(0, 0, 1920, 1080)]), 0)
        XCTAssertEqual(ScreenCompare.remaining(screen: screen, leaveOut: [rect(0, 0, 960, 1080), rect(960, 0, 960, 1080)]), 0)
        XCTAssertEqual(ScreenCompare.remaining(screen: screen, leaveOut: [rect(0, 0, 960, 1080), rect(0, 0, 960, 1080)]), 0.5)
        XCTAssertEqual(ScreenCompare.remaining(screen: screen, leaveOut: [rect(0, 0, 960, 1080), rect(480, 0, 960, 1080)]), 0.25)
        XCTAssertEqual(ScreenCompare.remaining(screen: screen, leaveOut: [rect(-960, 0, 1920, 1080)]), 0.5)
        XCTAssertEqual(ScreenCompare.remaining(screen: screen, leaveOut: [rect(2000, 0, 960, 1080)]), 1)
        XCTAssertEqual(ScreenCompare.remaining(screen: screen, leaveOut: [rect(0, 0, 1728, 1080)]), 0.1)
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
