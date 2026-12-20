import CoreGraphics

/// Decides whether a captured frame is worth showing.
///
/// A covered window can come back black (Safari's video layer: mean luminance ≈ 5 vs ≈ 270 visible,
/// on a 0–765 R+G+B scale). Only near-black frames are rejected; a uniform frame is legitimate
/// (an empty document, a dark-mode window).
public enum FrameCheck {
    /// Mean R+G+B (0…765) below this counts as black.
    public static let blackThreshold: Double = 24

    public static func isUsable(meanLuminance: Double) -> Bool { meanLuminance >= blackThreshold }

    /// Mean R+G+B of `image`, sampled at 16×16.
    public static func meanLuminance(_ image: CGImage) -> Double {
        let side = 16
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data else { return 0 }
        let px = data.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0
        for i in 0..<(side * side) { sum += Double(px[i * 4]) + Double(px[i * 4 + 1]) + Double(px[i * 4 + 2]) }
        return sum / Double(side * side)
    }

    public static func isUsable(_ image: CGImage) -> Bool { isUsable(meanLuminance: meanLuminance(image)) }
}
