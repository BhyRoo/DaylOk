import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns a screen image into a small file, and tells whether two are the same.
enum ImageShrinker {
    static let targetBytes = 150_000

    /// HEIC under the target size: lower quality first, then fewer pixels.
    static func heic(_ image: CGImage, maxPixels: Int, targetBytes: Int = targetBytes) -> Data? {
        var smallest: Data?
        for scale in [1.0, 0.8, 0.65, 0.5] {
            guard let scaled = scaled(image, maxPixels: Int(Double(maxPixels) * scale)) else { continue }
            for quality in [0.6, 0.45, 0.3] {
                guard let data = encode(scaled, as: .heic, quality: quality) else { return nil }
                if data.count <= targetBytes { return data }
                if data.count < smallest?.count ?? .max { smallest = data }
            }
        }
        return smallest
    }

    /// A small JPEG, which mail programs and Excel can all show.
    static func thumbnail(of file: URL, maxPixels: Int = 480) -> (data: Data, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary),
              let data = encode(image, as: .jpeg, quality: 0.6)
        else { return nil }
        return (data, image.width, image.height)
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func scaled(_ image: CGImage, maxPixels: Int) -> CGImage? {
        let ratio = min(1, Double(maxPixels) / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * ratio)), height = max(1, Int(Double(image.height) * ratio))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// A coarse grey copy to compare captures by.
    static func fingerprint(_ image: CGImage) -> [UInt8] {
        let width = 160, height = 100
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    /// The same but for a few cells, such as the clock in the menu bar.
    static func isUnchanged(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count else { return false }
        return zip(old, new).count { abs(Int($0) - Int($1)) > 8 } <= 16
    }
}
