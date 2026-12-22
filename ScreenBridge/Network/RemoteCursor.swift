import AppKit

// Transmit the actual pointer artwork, not its screen position. The viewer
// moves its local cursor immediately; only shape changes need the network.
@MainActor
enum RemoteCursor {
    private static let maxPoints = 96
    static let maxBytes = 4 + maxPoints * maxPoints * 16
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

    // Four one-byte fields: point dimensions and hotspot in half-points,
    // followed by tightly packed 2x RGBA. No remote image codec or archives.
    static func encode(_ cursor: NSCursor) -> Data? {
        let size = cursor.image.size
        guard size.width > 0, size.height > 0, max(size.width, size.height) <= CGFloat(maxPoints),
              let image = cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = Int(ceil(size.width)), h = Int(ceil(size.height))
        let hot = cursor.hotSpot
        var data = Data([UInt8(w), UInt8(h), UInt8(min(CGFloat(w), max(0, hot.x)) * 2),
                         UInt8(min(CGFloat(h), max(0, hot.y)) * 2)])
        data.append(Data(count: w * h * 16))
        let drawn = data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
            guard let context = CGContext(data: bytes.baseAddress!.advanced(by: 4), width: w * 2, height: h * 2,
                                          bitsPerComponent: 8, bytesPerRow: w * 8, space: space,
                                          bitmapInfo: format.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w * 2, height: h * 2))
            return true
        }
        return drawn ? data : nil
    }

    static func decode(_ data: Data) -> NSCursor? {
        guard (4...maxBytes).contains(data.count) else { return nil }
        let header = data.prefix(4).map(Int.init)
        let w = header[0], h = header[1]
        guard (1...maxPoints).contains(w), (1...maxPoints).contains(h),
              header[2] <= w * 2, header[3] <= h * 2, data.count == 4 + w * h * 16,
              let provider = CGDataProvider(data: Data(data.dropFirst(4)) as CFData),
              let image = CGImage(width: w * 2, height: h * 2, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: w * 8, space: space, bitmapInfo: format, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let hot = NSPoint(x: CGFloat(header[2]) / 2, y: CGFloat(header[3]) / 2)
        return NSCursor(image: NSImage(cgImage: image, size: CGSize(width: w, height: h)), hotSpot: hot)
    }
}
