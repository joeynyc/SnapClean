import AVFoundation
import AppKit
import XCTest
@testable import SnapClean

extension RecordingTests {
    func testCaptureQualityRespectsSource() {
        let retina = CGSize(width: 5120, height: 2880)
        XCTAssertEqual(CaptureQuality(resolution: .ultra).output(for: retina), CGSize(width: 3840, height: 2160))
        XCTAssertEqual(CaptureQuality(codec: .hevc).output(for: retina), retina)
        XCTAssertEqual(CaptureQuality(resolution: .high).output(for: retina), CGSize(width: 2560, height: 1440))
        let small = CGSize(width: 1280, height: 720)
        XCTAssertEqual(CaptureQuality(resolution: .ultra).output(for: small), small)
        let portrait = CGSize(width: 2160, height: 3840)
        XCTAssertEqual(CaptureQuality(resolution: .standard).output(for: portrait), CGSize(width: 1080, height: 1920))
    }

    func testPremiumLimits() {
        func x(_ seconds: Double) -> ShareProfile {
            .standard(.x, duration: seconds, source: CGSize(width: 3840, height: 2160), sourceFPS: 60, sourceCodec: .hevc)
        }
        XCTAssertEqual(x(60).mbps, 18)
        XCTAssertEqual(x(60).codec, .h264)
        XCTAssertEqual(x(60).fps, 30)
        XCTAssertEqual(x(7200).height, 1080)
        XCTAssertEqual(x(7201).height, 720)
        XCTAssertLessThan(x(14399).estimatedBytes(seconds: 14399), 16_000_000_000)
        XCTAssertNotNil(x(14400).issue(duration: 14400))
        XCTAssertNotNil(ShareProfile(preset: .custom, width: 1001).issue(duration: 1))
    }

    func testDeliveryExports() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("master.mp4")
        let size = CGSize(width: 320, height: 240)
        let writer = try RecordingWriter(size: size, audio: .init(system: true, microphone: true),
            destination: source, quality: CaptureQuality(fps: 60, codec: .hevc))
        for i: Int64 in 0..<60 {
            let time = CMTime(value: 600 + i, timescale: 60)
            try writer.append(frame(at: time, fill: 255), from: .video)
            if i.isMultiple(of: 6) {
                try writer.append(sound(at: time), from: .system)
                try writer.append(sound(at: time), from: .microphone)
            }
            try await Task.sleep(for: .milliseconds(12))
        }
        let _: URL = try await withCheckedThrowingContinuation { continuation in
            writer.finish(at: CMTime(value: 11, timescale: 1)) { continuation.resume(with: $0) }
        }
        let master = AVURLAsset(url: source)
        let masterTracks = try await master.loadTracks(withMediaType: .video)
        let masterVideo = try XCTUnwrap(masterTracks.first)
        let masterFormats = try await masterVideo.load(.formatDescriptions)
        XCTAssertEqual(masterFormats.first?.mediaSubType, .hevc)
        let actualDuration = try await master.load(.duration).seconds
        let unedited = try await VideoRender.build(source: master, timeline: VideoTimeline(duration: actualDuration))
        let copy = folder.appendingPathComponent("original.mp4")
        let original = ShareProfile.standard(.original, duration: actualDuration, source: size, sourceFPS: 60, sourceCodec: .hevc)
        try await unedited.export(.delivery(original), to: copy)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: source))
        var timeline = VideoTimeline(duration: 1)
        timeline.masks = [VideoMask(style: .cover, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), interval: 0..<1)]
        let render = try await VideoRender.build(source: master, timeline: timeline)
        XCTAssertNil(render.untouchedSource)
        for preset in [ShareProfile.Preset.x, .reels, .custom, .youtube] {
            var profile = ShareProfile.standard(preset, duration: 1, source: size, sourceFPS: 60, sourceCodec: .hevc)
            if preset == .custom {
                profile.width = 640
                profile.height = 480
                profile.codec = .hevc
                profile.fps = 60
            }
            profile.clarity = true
            let file = folder.appendingPathComponent("\(preset.rawValue).mp4")
            try await render.export(.delivery(profile), to: file)
            let result = AVURLAsset(url: file)
            let video = try await result.loadTracks(withMediaType: .video)
            let audio = try await result.loadTracks(withMediaType: .audio)
            let track = try XCTUnwrap(video.first)
            let dimensions = try await track.load(.naturalSize)
            let fps = try await track.load(.nominalFrameRate)
            let formats = try await track.load(.formatDescriptions)
            let duration = try await result.load(.duration)
            XCTAssertEqual(duration.seconds, 1, accuracy: 0.05)
            XCTAssertEqual(dimensions, profile.size)
            XCTAssertEqual(fps, Float(profile.fps), accuracy: 0.1)
            XCTAssertEqual(formats.first?.mediaSubType, profile.codec == .hevc ? .hevc : .h264)
            XCTAssertEqual(audio.count, 1)
            let image = try await AVAssetImageGenerator(asset: result).image(at: .zero).image
            let bitmap = NSBitmapImageRep(cgImage: image)
            let dark = try XCTUnwrap(bitmap.colorAt(x: image.width * 2 / 5, y: image.height * 2 / 5)?.usingColorSpace(.sRGB))
            let bright = try XCTUnwrap(bitmap.colorAt(x: image.width * 3 / 5, y: image.height * 3 / 5)?.usingColorSpace(.sRGB))
            XCTAssertLessThan(dark.redComponent, 0.1)
            XCTAssertGreaterThan(bright.redComponent, 0.9)
        }
    }
}
