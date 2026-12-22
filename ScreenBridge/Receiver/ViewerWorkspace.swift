import SwiftUI

// During a session the video gets the entire content area below one row.
// Keep connection details in a popover so they never resize the picture.
struct ViewerWorkspace<Details: View>: View {
    @ObservedObject var discovery: DiscoveryService
    @Binding var scaling: DisplayScalingMode
    @Binding var picture: PictureMode
    let fullscreen: () -> Void
    @ViewBuilder var details: () -> Details

    @State private var showDetails = false
    @State private var showPicture = false
    @AppStorage("customSaturation") private var saturation = PictureAdjustments.neutral.saturation
    @AppStorage("customContrast") private var contrast = PictureAdjustments.neutral.contrast
    @AppStorage("customGamma") private var gamma = PictureAdjustments.neutral.gamma

    private var custom: PictureAdjustments {
        PictureAdjustments(saturation: saturation, contrast: contrast, gamma: gamma)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { showDetails.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: discovery.controlEnabled ? "keyboard" : "eye")
                        Text(discovery.controlEnabled ? "Control enabled" : "View only")
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                }
                .buttonStyle(.plain)
                .help("Connection, pairing and control details")
                .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(discovery.connectionStatus).font(.headline)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            let renderer = discovery.receiverRenderer
                            Text("Decoded \(renderer.decoded.fps) · Rendered \(renderer.submitted.fps) fps")
                                .monospacedDigit()
                        }
                        Text("Measured over the last second. Still screens can drop to zero.")
                            .font(.caption).foregroundStyle(.secondary)
                        if discovery.controlEnabled {
                            Text("Hover to point. Click the picture to type or scroll. Esc releases keyboard focus or closes fullscreen.")
                            Text("Clicks sent: \(discovery.clickCount)").monospacedDigit()
                        } else {
                            Text("Choose Allow Control on the sharing Mac to click and type.")
                        }
                        details()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 260, alignment: .leading)
                    .padding(16)
                }

                Spacer(minLength: 0)
                Picker("Scaling", selection: $scaling) {
                    ForEach(DisplayScalingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 188)
                .help(scaling.subtitle)

                Button { showPicture.toggle() } label: {
                    Label(picture.rawValue, systemImage: "slider.horizontal.3")
                        .frame(minWidth: 86)
                }
                .help("Picture presets and color adjustments")
                .accessibilityLabel("Picture: \(picture.rawValue)")
                .popover(isPresented: $showPicture, arrowEdge: .bottom) {
                    pictureControls
                }

                Button(action: fullscreen) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel("Open Fullscreen Display")
                .help("Open Fullscreen Display")
                .disabled(!discovery.isReceiving)

                Divider().frame(height: 18)
                Button("Disconnect") { discovery.leave() }
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 36)
            ReceiverPreviewView(scalingMode: scaling, discovery: discovery)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { discovery.receiverRenderer.customPicture = custom }
        .onChange(of: custom) { discovery.receiverRenderer.customPicture = $0 }
    }

    private var pictureControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Picture").font(.headline)
            Picker("Picture", selection: $picture) {
                ForEach(PictureMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if picture == .custom {
                adjustment("Saturation", $saturation, range: 0.7...1.6)
                adjustment("Contrast", $contrast, range: 0.8...1.3)
                adjustment("Gamma", $gamma, range: 0.8...1.4)
                Text("Raise gamma to darken midtones. Changes are saved on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Reset to Natural") { apply(.neutral) }
                    Button("Use Vivid values") { apply(.vivid) }
                }
            } else if picture == .natural {
                Text("Original colors and contrast with light text sharpening.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Choose Custom to fine-tune color, contrast and gamma.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(width: 392)
        .padding(16)
    }

    private func apply(_ adjustments: PictureAdjustments) {
        saturation = adjustments.saturation
        contrast = adjustments.contrast
        gamma = adjustments.gamma
    }

    private func adjustment(_ title: String, _ value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).frame(width: 76, alignment: .leading)
            Slider(value: value, in: range, step: 0.01)
                .accessibilityLabel(title)
            AdjustmentField(title: title, value: value, range: range)
        }
    }
}

struct AdjustmentField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: Binding(
            get: { draft ?? value.formatted(.number.precision(.fractionLength(2))) },
            set: { draft = $0 }
        ))
        .textFieldStyle(.roundedBorder)
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .frame(width: 64)
        .accessibilityLabel(title)
        .focused($focused)
        .onSubmit { commit() }
        .onChange(of: focused) { if !$0 { commit() } }
        .onChange(of: value) { _ in draft = nil }
        .onDisappear { commit() }
    }

    private func commit() {
        guard let draft else { return }
        if let number = Self.parse(draft, in: range) { value = number }
        self.draft = nil
    }

    static func parse(_ input: String, in range: ClosedRange<Double>) -> Double? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let number = Double(text), number.isFinite else { return nil }
        return (min(range.upperBound, max(range.lowerBound, number)) * 100).rounded() / 100
    }
}
