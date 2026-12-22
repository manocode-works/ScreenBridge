import AppKit
import CoreMedia
import CoreGraphics
import Foundation
import Network
import VideoToolbox

struct DiscoveredSender: Identifiable {
    let endpoint: NWEndpoint
    let name: String
    var pairing: String? = nil
    var requiresCode: Bool { pairing == nil || pairing == "code" }

    var id: NWEndpoint { endpoint }
}

enum DiscoveryState: Equatable {
    case idle
    case starting
    case advertising
    case browsing
    case waiting(String)
    case failed(String)

    var title: String {
        switch self {
        case .idle: return "Local network idle"
        case .starting: return "Starting local network"
        case .advertising: return "Visible to nearby Macs"
        case .browsing: return "Looking for nearby Macs"
        case .waiting: return "Waiting for local network"
        case .failed: return "Local network unavailable"
        }
    }

    var message: String {
        switch self {
        case .idle:
            return "Start sharing to make this Mac discoverable."
        case .starting:
            return "Preparing Bonjour discovery."
        case .advertising:
            return "A nearby Mac running ScreenBridge can now find this Mac."
        case .browsing:
            return "Searching the local network for Macs sharing their screen."
        case .waiting(let reason), .failed(let reason):
            return reason
        }
    }
}

@MainActor
final class DiscoveryService: ObservableObject {
    static let serviceType = "_screenbridge._tcp"

    @Published private(set) var state: DiscoveryState = .idle
    @Published private(set) var senders: [DiscoveredSender] = []
    let receiverRenderer = SampleBufferRenderer()
    @Published private(set) var isReceiving = false
    @Published private(set) var videoSize = CGSize.zero
    @Published private(set) var pairingCode = ""
    @Published private(set) var rememberState: RememberState = .idle
    @Published private(set) var storageIssue: String?
    @Published private var rememberedPair: RememberedPair?
    var hasRememberedPair: Bool { rememberedPair != nil }
    private let pairingStore: PairingStore
    private var proposedPair: RememberedPair?
    private var switchingToSavedKey = false
    @Published private(set) var connected = false
    @Published private(set) var connectingSender: DiscoveredSender?
    var initialFrame: (() -> CMSampleBuffer?)?
    @Published private(set) var pairingFailure: String?
    @Published private(set) var controlEnabled = false
    @Published private(set) var remoteCursor: NSCursor?
    private var cursorTask: Task<Void, Never>?
    private let readCursor: @MainActor () -> NSCursor?
    @Published private(set) var clickCount = 0
    @Published private(set) var needsAccessibility = false
    private let prepareInput: @MainActor (CGDirectDisplayID) -> InputDestination?
    private var inputDestination: InputDestination?
    private var sharedDisplay: CGDirectDisplayID?
    private var streamQuality: StreamQuality = .high
    private var streamFrameRate: StreamFrameRate = .smooth
    private var receiving = false
    private var handshakeTimeout: Task<Void, Never>?
    @Published private(set) var connectionStatus = "Click Connect beside a nearby Mac."
    private let makeConnection: (NWEndpoint, NWParameters) -> NWConnection

    private let networkQueue = DispatchQueue(label: "app.screenbridge.discovery")
    private var listener: NWListener?
    var listeningPort: NWEndpoint.Port? {
        guard let listener, case .ready = listener.state, let port = listener.port, port != .any else { return nil }
        return port
    }
    private var browser: NWBrowser?
    private var peer: NWConnection?
    private var encoder: H264Encoder?
    private var videoFormat: CMVideoFormatDescription?
    private var decoder: VTDecompressionSession?
    private var decodeGeneration = 0
    private var videoConfig: Data?
    private var framesInFlight = 0
    private var sentConfig: Data?
    private var pendingFrame: CMSampleBuffer?
    private var generation = 0

