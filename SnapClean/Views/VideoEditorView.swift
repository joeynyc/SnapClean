import SwiftUI
import AVKit

struct VideoEditorView: View {
    @Environment(AppState.self) private var app
    @State private var editor: VideoEditor
    @State private var exportOptions = false
    @State private var gifOptions = false
    @State private var fps = 10
    @State private var edge = 640

    init(url: URL) { _editor = State(initialValue: VideoEditor(url: url)) }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                toolbar(compact: false)
                toolbar(compact: true)
            }
            .padding(14)
            .sheet(isPresented: $exportOptions) { ExportSettings(editor: editor) }
            Divider()
            HStack(spacing: 0) {
                preview
                if let style = editor.timeline.studio {
                    Divider()
                    StudioInspector(editor: editor, style: style)
                }
            }
            if let tool = editor.tool {
                Text("Drag on the video to apply \(tool.rawValue) during the selected time range.")
                    .font(.callout)
                    .padding(8)
            }
            VStack(spacing: 12) {
                transport
                TimeRuler(duration: editor.duration)
                Filmstrip(editor: editor)
                    .frame(height: 68)
                editActions
            }
            .padding(16)
        }
        .disabled(editor.busy != nil)
        .overlay {
            if let busy = editor.busy {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(busy)
                    if editor.exporting {
                        Button("Cancel") { editor.cancelExport() }
                    }
                }
                .padding(18)
                .background(.regularMaterial, in: .rect(cornerRadius: 14))
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .navigationTitle(editor.document.lastPathComponent)
        .task { await editor.load() }
        .task(id: editor.revision) { if editor.revision > 0 { await editor.loadFrames() } }
        .onDisappear { editor.close() }
        .alert("Video Editor", isPresented: Binding(get: { editor.error != nil }, set: { if !$0 { editor.error = nil } })) {
            Button("OK") { editor.error = nil }
        } message: { Text(editor.error ?? "") }
    }

    private var preview: some View {
        ZStack {
            Color.black
            if editor.render != nil {
                VideoSurface(player: editor.player)
                    .aspectRatio(editor.aspect, contentMode: .fit)
                    .overlay { MaskDrawing(editor: editor) }
            } else if editor.busy == nil {
                ContentUnavailableView("Recording unavailable", systemImage: "video.slash",
                                       description: Text("Check that the original recording is still available."))
                    .environment(\.colorScheme, .dark)
            }
        }
    }

    private func toolbar(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button { editor.apply(.undo) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .labelStyle(.iconOnly).disabled(editor.undo.isEmpty).help("Undo edit")
            Button { editor.apply(.redo) } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .labelStyle(.iconOnly).disabled(editor.redo.isEmpty).help("Redo edit")
            Divider().frame(height: 20)
            ForEach(VideoMask.Style.allCases, id: \.self) { style in
                Button {
                    editor.pause()
                    editor.tool = editor.tool == style ? nil : style
                    if editor.tool != nil, !editor.selection.contains(editor.position) {
                        editor.seek(editor.selection.lowerBound)
                    }
                } label: {
                    Label(style.rawValue, systemImage: maskIcon(style))
                        .labelStyle(AdaptiveToolLabel(compact: compact))
                }
                .buttonStyle(CaptureActionStyle(prominent: editor.tool == style))
                .help(style.rawValue)
            }
            if !editor.timeline.masks.isEmpty {
                Menu("Masks (\(editor.timeline.masks.count))") {
                    ForEach(editor.timeline.masks) { mask in
                        Menu("\(mask.style.rawValue) · \(stamp(mask.interval.lowerBound)) – \(stamp(mask.interval.upperBound))") {
                            Button("Select Range") {
                                editor.selection = mask.interval
                                editor.seek(mask.interval.lowerBound)
                            }
                            Button("Remove", role: .destructive) { editor.apply(.remove(mask.id)) }
                        }
                    }
                }.fixedSize()
            }
            Spacer()
            Button { editor.extract(into: app) } label: {
                Label("Edit Frame", systemImage: "photo")
                    .labelStyle(AdaptiveToolLabel(compact: compact))
            }
            .help("Open this frame in the screenshot editor")
            Button("GIF…") { gifOptions = true }
                .fixedSize()
                .popover(isPresented: $gifOptions) { gifSettings }
            Button("Export MP4…") {
                editor.pause()
                exportOptions = true
            }
            .fixedSize()
            Button {
                editor.export(.delivery(editor.profile(.x)), app: app)
            } label: {
                Label("Export for X", systemImage: "arrow.up.right").fixedSize()
            }
            .buttonStyle(CaptureActionStyle(prominent: true))
            .help("Save an X Premium MP4 in Downloads. Nothing is posted.")
        }
        .buttonStyle(CaptureActionStyle())
        .disabled(editor.render == nil)
    }

    private func maskIcon(_ style: VideoMask.Style) -> String {
        switch style {
        case .blur: "drop"
        case .pixelate: "square.grid.3x3.fill"
        case .cover: "rectangle.fill"
        }
    }

    private var gifSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Looping GIF").font(.headline)
            Picker("Longest edge", selection: $edge) {
                ForEach([480, 640, 960], id: \.self) { Text("\($0) px") }
            }
            Picker("Frame rate", selection: $fps) {
                ForEach([5, 10, 20], id: \.self) { Text("\($0) fps") }
            }
            Text("Exports the full edited timeline without audio. Trim first for a shorter loop.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            Button("Export GIF to Downloads") {
                gifOptions = false
                editor.export(.gif(fps: fps, edge: edge), app: app)
            }
            .buttonStyle(CaptureActionStyle(prominent: true))
        }
        .frame(width: 255)
        .padding(18)
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button { editor.togglePlayback() } label: {
                Label(editor.playing ? "Pause" : "Play", systemImage: editor.playing ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly).frame(width: 32, height: 32)
                    .foregroundStyle(.white).background(Color.snapGradient, in: .circle)
            }
            .keyboardShortcut(.space, modifiers: [])
            Button { editor.seek(editor.position - 1.0 / 30) } label: {
                Label("Back 1/30 s", systemImage: "backward.frame.fill").labelStyle(.iconOnly)
            }
            Button { editor.seek(editor.position + 1.0 / 30) } label: {
                Label("Forward 1/30 s", systemImage: "forward.frame.fill").labelStyle(.iconOnly)
            }
            Text("\(stamp(editor.position)) / \(stamp(editor.duration))").monospacedDigit()
            Spacer()
            if let url = editor.saved {
                Button("Show Export in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.link)
            }
            Text("Selected  \(stamp(editor.selectedLength))").monospacedDigit().foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .disabled(editor.render == nil)
    }

    private var editActions: some View {
        HStack(spacing: 12) {
            Button("Set In") { editor.selection = editor.position..<editor.selection.upperBound }
                .disabled(editor.position >= editor.selection.upperBound)
            Text(stamp(editor.selection.lowerBound)).monospacedDigit()
            Text("–").foregroundStyle(.secondary)
            Text(stamp(editor.selection.upperBound)).monospacedDigit()
            Button("Set Out") { editor.selection = editor.selection.lowerBound..<editor.position }
                .disabled(editor.position <= editor.selection.lowerBound)
            Button("Select All") { editor.selection = 0..<editor.duration }
            Spacer()
            Button { editor.apply(.trim) } label: { Label("Keep Selection", systemImage: "crop") }
                .disabled(!editor.canEdit)
            Button { editor.apply(.cut) } label: { Label("Cut Selection", systemImage: "scissors") }
                .disabled(!editor.canEdit)
        }
        .buttonStyle(CaptureActionStyle())
    }

    private func stamp(_ seconds: Double) -> String {
        RecordingClock.formatted(seconds) + String(format: ".%02d", Int(seconds * 100) % 100)
    }
}

