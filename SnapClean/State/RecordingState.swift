import SwiftUI
import AVFoundation
import ScreenCaptureKit

@MainActor @Observable
final class RecordingState {
    enum Phase: Equatable {
        case idle, requestingAccess, selecting, countdown, starting, recording, paused, saving
    }

    var phase: Phase = .idle
    var audio = RecordingAudio()
    var studio = false
    var quality = CaptureQuality()
    var sourceSize: CGSize?
    var lastSaved: URL?
    var clock = RecordingClock()
    var recoverable: [URL] = []
    @ObservationIgnored var openSetup: (() -> Void)?
    @ObservationIgnored let panels = RecordingPanels()
    var canStop: Bool { phase == .recording || phase == .paused }
    @ObservationIgnored var countdown: Task<Void, Never>?
    @ObservationIgnored var service: ScreenRecording?
    @ObservationIgnored var interruption: Error?
    /// Set while quitting waits for the recording; called with whether it was saved.
    @ObservationIgnored var onFinishedForQuit: ((Bool) -> Void)?
    @ObservationIgnored var sessionID = UUID()

    var isBusy: Bool { phase != .idle }
    var needsFinalization: Bool { [.starting, .recording, .paused, .saving].contains(phase) }
}

extension AppState {
    func chooseRecordingSource(mode: CaptureMode, audio: RecordingAudio, studio: Bool = false) {
        guard !capture.isCapturing, !recording.isBusy, !isQuitting else { return }
        recording.phase = .requestingAccess
        Task {
            guard await capture.hasUsableScreenCaptureAccess() || capture.requestScreenCaptureAccess() else {
                recording.phase = .idle
                capture.lastCaptureError = .permissionDenied
                capture.revealMainWindow()
                return
            }
            if audio.microphone, !(await AVCaptureDevice.requestAccess(for: .audio)) {
                recording.phase = .idle
                capture.lastCaptureError = .recording("Allow SnapClean in System Settings → Privacy & Security → Microphone, or turn off the microphone.")
                capture.revealMainWindow()
                return
            }
            recording.studio = studio
            recording.audio = audio
            recording.phase = .selecting
            capture.wasMainWindowVisibleBeforeCapture = capture.mainWindow?.isVisible ?? false
            capture.mainWindow?.orderOut(nil)
            capture.captureOverlayController.show(mode: mode, appState: self)
        }
    }

    func selectRecordingTarget(_ target: RecordingTarget) {
        guard recording.phase == .selecting else { return }
        recording.phase = .countdown
        recording.sourceSize = nil
        capture.captureCountdown = 3
        capture.captureOverlayController.show(mode: .screen, appState: self)
        recording.countdown = Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !Task.isCancelled else { return }
                recording.sourceSize = try target.configuration(in: content, quality: recording.quality).2
            } catch {
                guard !Task.isCancelled else { return }
                cancelRecordingSelection()
                capture.lastCaptureError = .recording(error.localizedDescription)
                capture.revealMainWindow()
                return
            }
            for second in (1...3).reversed() {
                guard !Task.isCancelled else { return }
                capture.captureCountdown = second
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            capture.endCapture(showMainWindow: false)
            await startRecording(target)
        }
    }

    func cancelRecordingSelection() {
        guard [.selecting, .countdown].contains(recording.phase) else { return }
        recording.countdown?.cancel()
        recording.countdown = nil
        recording.phase = .idle
        capture.endCapture(showMainWindow: capture.wasMainWindowVisibleBeforeCapture)
    }

    private func startRecording(_ target: RecordingTarget) async {
        recording.countdown = nil
        recording.phase = .starting
        let id = UUID()
        recording.sessionID = id
        let service = ScreenRecordingService(quality: recording.quality) { [weak self] error in
            Task { @MainActor in
                guard let self, self.recording.sessionID == id,
                      [.starting, .recording, .paused].contains(self.recording.phase) else { return }
                self.recording.interruption = error
                self.stopRecording()
            }
        }
        recording.service = service
        let stamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let file = history.historyManager.saveDirectory
            .appendingPathComponent("SnapClean \(stamp) \(id.uuidString.prefix(6))")
            .appendingPathExtension(recording.studio ? "snaprec" : "mp4")
        do {
            try await service.start(target: target, audio: recording.audio, destination: file)
            recording.clock = RecordingClock()
            recording.phase = .recording
            recording.panels.show(for: target, state: self, excludeControls: service.excludeControls)
            if recording.onFinishedForQuit != nil || recording.interruption != nil { stopRecording() }
        } catch {
            finishRecording(error: error)
        }
    }

    func toggleRecordingPause() {
        guard recording.canStop, let service = recording.service else { return }
        let pause = recording.phase == .recording
        let time = RecordingClock.now
        recording.clock.setPaused(pause, at: time)
        service.setPaused(pause, at: time)
        recording.phase = pause ? .paused : .recording
    }

    func recoverRecording(_ file: URL) {
        guard !recording.isBusy, recording.recoverable.contains(file) else { return }
        recording.phase = .saving
        let output = history.historyManager.saveDirectory
            .appendingPathComponent("SnapClean Recovered \(UUID().uuidString.prefix(8)).mp4")
        capture.wasMainWindowVisibleBeforeCapture = capture.mainWindow?.isVisible ?? false
        Task {
            do {
                let url = try await RecordingRecovery.publish(file, to: output)
                recording.recoverable.removeAll { $0 == file }
                recording.lastSaved = url
                await history.addRecording(url, limit: historyLimit)
                finishRecording(error: nil)
            } catch {
                finishRecording(error: error)
            }
        }
    }

    func stopRecording() {
        guard recording.canStop, let service = recording.service else { return }
        recording.panels.hide()
        recording.phase = .saving
        Task {
            do {
                let url = try await service.stop()
                recording.lastSaved = url
                await history.addRecording(url, limit: historyLimit)
                finishRecording(error: recording.interruption)
            } catch {
                finishRecording(error: error)
            }
        }
    }

    private func finishRecording(error: Error?) {
        recording.service = nil
        recording.phase = .idle
        recording.interruption = nil
        if let error { capture.lastCaptureError = .recording(error.localizedDescription) }
        let onFinishedForQuit = recording.onFinishedForQuit
        recording.onFinishedForQuit = nil
        if error != nil || (onFinishedForQuit == nil && capture.wasMainWindowVisibleBeforeCapture) {
            capture.revealMainWindow()
        }
        onFinishedForQuit?(error == nil)
    }
}
