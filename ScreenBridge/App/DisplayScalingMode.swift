import AVFoundation
import Foundation

enum DisplayScalingMode: String, CaseIterable, Identifiable {
    case fit
    case fill
    case stretch

    var id: Self { self }

    var title: String {
        switch self {
        case .fit:
            return "Fit"
        case .fill:
            return "Fill"
        case .stretch:
            return "Stretch"
        }
    }

    var subtitle: String {
        switch self {
        case .fit:
            return "No crop"
        case .fill:
            return "Zoom to fill (crops edges)"
        case .stretch:
            return "Distort"
        }
    }

    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fit:
            return .resizeAspect
        case .fill:
            return .resizeAspectFill
        case .stretch:
            return .resize
        }
    }
}
