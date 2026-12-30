import AVFoundation
import AppKit
import XCTest
@testable import SnapClean

extension RecordingTests {
    func testStudioPointerPrivacyAndCoordinates() {
        let display = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let region = CGRect(x: -800, y: 100, width: 400, height: 200)
        var recorder = PointerRecorder(target: .display(frame: display, region: region))
        recorder.append(at: 0, location: .zero, down: false)
        recorder.append(at: 0.2, location: CGPoint(x: 100, y: 200), down: true)
        recorder.append(at: 0.3, location: CGPoint(x: -600, y: 200), down: false)
        recorder.append(at: 0.4, location: CGPoint(x: -600, y: 200), down: true)
        recorder.pause()
        recorder.append(at: 0.5, location: CGPoint(x: -500, y: 200), down: true)
        recorder.controls = CGRect(x: -600, y: 150, width: 150, height: 100)
        recorder.append(at: 0.6, location: CGPoint(x: -500, y: 200), down: false)
        recorder.append(at: 0.7, location: CGPoint(x: -500, y: 200), down: true)
        XCTAssertNil(recorder.samples.last?.point)
        XCTAssertEqual(recorder.samples.count, 5)
        XCTAssertNil(recorder.samples.first?.point)
        XCTAssertEqual(recorder.samples.filter(\.click).map(\.point), [CGPoint(x: 0.5, y: 0.5)])
    }

    func testCursorSmoothingAndClickVisibility() throws {
        let samples = [
            PointerSample(time: 0, point: CGPoint(x: 0.2, y: 0.2), click: false),
            PointerSample(time: 1, point: CGPoint(x: 0.8, y: 0.8), click: true),
            PointerSample(time: 1.4, point: nil, click: false)
        ]
        var style = StudioStyle()
        let motion = StudioMotion(style: style, clips: [0..<2], samples: samples)
        let p = try XCTUnwrap(motion.frame(at: 1).cursor)
        XCTAssertGreaterThan(p.x, 0.2)
        XCTAssertLessThan(p.x, 0.8)
        XCTAssertNil(motion.frame(at: 1.5).cursor)
        style.smoothing = false
        style.ripples = false
        style.zoom = 1
        let exact = StudioMotion(style: style, clips: [0..<2], samples: samples).frame(at: 1)
        XCTAssertNil(exact.ripple)
        XCTAssertEqual(exact.cursor, samples[1].point)
        XCTAssertEqual(exact.crop.width, 1)
    }

    func testStudioZoomAndTrimMapping() throws {
        let samples = [
            PointerSample(time: 0, point: .zero, click: false),
            PointerSample(time: 1, point: CGPoint(x: 0.1, y: 0.1), click: true),
            PointerSample(time: 4, point: CGPoint(x: 0.9, y: 0.8), click: true)
        ]
        let clips = [0..<0.5, 3..<6]
        var style = StudioStyle()
        let motion = StudioMotion(style: style, clips: clips, samples: samples)
        XCTAssertEqual(motion.markers.map(\.edited), [1.5])
        XCTAssertEqual(motion.frame(at: 0.45).crop.width, 1)
        let frame = motion.frame(at: 1.6)
        XCTAssertEqual(frame.crop.width, 1 / style.zoom, accuracy: 0.001)
        XCTAssertEqual(frame.crop.maxX, 1, accuracy: 0.001)
        XCTAssertNotNil(frame.ripple)
        XCTAssertNil(motion.frame(at: 2.1).ripple)
        let mapped = try XCTUnwrap(frame.sourceRect(CGRect(x: 0, y: 0, width: 1, height: 1)))
        XCTAssertEqual(mapped.width, frame.crop.width, accuracy: 0.001)
        XCTAssertEqual(mapped.minY, frame.crop.minY, accuracy: 0.001)
        XCTAssertNil(frame.sourceRect(CGRect(x: 0, y: 0, width: 0.01, height: 0.01)))
        style.disabledClicks = [4]
        XCTAssertEqual(StudioMotion(style: style, clips: clips, samples: samples).frame(at: 1.6).crop.width, 1)
    }

