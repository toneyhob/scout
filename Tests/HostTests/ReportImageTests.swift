import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Host

final class ReportImageTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("reportimage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Transparent, with `color` over the left half, or everywhere.
    private func png(_ name: String, w: Int, h: Int, color: CGColor, leftHalf: Bool = false) throws -> URL {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: leftHalf ? w / 2 : w, height: h))
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func read(_ jpeg: Data) throws -> CGImage {
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// Red, green and blue at a point given as fractions of the image.
    private func pixel(_ image: CGImage, _ x: Double, _ y: Double) -> [Int] {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let i = (Int(y * Double(image.height)) * image.width + Int(x * Double(image.width))) * 4
        return px[i..<(i + 3)].map(Int.init)
    }

    private let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

    func testReducesToMaxWidth() throws {
        let image = try read(XCTUnwrap(ReportImage.jpeg(png: png("a.png", w: 3840, h: 2160, color: blue))))
        XCTAssertEqual([image.width, image.height], [1280, 720])
    }

    /// The limit is on the width, not on the longer side.
    func testTallImage() throws {
        let image = try read(XCTUnwrap(ReportImage.jpeg(png: png("a.png", w: 1000, h: 2000, color: blue))))
        XCTAssertEqual([image.width, image.height], [1000, 2000])
    }

    func testDoesNotEnlarge() throws {
        let image = try read(XCTUnwrap(ReportImage.jpeg(png: png("a.png", w: 640, h: 360, color: blue))))
        XCTAssertEqual([image.width, image.height], [640, 360])
    }

    func testOverlayIsStretchedOver() throws {
        let shot = try png("a.png", w: 640, h: 360, color: blue)
        let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.6)
        let overlay = try png("o.png", w: 320, h: 180, color: red, leftHalf: true)
        let image = try read(XCTUnwrap(ReportImage.jpeg(png: shot, overlay: overlay)))
        XCTAssertEqual([image.width, image.height], [640, 360])
        let left = pixel(image, 0.4, 0.8), right = pixel(image, 0.75, 0.8)
        XCTAssertGreaterThan(left[0], 100)
        XCTAssertLessThan(right[0], 30)
        XCTAssertGreaterThan(right[2], 220)
    }

    func testUnreadable() throws {
        let text = dir.appendingPathComponent("text.png")
        try Data("not an image".utf8).write(to: text)
        let shot = try png("a.png", w: 64, h: 36, color: blue)
        let missing = dir.appendingPathComponent("missing.png")
        XCTAssertNil(ReportImage.jpeg(png: missing))
        XCTAssertNil(ReportImage.jpeg(png: text))
        // Shown as the marked image, one without its marks would say that nothing differs.
        XCTAssertNil(ReportImage.jpeg(png: shot, overlay: missing))
    }
}