private struct AdaptiveToolLabel: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            if !compact { configuration.title }
        }
        .fixedSize()
        .accessibilityRepresentation { configuration.title }
    }
}

private struct TimeRuler: View {
    let duration: Double

    var body: some View {
        Canvas { context, size in
            guard duration.isFinite, duration > 0, size.width > 0 else { return }
            let minimum = duration / max(1, size.width / 90)
            let steps: [Double] = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
            let step = steps.first { $0 >= minimum } ?? ceil(minimum / 3600) * 3600
            let spacing = step / duration * size.width / 4
            for index in 0...Int(size.width / spacing) {
                let x = CGFloat(index) * spacing
                if index.isMultiple(of: 4) {
                    let value = Double(index / 4) * step
                    let label = step < 1 ? String(format: "%.2fs", value) : RecordingClock.formatted(value)
                    let text = Text(label).font(.caption2.monospacedDigit()).foregroundColor(.secondary)
                    context.draw(text, at: CGPoint(x: x, y: 7),
                                 anchor: index == 0 ? .leading : x > size.width - 26 ? .trailing : .center)
                } else {
                    context.fill(Path(CGRect(x: x, y: 6, width: 1, height: 5)), with: .color(.secondary.opacity(0.55)))
                }
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}

private struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

private struct MaskDrawing: View {
    let editor: VideoEditor
    @State private var box: CGRect?

    var body: some View {
        if let tool = editor.tool {
            GeometryReader { proxy in
                let bounds = CGRect(origin: .zero, size: proxy.size)
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { drag in
                            box = CGRect(origin: drag.startLocation, size: drag.translation).standardized.intersection(bounds)
                        }
                        .onEnded { _ in
                            defer { box = nil }
                            guard let box, box.width > 2, box.height > 2 else { return }
                            let rect = CGRect(x: box.minX / bounds.width, y: box.minY / bounds.height,
                                              width: box.width / bounds.width, height: box.height / bounds.height)
                            var sourceRect = rect
                            if let motion = editor.render?.motion {
                                guard let mapped = motion.frame(at: editor.position).sourceRect(rect) else { return }
                                sourceRect = mapped
                            }
                            editor.apply(.add(VideoMask(style: tool, rect: sourceRect, interval: editor.selection)))
                        })
                if let box {
                    Rectangle().fill(.black.opacity(0.35)).overlay { Rectangle().stroke(.white, lineWidth: 2) }
                        .frame(width: box.width, height: box.height).position(x: box.midX, y: box.midY)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

private struct Filmstrip: View {
    let editor: VideoEditor
    private enum Drag { case start, end, scrub }
    @State private var drag: Drag?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let scale = width / max(0.0001, editor.duration)
            let left = editor.selection.lowerBound * scale
            let right = editor.selection.upperBound * scale
            ZStack(alignment: .leading) {
                HStack(spacing: 1) {
                    ForEach(0..<12, id: \.self) { index in
                        Color.black.opacity(0.6)
                            .overlay {
                                if index < editor.frames.count {
                                    Image(decorative: editor.frames[index], scale: 1)
                                        .resizable().scaledToFill()
                                }
                            }
                            .clipped()
                    }
                }
                Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, left))
                Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, width - right)).offset(x: right)
                if let motion = editor.render?.motion {
                    Canvas { context, size in
                        for marker in motion.markers where !motion.style.disabledClicks.contains(marker.source) {
                            let dot = CGRect(x: marker.edited * scale - 3, y: 5, width: 6, height: 6)
                            context.fill(Path(ellipseIn: dot), with: .color(.yellow))
                        }
                    }
                }
                ForEach(editor.timeline.masks) { mask in
                    Rectangle().fill(.cyan)
                        .frame(width: (mask.interval.upperBound - mask.interval.lowerBound) * scale, height: 4)
                        .offset(x: mask.interval.lowerBound * scale, y: 26)
                }
                RoundedRectangle(cornerRadius: 6).strokeBorder(.yellow, lineWidth: 2)
                    .frame(width: max(0, right - left)).offset(x: left)
                handle.offset(x: left)
                handle.offset(x: right - 10)
                Rectangle().fill(.white).frame(width: 2).shadow(radius: 2)
                    .offset(x: editor.position * scale - 1)
            }
            .clipShape(.rect(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard editor.duration > 0 else { return }
                    let x = value.startLocation.x
                    if drag == nil {
                        let start = abs(x - left), end = abs(x - right)
                        drag = min(start, end) > 12 ? .scrub : (start < end ? .start : .end)
                    }
                    let time = min(editor.duration, max(0, value.location.x / scale))
                    switch drag {
                    case .start:
                        let start = min(time, max(0, editor.selection.upperBound - 0.05))
                        editor.selection = start..<editor.selection.upperBound
                        editor.seek(start)
                    case .end:
                        let end = max(time, min(editor.duration, editor.selection.lowerBound + 0.05))
                        editor.selection = editor.selection.lowerBound..<end
                        editor.seek(end)
                    default: editor.seek(time)
                    }
                }
                .onEnded { _ in drag = nil })
            .help("Drag the white playhead to scrub or move the yellow handles to select a range.")
        }
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 4).fill(.yellow).frame(width: 10)
            .overlay { Capsule().fill(.black.opacity(0.6)).frame(width: 2, height: 18) }
    }
}
