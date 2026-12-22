import CoreImage
import CoreMedia
import Metal

enum PictureMode: String, CaseIterable {
    case natural = "Natural"
    case original = "Original"
    case enhanced = "Enhanced"
    case vivid = "Vivid"
    case custom = "Custom"

    func adjustments(custom: PictureAdjustments) -> PictureAdjustments {
        switch self {
        case .natural, .original: return .neutral
        case .enhanced: return PictureAdjustments(saturation: 1.10, contrast: 1.035)
        case .vivid: return .vivid
        case .custom: return custom
        }
    }
}

struct PictureAdjustments: Equatable {
    static let neutral = PictureAdjustments(saturation: 1, contrast: 1)
    static let vivid = PictureAdjustments(saturation: 1.24, contrast: 1.08)
    var saturation: Double
    var contrast: Double
    var gamma: Double = 1
}

// Keep the Metal context and buffer pool off the main actor. Keep the decoded
// original intact for fast mode changes, even when the desktop is idle.
actor PictureProcessor {
    // Retain the sample during processing. Both video buffers are read-only
    // after publication; the pool cannot recycle them until the last release.
    struct Frame: @unchecked Sendable {
        let sample: CMSampleBuffer
    }

    func render(_ frame: Frame, adjustments: PictureAdjustments, fullscreen: CGSize, fullDetail: Bool) -> Frame {
        autoreleasepool {
            guard let output = process(frame.sample, adjustments: adjustments, fullscreen: fullscreen,
                                       fullDetail: fullDetail) else { return frame }
            return Frame(sample: output)
        }
    }
    private let profile = CGColorSpace(name: CGColorSpace.displayP3)!
    private lazy var context = MTLCreateSystemDefaultDevice().map {
        CIContext(mtlDevice: $0, options: [.cacheIntermediates: false, .workingColorSpace: profile])
    }
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    private func process(_ input: CMSampleBuffer, adjustments: PictureAdjustments, fullscreen: CGSize,
                         fullDetail: Bool) -> CMSampleBuffer? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(input),
              let context else { return nil }
        let source = CIImage(cvPixelBuffer: pixelBuffer)
        var image = source
        // Use physical pixels, not AppKit points. Bound the intermediate for
        // very wide Fill crops; AVFoundation handles any remaining scaling.
        let target = CGSize(width: fullscreen.width.rounded(), height: fullscreen.height.rounded())
        if fullDetail, target.width > source.extent.width || target.height > source.extent.height,
           target.width > 0, target.height > 0, max(target.width, target.height) <= 6144,
           target.width * target.height <= 18_000_000 {
            let scale = target.height / source.extent.height
            image = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale, kCIInputAspectRatioKey: target.width / source.extent.width / scale
            ]).cropped(to: CGRect(origin: .zero, size: target))
        }
        guard let output = buffer(size: image.extent.size) else { return nil }
        let bounds = image.extent
        if fullDetail {
            image = image.clampedToExtent()
                .applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: adjustments == .neutral ? 0.16 : 0.35])
                .cropped(to: bounds)
        }
        // Even a small global contrast boost clips near-white interface fills.
        if adjustments.saturation != 1 || adjustments.contrast != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: adjustments.saturation,
                kCIInputContrastKey: adjustments.contrast
            ])
        }
        if adjustments.gamma != 1 {
            image = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": adjustments.gamma])
        }
        context.render(image, to: output, bounds: bounds, colorSpace: profile)
        CVBufferSetAttachment(output, kCVImageBufferCGColorSpaceKey, profile, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        return Self.sample(output, time: CMSampleBufferGetPresentationTimeStamp(input),
                           duration: CMSampleBufferGetDuration(input))
    }

    private func buffer(size: CGSize) -> CVPixelBuffer? {
        if size != poolSize || pool == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferWidthKey: Int(size.width), kCVPixelBufferHeightKey: Int(size.height),
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == noErr else { return nil }
            poolSize = size
        }
        guard let pool else { return nil }
        var output: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 4] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &output) == noErr else { return nil }
        return output
    }

    static func sample(_ image: CVImageBuffer, time: CMTime, duration: CMTime) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var output: CMSampleBuffer?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                            formatDescriptionOut: &format) == noErr, let format,
              CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: format,
                                                        sampleTiming: &timing, sampleBufferOut: &output) == noErr,
              let sample = output else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
