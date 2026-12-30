import AVFoundation
import ScreenCaptureKit
import XCTest
@testable import SnapClean

final class RecordingTests: XCTestCase {
    func testOutputDimensions() {
        XCTAssertEqual(RecordingTarget.encodedSize(CGSize(width: 501, height: 301), scale: 1),
                       CGSize(width: 500, height: 300))
        XCTAssertEqual(RecordingTarget.encodedSize(CGSize(width: 3840, height: 2160), scale: 2),
                       CGSize(width: 4096, height: 2304))
    }

    @MainActor
    func testEscapeCancelsCountdownAndRestoresScreenshotMode() async {
        let state = AppState()
        state.recording.phase = .countdown
        state.capture.captureCountdown = 3
        state.recording.countdown = Task { try? await Task.sleep(for: .seconds(3)) }
        let countdown = state.recording.countdown
        state.cancelCapture()
        XCTAssertTrue(countdown?.isCancelled == true)
        XCTAssertEqual(state.recording.phase, .idle)
        XCTAssertEqual(state.capture.captureCountdown, 0)
    }

    func frame(at time: CMTime, fill: Int32 = 0) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &pixel)
        let image = try XCTUnwrap(pixel)
        CVPixelBufferLockBaseAddress(image, [])
        memset(CVPixelBufferGetBaseAddress(image), fill, CVPixelBufferGetDataSize(image))
        CVPixelBufferUnlockBaseAddress(image, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
            formatDescription: try XCTUnwrap(format), sampleTiming: &timing, sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    func sound(at time: CMTime) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        var block: CMBlockBuffer?
        let length = 4800 * MemoryLayout<Float>.size
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: length,
            flags: 0, blockBufferOut: &block)
        let data = try XCTUnwrap(block)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: data, offsetIntoDestination: 0, dataLength: length)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: data,
            formatDescription: format.formatDescription, sampleCount: 4800, presentationTimeStamp: time,
            packetDescriptions: nil, sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    func testMP4Exports() async throws {
        for audio in [RecordingAudio(), RecordingAudio(system: true), RecordingAudio(microphone: true),
                      RecordingAudio(system: true, microphone: true)] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
            defer { try? FileManager.default.removeItem(at: url) }
            let writer = try RecordingWriter(size: CGSize(width: 320, height: 240), audio: audio, destination: url)
            let start = CMTime(value: 100, timescale: 1)
            try writer.append(frame(at: start), from: .video)
            for index in 0..<10 {
                let time = start + CMTime(value: Int64(index), timescale: 10)
                if audio.system { try writer.append(sound(at: time), from: .system) }
                if audio.microphone { try writer.append(sound(at: time), from: .microphone) }
            }
            let result: URL = try await withCheckedThrowingContinuation { continuation in
                writer.finish(at: start + CMTime(value: 1, timescale: 1)) { continuation.resume(with: $0) }
            }
            let asset = AVURLAsset(url: result)
            let video = try await asset.loadTracks(withMediaType: .video)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let duration = try await asset.load(.duration)
            XCTAssertEqual(video.count, 1)
            XCTAssertEqual(tracks.count, audio.system || audio.microphone ? 1 : 0)
            XCTAssertEqual(duration.seconds, 1, accuracy: 0.1)
        }
    }
}

