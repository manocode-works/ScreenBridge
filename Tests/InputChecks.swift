import AppKit
import AVFoundation
import CoreImage
import CoreMedia
import Network
import SwiftUI

// Standalone macOS smoke test. Uses generated video and collects CGEvents in memory.
@main @MainActor
struct InputChecks {
    static func main() async throws {
        _ = NSApplication.shared
        if CommandLine.arguments.contains("--connect-only") {
            try await checkOneClickReconnect()
            return
        }
        let range = 0.7...1.6
        precondition(AdjustmentField.parse("1,24", in: range) == 1.24)
        precondition(AdjustmentField.parse(" 1.07 ", in: range) == 1.07)
        precondition(AdjustmentField.parse("2.0", in: range) == 1.6)
        precondition(AdjustmentField.parse("nan", in: range) == nil)
        precondition(AdjustmentField.parse("bad input", in: range) == nil)
        precondition(RemoteCursor.decode(Data([1, 1, 0, 0])) == nil)
        precondition(RemoteCursor.decode(Data([255, 255, 0, 0])) == nil)
        print("Numeric entry and malformed cursor checks passed")
        let size = CGSize(width: 900, height: 900)
        let video = CGSize(width: 1280, height: 720)
        let left = CGPoint(x: 0, y: 450)
        let top = CGPoint(x: 450, y: 0)
        let fit = VideoPoint.videoRect(in: size, video: video, mode: .fit)
        precondition(VideoPoint.map(top, in: fit) == nil)
        precondition(VideoPoint.map(top, in: fit, clamp: true) == VideoPoint(x: 0.5, y: 0))
        let fill = VideoPoint.videoRect(in: size, video: video, mode: .fill)
        precondition(VideoPoint.map(left, in: fill) == VideoPoint(x: 0.21875, y: 0.5))
        let stretch = VideoPoint.videoRect(in: size, video: video, mode: .stretch)
        precondition(VideoPoint.map(left, in: stretch) == VideoPoint(x: 0, y: 0.5))
        let laptop = CGRect(x: 0, y: 0, width: 1728, height: 1116)
        let desktop = CGSize(width: 2560, height: 1440)
        let target = CGPoint(x: 38, y: 52)
        for view in [desktop, CGSize(width: 620, height: 400), CGSize(width: 564, height: 340)] {
            for mode in DisplayScalingMode.allCases {
                let rect = VideoPoint.videoRect(in: view, video: laptop.size, mode: mode)
                let mouse = CGPoint(x: rect.minX + target.x * rect.width / laptop.width,
                                    y: rect.minY + target.y * rect.height / laptop.height)
                if !CGRect(origin: .zero, size: view).contains(mouse) {
                    precondition(mode == .fill)
                    continue
                }
                let hit = VideoPoint.map(mouse, in: rect)!.position(in: laptop)!
                precondition(abs(hit.x - target.x) < 0.01 && abs(hit.y - target.y) < 0.01)
            }
        }
        let display = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        precondition(VideoPoint(x: 1, y: 1).position(in: display) == CGPoint(x: -1, y: 899))
        precondition(VideoPoint(x: 2, y: 1).position(in: display) == nil)
        print("Scaling and display offsets passed")

        var events = [CGEvent]()
        var authorized = false
        let store = TestPairingStore()
        var cursor = NSCursor.pointingHand
        let host = DiscoveryService(pairingStore: store, readCursor: { cursor }) { _ in
            guard authorized else { return nil }
            return InputDestination(bounds: { display }, canPost: { authorized }, post: { events.append($0) })
        }
        let viewer = DiscoveryService(pairingStore: store)
        host.startAdvertising(displayID: 1)
        viewer.startBrowsing()
        defer { viewer.stop(); host.stop() }

        // Use the actual ephemeral port, never connect to a different Mac on the LAN.
        try await wait("listener") { host.listeningPort != nil }
        let sender = DiscoveredSender(endpoint: .hostPort(host: "127.0.0.1", port: host.listeningPort!), name: "Loopback", pairing: "code")
        let wrongCode = (host.pairingCode.first == "A" ? "B" : "A") + host.pairingCode.dropFirst()
        viewer.connect(to: sender, code: wrongCode, remember: true)
        try await wait("wrong code") { !viewer.connectionStatus.hasPrefix("Connecting") }
        print(viewer.connectionStatus, host.connectionStatus)
        precondition(!host.connected && !viewer.connected)
        precondition(host.pairingFailure != nil)
        precondition(store.pairs.isEmpty)
        print("Rejected incorrect pairing code")
        viewer.connect(to: sender, code: host.pairingCode.lowercased())
        try await wait("pairing") { viewer.connected && host.connected }
        precondition(host.pairingFailure == nil)
        let frame = makeFrame()
        host.sendInitialFrameIfNeeded(frame)
        try await wait("video") { viewer.isReceiving }
        precondition(viewer.videoSize == video)
        print("Encrypted H.264 loopback passed")
        let renderer = viewer.receiverRenderer
        precondition(CMSampleBufferGetImageBuffer(renderer.latestFrame!) != nil)
        // A busy sender must preserve the final update, including when the desktop goes idle.
        let dark = makeFrame(index: 1, gray: 0)
        let light = makeFrame(index: 2, gray: 245)
        let initial = renderer.decoded.total
        host.sendFrame(dark)
        host.sendFrame(light)
        try await wait("latest frame") {
            renderer.decoded.total == initial + 2
        }
        let image = CIImage(cvPixelBuffer: CMSampleBufferGetImageBuffer(renderer.latestFrame!)!)
        var rgba = [UInt8](repeating: 0, count: 4)
        CIContext().render(image, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: 10, y: 10, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        precondition(rgba.prefix(3).allSatisfy { $0 > 190 })
        let fullscreen = AVSampleBufferDisplayLayer()
        renderer.attach(fullscreen)
        if #available(macOS 14.4, *) {
            try await wait("fullscreen without another frame") { fullscreen.isReadyForDisplay }
        } else {
            try await wait("fullscreen without another frame") { fullscreen.status == .rendering }
        }
        renderer.detach(fullscreen)
        print("Burst delivery and fullscreen from a cached decoded frame passed")

        let point = VideoPoint(x: 0.5, y: 0.25)
        let click = RemoteInput.pointer(.down, point, right: false, clicks: 1, flags: 0)
        viewer.sendInput(click)
        host.setControl(true)
        precondition(host.needsAccessibility && !host.controlEnabled)
        authorized = true
        host.setControl(true)
        try await wait("grant") { viewer.controlEnabled }
        let hand = RemoteCursor.encode(.pointingHand)!
        let textCursor = RemoteCursor.encode(.iBeam)!
        precondition(hand != textCursor)
        try await wait("hand cursor") { viewer.remoteCursor.flatMap(RemoteCursor.encode) == hand }
        cursor = .iBeam
        try await wait("text cursor") { viewer.remoteCursor.flatMap(RemoteCursor.encode) == textCursor }
        precondition(viewer.remoteCursor?.hotSpot == NSCursor.iBeam.hotSpot)
        print("Encrypted hand → I-beam cursor changes and hotspot passed")
        precondition(events.isEmpty)
        try await checkReceiverWindow(viewer, host: host)
        try await wait("complete window clicks") { events.count == 9 }
        precondition(events.map(\.type) == Array(repeating: [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp], count: 3).flatMap { $0 })
        events.removeAll()
        authorized = false
        viewer.sendInput(click)
        try await wait("lost permission") { !viewer.controlEnabled && host.needsAccessibility }
        precondition(viewer.remoteCursor == nil)
        precondition(host.clickCount == 0 && viewer.clickCount == 0 && events.isEmpty)
        authorized = true
        host.setControl(true)
        try await wait("permission restored") { viewer.controlEnabled }
        viewer.sendInput(click)
        viewer.sendInput(.pointer(.drag, point, right: false, clicks: 0, flags: 0))
        viewer.sendInput(.pointer(.up, point, right: false, clicks: 1, flags: 0))
        viewer.sendInput(.scroll(point, dx: 0, dy: 24, flags: 0))
        viewer.sendInput(.key(0, down: true, repeating: false, flags: CGEventFlags.maskShift.rawValue))
        viewer.sendInput(.pointer(.down, point, right: true, clicks: 1, flags: 0))
        try await wait("input") { events.count >= 6 }
        precondition(events.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .keyDown, .rightMouseDown])
        precondition(events[0].location == CGPoint(x: -720, y: 225))
        precondition(events[4].flags.contains(.maskShift))
        host.setControl(false)
        try await wait("revoke") { !viewer.controlEnabled }
        precondition(events.suffix(2).map(\.type) == [.keyUp, .rightMouseUp])
        host.setControl(true)
        try await wait("grant again") { viewer.controlEnabled }
        viewer.sendInput(click)
        try await wait("click") { events.count == 9 }
        viewer.leave()
        precondition(renderer.latestFrame == nil)
        try await wait("disconnect") { !host.connected }
        precondition(!host.controlEnabled && events.last?.type == .leftMouseUp)
        print("Permission, clicks, drag, scroll, keys, revocation and disconnect passed")
        precondition(store.pairs.isEmpty)
        viewer.connect(to: sender, code: host.pairingCode)
        try await wait("reconnect") { viewer.connected && host.connected }
        let retina = CaptureDisplay.streamSize(pixelWidth: 3456, pixelHeight: 2234)
        precondition(retina == (3456, 2234))
        let large = CaptureDisplay.streamSize(pixelWidth: 5120, pixelHeight: 2880)
        precondition(large == (3840, 2160))
        let choices = CaptureDisplay.resolutions(pixelWidth: 3456, pixelHeight: 2234)
        precondition(choices.map(\.width) == [3456, 2560, 1920, 1280])
        precondition(CaptureDisplay.resolutions(pixelWidth: 1280, pixelHeight: 720).count == 1)
        for size in choices {
            precondition(size.width.isMultiple(of: 2) && size.height.isMultiple(of: 2))
            precondition(abs(Double(size.width) * 2234 / 3456 - Double(size.height)) <= 1)
            let rates = StreamQuality.allCases.map { $0.megabits(width: size.width, height: size.height) }
            precondition(rates[0] > rates[1] && rates[1] > rates[2])
            print(size.label, "High / Balanced / Low bandwidth:", rates, "Mbps")
        }
        host.sendInitialFrameIfNeeded(makeRetinaFrame())
        try await wait("Retina H.264") { viewer.isReceiving }
        precondition(viewer.videoSize == CGSize(width: 3456, height: 2234))
        let decoded = CMSampleBufferGetImageBuffer(renderer.latestFrame!)!
        for (key, expected) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65),
                                (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB),
                                (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
            let actual = CVBufferCopyAttachment(decoded, key, nil) as? String
            precondition(actual == expected as String, "Unexpected \(key): \(String(describing: actual))")
        }
        let patches = CIImage(cvPixelBuffer: decoded)
        let context = CIContext()
        for (x, expected) in [(100, 0), (1700, 128), (3300, 255)] {
            context.render(patches, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: x, y: 100, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
            precondition(rgba.prefix(3).allSatisfy { abs(Int($0) - expected) <= 6 }, "Levels: \(rgba)")
        }
        print("3456×2234 H.264 roundtrip with Display P3, sRGB transfer, 709 matrix and video levels passed")
        try await checkWorkspace(viewer)
        try await checkPicture(renderer)
        try await checkMotion(host, renderer: renderer, width: 3456, height: 2234)
        viewer.leave()
        try await wait("change stream size") { !host.connected }
        viewer.connect(to: sender, code: host.pairingCode)
        try await wait("smaller stream paired") { viewer.connected && host.connected }
        host.sendInitialFrameIfNeeded(makeSample(motionBuffer(width: 2560, height: 1654, step: 0), index: 0))
        try await wait("smaller video") { viewer.isReceiving }
        try await checkMotion(host, renderer: renderer, width: 2560, height: 1654)
        viewer.stop()
        host.stop()
        try await checkRemembering(store)
        try await checkOneClickReconnect()
    }

    static func motionBuffer(width: Int, height: Int, step: Int) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        precondition(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                         attrs, &buffer) == noErr)
        let image = buffer!
        CVPixelBufferLockBaseAddress(image, [])
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let base = CVPixelBufferGetBaseAddressOfPlane(image, 0)!
        memset(base, 80, stride * height)
        for y in 0..<height {
            memset(base.advanced(by: y * stride + step * 90), 180, 80)
        }
        memset(CVPixelBufferGetBaseAddressOfPlane(image, 1)!, 128,
               CVPixelBufferGetBytesPerRowOfPlane(image, 1) * height / 2)
        CVPixelBufferUnlockBaseAddress(image, [])
        return image
    }

    static func checkMotion(_ host: DiscoveryService, renderer: SampleBufferRenderer, width: Int, height: Int) async throws {
        // Feed a moving stripe at 60 Hz without repeatedly allocating Retina
        // buffers. Report throughput rather than assuming a particular GPU.
        let frames = (0...8).map { motionBuffer(width: width, height: height, step: $0) }
        renderer.pictureMode = .vivid
        renderer.fullscreenPixels = CGSize(width: 4455, height: 2880)
        let start = CACurrentMediaTime()
        let initial = renderer.decoded.total
        let shown = renderer.submitted.total
        for index in 1...120 {
            let deadline = start + Double(index) / 60
            let remaining = deadline - CACurrentMediaTime()
            if remaining > 0 { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
            let time = CMTime(value: Int64(index), timescale: 60)
            let frame = PictureProcessor.sample(frames[index == 120 ? 8 : index % 8], time: time,
                                                duration: CMTime(value: 1, timescale: 60))!
            host.sendFrame(frame)
        }
        let elapsed = CACurrentMediaTime() - start
        print("\(width) motion: \(renderer.decoded.total - initial) decoded / \(renderer.submitted.total - shown) rendered in \(elapsed)s")
        precondition(renderer.decoded.total > initial && renderer.submitted.total > shown)
        try await wait("final moving frame") {
            guard let last = renderer.latestFrame, let output = renderer.displayedFrame,
                  CMSampleBufferGetPresentationTimeStamp(output) == CMSampleBufferGetPresentationTimeStamp(last),
                  let buffer = CMSampleBufferGetImageBuffer(output) else { return false }
            guard CVPixelBufferGetWidth(buffer) == 4455, let input = CMSampleBufferGetImageBuffer(last) else { return false }
            CVPixelBufferLockBaseAddress(input, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(input, .readOnly) }
            return CVPixelBufferGetBaseAddressOfPlane(input, 0)!.load(fromByteOffset: 760, as: UInt8.self) > 140
        }
        renderer.pictureMode = .original
        renderer.fullscreenPixels = .zero
    }

    static func checkWorkspace(_ viewer: DiscoveryService) async throws {
        let root = NSHostingView(rootView: ViewerWorkspace(
            discovery: viewer, scaling: .constant(.fit), picture: .constant(.vivid), fullscreen: {}
        ) { Text("Details") })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for size in [CGSize(width: 760, height: 560), CGSize(width: 1874, height: 1186)] {
            window.setContentSize(size)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            try await wait("compact viewer layout") {
                root.layoutSubtreeIfNeeded()
                guard let input = root.hitTest(center) as? InputView else { return false }
                return input.bounds.size == CGSize(width: size.width, height: size.height - 36)
            }
            let input = root.hitTest(center) as! InputView
            let video = input.videoLayer.frame
            let expected = VideoPoint.videoRect(in: input.bounds.size, video: viewer.videoSize, mode: .fit)
            precondition(abs(video.width - expected.width) < 1 && abs(video.height - expected.height) < 1)
            let frame = input.convert(input.bounds, to: root)
            precondition(frame.minX == 0 && (root.isFlipped ? frame.maxY == size.height : frame.minY == 0))
            print("Viewer", size, "Fit picture:", video.size, "no sidebar or bottom padding")
        }
    }

    static func checkPicture(_ renderer: SampleBufferRenderer) async throws {
        let source = renderer.latestFrame!
        let context = CIContext()
        let profile = CGColorSpace(name: CGColorSpace.displayP3)!
        func patch(_ sample: CMSampleBuffer, _ x: CGFloat) -> [Int] {
            var rgba = [UInt8](repeating: 0, count: 4)
            let image = CIImage(cvPixelBuffer: CMSampleBufferGetImageBuffer(sample)!)
            let point = CGRect(x: image.extent.width * x, y: image.extent.midY, width: 1, height: 1).integral
            context.render(image, toBitmap: &rgba, rowBytes: 4,
                           bounds: CGRect(origin: point.origin, size: CGSize(width: 1, height: 1)),
                           format: .RGBA8, colorSpace: profile)
            return rgba.prefix(3).map(Int.init)
        }
        let original = patch(source, 0.5)
        precondition(original[0] > original[1] + 50 && original[1] > original[2], "red patch: \(original)")
        let target = VideoPoint.videoRect(in: CGSize(width: 5120, height: 2880),
                                          video: CGSize(width: 3456, height: 2234), mode: .fit)
        renderer.fullscreenPixels = target.size
        renderer.pictureMode = .natural
        try await wait("natural") { renderer.displayedFrame !== source }
        let tones: [CGFloat] = [0.06, 0.4, 0.71, 0.77, 0.85]
        let reference = tones.map { patch(source, $0)[0] }
        let natural = tones.map { patch(renderer.displayedFrame!, $0)[0] }
        print("Decoded vs Natural gray fills:", reference, natural)
        precondition(zip(reference, natural).allSatisfy { abs($0 - $1) <= 2 })
        precondition(natural[2] < natural[3] && natural[3] < natural[4])
        precondition(zip(original, patch(renderer.displayedFrame!, 0.5)).allSatisfy { abs($0 - $1) <= 2 })
        renderer.pictureMode = .original
        renderer.pictureMode = .enhanced
        try await wait("enhanced") { renderer.displayedFrame !== source }
        let enhanced = renderer.displayedFrame!
        let output = CMSampleBufferGetImageBuffer(enhanced)!
        precondition(CVPixelBufferGetWidth(output) == Int(target.width.rounded()) && CVPixelBufferGetHeight(output) == 2880)
        precondition(patch(enhanced, 0.15).allSatisfy { $0 < 6 } && patch(enhanced, 0.85).allSatisfy { $0 > 249 })
        let stronger = patch(enhanced, 0.5)
        renderer.pictureMode = .vivid
        try await wait("vivid") { renderer.displayedFrame !== enhanced }
        let vivid = patch(renderer.displayedFrame!, 0.5)
        print("Fit at 5K:", CVPixelBufferGetWidth(output), "× 2880; Original / Enhanced / Vivid:", original, stronger, vivid)
        precondition(vivid[0] > stronger[0] && stronger[0] > original[0])
        let vividFrame = renderer.displayedFrame!
        renderer.customPicture = .vivid
        renderer.pictureMode = .custom
        try await wait("custom defaults") { renderer.displayedFrame !== vividFrame }
        precondition(patch(renderer.displayedFrame!, 0.5) == vivid)
        let neutral = patch(renderer.displayedFrame!, 0.4)
        let before = renderer.displayedFrame!
        renderer.customPicture.gamma = 1.12
        try await wait("gamma change") { renderer.displayedFrame !== before }
        let darker = patch(renderer.displayedFrame!, 0.4)
        precondition(darker[0] < neutral[0] - 5 && darker.max()! - darker.min()! <= 2)
        print("Custom with Vivid values; gamma 1.12:", neutral, "→", darker)
        let previousTotal = renderer.submitted.total
        // Force the GPU backlog path without depending on the machine's speed.
        // Repeated presentations of one timestamp should not inflate the meter.
        renderer.enqueue(source)
        renderer.enqueue(source)
        renderer.enqueue(source)
        try await wait("fast path") {
            guard let sample = renderer.displayedFrame, let image = CMSampleBufferGetImageBuffer(sample) else { return false }
            return CVPixelBufferGetWidth(image) == 3456 && CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA
        }
        let fastGray = patch(renderer.displayedFrame!, 0.4)
        print("Fast vs full detail gray:", fastGray, darker)
        precondition(zip(fastGray, darker).allSatisfy { abs($0 - $1) <= 2 })
        try await wait("detail restored") {
            guard let sample = renderer.displayedFrame, let image = CMSampleBufferGetImageBuffer(sample) else { return false }
            return CVPixelBufferGetWidth(image) == 4455
        }
        precondition(renderer.submitted.total == previousTotal)
        print("Overload fallback preserves color, restores 5K Fit and excludes redraws from FPS")
        renderer.fullscreenPixels = .zero
        renderer.pictureMode = .original
        try await Task.sleep(nanoseconds: 150_000_000)
        precondition(renderer.displayedFrame === source && renderer.latestFrame === source)
    }

    static func checkRemembering(_ store: TestPairingStore) async throws {
        let host = DiscoveryService(pairingStore: store, prepareInput: { _ in
            InputDestination(bounds: { .zero }, post: { _ in })
        })
        let viewer = DiscoveryService(pairingStore: store)
        host.startAdvertising(displayID: 1)
        viewer.startBrowsing()
        defer { viewer.stop(); host.stop() }
        try await wait("code listener") { host.listeningPort != nil }
        let code = host.pairingCode
        let sender = DiscoveredSender(endpoint: .hostPort(host: "127.0.0.1", port: host.listeningPort!),
                                      name: "Loopback", pairing: "code")
        viewer.connect(to: sender, code: code, remember: true)
        try await wait("approval request") { host.rememberState == .askingApproval }
        host.setControl(true)
        precondition(!host.controlEnabled)
        precondition(store.pairs.isEmpty)
        host.answerRememberRequest(allow: false)
        try await wait("declined") { viewer.rememberState == .declined }
        precondition(store.pairs.isEmpty && viewer.connected)
        viewer.leave()
        try await wait("left without saving") { !host.connected }

        store.rejectSharing = true
        viewer.connect(to: sender, code: code, remember: true)
        try await wait("retry approval") { host.rememberState == .askingApproval }
        host.answerRememberRequest(allow: true)
        try await wait("save failure") { viewer.rememberState == .failed }
        precondition(store.pairs.isEmpty && !viewer.hasRememberedPair && viewer.connected)
        viewer.leave()
        try await wait("left after storage failure") { !host.connected }

        store.rejectSharing = false
        viewer.connect(to: sender, code: code, remember: true)
        try await wait("new approval") { host.rememberState == .askingApproval }
        host.answerRememberRequest(allow: true)
        try await wait("both saved") { viewer.rememberState == .saved && host.rememberState == .saved }
        let pair = store.pairs[.sharing]!
        precondition(pair.secret.count == 32 && pair.secret == store.pairs[.viewing]?.secret)
        precondition(!host.controlEnabled && !viewer.controlEnabled)
        viewer.leave()
        try await wait("rotate to trusted listener") { !host.connected && host.listeningPort != nil }
        precondition(host.pairingCode.isEmpty)
        try await wait("remembered Bonjour metadata") { viewer.senders.contains { viewer.isRemembered($0) } }
        viewer.stop()
        host.stop()

        let newHost = DiscoveryService(pairingStore: store)
        let newViewer = DiscoveryService(pairingStore: store)
        newHost.startAdvertising(displayID: 1)
        newViewer.startBrowsing()
        defer { newHost.stop(); newViewer.stop() }
        try await wait("restarted") { newHost.listeningPort != nil }
        var saved = DiscoveredSender(endpoint: .hostPort(host: "127.0.0.1", port: newHost.listeningPort!),
                                     name: "Renamed Mac", pairing: RememberedPair().id)
        precondition(!newViewer.isRemembered(saved))
        saved.pairing = pair.id
        newViewer.connect(to: saved, code: "")
        try await wait("code-free reconnection") { newViewer.connected && newHost.connected }
        precondition(!newHost.controlEnabled && !newViewer.controlEnabled)
        newHost.sendInitialFrameIfNeeded(makeFrame(gray: 90))
        try await wait("remembered video") { newViewer.isReceiving }
        newHost.forgetPair()
        try await wait("revocation") { !newViewer.connected && newHost.listeningPort != nil }
        precondition(!newHost.hasRememberedPair && Pairing.valid(newHost.pairingCode) && newHost.pairingCode != code)
        newViewer.forgetPair()
        precondition(store.pairs.isEmpty && !newViewer.hasRememberedPair)
        print("Remember, decline, storage rollback, Bonjour, relaunch, encrypted video and revocation passed")
    }

    static func checkOneClickReconnect() async throws {
        let store = TestPairingStore()
        let pair = RememberedPair()
        store.pairs = [.viewing: pair, .sharing: pair]
        let host = DiscoveryService(pairingStore: store)
        let still = makeFrame(gray: 126)
        host.initialFrame = { still }
        host.startAdvertising(displayID: 1)
        defer { host.stop() }

        // Accept the first TCP socket locally without completing the handshake.
        // Only the automatic retry reaches the real, paired ScreenBridge host.
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let stalled = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "test.stalled.listener")
        var sockets: [NWConnection] = []
        stalled.newConnectionHandler = { connection in
            Task { @MainActor in
                sockets.append(connection)
                connection.start(queue: queue)
            }
        }
        stalled.start(queue: queue)
        defer {
            sockets.forEach { $0.cancel() }
            stalled.cancel()
        }
        try await wait("local listeners") {
            guard case .ready = stalled.state, let port = stalled.port else { return false }
            return port != .any && host.listeningPort != nil
        }
        let sender = DiscoveredSender(endpoint: .hostPort(host: "127.0.0.1", port: host.listeningPort!),
                                      name: "Remembered loopback", pairing: pair.id)
        let stalledEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: stalled.port!)
        precondition(sender.endpoint != stalledEndpoint)
        var transport: NWConnection?
        var attempts = 0
        let viewer = DiscoveryService(pairingStore: store, makeConnection: { endpoint, params in
            attempts += 1
            let connection = NWConnection(to: attempts == 1 ? stalledEndpoint : endpoint, using: params)
            transport = connection
            return connection
        })
        viewer.startBrowsing()
        defer { viewer.stop() }
        viewer.connect(to: sender, code: "")
        precondition(viewer.connectingSender?.id == sender.id && attempts == 1)
        var status = ""
        try await wait("one-click video from idle desktop") {
            let update = "\(attempts) attempt(s): \(viewer.connectionStatus) / \(host.connectionStatus) \(host.state) \(transport!.state) stalled sockets: \(sockets.count)"
            if update != status { print(update); status = update }
            return viewer.isReceiving
        }
        precondition(sockets.count == 1 && attempts == 2 && viewer.connectingSender == nil)
        precondition(viewer.connected && host.connected && !viewer.controlEnabled)
        precondition(viewer.receiverRenderer.decoded.total == 1)
        viewer.leave()
        try await wait("clean disconnect") { !host.connected }
        print("One click recovered a stalled saved connection and displayed the cached frame")

        attempts = 0
        viewer.connect(to: sender, code: "")
        viewer.connect(to: sender, code: "")
        precondition(attempts == 1)
        try await wait("retry pause") { viewer.connectionStatus.hasPrefix("Retrying") }
        viewer.leave()
        try await Task.sleep(nanoseconds: 600_000_000)
        precondition(attempts == 1 && viewer.connectingSender == nil && !viewer.connected)
        precondition(viewer.isRemembered(sender))
        print("Duplicate requests ignored; Cancel stopped the retry without forgetting the Mac")
    }

    static func checkReceiverWindow(_ viewer: DiscoveryService, host: DiscoveryService) async throws {
        // Route events through SwiftUI and AppKit, not directly into InputView.
        let window = FullscreenDisplayWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: ReceiverPreviewView(scalingMode: .fit, discovery: viewer))
        window.contentView = root
        window.setContentSize(CGSize(width: 640, height: 400))
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let center = CGPoint(x: 320, y: 200)
        for (index, mode) in DisplayScalingMode.allCases.enumerated() {
            root.rootView = ReceiverPreviewView(scalingMode: mode, discovery: viewer)
            try await wait("video geometry in " + mode.title) {
                root.layoutSubtreeIfNeeded()
                guard let view = root.hitTest(center) as? InputView else { return false }
                let rect = view.videoLayer.frame
                guard let cursor = viewer.remoteCursor, view.remoteCursor === cursor,
                      view.remoteCursorRect == rect.intersection(view.bounds) else { return false }
                switch mode {
                case .fit: return rect.width == 640 && rect.height == 360
                case .fill: return rect.width > 640 && rect.height == 400
                case .stretch: return rect.size == CGSize(width: 640, height: 400)
                }
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 1,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
            try await wait("click in " + mode.title) { host.clickCount == index + 1 }
            precondition(viewer.clickCount == host.clickCount)
        }
        precondition(window.firstResponder is InputView && window.isVisible)
        let esc = NSEvent.keyEvent(with: .keyDown, location: center, modifierFlags: [], timestamp: 2,
                                   windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                   charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        window.sendEvent(esc)
        precondition(!window.isVisible && viewer.isReceiving && viewer.controlEnabled)
        print("SwiftUI scaling, click delivery and Esc closing only the display window passed")
    }

    static func wait(_ label: String, until ready: () -> Bool) async throws {
        for _ in 0..<700 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        fatalError("Timed out during \(label)")
    }

    static func makeRetinaFrame() -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        precondition(CVPixelBufferCreate(nil, 3456, 2234, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                        attrs, &buffer) == noErr)
        let image = buffer!
        CVPixelBufferLockBaseAddress(image, [])
        let luma = CVPixelBufferGetBaseAddressOfPlane(image, 0)!
        for row in 0..<2234 {
            let line = luma.advanced(by: row * CVPixelBufferGetBytesPerRowOfPlane(image, 0))
            memset(line, 16, 1152)
            memset(line.advanced(by: 1152), 126, 1152)
            memset(line.advanced(by: 2304), 235, 1152)
            // Shadow, light gray and almost-white UI fills from a diagram.
            memset(line.advanced(by: 128), 38, 160)
            memset(line.advanced(by: 2368), 224, 176)
            memset(line.advanced(by: 2576), 229, 176)
        }
        memset(CVPixelBufferGetBaseAddressOfPlane(image, 1)!, 128,
               CVPixelBufferGetBytesPerRowOfPlane(image, 1) * CVPixelBufferGetHeightOfPlane(image, 1))
        for row in 450..<650 {
            let line = CVPixelBufferGetBaseAddressOfPlane(image, 1)!.advanced(by: row * CVPixelBufferGetBytesPerRowOfPlane(image, 1))
            for col in stride(from: 1500, to: 1900, by: 2) {
                line.storeBytes(of: UInt8(105), toByteOffset: col, as: UInt8.self)
                line.storeBytes(of: UInt8(165), toByteOffset: col + 1, as: UInt8.self)
            }
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        return makeSample(image, index: 0)
    }

    static func makeFrame(index: Int64 = 0, gray: UInt8? = nil) -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        precondition(CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_32BGRA, attrs, &buffer) == noErr)
        let image = buffer!
        CVPixelBufferLockBaseAddress(image, [])
        if let gray {
            memset(CVPixelBufferGetBaseAddress(image)!, Int32(gray), CVPixelBufferGetDataSize(image))
        } else {
            arc4random_buf(CVPixelBufferGetBaseAddress(image)!, CVPixelBufferGetDataSize(image))
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        return makeSample(image, index: index)
    }

    static func makeSample(_ image: CVPixelBuffer, index: Int64) -> CMSampleBuffer {
        var format: CMVideoFormatDescription?
        precondition(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                     formatDescriptionOut: &format) == noErr)
        var time = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                      presentationTimeStamp: CMTime(value: index, timescale: 30), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        precondition(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
                     formatDescription: format!, sampleTiming: &time, sampleBufferOut: &sample) == noErr)
        return sample!
    }
}

final class TestPairingStore: PairingStore {
    var pairs: [PairingRole: RememberedPair] = [:]
    var rejectSharing = false
    func load(_ role: PairingRole) -> RememberedPair? { pairs[role] }
    func save(_ pair: RememberedPair, for role: PairingRole) throws {
        if rejectSharing && role == .sharing { throw CocoaError(.fileWriteNoPermission) }
        precondition(pairs[role] == nil)
        pairs[role] = pair
    }
    func forget(_ role: PairingRole) { pairs[role] = nil }
}
