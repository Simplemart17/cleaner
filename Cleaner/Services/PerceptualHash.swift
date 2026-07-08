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

    /// Blur score via variance of the Laplacian on a 32×32 gray thumbnail.
    /// Low values mean few sharp edges (out of focus). Returns nil if the
    /// image can't be rasterized. Scale-normalized so it's comparable across
    /// photos. A typical cutoff for "blurry" is ~ < 60.
    static func sharpness(_ image: CGImage) -> Double? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side)
        guard let context = CGContext(
            data: &pixels,
            width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        // Discard blank frames (contrastless) so they aren't called "blurry".
        guard let lo = pixels.min(), let hi = pixels.max(), hi - lo >= 8 else { return nil }

        var values: [Double] = []
        values.reserveCapacity((side - 2) * (side - 2))
        for y in 1..<(side - 1) {
            for x in 1..<(side - 1) {
                let center = Int(pixels[y * side + x])
                let lap = 4 * center
                    - Int(pixels[(y - 1) * side + x])
                    - Int(pixels[(y + 1) * side + x])
                    - Int(pixels[y * side + x - 1])
                    - Int(pixels[y * side + x + 1])
                values.append(Double(lap))
            }
        }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return variance
    }
}
