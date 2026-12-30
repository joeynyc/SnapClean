import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// A snapshot shared by preview, frame extraction, the filmstrip and both exporters.
struct VideoRender {
    let asset: AVComposition
    let untouchedSource: URL?
    let effects: AVVideoComposition?
    let motion: StudioMotion?
    let duration: Double

    static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 60000)
    }

    static func build(source: AVAsset, timeline: VideoTimeline, samples: [PointerSample] = []) async throws -> VideoRender {
        let movie = AVMutableComposition()
        var cursor = CMTime.zero
        for clip in timeline.clips {
            let range = CMTimeRange(start: time(clip.lowerBound), end: time(clip.upperBound))
            try await movie.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
        }
        let masks = timeline.masks
        var effects: AVVideoComposition?
        let motion = timeline.studio.map { StudioMotion(style: $0, clips: timeline.clips, samples: samples) }
        let photo: CIImage?
        if let style = timeline.studio, style.background == .photo,
           let folder = (source as? AVURLAsset)?.url.deletingLastPathComponent(), let id = style.photoID {
            photo = try StudioBackdrop.load(id, from: folder)
        } else { photo = nil }
        let studio = motion.map { StudioCompositor(motion: $0, photo: photo) }
        if !masks.isEmpty || studio != nil {
            let composition = try await AVMutableVideoComposition.videoComposition(with: movie, applyingCIFiltersWithHandler: { request in
                let image = apply(masks, at: request.compositionTime.seconds, to: request.sourceImage)
                request.finish(with: studio?.render(image, at: request.compositionTime.seconds) ?? image, context: nil)
            })
            // ScreenCaptureKit can leave long gaps on a static desktop. Zooms,
            // pointer motion and mask boundaries must advance independently.
            composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
            composition.frameDuration = CMTime(value: 1, timescale: 30)
            effects = composition
        }
        var original: URL?
        if effects == nil, timeline.clips.count == 1, timeline.clips.first?.lowerBound == 0,
           let source = source as? AVURLAsset, source.url.pathExtension.lowercased() == "mp4",
           try await source.load(.duration).seconds == timeline.duration {
            original = source.url
        }
        return VideoRender(asset: movie, untouchedSource: original, effects: effects, motion: motion, duration: cursor.seconds)
    }

    static func apply(_ masks: [VideoMask], at seconds: Double, to input: CIImage) -> CIImage {
        var image = input
        for mask in masks where mask.interval.contains(seconds) {
            guard let rect = CaptureGeometry.imagePixelRect(forTopLeftPointRect: mask.rect,
                imagePointSize: CGSize(width: 1, height: 1), imagePixelSize: input.extent.size) else { continue }
            let area = rect.offsetBy(dx: input.extent.minX, dy: input.extent.minY)
            let region = image.cropped(to: area).clampedToExtent()
            let replacement: CIImage
            let scale = max(12, input.extent.width / 80)
            switch mask.style {
            case .blur:
                replacement = region.applyingGaussianBlur(sigma: scale)
            case .pixelate:
                replacement = region.applyingFilter("CIPixellate", parameters: [
                    kCIInputScaleKey: scale, kCIInputCenterKey: CIVector(x: area.midX, y: area.midY)
                ])
            case .cover:
                replacement = CIImage(color: .black)
            }
            image = replacement.cropped(to: area).composited(over: image)
        }
        return image
    }

    func generator(maxEdge: Int = 0) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = effects
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        if maxEdge > 0 { generator.maximumSize = CGSize(width: maxEdge, height: maxEdge) }
        return generator
    }

    func frame(at seconds: Double) async throws -> CGImage {
        let time = min(max(0, seconds), max(0, duration - 1.0 / 600))
        return try await generator().image(at: Self.time(time)).image
    }

    enum Format {
        case delivery(ShareProfile)
        case gif(fps: Int, edge: Int)
    }

    func export(_ format: Format, to url: URL,
                progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws {
        try Task.checkCancellation()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
        defer { try? FileManager.default.removeItem(at: staging) }
        switch format {
        case .delivery(let profile):
            if profile.preset == .original, !profile.clarity, let untouchedSource {
                try FileManager.default.copyItem(at: untouchedSource, to: staging)
            } else {
                try await VideoEncoder.encode(asset: asset, effects: effects, profile: profile, to: staging, progress: progress)
            }
        case .gif(let fps, let edge):
            try await writeGIF(to: staging, fps: fps, edge: edge, progress: progress)
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: staging, to: url)
    }

    private func writeGIF(to url: URL, fps: Int, edge: Int,
                          progress: @Sendable (Int, Int) -> Void) async throws {
        let count = max(1, Int(ceil(duration * Double(fps))))
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw RecordingIssue.message("Couldn’t create a GIF.")
        }
        CGImageDestinationSetProperties(output, [kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFLoopCount: 0
        ]] as CFDictionary)
        let generator = generator(maxEdge: edge)
        let delay = 1.0 / Double(fps)
        for index in 0..<count {
            try Task.checkCancellation()
            let frame = try await generator.image(at: Self.time(Double(index) * delay)).image
            CGImageDestinationAddImage(output, frame, [kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay
            ]] as CFDictionary)
            if (index + 1).isMultiple(of: fps) || index + 1 == count { progress(index + 1, count) }
        }
        guard CGImageDestinationFinalize(output) else { throw RecordingIssue.message("GIF export failed.") }
    }
}
