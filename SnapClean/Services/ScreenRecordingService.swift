import AVFoundation
import ScreenCaptureKit

enum RecordingTarget {
    case window(CGWindowID)
    case display(frame: CGRect, region: CGRect?)

    static func encodedSize(_ size: CGSize, scale: CGFloat) -> CGSize {
        CaptureQuality().output(for: CGSize(width: size.width * scale, height: size.height * scale))
    }

    func configuration(in content: SCShareableContent, quality: CaptureQuality = .init()) throws -> (SCContentFilter, SCStreamConfiguration, CGSize) {
        let config = SCStreamConfiguration()
        let filter: SCContentFilter
        let size: CGSize
        switch self {
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw RecordingIssue.message("The selected window is no longer available.")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            size = window.frame.size
            config.ignoreShadowsSingleWindow = true
        case .display(let frame, let region):
            guard let display = content.displays.first(where: { $0.frame == frame }) else {
                throw RecordingIssue.message("The display layout changed. Select a display again.")
            }
            let excluded = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
            let bounds = region ?? frame
            guard frame.contains(bounds), bounds.width > 10, bounds.height > 10 else {
                throw RecordingIssue.message("Select a region entirely within one display.")
            }
            config.sourceRect = CaptureGeometry.sourceRect(forSlice: bounds, displayFrame: frame)
            size = bounds.size
        }
        let scale = CGFloat(filter.pointPixelScale)
        let source = CGSize(width: size.width * scale, height: size.height * scale)
        let pixels = quality.output(for: source)
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(quality.fps))
        config.showsCursor = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return (filter, config, source)
    }
}

protocol ScreenRecording: AnyObject {
    func start(target: RecordingTarget, audio: RecordingAudio, destination: URL) async throws
    func setPaused(_ paused: Bool, at time: CMTime)
    func stop() async throws -> URL
}

final class ScreenRecordingService: NSObject, ScreenRecording, SCStreamOutput, SCStreamDelegate,
                                    AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "com.snapclean.recording.samples", qos: .userInitiated)
    private var stream: SCStream?
    private var mic: AVCaptureSession?
    private var writer: RecordingWriter?
    private var pointerTimer: DispatchSourceTimer?
    private var checkpointTimer: DispatchSourceTimer?
    private let interrupted: (Error) -> Void

    private let quality: CaptureQuality

    init(quality: CaptureQuality = .init(), interrupted: @escaping (Error) -> Void) {
        self.quality = quality
        self.interrupted = interrupted
    }

    func start(target: RecordingTarget, audio: RecordingAudio, destination: URL) async throws {
        // Off-screen windows too: SnapClean has just hidden its own, and an app without a listed
        // window is missing from `applications`, so the recording controls couldn't be excluded.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let (filter, config, _) = try target.configuration(in: content, quality: quality)
        let studio = StudioProject.isProject(destination)
        config.showsCursor = !studio
        config.capturesAudio = audio.system
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if audio.system { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if audio.microphone { mic = try microphoneSession() }
        writer = try RecordingWriter(size: CGSize(width: config.width, height: config.height),
                                     audio: audio, destination: destination, studioTarget: studio ? target : nil, quality: quality)
        self.stream = stream
        do {
            mic?.startRunning()
            if let mic, !mic.isRunning { throw RecordingIssue.message("The microphone couldn’t start.") }
            try await stream.startCapture()
            if studio {
                let pointer = DispatchSource.makeTimerSource(queue: queue)
                pointer.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .milliseconds(2))
                pointer.setEventHandler { [weak self] in self?.writer?.samplePointer(at: RecordingClock.now) }
                pointerTimer = pointer
                pointer.resume()
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in
                do { try self?.writer?.checkpoint(at: RecordingClock.now) }
                catch { self?.interrupted(error) }
            }
            checkpointTimer = timer
            timer.resume()
        } catch {
            mic?.stopRunning()
            queue.sync { writer?.cancel() }
            throw error
        }
    }

    private func microphoneSession() throws -> AVCaptureSession {
        guard let device = AVCaptureDevice.default(for: .audio) else {
            throw RecordingIssue.message("No microphone is available.")
        }
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input) else { throw RecordingIssue.message("Microphone unavailable.") }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw RecordingIssue.message("Microphone output unavailable.") }
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        return session
    }

    func excludeControls(_ frame: CGRect) {
        guard let writer else { return }
        queue.async { writer.excludeControls(frame) }
    }

    func setPaused(_ paused: Bool, at time: CMTime) {
        guard let writer else { return }
        queue.async { writer.setPaused(paused, at: time) }
    }

    func stop() async throws -> URL {
        guard let writer else { throw RecordingIssue.message("No active recording.") }
        pointerTimer?.cancel()
        pointerTimer = nil
        checkpointTimer?.cancel()
        checkpointTimer = nil
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        // An interrupted stream can already be stopped. Still finalize the frames we received.
        try? await stream?.stopCapture()
        mic?.stopRunning()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                writer.finish(at: end) { continuation.resume(with: $0) }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        interrupted(error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: status) == .complete, sample.imageBuffer != nil else { return }
            append(sample, from: .video)
        } else if type == .audio {
            append(sample, from: .system)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // The microphone may be clocked by its device. Align its timestamps
        // with ScreenCaptureKit even when an external audio device is in use.
        if let clock = mic?.synchronizationClock {
            let hostTime = CMSyncConvertTime(sampleBuffer.presentationTimeStamp, from: clock,
                                             to: CMClockGetHostTimeClock())
            var timing = CMSampleTimingInfo(duration: sampleBuffer.duration,
                                            presentationTimeStamp: hostTime, decodeTimeStamp: .invalid)
            guard CMSampleBufferGetSampleTimingInfo(sampleBuffer, at: 0, timingInfoOut: &timing) == noErr else { return }
            timing.presentationTimeStamp = hostTime
            var aligned: CMSampleBuffer?
            let status = CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sampleBuffer,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &aligned)
            guard status == noErr, let aligned else {
                interrupted(RecordingIssue.message("Couldn’t synchronize microphone audio."))
                return
            }
            append(aligned, from: .microphone)
        } else {
            append(sampleBuffer, from: .microphone)
        }
    }

    private func append(_ sample: CMSampleBuffer, from source: RecordingWriter.Source) {
        do { try writer?.append(sample, from: source) }
        catch { interrupted(error) }
    }
}
