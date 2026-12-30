import SwiftUI

struct HistoryPanel: View {
    @Environment(AppState.self) var appState

    private enum Filter: String, CaseIterable { case all = "All", images = "Screenshots", movies = "Recordings", studio = "Studio" }
    @State private var filter = Filter.all

    private var items: [ScreenshotItem] {
        appState.history.screenshotHistory.filter { item in
            switch filter {
            case .all: true
            case .images: !item.isRecording
            case .movies: item.isRecording
            case .studio: item.isStudio
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("History")
                    .font(.system(size: 18, weight: .bold, design: .rounded))

                Spacer()

                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 345)
                Text("\(items.count)")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            // Content
            if items.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)

                    Text("No captures here yet")
                        .font(.system(size: 16, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)

                    Text("New screenshots and recordings appear in History.")
                        .font(.system(size: 13, weight: .regular, design: .rounded))
                        .foregroundStyle(.secondary.opacity(0.8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [
                        GridItem(.flexible()),
                        GridItem(.flexible()),
                        GridItem(.flexible())
                    ], spacing: 16) {
                        ForEach(items) { item in
                            HistoryItemView(item: item)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .frame(minWidth: 540, idealWidth: 620, minHeight: 480, idealHeight: 560)
    }
}

struct HistoryItemView: View {
    @Environment(\.openWindow) private var openWindow
    let item: ScreenshotItem
    @Environment(AppState.self) var appState
    @State private var thumbnailImage: NSImage?

    var body: some View {
        VStack(spacing: 8) {
            // Thumbnail
            Button {
                if item.isRecording {
                    openWindow(id: SnapCleanWindowID.editor, value: URL(fileURLWithPath: item.filePath))
                    return
                }
                Task {
                    let path = item.filePath
                    let loaded = await Task.detached(priority: .userInitiated) { NSImage(contentsOfFile: path) }.value
                    if let image = loaded {
                        appState.pinToScreen(image, sourcePath: path)
                    }
                }
            } label: {
                if let nsImage = thumbnailImage {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.secondary.opacity(0.1))
                        .frame(maxWidth: .infinity)
                        .frame(height: 80)
                        .overlay(
                            Image(systemName: "photo")
                                .font(.system(size: 24))
                                .foregroundStyle(.secondary)
                        )
                }
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) { RecordingBadge(item: item) }
            .onDrag { ScreenshotDragItem.provider(forSavedFileAtPath: item.filePath) }
            // New items get their thumbnail file shortly after they appear; the revision triggers a reload.
            .task(id: appState.history.thumbnailRevisions[item.id] ?? 0) {
                let url = appState.history.historyManager.thumbnailURL(for: item.id)
                thumbnailImage = await Task.detached(priority: .utility) { NSImage(contentsOf: url) }.value
            }

            // Info
            VStack(spacing: 2) {
                Text(item.date, style: .date)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.primary)

                Text(item.date, style: .time)
                    .font(.system(size: 10, weight: .regular, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            // Actions
            HStack(spacing: 2) {
                if item.isRecording && !item.isStudio {
                    ActionIconButton(icon: "play.fill", tooltip: "Open in Default Player") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: item.filePath))
                    }
                }
                ActionIconButton(icon: "doc.on.doc", tooltip: item.isStudio ? "Copy Project Including Original" : "Copy") {
                    if item.isRecording {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([URL(fileURLWithPath: item.filePath) as NSURL])
                        return
                    }
                    Task {
                        let path = item.filePath
                        let loaded = await Task.detached(priority: .userInitiated) { NSImage(contentsOfFile: path) }.value
                        if let image = loaded {
                            appState.capture.screenCapture.copyToClipboard(image)
                        }
                    }
                }

                ActionIconButton(icon: "arrow.right.doc.on.clipboard", tooltip: "Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.filePath, forType: .string)
                }

                ActionIconButton(icon: "folder", tooltip: "Show in Finder") {
                    appState.capture.screenCapture.openInFinder(item.filePath)
                }

                ActionIconButton(icon: "trash", tooltip: "Delete") {
                    appState.history.deleteHistoryItem(item)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(NSColor.controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }
}

struct ActionIconButton: View {
    let icon: String
    let tooltip: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? Color.accentColor : .secondary)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(isHovered ? Color.accentColor.opacity(0.1) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }
}

#Preview {
    HistoryPanel()
        .environment(AppState())
}

struct RecordingBadge: View {
    let item: ScreenshotItem

    var body: some View {
        if item.isRecording {
            Label(item.duration.map(RecordingClock.formatted) ?? "Video", systemImage: item.isStudio ? "sparkles" : "play.fill")
                .font(.caption2.bold().monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.black.opacity(0.75), in: Capsule())
                .padding(4)
                .allowsHitTesting(false)
        }
    }
}
