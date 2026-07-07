import Foundation
import CoreGraphics

/// Difference-hash (dHash) perceptual image hashing. Two images whose hashes
/// are within a small Hamming distance are visually near-identical, which is
/// robust to re-encoding, resizing, and small edits — unlike byte checksums.
enum PerceptualHash {
    static func dHash(_ image: CGImage) -> UInt64? {
        let width = 9, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Featureless images (solid walls, blank screenshots) all produce the
        // same hash and would be falsely grouped as duplicates — skip them.
        guard let minPixel = pixels.min(), let maxPixel = pixels.max(),
              maxPixel - minPixel >= 10 else { return nil }

        var hash: UInt64 = 0
        for y in 0..<height {
            for x in 0..<(width - 1) {
                hash <<= 1
                if pixels[y * width + x] > pixels[y * width + x + 1] {
                    hash |= 1
                }
            }
        }
        return hash
    }

    static func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }
}