    @MainActor
    func testStudioPackageReopenAndRender() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Demo.snaprec")
        let frameRect = CGRect(x: 0, y: 0, width: 320, height: 240)
        let writer = try RecordingWriter(size: frameRect.size, audio: .init(), destination: url,
                                         studioTarget: .display(frame: frameRect, region: nil))
        try writer.append(frame(at: .zero, fill: 255), from: .video)
        let result: URL = try await withCheckedThrowingContinuation { continuation in
            writer.finish(at: CMTime(value: 3, timescale: 1)) { continuation.resume(with: $0) }
        }
        XCTAssertEqual(result, url)
        let original = try Data(contentsOf: StudioProject.movie(url))
        let samples = [PointerSample(time: 0, point: CGPoint(x: 0.25, y: 0.4), click: false),
                       PointerSample(time: 1, point: CGPoint(x: 0.5, y: 0.5), click: true)]
        try JSONEncoder().encode(samples).write(to: url.appendingPathComponent("Pointer.json"))
        let editor = VideoEditor(url: url)
        await editor.load()
        XCTAssertNil(editor.error)
        var style = try XCTUnwrap(editor.timeline.studio)
        style.background = .solid
        style.firstColor = 0xFF0000
        style.padding = 0.15
        editor.apply(.style(style))
        func waitForEdit() async throws {
            for _ in 0..<100 where editor.busy != nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNil(editor.error)
            XCTAssertNil(editor.busy)
        }
        try await waitForEdit()
        editor.selection = 0.5..<2.5
        editor.apply(.trim)
        try await waitForEdit()
        editor.close()
        let reopened = VideoEditor(url: url)
        await reopened.load()
        defer { reopened.close() }
        XCTAssertEqual(reopened.timeline.studio, style)
        XCTAssertEqual(reopened.duration, 2, accuracy: 0.01)
        let render = try XCTUnwrap(reopened.render)
        XCTAssertEqual(render.motion?.markers.map(\.edited), [0.5])
        let output = folder.appendingPathComponent("Export.mp4")
        try await render.export(.delivery(ShareProfile(preset: .custom, width: 320, height: 240, mbps: 4)), to: output)
        let movie = AVURLAsset(url: output)
        let generator = AVAssetImageGenerator(asset: movie)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: VideoRender.time(0.6)).image
        let bitmap = NSBitmapImageRep(cgImage: image)
        let corner = try XCTUnwrap(bitmap.colorAt(x: 3, y: 3)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(corner.redComponent, 0.8)
        XCTAssertLessThan(corner.greenComponent, 0.2)
        let middle = try XCTUnwrap(bitmap.colorAt(x: 100, y: 100)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(middle.greenComponent, 0.85)
        let video = try await movie.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(video.first)
        let fps = try await track.load(.nominalFrameRate)
        XCTAssertGreaterThan(fps, 25)
        XCTAssertEqual(try Data(contentsOf: StudioProject.movie(url)), original)
        let gif = folder.appendingPathComponent("Studio.gif")
        try await render.export(.gif(fps: 5, edge: 160), to: gif)
        let images = try XCTUnwrap(CGImageSourceCreateWithURL(gif as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(images), 10)
        let photo = folder.appendingPathComponent("background.png")
        let context = CIContext()
        let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 50, height: 90))
        try context.writePNGRepresentation(of: green, to: photo, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        style.photoID = try await StudioBackdrop.store(photo, in: url)
        try FileManager.default.removeItem(at: photo)
        style.background = .photo
        var timeline = reopened.timeline
        timeline.studio = style
        let custom = try await VideoRender.build(source: reopened.source, timeline: timeline, samples: samples)
        let customFrame = try await custom.frame(at: 0.3)
        let customCorner = NSBitmapImageRep(cgImage: customFrame).colorAt(x: 3, y: 3)?.usingColorSpace(.sRGB)
        XCTAssertGreaterThan(try XCTUnwrap(customCorner).greenComponent, 0.8)
        let history = HistoryState(historyManager: ScreenshotHistoryManager(saveDirectory: folder, storeDirectory: folder.appendingPathComponent("History")))
        await history.addRecording(url, limit: 2)
        XCTAssertTrue(history.screenshotHistory.first?.isRecording == true)
        XCTAssertTrue(history.screenshotHistory.first?.isStudio == true)
    }
}

extension RecordingTests {
    @MainActor
    func testLiveStudioWindowWhenAuthorized() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Requires existing screen recording permission.")
        let window = NSWindow(contentRect: CGRect(x: 20, y: 20, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .systemIndigo
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(350))
        let url = URL.temporaryDirectory.appendingPathComponent("\(UUID()).snaprec")
        defer { try? FileManager.default.removeItem(at: url) }
        let service = ScreenRecordingService { error in XCTFail(error.localizedDescription) }
        try await service.start(target: .window(CGWindowID(window.windowNumber)), audio: .init(), destination: url)
        try await Task.sleep(for: .milliseconds(700))
        service.setPaused(true, at: RecordingClock.now)
        try await Task.sleep(for: .milliseconds(550))
        service.setPaused(false, at: RecordingClock.now)
        window.backgroundColor = .systemOrange
        try await Task.sleep(for: .milliseconds(600))
        let result = try await service.stop()
        let editor = VideoEditor(url: result)
        defer { editor.close() }
        await editor.load()
        XCTAssertNil(editor.error)
        let motion = try XCTUnwrap(editor.render?.motion)
        XCTAssertFalse(motion.samples.isEmpty)
        XCTAssertEqual(editor.duration, 1.3, accuracy: 0.4)
        XCTAssertTrue(motion.samples.allSatisfy { $0.time <= editor.duration + 0.05 })
        await editor.loadFrames()
        XCTAssertEqual(editor.frames.count, 12)
    }
}
