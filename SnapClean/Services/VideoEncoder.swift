import AVFoundation
import CoreImage

/// Reads a composition in presentation order and writes the final delivery file once.
/// During capture finalization, pass through the compressed video and mix only the audio.
enum VideoEncoder {
    static func fitted(_ input: CIImage, profile: ShareProfile) -> CIImage {
        let canvas = CGRect(origin: .zero, size: profile.size)
        let scale = min(canvas.width / input.extent.width, canvas.height / input.extent.height)
        var image = input
        if abs(scale - 1) > 0.000001 {
            image = image.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1
            ])
        }
        if profile.clarity {
            image = image.clampedToExtent().applyingFilter("CISharpenLuminance",
                parameters: [kCIInputSharpnessKey: 0.32]).cropped(to: image.extent)
        }
        let centered = image.transformed(by: CGAffineTransform(
            translationX: canvas.midX - image.extent.midX, y: canvas.midY - image.extent.midY))
        return centered.composited(over: CIImage(color: .black)).cropped(to: canvas)
    }

    static func encode(asset: AVAsset, effects: AVVideoComposition? = nil, profile: ShareProfile? = nil,
                       to output: URL, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws {
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, duration.seconds > 0 else {
            throw RecordingIssue.message("The recording has no usable duration.")
        }
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw RecordingIssue.message("No video track to export.")
        }
        if let message = profile?.issue(duration: duration.seconds) { throw RecordingIssue.message(message) }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoOutput: AVAssetReaderOutput
        let videoInput: AVAssetWriterInput
        var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        let context = CIContext(options: [.cacheIntermediates: false])
        let colorSpace = CGColorSpace(name: CGColorSpace.itur_709)!
        if let profile {
            let composition: AVMutableVideoComposition
            if let copy = effects?.mutableCopy() as? AVMutableVideoComposition {
                composition = copy
            } else {
                composition = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: {
                    $0.finish(with: $0.sourceImage, context: nil)
                })
            }
            composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
            composition.frameDuration = CMTime(value: 1, timescale: Int32(profile.fps))
            let frames = AVAssetReaderVideoCompositionOutput(videoTracks: [video],
                videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            frames.videoComposition = composition
            videoOutput = frames
            let settings = profile.codec.settings(size: profile.size, fps: profile.fps, mbps: profile.mbps)
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
                throw RecordingIssue.message("This Mac cannot encode the requested size and codec.")
            }
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: profile.width,
                kCVPixelBufferHeightKey as String: profile.height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ])
        } else {
            videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
            let format = try await video.load(.formatDescriptions).first
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
            videoInput.transform = try await video.load(.preferredTransform)
        }
        reader.add(videoOutput)
        writer.add(videoInput)

        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var audioInput: AVAssetWriterInput?
        var audioOutput: AVAssetReaderAudioMixOutput?
        if !tracks.isEmpty {
            let audio = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2
            ])
            if tracks.count > 1 {
                let mix = AVMutableAudioMix()
                mix.inputParameters = tracks.map {
                    let parameters = AVMutableAudioMixInputParameters(track: $0)
                    parameters.setVolume(0.7, at: .zero)
                    return parameters
                }
                audio.audioMix = mix
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 48000, AVEncoderBitRateKey: 192000
            ])
            reader.add(audio)
            writer.add(input)
            audioInput = input
            audioOutput = audio
        }

        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        guard writer.startWriting(), reader.startReading() else {
            throw writer.error ?? reader.error ?? RecordingIssue.message("Couldn’t start export.")
        }
        writer.startSession(atSourceTime: .zero)
        var videoDone = false
        var audioDone = audioInput == nil
        var percent = -1
        while !videoDone || !audioDone {
            try Task.checkCancellation()
            guard writer.status == .writing, reader.status != .failed else {
                throw writer.error ?? reader.error ?? RecordingIssue.message("Media encoding failed.")
            }
            var advanced = false
            if !videoDone, videoInput.isReadyForMoreMediaData {
                advanced = true
                if let sample = videoOutput.copyNextSampleBuffer() {
                    let time = sample.presentationTimeStamp
                    let appended: Bool = try autoreleasepool {
                        guard let profile, let adaptor else { return videoInput.append(sample) }
                        guard let buffer = sample.imageBuffer, let pool = adaptor.pixelBufferPool else {
                            throw RecordingIssue.message("Couldn’t read a video frame.")
                        }
                        var pixel: CVPixelBuffer?
                        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let pixel else {
                            throw RecordingIssue.message("Insufficient memory for this export size.")
                        }
                        let image = fitted(CIImage(cvPixelBuffer: buffer), profile: profile)
                        context.render(image, to: pixel, bounds: image.extent, colorSpace: colorSpace)
                        return adaptor.append(pixel, withPresentationTime: time)
                    }
                    guard appended else { throw writer.error ?? RecordingIssue.message("Couldn’t write video.") }
                    // Compressed passthrough can include timing markers without a numeric PTS.
                    if time.isNumeric {
                        let current = Int(min(100, max(0, time.seconds / duration.seconds * 100)))
                        if current > percent {
                            percent = current
                            progress(current, 100)
                        }
                    }
                } else {
                    videoDone = true
                    videoInput.markAsFinished()
                }
            }
            if !audioDone, let audioInput, let audioOutput, audioInput.isReadyForMoreMediaData {
                advanced = true
                if let sample = audioOutput.copyNextSampleBuffer() {
                    guard audioInput.append(sample) else { throw writer.error ?? RecordingIssue.message("Couldn’t encode audio.") }
                } else {
                    audioDone = true
                    audioInput.markAsFinished()
                }
            }
            // Give the encoders time to drain without blocking a cooperative thread.
            if !advanced { try await Task.sleep(for: .milliseconds(2)) }
        }
        guard reader.status == .completed else { throw reader.error ?? RecordingIssue.message("Incomplete video output.") }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecordingIssue.message("Couldn’t finalize MP4.") }
        if profile?.preset == .x {
            let file = AVURLAsset(url: output)
            let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard let track = try await file.loadTracks(withMediaType: .video).first,
                  try await track.load(.naturalSize) == profile?.size,
                  try await track.load(.nominalFrameRate) <= 40, bytes <= 16_000_000_000,
                  Double(bytes) * 8 / duration.seconds <= 25_000_000 else {
                throw RecordingIssue.message("The encoded file exceeded X’s web upload limits. Try a shorter edit.")
            }
        }
    }
}