extension RecordingTests {
    /// Only capture our own disposable test window. No desktop or audio access.
    @MainActor
    func testWindowStreamWhenAuthorized() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Requires existing screen recording permission.")
        let window = NSWindow(contentRect: CGRect(x: 20, y: 20, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.close() }
        // Let the window opening animation settle before reading its capture dimensions.
        try await Task.sleep(for: .milliseconds(350))
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let source = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let service = ScreenRecordingService { error in XCTFail(error.localizedDescription) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await service.start(target: .window(CGWindowID(window.windowNumber)), audio: .init(), destination: url)
        try await Task.sleep(for: .seconds(1))
        service.setPaused(true, at: RecordingClock.now)
        window.backgroundColor = .red
        try await Task.sleep(for: .seconds(1))
        service.setPaused(false, at: RecordingClock.now)
        window.backgroundColor = .green
        try await Task.sleep(for: .milliseconds(650))
        let result = try await service.stop()
        let asset = AVURLAsset(url: result)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 1.65, accuracy: 0.45)
        let generator = AVAssetImageGenerator(asset: asset)
        let frame = try await generator.image(at: .zero)
        let expected = RecordingTarget.encodedSize(source.frame.size, scale: CGFloat(filter.pointPixelScale))
        XCTAssertEqual(frame.image.width, Int(expected.width))
        XCTAssertEqual(frame.image.height, Int(expected.height))
        let bitmap = NSBitmapImageRep(cgImage: frame.image)
        let center = try XCTUnwrap(bitmap.colorAt(x: frame.image.width / 2, y: frame.image.height / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(center.blueComponent, 0.8)
        XCTAssertLessThan(center.redComponent, 0.2)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let last = try await generator.image(at: duration - CMTime(seconds: 0.25, preferredTimescale: 600))
        let finalImage = NSBitmapImageRep(cgImage: last.image)
        let pixel = try XCTUnwrap(finalImage.colorAt(x: last.image.width / 2, y: last.image.height / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(pixel.greenComponent, 0.8)
    }
}

extension RecordingTests {
    func testPauseClock() {
        func t(_ second: Int64) -> CMTime { CMTime(value: second, timescale: 1) }
        var clock = RecordingClock(start: t(10))
        clock.setPaused(true, at: t(14))
        XCTAssertEqual(clock.elapsed(at: t(44)), "00:04")
        clock.setPaused(false, at: t(54))
        clock.setPaused(true, at: t(59))
        XCTAssertEqual(clock.elapsed(at: t(80)), "00:09")
        clock.setPaused(false, at: t(81))
        XCTAssertEqual(clock.elapsed(at: t(82)), "00:10")
        XCTAssertEqual(RecordingClock.formatted(3601), "1:00:01")
    }

    @MainActor
    func testPausedExportAndVideoHistory() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("test.mp4")
        let writer = try RecordingWriter(size: CGSize(width: 320, height: 240),
                                         audio: .init(system: true, microphone: true), destination: output)
        func t(_ tenth: Int64) -> CMTime { CMTime(value: 1000 + tenth, timescale: 10) }
        for index: Int64 in 0..<20 {
            if index == 10 {
                writer.setPaused(true, at: t(10))
                try writer.append(frame(at: t(30)), from: .video)
                writer.setPaused(false, at: t(60))
                try writer.append(sound(at: t(59)), from: .microphone)
            }
            let time = t(index < 10 ? index : index + 50)
            try writer.append(frame(at: time), from: .video)
            try writer.append(sound(at: time), from: .system)
            try writer.append(sound(at: time), from: .microphone)
        }
        writer.setPaused(true, at: t(70))
        let url: URL = try await withCheckedThrowingContinuation { continuation in
            writer.finish(at: t(200)) { continuation.resume(with: $0) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: writer.sourceURL.path))
        let manager = ScreenshotHistoryManager(saveDirectory: folder, storeDirectory: folder.appendingPathComponent("History"))
        let state = HistoryState(historyManager: manager)
        await state.addRecording(url, limit: 5)
        let history = await manager.loadHistory()
        let item = try XCTUnwrap(history.first)
        XCTAssertTrue(item.isRecording)
        XCTAssertEqual(try XCTUnwrap(item.duration), 2, accuracy: 0.1)
        XCTAssertNotNil(NSImage(contentsOf: manager.thumbnailURL(for: item.id)))
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let range = try await track.load(.timeRange)
        XCTAssertEqual(range.duration.seconds, 2, accuracy: 0.15)
        state.clearHistory()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testRecoveryFromUnfinishedMovie() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("recovered.mp4")
        let writer = try RecordingWriter(size: CGSize(width: 320, height: 240), audio: .init(), destination: output)
        defer { writer.cancel() }
        try writer.append(frame(at: CMTime(value: 100, timescale: 1)), from: .video)
        for index: Int64 in 1...12 {
            try writer.checkpoint(at: CMTime(value: 100 + index, timescale: 1))
            try await Task.sleep(for: .milliseconds(60))
        }
        // Snapshot the bytes on disk without calling finishWriting.
        let snapshot = folder.appendingPathComponent("999999-\(UUID()).mov")
        try FileManager.default.copyItem(at: writer.sourceURL, to: snapshot)
        try FileManager.default.copyItem(at: writer.sourceURL, to: folder.appendingPathComponent(writer.sourceURL.lastPathComponent))
        XCTAssertEqual(RecordingRecovery.candidates(in: folder).map(\.lastPathComponent), [snapshot.lastPathComponent])
        let url = try await RecordingRecovery.publish(snapshot, to: output)
        let duration = try await AVURLAsset(url: url).load(.duration)
        XCTAssertGreaterThan(duration.seconds, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path))
    }

    @MainActor
    func testRecordingShortcutConflictsAreRejected() {
        let state = AppState()
        XCTAssertFalse(state.setShortcut(state.shortcut(for: .region), for: .record))
        XCTAssertFalse(state.setShortcut(state.shortcut(for: .pause), for: .screen))
    }
}
