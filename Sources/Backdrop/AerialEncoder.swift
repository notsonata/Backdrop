import AVFoundation
import VideoToolbox

/// Converts a video to what Apple's aerial player expects: silent HEVC Main 10 with temporal layers.
/// The layers let the player slow down smoothly when you unlock.
enum AerialEncoder {
    /// Short clips are repeated up to this length, in case the lock screen holds the last frame.
    static let minimumSeconds = 120.0
    static let maximumFPS = 60.0

    static func passes(forDuration seconds: Double) -> Int {
        max(1, Int((minimumSeconds / max(seconds, 0.1)).rounded(.up)))
    }

    static func outputSize(for size: CGSize) -> (width: Int, height: Int) {
        let scale = min(1, 3840 / max(size.width, size.height))
        func even(_ value: CGFloat) -> Int { max(2, Int((value * scale / 2).rounded()) * 2) }
        return (even(size.width), even(size.height))
    }

    /// Use enough pixels to fill the panel without upscaling or changing the video's aspect ratio.
    static func desktopSize(for natural: CGSize, transform: CGAffineTransform = .identity,
                            display: CGSize) -> (width: Int, height: Int) {
        let oriented = CGRect(origin: .zero, size: natural).applying(transform).size
        guard natural.width >= 2, natural.height >= 2, natural.width.isFinite, natural.height.isFinite,
              oriented.width > 0, oriented.height > 0, display.width > 0, display.height > 0
        else { return (0, 0) }
        let scale = min(1, max(display.width / oriented.width, display.height / oriented.height))
        func even(_ value: CGFloat) -> Int {
            max(2, min(Int(value / 2) * 2, Int((value * scale / 2).rounded(.up)) * 2))
        }
        return (even(natural.width), even(natural.height))
    }

