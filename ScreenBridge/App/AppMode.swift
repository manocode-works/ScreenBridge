import Foundation

enum AppMode: String, CaseIterable, Identifiable {
    case sender
    case receiver

    var id: Self { self }

    var title: String {
        switch self {
        case .sender:
            return "Share This Mac"
        case .receiver:
            return "View Another Mac"
        }
    }

    var subtitle: String {
        switch self {
        case .sender:
            return "Capture this display and send it to another Mac."
        case .receiver:
            return "Discover another Mac and show its display fullscreen."
        }
    }

    var systemImage: String {
        switch self {
        case .sender:
            return "rectangle.on.rectangle.angled"
        case .receiver:
            return "display"
        }
    }
}

