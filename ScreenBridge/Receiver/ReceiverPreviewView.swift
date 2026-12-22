import AVFoundation
import SwiftUI

struct ReceiverPreviewView: View {
    let scalingMode: DisplayScalingMode
    @ObservedObject var discovery: DiscoveryService
    var isFullscreen = false

    private var inputHandler: ((RemoteInput) -> Void)? {
        guard discovery.isReceiving, discovery.controlEnabled else { return nil }
        return { discovery.sendInput($0) }
    }

    var body: some View {
        ZStack {
            Color.black
            ReceiverSurface(renderer: discovery.receiverRenderer, size: discovery.videoSize,
                            mode: scalingMode, isFullscreen: isFullscreen, send: inputHandler,
                            cursor: discovery.remoteCursor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if discovery.isReceiving && !discovery.controlEnabled && (isFullscreen || discovery.rememberState == .waitingForApproval || discovery.rememberState == .saving) {
                VStack {
                    Spacer()
                    Text(discovery.rememberState == .waitingForApproval || discovery.rememberState == .saving
                         ? "View only · Finish pairing on the sharing Mac"
                         : "View only · Click Allow Control on the sharing Mac")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.82), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(12)
                }
                .allowsHitTesting(false)
            } else if !discovery.isReceiving {
                VStack(spacing: 8) {
                    Text(discovery.connected ? "Waiting for video" : "View another Mac")
                        .font(isFullscreen ? .title2.weight(.semibold) : .headline)
                    Text(discovery.connected || discovery.connectingSender != nil
                         ? discovery.connectionStatus : "Click Connect beside a Mac under Nearby Macs.")
                        .foregroundStyle(.secondary)
                }
                .padding(24)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isFullscreen || discovery.connected ? 0 : 8))
    }
}

private struct ReceiverSurface: NSViewRepresentable {
    let renderer: SampleBufferRenderer
    let size: CGSize
    let mode: DisplayScalingMode
    let isFullscreen: Bool
    let send: ((RemoteInput) -> Void)?
    let cursor: NSCursor?

    func makeCoordinator() -> SampleBufferRenderer { renderer }

    func makeNSView(context: Context) -> InputView {
        let view = InputView()
        if isFullscreen { view.fullscreenRenderer = renderer }
        renderer.attach(view.videoLayer)
        view.videoLayer.videoGravity = .resize
        return view
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.updateGeometry(size: size, mode: mode)
        view.send = send
        view.remoteCursor = send == nil ? nil : cursor
    }

    static func dismantleNSView(_ view: InputView, coordinator: SampleBufferRenderer) {
        view.send = nil
        view.remoteCursor = nil
        view.fullscreenRenderer?.fullscreenPixels = .zero
        view.fullscreenRenderer = nil
        coordinator.detach(view.videoLayer)
    }
}

