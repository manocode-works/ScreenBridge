import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

enum CaptureState: Equatable {
    case idle
    case loadingDisplays
    case permissionRequired
    case starting
    case running
    case failed(String)

    var title: String {
        switch self {
        case .idle:
            return "Ready"
        case .loadingDisplays:
            return "Loading displays"
        case .permissionRequired:
            return "Screen recording permission needed"
        case .starting:
            return "Starting capture"
        case .running:
            return "Sharing"
        case .failed:
            return "Capture failed"
        }
    }

    var message: String {
        switch self {
        case .idle:
            return "Select a display and start sharing."
        case .loadingDisplays:
            return "Reading available displays from macOS."
        case .permissionRequired:
            return "Allow ScreenBridge in Screen Recording, then restart the app."
        case .starting:
            return "Preparing the screen stream."
        case .running:
            return "This Mac’s display is being captured."
        case .failed(let message):
            return message
        }
    }

    var isRunning: Bool {
        if case .running = self {
            return true
        }
        return false
    }
}

@MainActor
final class ScreenCaptureController: NSObject, ObservableObject {
    @Published private(set) var state: CaptureState = .idle
    @Published private(set) var displays: [CaptureDisplay] = []
    @Published var selectedDisplayID: CGDirectDisplayID?

    let renderer = SampleBufferRenderer()
    var onFrame: ((CMSampleBuffer) -> Void)?

    private let outputQueue = DispatchQueue(label: "app.screenbridge.capture-output", qos: .userInteractive)
    private var shareableContent: SCShareableContent?
    private var stream: SCStream?
    private var streamOutput: ScreenCaptureOutput?
    private var configuration: SCStreamConfiguration?
    private var remoteControlActive = false
    private var updatingCursor = false

    func setRemoteControlActive(_ active: Bool) {
        remoteControlActive = active
        // The viewer already draws its own pointer. Keep the captured pointer
        // for view-only sessions, and serialize changes if approval flips twice.
        guard !updatingCursor, stream != nil else { return }
        updatingCursor = true
        Task {
            defer { updatingCursor = false }
            while let stream, let configuration, configuration.showsCursor == remoteControlActive {
                configuration.showsCursor = !remoteControlActive
                do {
                    try await stream.updateConfiguration(configuration)
                } catch {
                    guard self.stream === stream else { continue }
                    configuration.showsCursor.toggle()
                    NSLog("Could not update captured cursor: %@", error.localizedDescription)
                    break
                }
            }
        }
    }

    func refreshDisplays() {
        Task {
            await loadDisplays()
        }
    }

    func startSharing(resolutionLimit: Int, frameRate: StreamFrameRate) {
        Task {
            await startCapture(resolutionLimit: resolutionLimit, frameRate: frameRate)
        }
    }

    func stopSharing() {
        Task {
            await stopCapture()
        }
    }

    private func loadDisplays() async {
        guard ensureScreenCapturePermission() else {
            state = .permissionRequired
            return
        }

        state = .loadingDisplays

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            shareableContent = content

            let mappedDisplays = content.displays.map { display in
                CaptureDisplay(
                    displayID: display.displayID,
                    name: Self.displayName(for: display.displayID),
                    width: display.width,
                    height: display.height
                )
            }

            displays = mappedDisplays

            if selectedDisplayID == nil || !mappedDisplays.contains(where: { $0.displayID == selectedDisplayID }) {
                selectedDisplayID = mappedDisplays.first?.displayID
            }

            state = .idle
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func startCapture(resolutionLimit: Int, frameRate: StreamFrameRate) async {
        guard ensureScreenCapturePermission() else {
            state = .permissionRequired
            return
        }

        if displays.isEmpty || shareableContent == nil {
            await loadDisplays()
        }

        guard let content = shareableContent else {
            state = .failed("No shareable display content is available.")
            return
        }

        let selectedDisplay = content.displays.first(where: { $0.displayID == selectedDisplayID }) ?? content.displays.first

        guard let selectedDisplay else {
            state = .failed("No display was found to capture.")
            return
        }
        selectedDisplayID = selectedDisplay.displayID

        state = .starting
        await stopCapture()
        state = .starting

        let resolutions = displays.first { $0.displayID == selectedDisplay.displayID }?.resolutions
            ?? CaptureDisplay.resolutions(pixelWidth: selectedDisplay.width, pixelHeight: selectedDisplay.height)
        let size = resolutions.first { $0.limit == resolutionLimit } ?? resolutions[0]
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: Int32(frameRate.rawValue))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.displayP3
        configuration.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        configuration.queueDepth = 6
        configuration.showsCursor = !remoteControlActive
        configuration.scalesToFit = true

        if #available(macOS 14.0, *) {
            configuration.captureResolution = .best
            configuration.preservesAspectRatio = true
        }

        let filter = SCContentFilter(display: selectedDisplay, excludingWindows: [])
        let output = ScreenCaptureOutput { [weak self] sampleBuffer in
            guard let self else { return }
            Task { @MainActor in
                self.renderer.enqueue(sampleBuffer)
                self.onFrame?(sampleBuffer)
            }
        }

        do {
            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: outputQueue)
            try await stream.startCapture()

            self.stream = stream
            self.configuration = configuration
            setRemoteControlActive(remoteControlActive)
            self.streamOutput = output
            state = .running
        } catch {
            renderer.flush()
            state = .failed(error.localizedDescription)
        }
    }

    private func stopCapture() async {
        guard let stream else {
            renderer.flush()
            return
        }

        do {
            try await stream.stopCapture()
        } catch {
            state = .failed(error.localizedDescription)
        }

        self.stream = nil
        configuration = nil
        streamOutput = nil
        renderer.flush()

        if !state.isRunning {
            return
        }

        state = .idle
    }

    private func ensureScreenCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }

        return CGRequestScreenCaptureAccess()
    }

    private static func displayName(for displayID: CGDirectDisplayID) -> String {
        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        if let screen = NSScreen.screens.first(where: { screen in
            guard let screenID = screen.deviceDescription[screenNumberKey] as? NSNumber else {
                return false
            }
            return screenID.uint32Value == displayID
        }) {
            return screen.localizedName
        }

        return "Display \(displayID)"
    }
}

extension ScreenCaptureController: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.stream = nil
            self.configuration = nil
            self.streamOutput = nil
            self.renderer.flush()
            self.state = .failed(error.localizedDescription)
        }
    }
}

private final class ScreenCaptureOutput: NSObject, SCStreamOutput {
    private let onFrame: (CMSampleBuffer) -> Void

    init(onFrame: @escaping (CMSampleBuffer) -> Void) {
        self.onFrame = onFrame
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferDataIsReady(sampleBuffer),
              let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                  as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int,
              status == SCFrameStatus.complete.rawValue else {
            return
        }

        onFrame(sampleBuffer)
    }
}
