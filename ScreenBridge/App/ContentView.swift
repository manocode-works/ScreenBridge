import AppKit
import SwiftUI

struct ContentView: View {
    @AppStorage("preferredMode") private var preferredMode = AppMode.receiver.rawValue
    @AppStorage("displayScalingMode") private var displayScalingMode: DisplayScalingMode = .fit
    @AppStorage("streamResolutionLimit") private var resolutionLimit = 0
    @AppStorage("streamQuality") private var streamQuality: StreamQuality = .high
    @AppStorage("streamFrameRate") private var frameRate: StreamFrameRate = .smooth
    @AppStorage("viewerPictureV2") private var viewerPicture: PictureMode = .natural
    @StateObject private var captureController = ScreenCaptureController()
    @StateObject private var displayWindowPresenter = DisplayWindowPresenter()
    @StateObject private var discovery = DiscoveryService()
    @State private var enteredCode = ""
    @State private var rememberMac = false
    @State private var confirmForget = false

    private var selectedMode: Binding<AppMode> {
        Binding(
            get: { AppMode(rawValue: preferredMode) ?? .receiver },
            set: { preferredMode = $0.rawValue }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if selectedMode.wrappedValue == .receiver && discovery.connected {
                ViewerWorkspace(discovery: discovery, scaling: $displayScalingMode, picture: $viewerPicture,
                                fullscreen: { displayWindowPresenter.showReceiverPreview(discovery: discovery) }) {
                    rememberStatus
                    pairingManagement
                }
            } else {
                setupView
            }
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 560, idealHeight: 660)
        .alert("Forget this pairing?", isPresented: $confirmForget) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) {
                enteredCode = ""
                rememberMac = false
                discovery.forgetPair()
            }
        } message: {
            Text(selectedMode.wrappedValue == .sender
                ? "Disconnect the viewer, revoke its saved key, and show a fresh pairing code."
                : "Remove the saved key from this Mac and disconnect. To pair again, also forget the viewer on the sharing Mac.")
        }
        .task { [discovery, captureController] in
            discovery.receiverRenderer.pictureMode = viewerPicture
            discovery.initialFrame = { [weak captureController] in captureController?.renderer.latestFrame }
            captureController.onFrame = { [weak discovery] sampleBuffer in
                discovery?.sendFrame(sampleBuffer)
            }
            if selectedMode.wrappedValue == .sender {
                captureController.refreshDisplays()
            }
            syncDiscovery()
        }
        .onChange(of: selectedMode.wrappedValue) { mode in
            displayWindowPresenter.close()
            discovery.stop()
            enteredCode = ""
            rememberMac = false
            if mode == .receiver {
                captureController.stopSharing()
            } else {
                captureController.refreshDisplays()
            }
            syncDiscovery()
        }
        .onChange(of: captureController.state.isRunning) { _ in
            syncDiscovery()
        }
        .onChange(of: viewerPicture) { discovery.receiverRenderer.pictureMode = $0 }
        .onChange(of: discovery.controlEnabled) { active in
            captureController.setRemoteControlActive(active && selectedMode.wrappedValue == .sender)
        }
        .onChange(of: discovery.connected) { connected in
            if connected {
                enteredCode = ""
                rememberMac = false
            } else if selectedMode.wrappedValue == .receiver {
                displayWindowPresenter.close()
            }
        }
        .onDisappear {
            displayWindowPresenter.close()
            discovery.stop()
            captureController.stopSharing()
        }
    }

    private var setupView: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            Picker("Mode", selection: selectedMode) {
                ForEach(AppMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch selectedMode.wrappedValue {
            case .sender:
                senderView
            case .receiver:
                receiverView
            }

            Spacer(minLength: 0)
        }
        .padding(24)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("ScreenBridge")
                        .font(.largeTitle.bold())
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text(version)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(selectedMode.wrappedValue.subtitle)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("Scaling", selection: $displayScalingMode) {
                ForEach(DisplayScalingMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 260)
        }
    }

    private func sidebar<Content: View>(spacing: CGFloat, width: CGFloat = 270, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
        }
        .frame(width: width)
    }

    private var senderView: some View {
        HStack(alignment: .top, spacing: 18) {
            capturePreview
                .frame(minWidth: 460, minHeight: 320)

            sidebar(spacing: 12) {
                statusBlock
                if discovery.connected {
                    rememberStatus
                    if discovery.rememberState != .askingApproval && discovery.rememberState != .saving {
                        controlSettings
                    }
                } else {
                    discoveryStatus
                    if discovery.hasRememberedPair {
                        Label("Only the remembered viewer can connect.", systemImage: "lock.fill")
                            .fixedSize(horizontal: false, vertical: true)
                        if let failure = discovery.pairingFailure {
                            Text(failure).foregroundStyle(.secondary)
                        }
                    }
                    if !discovery.pairingCode.isEmpty {
                        PairingCodeView(code: discovery.pairingCode)
                        Text(discovery.pairingFailure ?? "Paste or type this code on the other Mac. If there’s no code field, update ScreenBridge there.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                pairingManagement
                if !captureController.state.isRunning {
                    displayPicker
                } else if let selectedResolution {
                    Text("\(selectedResolution.label) · \(streamQuality.rawValue) · \(frameRate.rawValue) fps target")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help("Stop sharing to change resolution or quality.")
                }
                scalingBlock
                senderActions
            }
        }
    }

    private var receiverView: some View {
        HStack(alignment: .top, spacing: 18) {
            ReceiverPreviewView(scalingMode: displayScalingMode, discovery: discovery)
                .frame(minWidth: 400, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)

            sidebar(spacing: 14, width: 294) {
                if discovery.connectingSender == nil { discoveryStatus }
                nearbySenders
                if discovery.connectingSender == nil {
                    pairingManagement
                    Text(discovery.connectionStatus)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                scalingBlock

                Picker("Picture", selection: $viewerPicture) {
                    ForEach(PictureMode.allCases, id: \.self) { picture in
                        Text(picture.rawValue).tag(picture)
                    }
                }
                .help("Natural preserves the stream’s colors with light sharpening. Original bypasses all picture processing.")
            }
        }
    }

    @ViewBuilder private var rememberStatus: some View {
        switch discovery.rememberState {
        case .idle: EmptyView()
        case .askingApproval:
            VStack(alignment: .leading, spacing: 6) {
                Text("Remember this viewer?").font(.headline)
                Text("It can view future sharing sessions without a code. Control still requires approval.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Not Now") { discovery.answerRememberRequest(allow: false) }
                    Button("Remember") { discovery.answerRememberRequest(allow: true) }
                }
            }
        case .waitingForApproval:
            Text("Choose Remember on the sharing Mac to finish pairing.")
                .fixedSize(horizontal: false, vertical: true)
        case .saving: Text("Saving pairing in Keychain…")
        case .saved: Label("Pairing remembered", systemImage: "checkmark.shield")
        case .declined: Text("Paired for this session only.")
        case .failed:
            Text("Couldn’t save the pairing in Keychain. This session still works.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var pairingManagement: some View {
        if let issue = discovery.storageIssue {
            Text(issue).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if discovery.hasRememberedPair && discovery.rememberState != .saving {
            Button(selectedMode.wrappedValue == .sender ? "Forget Viewer…" : "Forget Saved Mac…") {
                confirmForget = true
            }
            .controlSize(.small)
        }
    }

    private var controlSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(discovery.controlEnabled ? "Remote control active" : "Connected · View only",
                  systemImage: "keyboard")
                .font(.headline)
            if discovery.controlEnabled {
                Text("Clicks received: \(discovery.clickCount)")
                    .font(.callout.monospacedDigit())
            } else if discovery.needsAccessibility {
                Text("Enable ScreenBridge in System Settings → Privacy & Security → Accessibility, then try again.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Accessibility Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            } else {
                Text("Allow the connected Mac to click and type on this Mac for this connection.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(discovery.controlEnabled ? "Stop Control" : "Allow Control") {
                discovery.setControl(!discovery.controlEnabled)
            }
        }
    }

    private var capturePreview: some View {
        ZStack {
            Color.black

            SampleBufferDisplayView(
                renderer: captureController.renderer,
                scalingMode: displayScalingMode
            )

            if !captureController.state.isRunning {
                VStack(spacing: 10) {
                    Image(systemName: "display.and.arrow.down")
                        .font(.system(size: 42, weight: .medium))
                    Text("Preview starts when sharing begins")
                        .font(.headline)
                }
                .foregroundStyle(.white.opacity(0.72))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
    }

    private var statusBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(captureController.state.title, systemImage: captureController.state.isRunning ? "record.circle" : "info.circle")
                .font(.headline)
            Text(captureController.state.message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var discoveryStatus: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(discovery.state.title, systemImage: "network")
                .font(.headline)
            Text(discovery.state.message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var nearbySenders: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Nearby Macs")
                    .font(.headline)
                Spacer()
                Button {
                    discovery.restartBrowsing()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Search again")
                .disabled(discovery.connectingSender != nil)
            }

            if let sender = discovery.connectingSender {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(sender.name).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Cancel") { discovery.leave() }
                }
                Text(discovery.connectionStatus)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if discovery.senders.isEmpty {
                Text("No sharing Macs found yet. Start sharing on the other Mac and keep both on the same local network.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if discovery.senders.contains(where: { $0.requiresCode }) {
                    SecureField("Pairing code from sharing Mac", text: $enteredCode)
                        .textFieldStyle(.roundedBorder)
                    if discovery.senders.contains(where: { $0.pairing == "code" }) && !discovery.hasRememberedPair {
                        Toggle("Remember this Mac", isOn: $rememberMac)
                            .toggleStyle(.checkbox)
                            .disabled(discovery.storageIssue != nil)
                    }
                    Text("Enter the code, then click Connect.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(discovery.senders) { sender in
                    let saved = discovery.isRemembered(sender)
                    HStack(spacing: 8) {
                        Label(sender.name, systemImage: saved ? "checkmark.shield" : "laptopcomputer")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Connect") {
                            discovery.connect(to: sender, code: enteredCode, remember: rememberMac)
                        }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                        .accessibilityLabel("Connect to \(sender.name)")
                        .disabled(!saved && (!sender.requiresCode || !Pairing.valid(enteredCode)))
                    }
                    if saved {
                        Text("Remembered · No code needed")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if !sender.requiresCode {
                        Text("To use a new code, choose Forget Viewer on the sharing Mac.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var resolutions: [StreamResolution] {
        captureController.displays.first { $0.displayID == captureController.selectedDisplayID }?.resolutions ?? []
    }

    private var selectedResolution: StreamResolution? {
        let choices = resolutions
        return choices.first { $0.limit == resolutionLimit } ?? choices.first
    }

    private var displayPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Display").font(.headline)
                Spacer()
                Button {
                    captureController.refreshDisplays()
                } label: {
                    Label("Refresh displays", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help("Refresh displays")
            }
            Picker("Display", selection: $captureController.selectedDisplayID) {
                ForEach(captureController.displays) { display in
                    Text(display.name).tag(Optional(display.displayID))
                }
            }
            .labelsHidden()
            .disabled(captureController.displays.isEmpty)

            if let selectedResolution {
                Picker("Resolution", selection: Binding(
                    get: { selectedResolution.limit },
                    set: { resolutionLimit = $0 }
                )) {
                    ForEach(resolutions) { option in
                        Text(option.label).tag(option.limit)
                    }
                }
                Picker("Quality", selection: $streamQuality) {
                    ForEach(StreamQuality.allCases, id: \.self) { quality in
                        Text(quality.rawValue).tag(quality)
                    }
                }
                Picker("Frame rate", selection: $frameRate) {
                    ForEach(StreamFrameRate.allCases, id: \.self) { rate in
                        Text("\(rate.rawValue) fps").tag(rate)
                    }
                }
                .pickerStyle(.segmented)
                let rate = streamQuality.megabits(width: selectedResolution.width, height: selectedResolution.height)
                Text("Stream target: \(rate) Mbps at up to \(frameRate.rawValue) fps")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(captureController.state == .starting || captureController.state == .loadingDisplays)
    }

    private var scalingBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(selectedMode.wrappedValue == .sender ? "Local preview scaling" : "Viewer scaling")
                .font(.headline)
            Text("\(displayScalingMode.title) · \(displayScalingMode.subtitle)")
                .foregroundStyle(.secondary)
            if selectedMode.wrappedValue == .sender {
                Text("Change scaling on the other Mac to adjust its picture.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var senderActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if captureController.state.isRunning {
                Button {
                    discovery.stop()
                    displayWindowPresenter.close()
                    captureController.stopSharing()
                } label: {
                    Label("Stop Sharing", systemImage: "stop.fill")
                }

                Button {
                    displayWindowPresenter.showSenderPreview(renderer: captureController.renderer)
                } label: {
                    Label("Open Fullscreen Preview", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    captureController.startSharing(resolutionLimit: resolutionLimit, frameRate: frameRate)
                } label: {
                    Label("Start Sharing", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func syncDiscovery() {
        switch selectedMode.wrappedValue {
        case .receiver:
            discovery.startBrowsing()
        case .sender:
            if captureController.state.isRunning, let displayID = captureController.selectedDisplayID {
                discovery.startAdvertising(displayID: displayID, quality: streamQuality, frameRate: frameRate)
            } else {
                discovery.stop()
            }
        }
    }
}

private struct PairingCodeView: View {
    let code: String
    @State private var copiedAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Pairing code").font(.headline)
                Spacer()
                Button {
                    copiedAt = Self.copy(code, to: .general) ? Date() : nil
                } label: {
                    Label(copiedAt == nil ? "Copy" : "Copied",
                          systemImage: copiedAt == nil ? "doc.on.doc" : "checkmark")
                }
                .help("Copy pairing code")
                .task(id: copiedAt) {
                    guard copiedAt != nil else { return }
                    do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                    copiedAt = nil
                }
            }
            Text(verbatim: code)
                .font(.system(size: 18, weight: .medium, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    static func copy(_ code: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(code, forType: .string)
    }
}