// AppKit delivers keys only to the focused picture. No system-wide event monitor.
final class InputView: NSView {
    let videoLayer = AVSampleBufferDisplayLayer()
    var remoteCursor: NSCursor? {
        didSet {
            if remoteCursor !== oldValue { window?.invalidateCursorRects(for: self) }
        }
    }
    weak var fullscreenRenderer: SampleBufferRenderer?
    private var videoSize = CGSize.zero
    private var mode = DisplayScalingMode.fit
    var send: ((RemoteInput) -> Void)? {
        willSet { if newValue == nil && send != nil { lostFocus() } }
    }
    private var tracking: NSTrackingArea?
    private var held = Set<Bool>()
    private var clicked = false
    private var focused: Bool { clicked && window?.firstResponder === self && window?.isKeyWindow == true }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { send != nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { send != nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(videoLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateGeometry(size: CGSize, mode: DisplayScalingMode) {
        guard videoSize != size || self.mode != mode else { return }
        videoSize = size
        self.mode = mode
        positionVideo()
    }

    override func layout() {
        super.layout()
        positionVideo()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        positionVideo()
    }

    private func positionVideo() {
        // One rectangle for both the displayed pixels and the mouse, including Fill's crop.
        let previous = videoLayer.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contentsScale = window?.backingScaleFactor ?? 1
        videoLayer.frame = VideoPoint.videoRect(in: bounds.size, video: videoSize, mode: mode)
        CATransaction.commit()
        if videoLayer.frame != previous { window?.invalidateCursorRects(for: self) }
        fullscreenRenderer?.fullscreenPixels = convertToBacking(videoLayer.frame).size
    }

    var remoteCursorRect: CGRect {
        guard remoteCursor != nil, send != nil else { return .zero }
        return visibleRect.intersection(videoLayer.frame)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let picture = remoteCursorRect
        if let remoteCursor, !picture.isEmpty {
            addCursorRect(picture, cursor: remoteCursor)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            if window.firstResponder === self { window.makeFirstResponder(nil) }
        }
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(lostFocus),
                                                   name: NSWindow.didResignKeyNotification, object: newWindow)
        }
    }

    @objc private func lostFocus() {
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    override func resignFirstResponder() -> Bool {
        clicked = false
        held.removeAll()
        send?(.release)
        return super.resignFirstResponder()
    }

    private func position(_ event: NSEvent, clamp: Bool = false) -> VideoPoint? {
        VideoPoint.map(convert(event.locationInWindow, from: nil), in: videoLayer.frame, clamp: clamp)
    }

    private func pointer(_ event: NSEvent, _ motion: RemoteInput.Motion, right: Bool = false) {
        guard send != nil else { return }
        let dragging = motion == .drag || motion == .up
        guard !dragging || held.contains(right) else { return }
        guard let point = position(event, clamp: dragging) else {
            if motion == .down { lostFocus() }
            return
        }
        if motion == .down {
            // A window may temporarily refuse keyboard focus. Mouse delivery is independent.
            clicked = window?.makeFirstResponder(self) == true
            held.insert(right)
            // The first click can arrive before any hover event, especially on window controls.
            send?(.pointer(.move, point, right: false, clicks: 0, flags: UInt64(event.modifierFlags.rawValue)))
        } else if motion == .up {
            held.remove(right)
        } else if motion == .move && window?.isKeyWindow != true { return }
        let count = (motion == .down || motion == .up) ? event.clickCount : 0
        send?(.pointer(motion, point, right: right, clicks: count, flags: UInt64(event.modifierFlags.rawValue)))
    }

    override func mouseMoved(with event: NSEvent) { pointer(event, .move) }
    override func mouseDown(with event: NSEvent) { pointer(event, .down) }
    override func mouseDragged(with event: NSEvent) { pointer(event, .drag) }
    override func mouseUp(with event: NSEvent) { pointer(event, .up) }
    override func rightMouseDown(with event: NSEvent) { pointer(event, .down, right: true) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event, .drag, right: true) }
    override func rightMouseUp(with event: NSEvent) { pointer(event, .up, right: true) }

    override func scrollWheel(with event: NSEvent) {
        guard focused, let point = position(event) else { return }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
        let dx = Int32((event.scrollingDeltaX * scale).rounded())
        let dy = Int32((event.scrollingDeltaY * scale).rounded())
        if dx != 0 || dy != 0 {
            send?(.scroll(point, dx: dx, dy: dy, flags: UInt64(event.modifierFlags.rawValue)))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard focused else { return }
        if event.keyCode == 53 { lostFocus(); return }
        send?(.key(event.keyCode, down: true, repeating: event.isARepeat, flags: UInt64(event.modifierFlags.rawValue)))
    }

    override func keyUp(with event: NSEvent) {
        guard focused else { return }
        send?(.key(event.keyCode, down: false, repeating: false, flags: UInt64(event.modifierFlags.rawValue)))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard focused, event.modifierFlags.contains(.command),
              ![12, 13].contains(event.keyCode),
              !(event.keyCode == 3 && event.modifierFlags.contains(.control)) else { return false }
        keyDown(with: event)
        // AppKit can consume the key-up of a Command shortcut.
        keyUp(with: event)
        return true
    }
}