    init(pairingStore: PairingStore = KeychainPairingStore(),
         makeConnection: @escaping (NWEndpoint, NWParameters) -> NWConnection = { NWConnection(to: $0, using: $1) },
         readCursor: @escaping @MainActor () -> NSCursor? = { NSCursor.currentSystem },
         prepareInput: @escaping @MainActor (CGDirectDisplayID) -> InputDestination? = { display in
        guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else { return nil }
        return InputDestination(bounds: { CGDisplayBounds(display) }, canPost: { CGPreflightPostEventAccess() })
    }) {
        self.prepareInput = prepareInput
        self.makeConnection = makeConnection
        self.readCursor = readCursor
        self.pairingStore = pairingStore
    }

    func startAdvertising(displayID: CGDirectDisplayID, quality: StreamQuality = .high,
                          frameRate: StreamFrameRate = .smooth) {
        guard listener == nil else { return }
        stop()
        sharedDisplay = displayID
        streamQuality = quality
        streamFrameRate = frameRate
        state = .starting

        do {
            rememberedPair = try pairingStore.load(.sharing)
        } catch {
            state = .failed("Could not read the remembered viewer from Keychain. Unlock it and restart sharing.")
            return
        }
        if rememberedPair == nil { pairingCode = Pairing.makeCode() }
        do {
            let parameters = rememberedPair.map { Pairing.parameters(pair: $0) } ?? Pairing.parameters(code: pairingCode)
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(
                name: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
                type: Self.serviceType,
                txtRecord: NWTXTRecord(["pair": rememberedPair?.id ?? "code"])
            )
            let currentGeneration = generation

            listener.stateUpdateHandler = { [weak self] newState in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == currentGeneration, self.listener != nil else { return }
                    switch newState {
                    case .failed(let error):
                        self.state = .failed(error.localizedDescription)
                        self.listener?.cancel()
                        self.listener = nil
                    case .waiting(let error):
                        self.state = .waiting(error.localizedDescription)
                    case .cancelled:
                        self.state = .idle
                        self.listener = nil
                    case .setup, .ready:
                        break
                    @unknown default:
                        break
                    }
                }
            }
            listener.serviceRegistrationUpdateHandler = { [weak self] change in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == currentGeneration, self.listener != nil else { return }
                    switch change {
                    case .add:
                        self.state = .advertising
                    case .remove:
                        self.state = .starting
                    @unknown default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == currentGeneration, self.listener != nil, self.peer == nil else {
                        connection.cancel()
                        return
                    }
                    self.useConnection(connection, receiving: false)
                }
            }

            self.listener = listener
            listener.start(queue: networkQueue)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func startBrowsing() {
        guard browser == nil else { return }
        stop()
        state = .starting
        do {
            rememberedPair = try pairingStore.load(.viewing)
        } catch {
            storageIssue = "Could not read Keychain. Unlock it and refresh Nearby Macs."
        }

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil),
            using: parameters
        )
        let currentGeneration = generation

        browser.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration, self.browser != nil else { return }
                switch newState {
                case .ready:
                    self.state = .browsing
                case .waiting(let error):
                    self.state = .waiting(error.localizedDescription)
                case .failed(let error):
                    self.state = .failed(error.localizedDescription)
                    self.senders = []
                    self.browser?.cancel()
                    self.browser = nil
                case .cancelled:
                    self.state = .idle
                    self.senders = []
                    self.browser = nil
                case .setup:
                    break
                @unknown default:
                    break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration, self.browser != nil else { return }
                self.senders = results.compactMap { result in
                    guard case let .service(name, _, _, _) = result.endpoint else {
                        return nil
                    }
                    var sender = DiscoveredSender(endpoint: result.endpoint, name: name)
                    if case .bonjour(let txt) = result.metadata { sender.pairing = txt["pair"] }
                    return sender
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }

        self.browser = browser
        browser.start(queue: networkQueue)
    }

    func restartBrowsing() {
        stop()
        startBrowsing()
    }

    func isRemembered(_ sender: DiscoveredSender) -> Bool {
        guard let rememberedPair else { return false }
        return sender.pairing == rememberedPair.id
    }