    static func encode(_ source: URL, to destination: URL, staging: URL, desktopDisplay: CGSize? = nil,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure("The file has no video track.")
        }
        let (natural, transform, nominal, range) = try await track.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange)
        let desktop = desktopDisplay != nil
        let size = desktopDisplay.map { desktopSize(for: natural, transform: transform, display: $0) }
            ?? outputSize(for: natural)
        guard size.width > 0, size.height > 0 else { throw Failure("The video has invalid dimensions.") }
        let sourceFPS = nominal.isFinite && nominal > 0 ? Double(nominal) : 30
        let fps = desktop ? sourceFPS : min(maximumFPS, sourceFPS)

        var color: [CFString: Any] = [:]
        var tenBit = !desktop
        var adjustedTransform = transform
        if desktop {
            let formats = try await track.load(.formatDescriptions)
            if let format = formats.first {
                let codec = CMFormatDescriptionGetMediaSubType(format)
                let atoms = CMFormatDescriptionGetExtension(
                    format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
                guard codec != kCMVideoCodecType_DolbyVisionHEVC,
                      atoms?["dvcC"] == nil, atoms?["dvvC"] == nil else {
                    throw Failure("Playing the original to preserve Dolby Vision metadata.")
                }
                color[kVTCompressionPropertyKey_ColorPrimaries] = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries)
                color[kVTCompressionPropertyKey_TransferFunction] = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction)
                color[kVTCompressionPropertyKey_YCbCrMatrix] = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix)
                // Keep wide-gamut/HDR and higher-bit-depth HEVC and ProRes paths in Main 10.
                tenBit = (color[kVTCompressionPropertyKey_ColorPrimaries] as? String).map {
                    $0 != (kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
                } ?? false
                let bits = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int
                tenBit = tenBit || (bits ?? (codec == kCMVideoCodecType_H264 ? 8 : 10)) > 8
            }
            let scale = min(CGFloat(size.width) / natural.width, CGFloat(size.height) / natural.height)
            adjustedTransform.tx *= scale
            adjustedTransform.ty *= scale
        } else {
            color = [
                kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
                kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
                kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            ]
        }

        // Encode elsewhere on the same disk, then move in, so a failure never leaves half a file.
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let partial = staging.appending(path: "\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: partial) }

        let worker = Task.detached(priority: desktop ? .utility : .userInitiated) {
            try run(asset: asset, track: track, range: range, transform: adjustedTransform,
                    size: size, fps: fps, desktop: desktop, tenBit: tenBit, color: color,
                    output: partial, progress: progress)
        }
        try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        guard rename(partial.path, destination.path) == 0 else {
            throw Failure("Couldn’t save the converted video (\(String(cString: strerror(errno)))).")
        }
    }

    private static func run(asset: AVAsset, track: AVAssetTrack, range: CMTimeRange,
                            transform: CGAffineTransform, size: (width: Int, height: Int), fps: Double,
                            desktop: Bool, tenBit: Bool, color: [CFString: Any],
                            output: URL, progress: (Double) -> Void) throws {
        var created: VTCompressionSession?
        try check(VTCompressionSessionCreate(
            allocator: nil, width: Int32(size.width), height: Int32(size.height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: desktop ? [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary : nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &created), "create the encoder")
        guard let session = created else { throw Failure("No HEVC encoder is available.") }
        defer { VTCompressionSessionInvalidate(session) }

        var settings: [CFString: Any] = color
        settings[kVTCompressionPropertyKey_ProfileLevel] = tenBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel
        settings[kVTCompressionPropertyKey_RealTime] = false
        settings[kVTCompressionPropertyKey_AllowFrameReordering] = !desktop
        settings[kVTCompressionPropertyKey_ExpectedFrameRate] = fps
        settings[kVTCompressionPropertyKey_AverageBitRate] = Int(Double(size.width * size.height) * fps * (desktop ? 0.14 : 0.05))
        settings[kVTCompressionPropertyKey_MaxKeyFrameInterval] = Int(fps * 2)
        if desktop {
            // Limit reference surfaces when the hardware encoder supports it.
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ReferenceBufferCount, value: 1 as CFNumber)
        } else {
            settings[kVTCompressionPropertyKey_BaseLayerFrameRate] = fps / 2
        }
        for (key, value) in settings {
            try check(VTSessionSetProperty(session, key: key, value: value as CFTypeRef), "set \(key)")
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        let sink = Sink(writer: writer, transform: transform)

        let loops = desktop ? 1 : passes(forDuration: range.duration.seconds)
        let minimumGap = 1 / (maximumFPS * 1.02)
        for pass in 0..<loops {
            let reader = try AVAssetReader(asset: asset)
            let frames = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: tenBit
                    ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: size.width,
                kCVPixelBufferHeightKey as String: size.height,
            ])
            frames.alwaysCopiesSampleData = false
            reader.add(frames)
            guard reader.startReading() else { throw reader.error ?? Failure("Couldn’t read the video.") }
            let offset = CMTimeMultiply(range.duration, multiplier: Int32(pass))
            var last = -Double.infinity

            while let sample = frames.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
                let local = CMTimeSubtract(sample.presentationTimeStamp, range.start)
                guard local.seconds >= 0, desktop || local.seconds - last >= minimumGap else { continue }
                last = local.seconds
                try check(VTCompressionSessionEncodeFrame(
                    session, imageBuffer: pixels, presentationTimeStamp: CMTimeAdd(offset, local),
                    duration: desktop ? sample.duration : .invalid, frameProperties: nil, infoFlagsOut: nil
                ) { status, _, encoded in sink.append(status, encoded) }, "encode a frame")
                if let error = sink.error { throw error }
                progress((Double(pass) + local.seconds / range.duration.seconds) / Double(loops))
            }
            guard reader.status == .completed else {
                throw reader.error ?? Failure("The video stopped decoding partway through.")
            }
        }
        try check(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid), "finish encoding")
        try sink.finish(at: CMTimeMultiply(range.duration, multiplier: Int32(loops)))
        progress(1)
    }

    private static func check(_ status: OSStatus, _ action: String) throws {
        if status != noErr { throw Failure("Couldn’t \(action) (error \(status)).") }
    }

    /// Receives encoded frames, in decode order, on VideoToolbox's thread.
    private final class Sink: @unchecked Sendable {
        private let writer: AVAssetWriter
        private let transform: CGAffineTransform
        private var input: AVAssetWriterInput?
        private let lock = NSLock()
        private var failure: Error?

        init(writer: AVAssetWriter, transform: CGAffineTransform) {
            self.writer = writer
            self.transform = transform
        }

        var error: Error? { lock.withLock { failure } }

        func append(_ status: OSStatus, _ sample: CMSampleBuffer?) {
            lock.withLock {
                guard failure == nil else { return }
                guard status == noErr, let sample else {
                    failure = Failure("The encoder dropped a frame (error \(status)).")
                    return
                }
                if input == nil {
                    let new = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                                 sourceFormatHint: sample.formatDescription)
                    new.expectsMediaDataInRealTime = false
                    new.transform = transform
                    writer.add(new)
                    guard writer.startWriting() else { failure = writer.error; return }
                    writer.startSession(atSourceTime: .zero)
                    input = new
                }
                while !input!.isReadyForMoreMediaData {
                    guard writer.status == .writing else { break }
                    usleep(2000)
                }
                if !input!.append(sample) { failure = writer.error ?? Failure("Couldn’t write a frame.") }
            }
        }

        func finish(at end: CMTime) throws {
            if let error { throw error }
            guard let input else { throw Failure("The video has no frames.") }
            input.markAsFinished()
            writer.endSession(atSourceTime: end)
            let done = DispatchSemaphore(value: 0)
            writer.finishWriting { done.signal() }
            done.wait()
            if writer.status != .completed { throw writer.error ?? Failure("Couldn’t finish the video.") }
        }
    }
}
