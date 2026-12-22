import AppKit
import AVFoundation
import CoreMedia
import Foundation

// Count unique stream frames, not window redraws or picture preset changes.
// The popover reads the last second on demand, including zero when idle.
struct FrameCounter {
    private var times: [CFTimeInterval] = []
    private(set) var total = 0

    mutating func record() {
        let now = CACurrentMediaTime()
        total += 1
        times.removeAll { $0 <= now - 1 }
        times.append(now)
    }

    var fps: Int {
        let cutoff = CACurrentMediaTime() - 1
        return times.lazy.filter { $0 > cutoff }.count
    }
}

@MainActor
final class SampleBufferRenderer: ObservableObject {
    private let layers = NSHashTable<AVSampleBufferDisplayLayer>.weakObjects()
    private(set) var latestFrame: CMSampleBuffer?
    private(set) var displayedFrame: CMSampleBuffer?
    private(set) var decoded = FrameCounter()
    private(set) var submitted = FrameCounter()
    private let processor = PictureProcessor()
    private var rendering = false
    private var pending = false
    private var restoreDetail: Task<Void, Never>?
    private var generation = 0
    var pictureMode: PictureMode = .original {
        didSet { if pictureMode != oldValue { refresh() } }
    }
    var customPicture = PictureAdjustments.neutral {
        didSet { if customPicture != oldValue && pictureMode == .custom { refresh() } }
    }
    var fullscreenPixels = CGSize.zero {
        didSet { if fullscreenPixels != oldValue && pictureMode != .original { refresh() } }
    }

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        layer.backgroundColor = NSColor.black.cgColor
        layer.videoGravity = .resizeAspect
        layers.add(layer)
        if let displayedFrame { layer.enqueue(displayedFrame) }
    }

    func detach(_ layer: AVSampleBufferDisplayLayer) {
        layer.flushAndRemoveImage()
        layers.remove(layer)
    }

    func setScalingMode(_ mode: DisplayScalingMode, for layer: AVSampleBufferDisplayLayer) {
        layer.videoGravity = mode.videoGravity
    }

    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        // A newly opened window can immediately show the same decoded image.
        decoded.record()
        latestFrame = sampleBuffer
        // Only switch to the lighter path if a waiting frame would actually
        // be dropped. Keep color processing live while the desktop moves.
        if pictureMode != .original && (pending || restoreDetail != nil) {
            restoreDetail?.cancel()
            restoreDetail = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.refresh()
            }
        }
        renderLatest()
    }

    private func refresh() {
        restoreDetail?.cancel()
        restoreDetail = nil
        generation += 1
        pending = false
        renderLatest()
    }

    private func renderLatest() {
        guard let input = latestFrame else { return }
        guard pictureMode != .original else { return display(input) }
        // Keep at most one GPU job and the newest waiting frame, shared by
        // both windows. A slow display must not queue seconds of mouse lag.
        guard !rendering else { pending = true; return }
        rendering = true
        let frame = PictureProcessor.Frame(sample: input)
        let adjustments = pictureMode.adjustments(custom: customPicture)
        let fullDetail = restoreDetail == nil
        Task { [weak self, processor, fullscreenPixels, generation] in
            let output = await processor.render(frame, adjustments: adjustments, fullscreen: fullscreenPixels,
                                                fullDetail: fullDetail)
            guard let self else { return }
            self.rendering = false
            if generation == self.generation { self.display(output.sample) }
            if self.pending {
                self.pending = false
                self.renderLatest()
            }
        }
    }

    private func display(_ sampleBuffer: CMSampleBuffer) {
        if displayedFrame.map(CMSampleBufferGetPresentationTimeStamp) != CMSampleBufferGetPresentationTimeStamp(sampleBuffer) {
            submitted.record()
        }
        displayedFrame = sampleBuffer
        for layer in layers.allObjects {
            if layer.status == .failed {
                layer.flush()
            }
            layer.enqueue(sampleBuffer)
        }
    }

    func flush() {
        restoreDetail?.cancel()
        restoreDetail = nil
        decoded = FrameCounter()
        submitted = FrameCounter()
        generation += 1
        pending = false
        displayedFrame = nil
        latestFrame = nil
        for layer in layers.allObjects {
            layer.flushAndRemoveImage()
        }
    }
}
