import SwiftUI

@MainActor
final class DisplayWindowPresenter: ObservableObject {
    private var window: NSWindow?
    private var windowDelegate: DisplayWindowDelegate?

    func close() { window?.close() }

    func showSenderPreview(renderer: SampleBufferRenderer) {
        showWindow {
            DisplayWindowView(renderer: renderer)
        }
    }

    func showReceiverPreview(discovery: DiscoveryService) {
        showWindow {
            ReceiverWindowView(discovery: discovery)
        }
    }

    private func showWindow<Content: View>(@ViewBuilder content: () -> Content) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        let window = FullscreenDisplayWindow(
            contentRect: screenFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        window.title = "ScreenBridge Display"
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = NSHostingView(rootView: content())
        window.isReleasedWhenClosed = false
        let windowDelegate = DisplayWindowDelegate { [weak self] in
            self?.window = nil
            self?.windowDelegate = nil
        }
        window.delegate = windowDelegate

        self.window = window
        self.windowDelegate = windowDelegate
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }
}

// This window exists only for fullscreen. Handle Esc before an input view or
// AppKit's default fullscreen shortcut can consume it and leave a second window.
final class FullscreenDisplayWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            cancelOperation(nil)
            return
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        makeFirstResponder(nil)
        close()
    }
}

private struct DisplayWindowView: View {
    let renderer: SampleBufferRenderer
    @AppStorage("displayScalingMode") private var scalingMode: DisplayScalingMode = .fit

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            SampleBufferDisplayView(renderer: renderer, scalingMode: scalingMode)
                .ignoresSafeArea()
        }
    }
}

private struct ReceiverWindowView: View {
    @ObservedObject var discovery: DiscoveryService
    @AppStorage("displayScalingMode") private var scalingMode: DisplayScalingMode = .fit

    var body: some View {
        ReceiverPreviewView(
            scalingMode: scalingMode,
            discovery: discovery,
            isFullscreen: true
        )
        .ignoresSafeArea()
    }
}

private final class DisplayWindowDelegate: NSObject, NSWindowDelegate {
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}
