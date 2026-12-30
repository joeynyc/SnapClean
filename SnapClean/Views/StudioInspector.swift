import SwiftUI
import UniformTypeIdentifiers

struct StudioInspector: View {
    let editor: VideoEditor
    @State private var style: StudioStyle
    private enum Section: String, CaseIterable { case frame = "Frame", motion = "Motion", clicks = "Clicks" }
    @State private var section = Section.frame
    @State private var choosePhoto = false

    init(editor: VideoEditor, style: StudioStyle) {
        self.editor = editor
        _style = State(initialValue: style)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("Studio", systemImage: "sparkles").font(.title3.bold())
                .padding(.horizontal, 16).padding(.top, 16)
            Picker("Studio controls", selection: $section) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden().pickerStyle(.segmented).padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch section {
                    case .frame: frameSettings
                    case .motion: motionSettings
                    case .clicks: clickSettings
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            Divider()
            Button {
                editor.apply(.style(style))
            } label: {
                Text(style == editor.timeline.studio ? "Style Applied" : "Apply Style")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CaptureActionStyle(prominent: true))
            .disabled(style == editor.timeline.studio || (style.background == .photo && style.photoID == nil))
            .padding(.horizontal, 14).padding(.top, 12)
            Button("Restore Original Timeline") { editor.apply(.restore) }
                .buttonStyle(.link).font(.caption)
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .help("Restore all footage and reset the style and masks. You can undo this.")
        }
        .frame(width: 258)
        .background(.bar)
        .tint(.indigo)
        .onChange(of: editor.timeline.studio) { _, value in
            if let value { style = value }
        }
    }

    @ViewBuilder private var motionSettings: some View {
        Label("Camera", systemImage: "viewfinder").font(.headline)
        control("Auto zoom", value: $style.zoom, range: 1...2.5, label: String(format: "%.2f×", style.zoom))
        control("Hold", value: $style.hold, range: 0.3...3, label: String(format: "%.1f s", style.hold))
        Divider()
        Toggle("Smooth cursor", isOn: $style.smoothing).toggleStyle(.switch)
        Toggle("Click ripples", isOn: $style.ripples).toggleStyle(.switch)
        control("Cursor", value: $style.cursorSize, range: 0...3, label: style.cursorSize == 0 ? "Off" : String(format: "%.1f×", style.cursorSize))
    }

    @ViewBuilder private var frameSettings: some View {
        Text("Background").font(.headline)
        HStack(spacing: 8) {
            ForEach([StudioStyle.Background.dusk, .ocean, .ember], id: \.self) { preset in
                let colors = StudioStyle(background: preset).colors
                let selected = style.background == preset
                Button { style.background = preset } label: {
                    VStack(spacing: 5) {
                        LinearGradient(colors: [Self.rgb(colors.0), Self.rgb(colors.1)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .frame(height: 44)
                            .clipShape(.rect(cornerRadius: 7))
                            .overlay {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.white).shadow(radius: 3)
                                }
                            }
                        Text(preset.rawValue).font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        Picker("Background", selection: $style.background) {
            ForEach(StudioStyle.Background.allCases, id: \.self) { Text($0.rawValue) }
        }
        .labelsHidden()
        if style.background == .solid || style.background == .gradient {
            HStack {
                ColorPicker("Color", selection: color($style.firstColor), supportsOpacity: false)
                if style.background == .gradient {
                    ColorPicker("End", selection: color($style.secondColor), supportsOpacity: false)
                }
            }
        }
        if style.background == .photo {
            Button(style.photoID == nil ? "Choose Image…" : "Change Image…") { choosePhoto = true }
                .fileImporter(isPresented: $choosePhoto, allowedContentTypes: [.image]) { result in
                    Task {
                        do {
                            let url = try result.get()
                            style.photoID = try await StudioBackdrop.store(url, in: editor.document)
                        } catch { editor.error = error.localizedDescription }
                    }
                }
        }
        Divider()
        control("Padding", value: $style.padding, range: 0...0.2)
        control("Corners", value: $style.radius, range: 0...0.12)
        control("Shadow", value: $style.shadow, range: 0...1)
    }

    @ViewBuilder private var clickSettings: some View {
        Text("Click zooms").font(.headline)
        if let motion = editor.render?.motion, !motion.markers.isEmpty {
            Text("Jump to a click or turn off its zoom.").font(.caption).foregroundStyle(.secondary)
            LazyVStack {
                ForEach(motion.markers, id: \.source) { marker in
                    HStack {
                        Button {
                            editor.seek(marker.edited)
                        } label: {
                            Label(RecordingClock.formatted(marker.edited) + String(format: ".%02d", Int(marker.edited * 100) % 100),
                                  systemImage: "scope").monospacedDigit()
                        }.buttonStyle(.plain)
                        Spacer()
                        Toggle("Zoom", isOn: Binding(get: {
                            !style.disabledClicks.contains(marker.source)
                        }, set: { enabled in
                            if enabled { style.disabledClicks.remove(marker.source) }
                            else { style.disabledClicks.insert(marker.source) }
                            var current = motion.style
                            current.disabledClicks = style.disabledClicks
                            editor.apply(.style(current))
                        }))
                        .toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
        } else {
            Text("No clicks in this recording.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private static func rgb(_ v: UInt32) -> Color {
        Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }

    private func control(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, label: String? = nil) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text(label ?? value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption.monospacedDigit()).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.primary.opacity(0.07), in: .rect(cornerRadius: 5))
            }
            Slider(value: value, in: range).accessibilityLabel(title)
        }
    }

    private func color(_ rgb: Binding<UInt32>) -> Binding<Color> {
        Binding(get: {
            Self.rgb(rgb.wrappedValue)
        }, set: { value in
            guard let c = NSColor(value).usingColorSpace(.sRGB) else { return }
            func channel(_ v: CGFloat) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
            rgb.wrappedValue = (channel(c.redComponent) << 16) | (channel(c.greenComponent) << 8) | channel(c.blueComponent)
        })
    }
}
