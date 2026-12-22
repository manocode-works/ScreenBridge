import CoreGraphics
import Foundation

struct CaptureDisplay: Identifiable, Hashable {
    let displayID: CGDirectDisplayID
    let name: String
    let width: Int
    let height: Int

    var id: CGDirectDisplayID { displayID }

    var resolutions: [StreamResolution] {
        let mode = CGDisplayCopyDisplayMode(displayID)
        return Self.resolutions(pixelWidth: mode?.pixelWidth ?? width, pixelHeight: mode?.pixelHeight ?? height)
    }

    static func resolutions(pixelWidth: Int, pixelHeight: Int) -> [StreamResolution] {
        let size = streamSize(pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        let maximum = StreamResolution(limit: 0, width: size.width, height: size.height)
        let smaller = [2560, 1920, 1280].filter { $0 < size.width }.map { width in
            let height = Int((Double(size.height * width) / Double(size.width * 2)).rounded()) * 2
            return StreamResolution(limit: width, width: width, height: max(2, height))
        }
        return [maximum] + smaller
    }

    // Use the display's backing pixels, not the logical desktop coordinates.
    // Keep larger displays within a 4K pixel budget, with even dimensions for 4:2:0.
    static func streamSize(pixelWidth: Int, pixelHeight: Int) -> (width: Int, height: Int) {
        let w = Double(max(2, pixelWidth))
        let h = Double(max(2, pixelHeight))
        let scale = min(1, 4096 / max(w, h), sqrt(3840 * 2160 / (w * h)))
        return (max(2, Int(w * scale) & ~1), max(2, Int(h * scale) & ~1))
    }
}

struct StreamResolution: Identifiable, Equatable {
    let limit: Int  // Zero follows the display's highest supported stream size.
    let width: Int
    let height: Int
    var id: Int { limit }
    var label: String { "\(width) × \(height)" }
}

enum StreamFrameRate: Int, CaseIterable {
    case standard = 30
    case smooth = 60
}

enum StreamQuality: String, CaseIterable {
    case high = "High"
    case balanced = "Balanced"
    case low = "Low bandwidth"

    func megabits(width: Int, height: Int) -> Int {
        let pixels = Double(width * height)
        switch self {
        case .high: return max(8, Int((pixels * 4 / 1_000_000).rounded()))
        case .balanced: return max(5, Int((pixels * 2.5 / 1_000_000).rounded()))
        case .low: return max(2, Int((pixels * 1.25 / 1_000_000).rounded()))
        }
    }
}
