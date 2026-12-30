import SwiftUI
import CoreImage

struct ExportSettings: View {
    let editor: VideoEditor
    @Environment(\.displayScale) private var displayScale
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var profile: ShareProfile
    @State private var preview: CGImage?
    @State private var actualSize = false
    @State private var previewError: String?

    init(editor: VideoEditor) {
        self.editor = editor
        _profile = State(initialValue: editor.profile(.x))
    }

    private var directCopy: URL? {
        profile.preset == .original && !profile.clarity ? editor.render?.untouchedSource : nil
    }

    private var issue: String? { directCopy == nil ? profile.issue(duration: editor.duration) : nil }

    private var fileSize: String {
        if let directCopy, let size = try? directCopy.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            return "File size  " + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        }
        return "Estimated size  " + ByteCountFormatter.string(fromByteCount: profile.estimatedBytes(seconds: editor.duration), countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "square.and.arrow.up").font(.title2).foregroundStyle(Color.snapGradient)
                Text("Export MP4").font(.title2.bold())
                Spacer()
                Text("Source  \(editor.sourceSize.pixelLabel)").foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    previewView
                        .frame(width: 382, height: 235)
                        .background(.black, in: .rect(cornerRadius: 8))
                        .clipShape(.rect(cornerRadius: 8))
                    HStack {
                        Text("Frame preview").foregroundStyle(.secondary)
                        Spacer()
                        Picker("Scale", selection: $actualSize) {
                            Text("Fit").tag(false)
                            Text("100%").tag(true)
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(width: 118)
                    }
                    HStack {
                        Label("Sharpen text", systemImage: "textformat")
                        Spacer()
                        Toggle("Sharpen text", isOn: $profile.clarity)
                            .labelsHidden().toggleStyle(.switch).tint(.indigo)
                    }
                    .help("Apply light luminance sharpening after scaling.")
                }
                .frame(width: 382)
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Preset", selection: Binding(get: { profile.preset }, set: { choice in
                        let clarity = profile.clarity
                        profile = editor.profile(choice)
                        profile.clarity = clarity
                    })) {
                        ForEach(ShareProfile.Preset.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .controlSize(.large)
                    Divider()
                    if profile.preset == .custom {
                        HStack {
                            TextField("Width", value: $profile.width, format: .number.grouping(.never))
                            Text("×")
                            TextField("Height", value: $profile.height, format: .number.grouping(.never))
                        }
                        Picker("Frame rate", selection: $profile.fps) {
                            Text("30 fps").tag(30)
                            Text("60 fps").tag(60)
                        }
                        Picker("Codec", selection: $profile.codec) {
                            ForEach(VideoCodec.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        Stepper("Target \(profile.mbps) Mbps", value: $profile.mbps, in: 1...180)
                    } else {
                        fact("Resolution", profile.size.pixelLabel)
                        if directCopy != nil {
                            Label("Copy original without re-encoding", systemImage: "doc.on.doc")
                        } else {
                            fact("Frame rate", "\(profile.fps) fps")
                            fact("Codec", profile.codec.rawValue)
                            fact("Target bitrate", "\(profile.mbps) Mbps")
                        }
                    }
                    if directCopy == nil {
                        Text("Rec. 709 SDR · AAC 192 kbps if audio is present")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    if let issue {
                        Text(issue).foregroundStyle(.orange)
                    } else if profile.preset == .x {
                        Label("Within X Premium web limits", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(editor.duration > 7200 ? "Clips over two hours use 720p. X may recompress uploads." : "X may recompress uploads and vary playback quality.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if profile.preset == .reels || profile.preset == .tiktok {
                        Text("The full recording fits inside a vertical frame. Empty space is filled with black.")
                            .foregroundStyle(.secondary)
                    }
                    if min(profile.size.width / editor.sourceSize.width, profile.size.height / editor.sourceSize.height) > 1 {
                        Text("Upscaling cannot restore missing detail.").font(.caption).foregroundStyle(.orange)
                    }
                }
                .frame(width: 245, alignment: .leading)
                .padding(16)
                .background(.primary.opacity(0.045), in: .rect(cornerRadius: 12))
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text(fileSize)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(CaptureActionStyle()).keyboardShortcut(.cancelAction)
                Button(profile.preset == .x ? "Export for X" : "Export to Downloads") {
                    dismiss()
                    editor.export(.delivery(profile), app: app)
                }
                .buttonStyle(CaptureActionStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(issue != nil)
            }
        }
        .padding(22)
        .task(id: profile) {
            preview = nil
            previewError = nil
            guard let render = editor.render, issue == nil else { return }
            do {
                try await Task.sleep(for: .milliseconds(150))
                let image = try await render.preview(at: editor.position, profile: profile)
                try Task.checkCancellation()
                preview = image
            } catch {
                if !Task.isCancelled { previewError = error.localizedDescription }
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit()
        }
    }

    @ViewBuilder private var previewView: some View {
        if let preview {
            if actualSize {
                ScrollView([.vertical, .horizontal]) {
                    Image(decorative: preview, scale: displayScale)
                }.defaultScrollAnchor(.center)
            } else {
                Image(decorative: preview, scale: 1).resizable().scaledToFit()
            }
        } else if let message = issue ?? previewError {
            Text(message).foregroundStyle(.white).padding()
        } else { ProgressView() }
    }
}

extension VideoRender {
    func preview(at time: Double, profile: ShareProfile) async throws -> CGImage {
        let image = try await frame(at: time)
        let scaled = VideoEncoder.fitted(CIImage(cgImage: image), profile: profile)
        guard let result = CIContext().createCGImage(scaled, from: scaled.extent) else {
            throw RecordingIssue.message("Couldn’t render the preview.")
        }
        return result
    }
}
