import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One-bit image. x runs along the tape, y across it (0 = top edge). true = black.
public struct Bitmap: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public private(set) var bits: [Bool]

    public init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
        bits = [Bool](repeating: false, count: self.width * self.height)
    }

    public subscript(x: Int, y: Int) -> Bool {
        get { bits[y * width + x] }
        set { bits[y * width + x] = newValue }
    }

    public var isBlank: Bool { !bits.contains(true) }

    /// ORs `other` in at a position; anything outside is clipped.
    public mutating func draw(_ other: Bitmap, x: Int, y: Int) {
        for sy in max(0, -y)..<max(max(0, -y), min(other.height, height - y)) {
            for sx in max(0, -x)..<max(max(0, -x), min(other.width, width - x)) where other[sx, sy] {
                self[x + sx, y + sy] = true
            }
        }
    }

    public mutating func fill(x: Int, y: Int, width w: Int, height h: Int) {
        for yy in max(0, y)..<max(max(0, y), min(height, y + h)) {
            for xx in max(0, x)..<max(max(0, x), min(width, x + w)) { self[xx, yy] = true }
        }
    }

    public func scaled(by k: Int) -> Bitmap {
        guard k != 1 else { return self }
        var out = Bitmap(width: width * k, height: height * k)
        for y in 0..<out.height { for x in 0..<out.width { out[x, y] = self[x / k, y / k] } }
        return out
    }

    /// Clockwise quarter turns.
    public func rotated(quarterTurns: Int) -> Bitmap {
        let q = ((quarterTurns % 4) + 4) % 4
        if q == 0 { return self }
        var out = q == 2 ? Bitmap(width: width, height: height) : Bitmap(width: height, height: width)
        for y in 0..<height {
            for x in 0..<width where self[x, y] {
                switch q {
                case 1: out[height - 1 - y, x] = true
                case 2: out[width - 1 - x, height - 1 - y] = true
                default: out[y, width - 1 - x] = true
                }
            }
        }
        return out
    }

    public func mirrored() -> Bitmap {
        var out = Bitmap(width: width, height: height)
        for y in 0..<height { for x in 0..<width where self[x, y] { out[width - 1 - x, y] = true } }
        return out
    }

    public func inverted() -> Bitmap {
        var out = self
        for i in out.bits.indices { out.bits[i].toggle() }
        return out
    }

    /// Removes blank rows and columns around the content.
    public func trimmed(horizontal: Bool = true, vertical: Bool = true) -> Bitmap {
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width where self[x, y] {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return Bitmap(width: horizontal ? 0 : width, height: height) }
        if !horizontal { minX = 0; maxX = width - 1 }
        if !vertical { minY = 0; maxY = height - 1 }
        var out = Bitmap(width: maxX - minX + 1, height: maxY - minY + 1)
        for y in 0..<out.height { for x in 0..<out.width { out[x, y] = self[x + minX, y + minY] } }
        return out
    }

    /// Drops up to `atMost` blank columns at the right end.
    public func droppingBlankEnd(atMost: Int, minimum: Int) -> Bitmap {
        var w = width
        while w > max(minimum, width - atMost), !(0..<height).contains(where: { self[w - 1, $0] }) { w -= 1 }
        var out = Bitmap(width: w, height: height)
        out.draw(self, x: 0, y: 0)
        return out
    }

    /// Runs a CoreGraphics drawing and thresholds it. Origin is bottom-left as usual in CG.
    static func drawing(width: Int, height: Int, threshold: UInt8 = 140, _ body: (CGContext) -> Void) -> Bitmap {
        var out = Bitmap(width: width, height: height)
        guard width > 0, height > 0 else { return out }
        let gray = grayscale(width: width, height: height, body)
        for i in out.bits.indices { out.bits[i] = gray[i] < threshold }
        return out
    }

    static func grayscale(width: Int, height: Int, _ body: (CGContext) -> Void) -> [UInt8] {
        var data = [UInt8](repeating: 255, count: width * height)
        data.withUnsafeMutableBytes { p in
            let ctx = CGContext(data: p.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.setShouldSmoothFonts(false)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.setStrokeColor(gray: 0, alpha: 1)
            body(ctx)
        }
        return data
    }

    public func cgImage(scale: Int = 1, paddingTop: Int = 0) -> CGImage? {
        let w = width * scale, h = (height + 2 * paddingTop) * scale
        guard w > 0, h > 0 else { return nil }
        var px = [UInt8](repeating: 255, count: w * h)
        for y in 0..<height * scale {
            for x in 0..<w where self[x / scale, y / scale] { px[(y + paddingTop * scale) * w + x] = 0 }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    public static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
