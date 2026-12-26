import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ReportImage {
    /// nil when `png`, or a given `overlay`, is missing or unreadable. `overlay` is drawn over `png`, stretched to its size.
    static func jpeg(png: URL, overlay: URL? = nil, maxWidth: Int = 1280, quality: Double = 0.7) -> Data? {
        // A report holds dozens of full-size screens, read one after another.
        autoreleasepool {
            guard let shot = reduced(png, maxWidth: maxWidth),
                  let ctx = CGContext(data: nil, width: shot.width, height: shot.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            let all = CGRect(x: 0, y: 0, width: shot.width, height: shot.height)
            ctx.draw(shot, in: all)
            if let overlay {
                guard let marks = reduced(overlay, maxWidth: maxWidth) else { return nil }
                ctx.draw(marks, in: all)
            }
            let data = NSMutableData()
            guard let image = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            return CGImageDestinationFinalize(dest) ? data as Data : nil
        }
    }

    private static func reduced(_ url: URL, maxWidth: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        // ImageIO limits the longer side.
        let longest = w > maxWidth ? max(maxWidth, h * maxWidth / w) : max(w, h)
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longest,
        ] as CFDictionary)
    }
}