    func connect(to sender: DiscoveredSender, code: String, remember: Bool = false) {
        guard browser != nil, peer == nil, connectingSender == nil else { return }
        let parameters: NWParameters
        let request: RememberState
        if isRemembered(sender), let rememberedPair {
            parameters = Pairing.parameters(pair: rememberedPair)
            request = .saved
        } else {
            guard sender.requiresCode, Pairing.valid(code) else { return }
            parameters = Pairing.parameters(code: code)
            request = remember && sender.pairing == "code" && !hasRememberedPair && storageIssue == nil
                ? .waitingForApproval : .idle
        }
        useConnection(makeConnection(sender.endpoint, parameters), receiving: true,
                      retrySaved: request == .saved)
        connectingSender = sender
        rememberState = request
        connectionStatus = "Connecting to \(sender.name)…"
    }

    // One retry for a stalled remembered connection. Keep the button busy
    // through the short pause and retire the old peer before its callbacks run.
    private func retrySavedConnection(_ connection: NWConnection) {
        guard peer === connection, !connected, let sender = connectingSender,
              isRemembered(sender) else { return }
        handshakeTimeout?.cancel()
        peer = nil
        connection.cancel()
        connectionStatus = "Retrying \(sender.name)…"
        handshakeTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.browser != nil, self.peer == nil,
                  self.connectingSender?.id == sender.id, self.isRemembered(sender),
                  let pair = self.rememberedPair else { return }
            // Bonjour may have refreshed the interface since the first click.
            let current = self.senders.first { $0.name == sender.name && self.isRemembered($0) } ?? sender
            let next = self.makeConnection(current.endpoint, Pairing.parameters(pair: pair))
            self.useConnection(next, receiving: true)
            self.connectingSender = current
            self.rememberState = .saved
        }
    }

    // All enrollment messages are carried inside the code-authenticated TLS
    // connection. Neither side accepts an unsolicited key or a replacement.
    func answerRememberRequest(allow: Bool) {
        guard let peer, connected, !receiving, rememberState == .askingApproval else { return }
        guard allow else {
            rememberState = .declined
            sendPacket(type: 6, payload: Data([0]), on: peer)
            return
        }
        let pair = RememberedPair()
        proposedPair = pair
        rememberState = .saving
        sendPacket(type: 6, payload: pair.secret, on: peer)
    }

    private func receivePairingMessage(_ type: UInt8, data: Data, on connection: NWConnection) -> Bool {
        switch (type, rememberState) {
        case (5, .idle):
            guard data.first == 1, !hasRememberedPair, !pairingCode.isEmpty, !controlEnabled else { return false }
            rememberState = .askingApproval
        case (6, .waitingForApproval):
            if data == Data([0]) {
                rememberState = .declined
                return true
            }
            guard let pair = RememberedPair(secret: data), !hasRememberedPair else { return false }
            do {
                try pairingStore.save(pair, for: .viewing)
                rememberedPair = pair
                rememberState = .saving
                sendPacket(type: 7, payload: Data([1]), on: connection)
            } catch {
                rememberState = .failed
                sendPacket(type: 7, payload: Data([0]), on: connection)
            }
        case (7, .saving):
            guard let pair = proposedPair else { return false }
            proposedPair = nil
            guard data.first == 1 else {
                rememberState = .failed
                return true
            }
            do {
                try pairingStore.save(pair, for: .sharing)
                rememberedPair = pair
                switchingToSavedKey = true
                pairingCode = ""
                rememberState = .saved
                sendPacket(type: 8, payload: Data([1]), on: connection)
            } catch {
                rememberState = .failed
                sendPacket(type: 8, payload: Data([0]), on: connection)
            }
        case (8, .saving):
            if data.first == 1 {
                rememberState = .saved
            } else {
                rememberState = .failed
                do {
                    try pairingStore.forget(.viewing)
                    rememberedPair = nil
                } catch {
                    storageIssue = "Could not clear an incomplete pairing. Choose Forget after disconnecting."
                }
            }
        default: return false
        }
        return true
    }

    func forgetPair() {
        guard hasRememberedPair else { return }
        let display = sharedDisplay
        do {
            try pairingStore.forget(display == nil ? .viewing : .sharing)
        } catch {
            storageIssue = "Keychain could not forget this pairing. Unlock it and retry."
            return
        }
        // Terminate any connection and discard the old listener's TLS options,
        // so that forgetting on the sharing Mac immediately revokes access.
        stop()
        if let display {
            startAdvertising(displayID: display, quality: streamQuality, frameRate: streamFrameRate)
        } else {
            startBrowsing()
        }
    }

    func setControl(_ enabled: Bool) {
        guard let peer, connected, !receiving, let display = sharedDisplay, enabled != controlEnabled else { return }
        if enabled {
            // The viewer must not be able to approve its own persistent access.
            guard rememberState != .askingApproval, rememberState != .saving else { return }
            guard let destination = prepareInput(display) else {
                needsAccessibility = true
                return
            }
            guard self.peer === peer else { return }
            inputDestination = destination
        } else {
            stopCursorUpdates()
            inputDestination?.releaseAll()
            inputDestination = nil
        }
        needsAccessibility = false
        controlEnabled = enabled
        clickCount = 0
        sendPacket(type: 3, payload: Data([enabled ? 1 : 0]), on: peer)
    }

    private func startCursorUpdates(on connection: NWConnection) {
        guard cursorTask == nil, controlEnabled, !receiving else { return }
        cursorTask = Task { [weak self, weak connection] in
            var previous: Data?
            while !Task.isCancelled {
                guard let self, let connection, self.peer === connection, self.controlEnabled else { return }
                let data = RemoteCursor.encode(self.readCursor() ?? .arrow) ?? RemoteCursor.encode(.arrow)
                if let data, data != previous {
                    self.sendPacket(type: 9, payload: data, on: connection)
                    previous = data
                }
                do { try await Task.sleep(nanoseconds: 40_000_000) } catch { return }
            }
        }
    }

    private func stopCursorUpdates() {
        cursorTask?.cancel()
        cursorTask = nil
        remoteCursor = nil
    }

    func sendInput(_ event: RemoteInput) {
        guard receiving, controlEnabled, isReceiving, let peer,
              let payload = try? JSONEncoder().encode(event) else { return }
        sendPacket(type: 4, payload: payload, on: peer)
        if event.isClick { clickCount += 1 }
    }

    func sendInitialFrameIfNeeded(_ frame: CMSampleBuffer) {
        // A static desktop may have no new complete captures after pairing.
        if encoder == nil { sendFrame(frame) }
    }

    func sendFrame(_ sampleBuffer: CMSampleBuffer) {
        guard connected, !receiving, let peer, case .ready = peer.state,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Coalesce raw captures only. Dropping an encoded frame can break every
        // dependent frame up to the next keyframe, including the last screen update.
        // Let the encoder work while the previous packet is being written,
        // but never build up an unbounded queue on a slower Wi-Fi connection.
        if framesInFlight >= (streamFrameRate == .smooth ? 3 : 2) {
            pendingFrame = sampleBuffer
            return
        }
        if encoder == nil {
            encoder = H264Encoder(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer),
                                  quality: streamQuality, frameRate: streamFrameRate) { [weak self, weak peer] packet in
                // Preserve the encoder callback order for dependent H.264 frames.
                DispatchQueue.main.async { [weak self, weak peer] in
                    guard let self, let peer, self.peer === peer else { return }
                    guard let (config, frame) = packet, frame.count <= 8_000_000 else {
                        self.disconnect(peer, reason: "Could not encode the shared display. Reconnect to retry.")
                        return
                    }
                    if self.sentConfig != config {
                        self.sendPacket(type: 1, payload: config, on: peer)
                        self.sentConfig = config
                    }
                    self.sendPacket(type: 2, payload: frame, on: peer) { [weak self] in
                        guard let self else { return }
                        self.framesInFlight -= 1
                        if let latest = self.pendingFrame {
                            self.pendingFrame = nil
                            self.sendFrame(latest)
                        }
                    }
                }
            }
        }
        framesInFlight += 1
        guard encoder?.encode(sampleBuffer) == true else {
            disconnect(peer, reason: "H.264 encoder could not start.")
            return
        }
    }

    private func sendPacket(type: UInt8, payload: Data, on connection: NWConnection, completion: (() -> Void)? = nil) {
        guard payload.count <= 8_000_000 else { completion?(); return }
        let length = UInt32(payload.count)
        var packet = Data([0x53, 0x42, 0x30, 0x32, type]) // SB02
        packet.append(contentsOf: [
            UInt8(truncatingIfNeeded: length >> 24), UInt8(truncatingIfNeeded: length >> 16),
            UInt8(truncatingIfNeeded: length >> 8), UInt8(truncatingIfNeeded: length)
        ])
        packet.append(payload)
        connection.send(content: packet, completion: .contentProcessed { [weak self, weak connection] error in
            Task { @MainActor [weak self, weak connection] in
                guard let self, let connection, self.peer === connection else { return }
                if let error {
                    self.disconnect(connection, reason: "Connection lost: \(error.localizedDescription)")
                } else {
                    completion?()
                }
            }
        })
    }

    private func useConnection(_ connection: NWConnection, receiving: Bool, retrySaved: Bool = false) {
        resetPeer()
        pairingFailure = nil
        peer = connection
        self.receiving = receiving
        handshakeTimeout = Task { @MainActor [weak self, weak connection] in
            do { try await Task.sleep(nanoseconds: retrySaved ? 3_000_000_000 : 12_000_000_000) } catch { return }
            guard let self, let connection, self.peer === connection, !self.connected, !Task.isCancelled else { return }
            if retrySaved {
                self.retrySavedConnection(connection)
                return
            }
            self.disconnect(connection, reason: self.hasRememberedPair && self.rememberState == .saved
                ? "Remembered Mac unavailable. Check sharing or forget and pair again."
                : "Connection timed out. Check the code and try again.")
        }
        connection.stateUpdateHandler = { [weak self, weak connection] newState in
            Task { @MainActor [weak self, weak connection] in
                guard let self, let connection, self.peer === connection else { return }
                switch newState {
                case .ready:
                    guard !self.connected else { return }
                    self.handshakeTimeout?.cancel()
                    self.connectingSender = nil
                    self.connected = true
                    if !receiving && self.hasRememberedPair { self.rememberState = .saved }
                    if receiving && self.rememberState == .waitingForApproval {
                        self.sendPacket(type: 5, payload: Data([1]), on: connection)
                    }
                    self.connectionStatus = receiving ? "Connected. Waiting for video…" : "Receiver connected. Sending video."
                    self.receiveHeader(on: connection)
                    // A still desktop may not produce another capture. Start
                    // video here even when the sender window isn't updating.
                    if !receiving, let frame = self.initialFrame?() {
                        self.sendInitialFrameIfNeeded(frame)
                    }
                case .failed(let error):
                    if retrySaved && !self.connected {
                        switch error {
                        case .posix, .dns:
                            self.retrySavedConnection(connection)
                            return
                        default: break // Never retry explicit TLS failures.
                        }
                    }
                    let failure = self.rememberState == .saved
                        ? "Saved pairing failed. Forget the pairing on both Macs and pair again."
                        : "Connection failed. Check the code and update ScreenBridge on both Macs."
                    self.disconnect(connection, reason: self.connected ? error.localizedDescription : failure)
                case .cancelled:
                    self.disconnect(connection, reason: "Disconnected.")
                default:
                    break
                }
            }
        }
        connection.start(queue: networkQueue)
    }

    private func receiveHeader(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 9, maximumLength: 9) { [weak self, weak connection] data, _, complete, error in
            Task { @MainActor [weak self, weak connection] in
                guard let self, let connection, self.peer === connection else { return }
                guard error == nil, !complete, let data, data.count == 9,
                      data.prefix(4).elementsEqual([0x53, 0x42, 0x30, 0x32]) else {
                    self.disconnect(connection, reason: self.connected ? "Stream ended." : "Check the pairing code.")
                    return
                }
                let bytes = [UInt8](data)
                let length = bytes[5...8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                let valid: Bool
                switch (self.receiving, bytes[4]) {
                case (true, 1), (true, 2): valid = true
                case (false, 4): valid = length <= 1024
                case (true, 3), (false, 5), (false, 7), (true, 8): valid = length == 1
                case (true, 6): valid = length == 1 || length == 32
                case (true, 9): valid = length >= 4 && length <= RemoteCursor.maxBytes
                default: valid = false
                }
                guard valid, length > 0, length <= 8_000_000 else {
                    self.disconnect(connection, reason: "Invalid stream message.")
                    return
                }
                self.receivePayload(on: connection, type: bytes[4], length: Int(length))
            }
        }
    }

    private func receivePayload(on connection: NWConnection, type: UInt8, length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self, weak connection] data, _, complete, error in
            Task { @MainActor [weak self, weak connection] in
                guard let self, let connection, self.peer === connection else { return }
                guard error == nil, let data, data.count == length else {
                    self.disconnect(connection, reason: "Video stream interrupted.")
                    return
                }
                switch type {
                case 1:
                    guard self.configureDecoder(data) else {
                        self.disconnect(connection, reason: "Unsupported H.264 stream.")
                        return
                    }
                case 2:
                    guard self.displayFrame(data) else {
                        self.disconnect(connection, reason: "Could not decode video frame.")
                        return
                    }
                case 3:
                    self.controlEnabled = data.first == 1
                    self.clickCount = 0
                    self.remoteCursor = nil
                    if self.controlEnabled, let request = try? JSONEncoder().encode(RemoteInput.requestCursor) {
                        self.sendPacket(type: 4, payload: request, on: connection)
                    }
                case 4:
                    if self.controlEnabled, let destination = self.inputDestination,
                       let input = try? JSONDecoder().decode(RemoteInput.self, from: data) {
                        if case .requestCursor = input {
                            self.startCursorUpdates(on: connection)
                        } else if input.isClick && !destination.canPost() {
                            self.setControl(false)
                            self.needsAccessibility = true
                        } else {
                            destination.apply(input)
                            if input.isClick { self.clickCount += 1 }
                        }
                    }
                case 9:
                    if self.controlEnabled { self.remoteCursor = RemoteCursor.decode(data) }
                case 5...8:
                    guard self.receivePairingMessage(type, data: data, on: connection) else {
                        self.disconnect(connection, reason: "Unexpected pairing message.")
                        return
                    }
                default:
                    self.disconnect(connection, reason: "Unknown video message.")
                    return
                }
                if complete {
                    self.disconnect(connection, reason: "Stream ended.")
                } else {
                    self.receiveHeader(on: connection)
                }
            }
        }
    }

    private func configureDecoder(_ data: Data) -> Bool {
        if data == videoConfig { return true }
        guard data.count >= 4 else { return false }
        let bytes = [UInt8](data)
        let spsLength = Int(bytes[0]) << 8 | Int(bytes[1])
        guard spsLength > 0, data.count >= 4 + spsLength else { return false }
        let ppsOffset = 2 + spsLength
        let ppsLength = Int(bytes[ppsOffset]) << 8 | Int(bytes[ppsOffset + 1])
        guard ppsLength > 0, data.count == ppsOffset + 2 + ppsLength else { return false }
        let sps = Array(bytes[2..<ppsOffset])
        let pps = Array(bytes[(ppsOffset + 2)...])
        var format: CMVideoFormatDescription?
        let status = sps.withUnsafeBufferPointer { spsBuffer in
            pps.withUnsafeBufferPointer { ppsBuffer in
                var pointers = [spsBuffer.baseAddress!, ppsBuffer.baseAddress!]
                var sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: &pointers, parameterSetSizes: &sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format
                )
            }
        }
        guard status == noErr, let format else { return false }
        var session: VTDecompressionSession?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
                                            decoderSpecification: nil, imageBufferAttributes: attributes,
                                            outputCallback: nil, decompressionSessionOut: &session) == noErr,
              let session else { return false }
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        decoder = session
        decodeGeneration += 1
        receiverRenderer.flush()
        isReceiving = false
        videoFormat = format
        videoSize = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true,
                                                                     useCleanAperture: true)
        videoConfig = data
        return true
    }

    private func displayFrame(_ data: Data) -> Bool {
        guard let videoFormat, let decoder else { return false }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                                blockLength: data.count, blockAllocator: kCFAllocatorDefault,
                                                customBlockSource: nil, offsetToData: 0, dataLength: data.count,
                                                flags: 0, blockBufferOut: &block) == noErr,
              let block else { return false }
        let copyStatus = data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: data.count)
        }
        guard copyStatus == noErr else { return false }
        // SB02 carries no clock. Use local arrival time for variable-rate
        // capture, and continue displaying decoded buffers immediately.
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sampleSize = data.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block,
                                        formatDescription: videoFormat, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize,
                                        sampleBufferOut: &sample) == noErr,
              let sample else { return false }
        // Decode once per connection. Both windows receive independent displayable images,
        // so a new fullscreen layer never has to start on an H.264 delta frame.
        let currentDecoder = decodeGeneration
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) { [weak self] result, _, image, pts, duration in
            Task { @MainActor [weak self] in
                guard let self, self.decodeGeneration == currentDecoder else { return }
                guard result == noErr, let image, self.present(image, time: pts, duration: duration) else {
                    if let peer = self.peer { self.disconnect(peer, reason: "Video decoding failed. Reconnect to retry.") }
                    return
                }
            }
        }
        return status == noErr
    }

    private func present(_ image: CVImageBuffer, time: CMTime, duration: CMTime) -> Bool {
        guard let sample = PictureProcessor.sample(image, time: time, duration: duration) else { return false }
        receiverRenderer.enqueue(sample)
        if !isReceiving {
            connectionStatus = "Receiving H.264 · \(Int(videoSize.width))×\(Int(videoSize.height))"
            isReceiving = true
        }
        return true
    }

    private func disconnect(_ connection: NWConnection, reason: String) {
        guard peer === connection else { return }
        if !receiving && !connected {
            pairingFailure = hasRememberedPair ? "Could not authenticate the remembered viewer."
                : "Pairing failed. Check the code. If the other Mac has no code field, update ScreenBridge there."
        }
        connectionStatus = reason
        if switchingToSavedKey, let display = sharedDisplay {
            // The old listener still uses the temporary code until this viewer leaves.
            stop()
            startAdvertising(displayID: display, quality: streamQuality, frameRate: streamFrameRate)
        } else {
            resetPeer()
        }
    }

    func leave() {
        resetPeer()
        pairingFailure = nil
        connectionStatus = "Click Connect beside a nearby Mac."
    }

    private func resetPeer() {
        connectingSender = nil
        stopCursorUpdates()
        rememberState = .idle
        proposedPair = nil
        switchingToSavedKey = false
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        inputDestination?.releaseAll()
        inputDestination = nil
        peer?.cancel()
        peer = nil
        connected = false
        controlEnabled = false
        clickCount = 0
        needsAccessibility = false
        receiving = false
        videoSize = .zero
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        decodeGeneration += 1
        receiverRenderer.flush()
        isReceiving = false
        videoFormat = nil
        videoConfig = nil
        encoder = nil
        pendingFrame = nil
        framesInFlight = 0
        sentConfig = nil
    }

    func stop() {
        generation += 1
        leave()
        sharedDisplay = nil
        rememberedPair = nil
        storageIssue = nil
        pairingCode = ""
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        senders = []
        state = .idle
    }
}

