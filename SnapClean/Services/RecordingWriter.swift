import AVFoundation

enum RecordingIssue: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

struct RecordingAudio {
    var system = false
    var microphone = false
}

/// All sample callbacks and the transition to finishing run on one serial queue.
/// Both sources arrive in host time. Once finishing starts, callbacks ignore new samples.
final class RecordingWriter: @unchecked Sendable {
    enum Source { case video, system, microphone }

    private let writer: AVAssetWriter
    private var inputs: [Source: AVAssetWriterInput] = [:]
    private var firstFrame: CMTime?
    private var received = Set<Source>()
    private let destination: URL
    private var finishing = false

    private var pointer: PointerRecorder?

    func excludeControls(_ frame: CGRect) { pointer?.controls = frame }

    func samplePointer(at time: CMTime) {
        guard !finishing, clock.pausedAt == nil, let firstFrame else { return }
        pointer?.sample(at: (clock.mediaTime(at: time) - firstFrame).seconds)
    }

    init(size: CGSize, audio: RecordingAudio, destination: URL, studioTarget: RecordingTarget? = nil, quality: CaptureQuality = .init()) throws {
        pointer = studioTarget.map(PointerRecorder.init)
        self.destination = destination
        // Keep the two sources independent until export. Players may otherwise
        // treat separate audio tracks in the shared MP4 as alternate languages.
        writer = try AVAssetWriter(outputURL: RecordingRecovery.makeURL(), fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        let settings = quality.codec.settings(size: size, fps: quality.fps, mbps: quality.bitrate(for: size))
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RecordingIssue.message("Unsupported video settings. Choose a smaller resolution or another codec.")
        }
        inputs[.video] = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        for source in [Source.system, .microphone] {
            guard source == .system ? audio.system : audio.microphone else { continue }
            inputs[source] = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: source == .system ? 2 : 1, AVEncoderBitRateKey: 128000
            ])
        }
        for input in inputs.values {
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecordingIssue.message("Unsupported recording format.") }
            writer.add(input)
        }
        guard writer.startWriting() else {
            throw writer.error ?? RecordingIssue.message("Couldn’t start the MP4 writer.")
        }
    }

    private var clock = RecordingClock()
    private var lastVideo: CMSampleBuffer?

    // A static desktop may have no new frames for minutes. Repeat the last
    // accepted frame so the writer can still commit recoverable fragments.
    func checkpoint(at time: CMTime) throws {
        guard !finishing, clock.pausedAt == nil, let lastVideo,
              (time - lastVideo.presentationTimeStamp).seconds >= 1 else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: lastVideo,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr, let copy else { return }
        try append(copy, from: .video)
    }

    var sourceURL: URL { writer.outputURL }

    func setPaused(_ paused: Bool, at time: CMTime) {
        clock.setPaused(paused, at: time)
        if paused { pointer?.pause() }
    }

    func append(_ sample: CMSampleBuffer, from source: Source) throws {
        guard !finishing, let input = inputs[source], sample.isValid, CMSampleBufferDataIsReady(sample) else { return }
        if writer.status == .failed { throw writer.error ?? RecordingIssue.message("Recording failed.") }
        guard clock.pausedAt == nil, sample.presentationTimeStamp >= (clock.resumedAt ?? .zero) else { return }
        if source == .video, let lastVideo, sample.presentationTimeStamp <= lastVideo.presentationTimeStamp { return }
        let time = clock.mediaTime(at: sample.presentationTimeStamp)
        if firstFrame == nil {
            guard source == .video else { return }
            firstFrame = time
            writer.startSession(atSourceTime: time)
        }
        guard let firstFrame, time >= firstFrame, input.isReadyForMoreMediaData else { return }
        var adjusted: CMSampleBuffer?
        if clock.offset > .zero {
            var timing = CMSampleTimingInfo()
            guard CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr else { return }
            timing.presentationTimeStamp = time
            if timing.decodeTimeStamp.isValid { timing.decodeTimeStamp = timing.decodeTimeStamp - clock.offset }
            guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &adjusted) == noErr else {
                throw RecordingIssue.message("Couldn’t resume the recording timeline.")
            }
        }
        guard input.append(adjusted ?? sample) else {
            throw writer.error ?? RecordingIssue.message("Couldn’t write a recording sample.")
        }
        if source == .video { lastVideo = sample }
        received.insert(source)
    }

    func cancel() {
        finishing = true
        lastVideo = nil
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: writer.outputURL)
    }

    func finish(at time: CMTime, completion: @escaping (Result<URL, Error>) -> Void) {
        finishing = true
        lastVideo = nil
        guard let firstFrame, received.contains(.video), writer.status == .writing else {
            let failure = writer.error ?? RecordingIssue.message("No video frames were saved.")
            if firstFrame == nil { cancel() }
            completion(.failure(failure))
            return
        }
        // Static screens can go seconds without a new frame.
        writer.endSession(atSourceTime: max(clock.mediaTime(at: time), firstFrame + CMTime(value: 1, timescale: 30)))
        for input in inputs.values { input.markAsFinished() }
        writer.finishWriting { [self] in
            guard writer.status == .completed else {
                completion(.failure(writer.error ?? RecordingIssue.message("Couldn’t finish recording.")))
                return
            }
            Task {
                do {
                    let output: URL
                    if let pointer {
                        output = try await StudioProject.publish(writer.outputURL, samples: pointer.samples, to: destination)
                    } else {
                        output = try await RecordingRecovery.publish(writer.outputURL, to: destination)
                    }
                    completion(.success(output))
                } catch {
                    // Preserve the original movie if conversion or the move to Downloads fails.
                    completion(.failure(RecordingIssue.message("\(error.localizedDescription) Original movie: \(writer.outputURL.path)")))
                }
            }
        }
    }
}
