import AppKit
import AVFoundation

// Exercise AppKit's window-to-view conversion without showing a window or posting events.
@main @MainActor
struct ReceiverViewChecks {
    static func main() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1024, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = InputView(frame: CGRect(x: 24, y: 86, width: 640, height: 360))
        window.contentView!.addSubview(view)
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1116)
        var events = [RemoteInput]()
        view.send = { events.append($0) }
        func click(x: CGFloat, y: CGFloat) {
            let location = CGPoint(x: view.frame.minX + x, y: view.frame.maxY - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                               timestamp: 1, windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 1, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { view.mouseDown(with: event) }
                else { view.mouseUp(with: event) }
            }
        }
        func check(x: CGFloat, y: CGFloat, expected: CGPoint) {
            events.removeAll()
            click(x: x, y: y)
            precondition(events.count == 3)
            guard case .pointer(.move, let hover, _, _, _) = events[0],
                  case .pointer(.down, let down, _, 1, _) = events[1],
                  case .pointer(.up, let up, _, 1, _) = events[2],
                  hover == down, up == down, let hit = down.position(in: display) else {
                fatalError("Incomplete click")
            }
            precondition(abs(hit.x - expected.x) < 0.1 && abs(hit.y - expected.y) < 0.1)
        }

        view.updateGeometry(size: display.size, mode: .fit)
        view.layoutSubtreeIfNeeded()
        view.remoteCursor = .pointingHand
        precondition(view.remoteCursorRect.contains(CGPoint(x: 320, y: 180)))
        precondition(!view.remoteCursorRect.contains(CGPoint(x: 5, y: 180)))
        click(x: 5, y: 180)
        precondition(events.isEmpty)
        let fitScale = 360 / display.height
        let leftBar = (640 - display.width * fitScale) / 2
        check(x: leftBar + 38 * fitScale, y: 52 * fitScale, expected: CGPoint(x: 38, y: 52))

        view.updateGeometry(size: display.size, mode: .fill)
        view.layoutSubtreeIfNeeded()
        check(x: 40, y: 20, expected: CGPoint(x: 108, y: 126))
        view.setFrameSize(CGSize(width: 864, height: 558))
        view.updateGeometry(size: display.size, mode: .fit)
        view.layoutSubtreeIfNeeded()
        check(x: 19, y: 26, expected: CGPoint(x: 38, y: 52))
        view.send = nil
        precondition(view.remoteCursorRect.isEmpty)
        let count = events.count
        click(x: 19, y: 26)
        precondition(events.count == count)
        print("AppKit Fit, bars, Fill, resize, hover, window controls and view-only passed")
    }
}
