import AppKit

// AppKit reports window coordinates in points. Only the video rectangle travels
// over the wire, normalized to a top-left origin independent of Retina scale.
struct VideoPoint: Codable, Equatable {
    let x: CGFloat
    let y: CGFloat

    static func videoRect(in view: CGSize, video: CGSize, mode: DisplayScalingMode) -> CGRect {
        guard view.width > 0, view.height > 0, video.width > 0, video.height > 0 else { return .zero }
        var size = view
        if mode != .stretch {
            let sx = view.width / video.width
            let sy = view.height / video.height
            let scale = mode == .fit ? min(sx, sy) : max(sx, sy)
            size = CGSize(width: video.width * scale, height: video.height * scale)
        }
        return CGRect(x: (view.width - size.width) / 2, y: (view.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    static func map(_ point: CGPoint, in rect: CGRect, clamp: Bool = false) -> VideoPoint? {
        guard !rect.isEmpty else { return nil }
        let x = (point.x - rect.minX) / rect.width
        let y = (point.y - rect.minY) / rect.height
        guard clamp || ((0...1).contains(x) && (0...1).contains(y)) else { return nil }
        return VideoPoint(x: max(0, min(1, x)), y: max(0, min(1, y)))
    }

    func position(in display: CGRect) -> CGPoint? {
        guard !display.isEmpty, (0...1).contains(x), (0...1).contains(y) else { return nil }
        return CGPoint(x: display.minX + min(x * display.width, display.width - 1),
                       y: display.minY + min(y * display.height, display.height - 1))
    }
}

enum RemoteInput: Codable {
    enum Motion: String, Codable { case move, down, drag, up }
    case pointer(Motion, VideoPoint, right: Bool, clicks: Int, flags: UInt64)
    case scroll(VideoPoint, dx: Int32, dy: Int32, flags: UInt64)
    case key(UInt16, down: Bool, repeating: Bool, flags: UInt64)
    case release
    // An explicit opt-in so a new sender never sends a cursor packet to an
    // older viewer. Older senders ignore unrecognized input variants.
    case requestCursor

    var isClick: Bool {
        if case .pointer(.down, _, _, _, _) = self { return true }
        return false
    }
}

@MainActor
final class InputDestination {
    let canPost: () -> Bool
    private let bounds: () -> CGRect
    private let post: (CGEvent) -> Void
    private var keys = Set<UInt16>()
    private var buttons = [Bool: CGPoint]()
    private let allowedFlags: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand,
                                              .maskAlphaShift, .maskNumericPad, .maskSecondaryFn]

    init(bounds: @escaping () -> CGRect, canPost: @escaping () -> Bool = { true },
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.canPost = canPost
        self.bounds = bounds
        self.post = post
    }

    func apply(_ input: RemoteInput) {
        switch input {
        case .pointer(let motion, let point, let right, let clicks, let flags):
            guard let location = point.position(in: bounds()) else { return }
            let type: CGEventType
            switch motion {
            case .move:
                type = .mouseMoved
            case .down:
                guard buttons[right] == nil else { return }
                buttons[right] = location
                type = right ? .rightMouseDown : .leftMouseDown
            case .drag:
                guard buttons[right] != nil else { return }
                buttons[right] = location
                type = right ? .rightMouseDragged : .leftMouseDragged
            case .up:
                guard buttons.removeValue(forKey: right) != nil else { return }
                type = right ? .rightMouseUp : .leftMouseUp
            }
            mouse(type, at: location, right: right, clicks: clicks, flags: flags)
        case .scroll(let point, let dx, let dy, let flags):
            guard let location = point.position(in: bounds()),
                  (-10000...10000).contains(dx), (-10000...10000).contains(dy),
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: dy, wheel2: dx, wheel3: 0) else { return }
            event.location = location
            event.flags = CGEventFlags(rawValue: flags).intersection(allowedFlags)
            post(event)
        case .key(let code, let down, let repeating, let flags):
            guard code < 128, !(54...63).contains(code),
                  let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
            if down {
                keys.insert(code)
            } else if keys.remove(code) == nil {
                return
            }
            event.flags = CGEventFlags(rawValue: flags).intersection(allowedFlags)
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
            post(event)
        case .release:
            releaseAll()
        case .requestCursor:
            break
        }
    }

    func releaseAll() {
        for code in keys {
            if let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) {
                event.flags = []
                post(event)
            }
        }
        for (right, point) in buttons {
            mouse(right ? .rightMouseUp : .leftMouseUp, at: point, right: right, clicks: 1, flags: 0)
        }
        keys.removeAll()
        buttons.removeAll()
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, right: Bool, clicks: Int, flags: UInt64) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: right ? .right : .left) else { return }
        event.flags = CGEventFlags(rawValue: flags).intersection(allowedFlags)
        event.setIntegerValueField(.mouseEventClickState, value: Int64(min(3, max(0, clicks))))
        post(event)
    }
}
