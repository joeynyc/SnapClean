import AVFoundation
import AppKit
import XCTest
@testable import SnapClean

extension RecordingTests {
    func testRepeatedTimelineEditsRemapMasks() {
        var edit = VideoTimeline(duration: 12)
        edit.masks = [
            VideoMask(style: .blur, rect: .zero, interval: 2..<10),
            VideoMask(style: .pixelate, rect: .zero, interval: 4..<5)
        ]
        edit.cut(3..<6)
        XCTAssertEqual(edit.clips, [0..<3, 6..<12])
        XCTAssertEqual(edit.masks.map(\.interval), [2..<7])
        edit.keep(1..<8)
        XCTAssertEqual(edit.clips, [1..<3, 6..<11])
        XCTAssertEqual(edit.masks.map(\.interval), [1..<6])
        edit.cut(1..<3)
        XCTAssertEqual(edit.clips, [1..<2, 7..<11])
        XCTAssertEqual(edit.masks.map(\.interval), [1..<4])
        edit.cut(0..<5)
        XCTAssertEqual(edit.duration, 5)
    }

    func testVideoEffectsRespectBoundsAndTime() throws {
        let context = CIContext()
        let extent = CGRect(x: 0, y: 0, width: 160, height: 120)
        let source = try XCTUnwrap(CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputWidth": 4, "inputSharpness": 1, "inputCenter": CIVector(x: 0, y: 0)
        ])?.outputImage?.cropped(to: extent))
        func samples(_ image: CIImage, x: CGFloat, y: CGFloat) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 16 * 16 * 4)
            context.render(image, toBitmap: &bytes, rowBytes: 16 * 4,
                           bounds: CGRect(x: x, y: y, width: 16, height: 16),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            return bytes
        }
        for style in VideoMask.Style.allCases {
            let mask = VideoMask(style: style, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), interval: 1..<2)
            let active = VideoRender.apply([mask], at: 1, to: source)
            let after = VideoRender.apply([mask], at: 2, to: source)
            XCTAssertNotEqual(samples(active, x: 10, y: 80), samples(source, x: 10, y: 80))
            XCTAssertEqual(samples(active, x: 10, y: 10), samples(source, x: 10, y: 10))
            XCTAssertEqual(samples(after, x: 10, y: 80), samples(source, x: 10, y: 80))
        }
    }

    func testEditedMovieFrameAndGIF() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mp4")
        let mp4 = folder.appendingPathComponent("edit.mp4")
        let gif = folder.appendingPathComponent("edit.gif")
        let writer = try RecordingWriter(size: CGSize(width: 320, height: 240), audio: .init(system: true), destination: source)
        for i: Int64 in 0..<30 {
            let time = CMTime(value: i + 100, timescale: 10)
            try writer.append(frame(at: time, fill: (10..<20).contains(i) ? 0 : 255), from: .video)
            try writer.append(sound(at: time), from: .system)
            try await Task.sleep(for: .milliseconds(8))
        }
        let original: URL = try await withCheckedThrowingContinuation { continuation in
            writer.finish(at: CMTime(value: 13, timescale: 1)) { continuation.resume(with: $0) }
        }
        let data = try Data(contentsOf: original)
        var timeline = VideoTimeline(duration: 3)
        timeline.cut(1..<2)
        timeline.keep(0.25..<1.75)
        timeline.masks = [VideoMask(style: .cover, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), interval: 0..<0.7)]
        let render = try await VideoRender.build(source: AVURLAsset(url: original), timeline: timeline)
        func brightness(_ image: CGImage, top: Bool) throws -> CGFloat {
            let bitmap = NSBitmapImageRep(cgImage: image)
            let color = try XCTUnwrap(bitmap.colorAt(x: image.width / 4, y: top ? image.height / 4 : 3 * image.height / 4))
            return try XCTUnwrap(color.usingColorSpace(.sRGB)).redComponent
        }
        let still = try await render.frame(at: 0.3)
        XCTAssertLessThan(try brightness(still, top: true), 0.1)
        XCTAssertGreaterThan(try brightness(still, top: false), 0.9)
        try await render.export(.delivery(ShareProfile(preset: .custom, width: 320, height: 240, mbps: 4)), to: mp4)
        let movie = AVURLAsset(url: mp4)
        let duration = try await movie.load(.duration)
        XCTAssertEqual(duration.seconds, 1.5, accuracy: 0.08)
        let audio = try await movie.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(audio.first)
        let range = try await track.load(.timeRange)
        XCTAssertEqual(range.duration.seconds, 1.5, accuracy: 0.1)
        let generator = AVAssetImageGenerator(asset: movie)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let first = try await generator.image(at: VideoRender.time(0.3)).image
        let second = try await generator.image(at: VideoRender.time(1.2)).image
        XCTAssertLessThan(try brightness(first, top: true), 0.1)
        XCTAssertGreaterThan(try brightness(second, top: true), 0.9)
        try await render.export(.gif(fps: 10, edge: 160), to: gif)
        let images = try XCTUnwrap(CGImageSourceCreateWithURL(gif as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(images), 15)
        let covered = try XCTUnwrap(CGImageSourceCreateImageAtIndex(images, 2, nil))
        XCTAssertEqual(covered.width, 160)
        XCTAssertLessThan(try brightness(covered, top: true), 0.1)
        XCTAssertEqual(data, try Data(contentsOf: original))
    }
}

extension RecordingTests {
    @MainActor
    func testStaticClipEditorPlaybackAndUndo() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(size: CGSize(width: 320, height: 240), audio: .init(), destination: url)
        try writer.append(frame(at: .zero, fill: 255), from: .video)
        let _: URL = try await withCheckedThrowingContinuation { continuation in
            writer.finish(at: CMTime(value: 2, timescale: 1)) { continuation.resume(with: $0) }
        }
        let editor = VideoEditor(url: url)
        await editor.load()
        defer { editor.close() }
        XCTAssertNil(editor.error)
        await editor.loadFrames()
        XCTAssertEqual(editor.frames.count, 12)
        func waitForEdit() async throws {
            for _ in 0..<100 where editor.busy != nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNil(editor.busy)
            XCTAssertNil(editor.error)
        }
        editor.selection = 0.25..<1.25
        editor.apply(.trim)
        try await waitForEdit()
        XCTAssertEqual(editor.duration, 1, accuracy: 0.01)
        editor.apply(.undo)
        try await waitForEdit()
        XCTAssertEqual(editor.duration, 2, accuracy: 0.01)
        editor.apply(.redo)
        try await waitForEdit()
        XCTAssertEqual(editor.duration, 1, accuracy: 0.01)
        let rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        editor.apply(.add(VideoMask(style: .cover, rect: rect, interval: 0.2..<0.7)))
        try await waitForEdit()
        let render = try XCTUnwrap(editor.render)
        let covered = try await render.frame(at: 0.4)
        let color = NSBitmapImageRep(cgImage: covered).colorAt(x: 20, y: 20)?.usingColorSpace(.sRGB)
        XCTAssertLessThan(try XCTUnwrap(color).redComponent, 0.1)
        editor.seek(0)
        editor.togglePlayback()
        for _ in 0..<100 where editor.position == 0 {
            try await Task.sleep(for: .milliseconds(30))
        }
        editor.pause()
        XCTAssertGreaterThan(editor.position, 0)
    }
}
