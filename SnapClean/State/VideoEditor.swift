import AVFoundation
import SwiftUI

@Observable @MainActor
final class VideoEditor {
    let player = AVPlayer()
    let source: AVURLAsset
    let document: URL
    @ObservationIgnored private var samples: [PointerSample] = []
    private(set) var originalDuration = 0.0
    private(set) var sourceSize = CGSize.zero
    private(set) var sourceFPS = 30
    private(set) var sourceCodec = VideoCodec.h264
    private(set) var aspect: CGFloat = 16.0 / 9
    private(set) var timeline = VideoTimeline(duration: 0)
    private(set) var render: VideoRender?
    private(set) var frames: [CGImage] = []
    private(set) var revision = 0
    private(set) var undo: [VideoTimeline] = []
    private(set) var redo: [VideoTimeline] = []
    private(set) var position: Double = 0
    private(set) var playing = false
    var selection = 0.0..<0.0
    var tool: VideoMask.Style?
    var error: String?
    var busy: String?
    var saved: URL?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var exportTask: Task<Void, Never>?

    init(url: URL) {
        document = url
        source = AVURLAsset(url: StudioProject.movie(url))
    }

    var duration: Double { timeline.duration }
    var selectedLength: Double { selection.upperBound - selection.lowerBound }
    var canEdit: Bool { selectedLength >= 0.05 && duration - selectedLength >= 0.05 }
    var exporting: Bool { exportTask != nil }

    func load() async {
        guard observer == nil else { return }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30),
                                                   queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.playing, time.seconds.isFinite else { return }
                self.position = min(self.duration, max(0, time.seconds))
                if self.position >= self.duration - 0.001 || self.player.currentItem?.status == .failed {
                    self.pause()
                }
            }
        }
        guard render == nil else { return }
        busy = "Opening recording…"
        defer { busy = nil }
        do {
            let duration = try await source.load(.duration).seconds
            guard duration.isFinite, duration > 0,
                  let track = try await source.loadTracks(withMediaType: .video).first else {
                throw RecordingIssue.message("This recording contains no playable video.")
            }
            let size = try await track.load(.naturalSize)
            sourceSize = size
            sourceFPS = try await track.load(.nominalFrameRate) > 35 ? 60 : 30
            let formats = try await track.load(.formatDescriptions)
            sourceCodec = formats.first?.mediaSubType == .hevc ? .hevc : .h264
            aspect = size.width / max(1, size.height)
            let (edits, events) = try await StudioProject.load(document, duration: duration)
            samples = events
            originalDuration = duration
            try await install(edits, at: 0)
        } catch { self.error = error.localizedDescription }
    }

    func close() {
        pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        exportTask?.cancel()
    }

    private func install(_ next: VideoTimeline, at time: Double) async throws {
        let movie = try await VideoRender.build(source: source, timeline: next, samples: samples)
        try Task.checkCancellation()
        if render != nil { try StudioProject.save(next, in: document) }
        let item = AVPlayerItem(asset: movie.asset)
        item.videoComposition = movie.effects
        player.replaceCurrentItem(with: item)
        render = movie
        let sameLength = next.duration == duration
        timeline = next
        if !sameLength { selection = 0..<duration }
        frames = []
        revision += 1
        saved = nil
        seek(time)
    }

    func loadFrames() async {
        guard let render else { return }
        let generator = render.generator(maxEdge: 200)
        for index in 0..<12 {
            let time = VideoRender.time(render.duration * (Double(index) + 0.5) / 12)
            guard let frame = try? await generator.image(at: time).image, !Task.isCancelled else { return }
            frames.append(frame)
        }
    }

    enum Action { case trim, cut, add(VideoMask), remove(UUID), undo, redo, style(StudioStyle), restore }

    func apply(_ action: Action) {
        guard busy == nil else { return }
        pause()
        var next = timeline
        var time = position
        switch action {
        case .style(let style):
            next.studio = style
        case .restore:
            next = VideoTimeline(duration: originalDuration)
            next.studio = StudioStyle()
        case .trim:
            guard canEdit else { return }
            next.keep(selection)
            time -= selection.lowerBound
        case .cut:
            guard canEdit else { return }
            next.cut(selection)
            time = selection.lowerBound
        case .add(let mask):
            next.masks.append(mask)
            time = mask.interval.contains(position) ? position : mask.interval.lowerBound
            tool = nil
        case .remove(let id): next.masks.removeAll { $0.id == id }
        case .undo:
            guard let previous = undo.last else { return }
            next = previous
        case .redo:
            guard let following = redo.last else { return }
            next = following
        }
        let old = timeline
        busy = "Updating preview…"
        Task {
            defer { busy = nil }
            do {
                try await install(next, at: time)
                switch action {
                case .undo: undo.removeLast(); redo.append(old)
                case .redo: redo.removeLast(); undo.append(old)
                default: undo.append(old); redo.removeAll()
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func pause() {
        player.pause()
        playing = false
    }

    func togglePlayback() {
        if playing { pause(); return }
        if position >= duration - 0.001 { seek(0) }
        playing = true
        player.play()
    }

    func seek(_ seconds: Double) {
        pause()
        position = min(duration, max(0, seconds))
        let target = min(position, max(0, duration - 1.0 / 600))
        player.seek(to: VideoRender.time(target), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func extract(into app: AppState) {
        guard let render, busy == nil else { return }
        pause()
        busy = "Extracting frame…"
        Task {
            defer { busy = nil }
            do {
                let frame = try await render.frame(at: position)
                guard !app.capture.showAnnotationCanvas, !app.capture.isCapturing, !app.isSaving else {
                    throw RecordingIssue.message("Finish the current screenshot first to keep your work safe.")
                }
                app.annotations.resetAnnotationState()
                app.capture.capturedImage = NSImage(cgImage: frame, size: .zero)
                app.capture.showAnnotationCanvas = true
                app.capture.revealMainWindow()
            } catch { self.error = error.localizedDescription }
        }
    }

    func profile(_ preset: ShareProfile.Preset) -> ShareProfile {
        .standard(preset, duration: duration, source: sourceSize, sourceFPS: sourceFPS, sourceCodec: sourceCodec)
    }

    func export(_ format: VideoRender.Format, app: AppState) {
        guard let render, busy == nil else { return }
        pause()
        let ext: String
        switch format {
        case .delivery: ext = "mp4"
        case .gif: ext = "gif"
        }
        var name = "Edit"
        if case .delivery(let profile) = format {
            if let message = profile.issue(duration: duration), profile.preset != .original {
                error = message
                return
            }
            name = profile.preset.rawValue
        }
        let url = app.history.historyManager.saveDirectory
            .appendingPathComponent("SnapClean \(name) \(UUID().uuidString.prefix(8)).\(ext)")
        busy = "Exporting \(ext.uppercased())…"
        saved = nil
        exportTask = Task {
            defer { busy = nil; exportTask = nil }
            do {
                try await render.export(format, to: url) { frame, count in
                    Task { @MainActor in
                        guard self.exporting else { return }
                        self.busy = ext == "mp4" ? "Exporting MP4… \(frame)%" : "Exporting GIF… \(frame) / \(count) frames"
                    }
                }
                if ext == "mp4" {
                    await app.history.addRecording(url, limit: app.historyLimit)
                }
                saved = url
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancelExport() { exportTask?.cancel() }
}
