import SwiftUI

struct RecordingControls: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let state = appState.recording
        VStack(spacing: 6) {
            switch state.phase {
            case .idle:
                Button {
                    openWindow(id: SnapCleanWindowID.recording)
                    NSApp.activate()
                } label: {
                    Label("Record Screen…", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CaptureActionStyle(prominent: true))
                .disabled(appState.capture.isCapturing)
                if let url = state.lastSaved {
                    Button("Edit Last Recording") {
                        openWindow(id: SnapCleanWindowID.editor, value: url)
                        NSApp.activate()
                    }
                    .buttonStyle(.link)
                    Button("Show Last Recording in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                if !state.recoverable.isEmpty {
                    Menu("Interrupted Recordings (\(state.recoverable.count))") {
                        ForEach(state.recoverable, id: \.self) { file in
                            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                            Menu(date?.formatted() ?? file.lastPathComponent) {
                                Button("Recover to Downloads") { appState.recoverRecording(file) }
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([file])
                                }
                            }
                        }
                    }
                }
            case .recording, .paused:
                Button(state.phase == .paused ? "Resume" : "Pause") {
                    appState.toggleRecordingPause()
                }
                Button(role: .destructive) {
                    appState.stopRecording()
                } label: {
                    Label("Stop and Save", systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(.red)
            case .selecting, .countdown:
                Button("Cancel Recording") { appState.cancelRecordingSelection() }
            case .requestingAccess, .starting, .saving:
                Text(state.phase == .saving ? "Saving MP4…" : "Preparing recording…")
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }
}

struct RecordingSetup: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var mode: CaptureMode = .region
    @State private var audio = RecordingAudio()
    @State private var studio = false

    var body: some View {
        @Bindable var recording = appState.recording
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "record.circle").foregroundStyle(.red)
                Text("Record Screen")
            }.font(.title2.bold())
            HStack(spacing: 10) {
                Button { studio = false } label: {
                    VStack(spacing: 5) {
                        Label("Quick Record", systemImage: "video")
                        Text("Ready-to-share MP4").font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(CaptureChoiceStyle(selected: !studio))
                Button { studio = true } label: {
                    VStack(spacing: 5) {
                        Label("Studio", systemImage: "sparkles")
                        Text("Editable project with auto zoom").font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(CaptureChoiceStyle(selected: studio))
            }
            if studio {
                Text("Save an editable .snaprec project with pointer movement and clicks for automatic zoom. No keystrokes are recorded.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Source").font(.headline)
            HStack(spacing: 10) {
                source(.region, "Region", "rectangle.dashed")
                source(.window, "Window", "macwindow")
                source(.screen, "Display", "desktopcomputer")
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading) {
                        Text("Resolution").font(.headline)
                        Picker("Resolution", selection: $recording.quality.resolution) {
                            ForEach(CaptureQuality.Resolution.allCases, id: \.self) { Text($0.rawValue) }
                        }.labelsHidden()
                    }
                    Spacer()
                    VStack(alignment: .leading) {
                        Text("Frame rate").font(.headline)
                        Picker("Frame rate", selection: $recording.quality.fps) {
                            Text("30 fps").tag(30)
                            Text("60 fps").tag(60)
                        }.labelsHidden()
                    }
                    Spacer()
                    VStack(alignment: .leading) {
                        Text("Codec").font(.headline)
                        Picker("Codec", selection: $recording.quality.codec) {
                            ForEach(VideoCodec.allCases, id: \.self) { Text($0.rawValue) }
                        }.labelsHidden()
                    }
                }.controlSize(.large)
                Text("Resolution is capped at the source size. Check the final dimensions during countdown.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Microphone", systemImage: "mic")
                    Spacer()
                    Toggle("Microphone", isOn: $audio.microphone).labelsHidden()
                }
                HStack {
                    Label("System audio", systemImage: "speaker.wave.2")
                    Spacer()
                    Toggle("System audio", isOn: $audio.system).labelsHidden()
                }
                if audio.system {
                    Text(mode == .window
                         ? "Audio includes all windows of the selected app."
                         : "Audio can include other apps and notifications, even outside the selected area.")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            .toggleStyle(.switch)
            .tint(.indigo)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            Label("3-second countdown · Saves to Downloads", systemImage: "timer")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(CaptureActionStyle())
                    .keyboardShortcut(.cancelAction)
                Button(mode == .region ? "Select Region" : mode == .window ? "Select Window" : "Select Display") {
                    dismiss()
                    appState.chooseRecordingSource(mode: mode, audio: audio, studio: studio)
                }
                .buttonStyle(CaptureActionStyle(prominent: true))
                .disabled(appState.recording.isBusy || appState.capture.isCapturing)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 474)
    }

    private func source(_ choice: CaptureMode, _ title: String, _ icon: String) -> some View {
        Button { mode = choice } label: {
            Label(title, systemImage: icon)
        }
        .buttonStyle(CaptureChoiceStyle(selected: mode == choice))
    }
}