private final class H264Encoder {
    private let width: Int32
    private let height: Int32
    private let bitRate: Int
    private let fps: Int
    private let onPacket: ((Data, Data)?) -> Void
    private var session: VTCompressionSession?

    init(width: Int, height: Int, quality: StreamQuality, frameRate: StreamFrameRate,
         onPacket: @escaping ((Data, Data)?) -> Void) {
        self.width = Int32(width)
        self.height = Int32(height)
        bitRate = quality.megabits(width: width, height: height) * 1_000_000
        fps = frameRate.rawValue
        self.onPacket = onPacket
    }

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    func encode(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return false }
        if session == nil, !prepareSession() { return false }
        guard let session else { return false }
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixelBuffer,
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            duration: CMTime(value: 1, timescale: Int32(fps)), frameProperties: nil,
            sourceFrameRefcon: nil, infoFlagsOut: nil
        )
        return status == noErr
    }

    private func prepareSession() -> Bool {
        var created: VTCompressionSession?
        let callback: VTCompressionOutputCallback = { refcon, _, status, _, sample in
            guard let refcon else { return }
            let encoder = Unmanaged<H264Encoder>.fromOpaque(refcon).takeUnretainedValue()
            encoder.onPacket(status == noErr ? sample.flatMap(H264Encoder.packet) : nil)
        }
        func create(_ spec: [CFString: Bool]) -> OSStatus {
            VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: width, height: height,
                                       codecType: kCMVideoCodecType_H264, encoderSpecification: spec as CFDictionary,
                                       imageBufferAttributes: nil, compressedDataAllocator: nil,
                                       outputCallback: callback, refcon: Unmanaged.passUnretained(self).toOpaque(),
                                       compressionSessionOut: &created)
        }
        let hardware = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        var interactive = hardware
        interactive[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true
        let lowLatency = fps == 60 && create(interactive) == noErr
        guard lowLatency || create(hardware) == noErr || create([:]) == noErr, let created else { return false }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: bitRate as CFNumber)
        // Only the H.264 parameter sets and frames cross the network, not the
        // original capture buffer's ICC profile. Signal Display P3 in the bitstream.
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ColorPrimaries,
                             value: kCVImageBufferColorPrimaries_P3_D65)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_TransferFunction,
                             value: kCVImageBufferTransferFunction_sRGB)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_YCbCrMatrix,
                             value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        // Low-latency H.264 selects its own High profile and GOP structure.
        if !lowLatency {
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (fps * 2) as CFNumber)
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        }
        guard VTCompressionSessionPrepareToEncodeFrames(created) == noErr else {
            VTCompressionSessionInvalidate(created)
            return false
        }
        session = created
        return true
    }

    private static func packet(_ sample: CMSampleBuffer) -> (Data, Data)? {
        guard CMSampleBufferDataIsReady(sample),
              let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var spsPointer: UnsafePointer<UInt8>?
        var ppsPointer: UnsafePointer<UInt8>?
        var spsSize = 0
        var ppsSize = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
                parameterSetPointerOut: &spsPointer, parameterSetSizeOut: &spsSize,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
              CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 1,
                parameterSetPointerOut: &ppsPointer, parameterSetSizeOut: &ppsSize,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
              let spsPointer, let ppsPointer, spsSize <= 65_535, ppsSize <= 65_535 else { return nil }

        var config = Data([UInt8(truncatingIfNeeded: spsSize >> 8), UInt8(truncatingIfNeeded: spsSize)])
        config.append(spsPointer, count: spsSize)
        config.append(contentsOf: [UInt8(truncatingIfNeeded: ppsSize >> 8), UInt8(truncatingIfNeeded: ppsSize)])
        config.append(ppsPointer, count: ppsSize)

        let length = CMBlockBufferGetDataLength(block)
        var bytes = [UInt8](repeating: 0, count: length)
        let status = bytes.withUnsafeMutableBytes { buffer in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: buffer.baseAddress!)
        }
        guard status == noErr else { return nil }
        return (config, Data(bytes))
    }
}
