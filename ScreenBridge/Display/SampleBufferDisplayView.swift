import AVFoundation
import SwiftUI

struct SampleBufferDisplayView: NSViewRepresentable {
    @ObservedObject var renderer: SampleBufferRenderer
    let scalingMode: DisplayScalingMode

    func makeNSView(context: Context) -> SampleBufferContainerView {
        let view = SampleBufferContainerView()
        renderer.attach(view.sampleBufferLayer)
        context.coordinator.attachedLayer = view.sampleBufferLayer
        return view
    }

    func updateNSView(_ nsView: SampleBufferContainerView, context: Context) {
        renderer.setScalingMode(scalingMode, for: nsView.sampleBufferLayer)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(renderer: renderer)
    }

    static func dismantleNSView(_ nsView: SampleBufferContainerView, coordinator: Coordinator) {
        if let layer = coordinator.attachedLayer {
            coordinator.renderer.detach(layer)
        }
    }

    final class Coordinator {
        let renderer: SampleBufferRenderer
        weak var attachedLayer: AVSampleBufferDisplayLayer?

        init(renderer: SampleBufferRenderer) {
            self.renderer = renderer
        }
    }
}

final class SampleBufferContainerView: NSView {
    let sampleBufferLayer = AVSampleBufferDisplayLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(sampleBufferLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        sampleBufferLayer.frame = bounds
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sampleBufferLayer.contentsScale = window?.backingScaleFactor ?? 1
    }
}
