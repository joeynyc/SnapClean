import SwiftUI
import AppKit

struct MainWindow: View {
    @Environment(AppState.self) var appState

    var body: some View {
        ZStack {
            if appState.capture.showAnnotationCanvas, let image = appState.capture.capturedImage {
                AnnotationCanvasView(image: image)
            } else {
                GeometryReader { proxy in
                    ScrollView {
                        WelcomeView()
                            .frame(minHeight: proxy.size.height)
                            .background(LinearGradient(colors: [.indigo.opacity(0.09), .clear],
                                                       startPoint: .topLeading, endPoint: .center))
                            .background(VisualEffectView(material: .windowBackground, blendingMode: .behindWindow))
                    }
                }
            }
        }
        .frame(minWidth: 800, minHeight: 600)
        .background(
            WindowAccessor { window in
                guard let window else { return }
                if let current = appState.capture.mainWindow, current === window {
                    return
                }
                window.identifier = NSUserInterfaceItemIdentifier("MainWindow")
                appState.capture.mainWindow = window
            }
        )
        .alert(
            appState.capture.lastCaptureError?.alertTitle ?? "",
            isPresented: Binding(
                get: { appState.capture.lastCaptureError != nil },
                set: { if !$0 { appState.capture.lastCaptureError = nil } }
            ),
            presenting: appState.capture.lastCaptureError
        ) { error in
            if error == .permissionDenied {
                Button("Open Settings") {
                    appState.capture.openScreenCaptureSettings()
                }
            }
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.errorDescription ?? "")
        }
    }
}

private extension CaptureError {
    var alertTitle: String {
        switch self {
        case .recording: return "Screen Recording"
        case .permissionDenied: return "Screen Recording Permission Needed"
        case .captureFailed: return "Couldn’t Capture Screenshot"
        case .saveFailed: return "Couldn’t Save Screenshot"
        }
    }
}

struct AboutView: View {
    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Version \(version) (\(build))"
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 48))
                .foregroundStyle(.linearGradient(
                    colors: [.blue, .purple],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))

            VStack(spacing: 4) {
                Text("SnapClean")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text(versionText)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Text("Fast native screenshots with annotation, history, and pinning.")
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 320)

            Text("Copyright © 2026 SnapClean. All rights reserved.")
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.tertiary)
        }
        .padding(32)
        .frame(width: 420)
    }
}

struct WelcomeView: View {
    @Environment(AppState.self) var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 62, height: 62)
                    .accessibilityHidden(true)
                Text("SnapClean")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                Spacer()
                RecordingControls().frame(width: 210)
            }

            if appState.capture.screenCapturePermissionStatus != .granted {
                ScreenCapturePermissionNotice()
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("Take a Screenshot").font(.title3.bold())
                HStack(spacing: 16) {
                    CaptureButton(title: "Region", icon: "rectangle.dashed", tint: .blue,
                                  keyboard: appState.shortcut(for: .region).displayString) {
                        appState.startCapture(mode: .region)
                    }
                    CaptureButton(title: "Window", icon: "macwindow", tint: .purple,
                                  keyboard: appState.shortcut(for: .window).displayString) {
                        appState.startCapture(mode: .window)
                    }
                    CaptureButton(title: "Full Screen", icon: "desktopcomputer", tint: .teal,
                                  keyboard: appState.shortcut(for: .screen).displayString) {
                        appState.startCapture(mode: .screen)
                    }
                }
            }
            Divider()
            RecentHistoryView()
        }
        .frame(maxWidth: 900)
        .padding(40)
        .frame(maxWidth: .infinity)
        .onAppear {
            appState.capture.refreshScreenCapturePermissionStatus()
        }
    }
}

struct ScreenCapturePermissionNotice: View {
    @Environment(AppState.self) var appState

    private var title: String {
        switch appState.capture.screenCapturePermissionStatus {
        case .checking:
            return "Checking Screen Recording Access"
        case .unknown:
            return "Screen Recording Permission Needed"
        case .denied:
            return "Screen Recording Still Blocked"
        case .granted:
            return "Screen Recording Enabled"
        }
    }

    private var message: String {
        switch appState.capture.screenCapturePermissionStatus {
        case .checking:
            return "SnapClean is checking macOS permission state."
        case .unknown:
            return "Enable Screen Recording for SnapClean in System Settings to capture screenshots."
        case .denied:
            return "If SnapClean is already enabled, toggle it off and back on, then restart SnapClean."
        case .granted:
            return "SnapClean can capture your screen."
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: appState.capture.screenCapturePermissionStatus == .checking ? "arrow.triangle.2.circlepath" : "exclamationmark.shield")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Text(message)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
            }

            Spacer()

            HStack(spacing: 8) {
                Button("Recheck") {
                    appState.capture.recheckScreenCapturePermissionStatus()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Open Settings") {
                    appState.capture.openScreenCaptureSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.orange.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

struct CaptureButton: View {
    let title: String
    let icon: String
    let tint: Color
    let keyboard: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 33, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 86, height: 62)
                    .background(LinearGradient(colors: [tint, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: .rect(cornerRadius: 14))
                    .shadow(color: tint.opacity(0.23), radius: 10, y: 5)
                    .padding(.bottom, 6)
                Text(title).font(.system(size: 16, weight: .semibold, design: .rounded))
                Text(keyboard)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.primary.opacity(0.06), in: .rect(cornerRadius: 6))
            }
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
            .background(hovered ? tint.opacity(0.1) : Color.primary.opacity(0.035), in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(hovered ? tint : .primary.opacity(0.1)) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct RecentHistoryView: View {
    @Environment(AppState.self) var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Recent Captures").font(.title3.bold())
                Spacer()
                Button("View All") { openWindow(id: SnapCleanWindowID.history) }
                    .buttonStyle(.link)
            }
            if appState.history.screenshotHistory.isEmpty {
                Label("Your screenshots and recordings will appear here.", systemImage: "photo.on.rectangle")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 110)
                    .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12))
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 5)) {
                    ForEach(appState.history.screenshotHistory.prefix(5)) { item in
                        HistoryThumbnailView(item: item)
                    }
                }
            }
        }
    }
}

struct HistoryThumbnailView: View {
    @Environment(\.openWindow) private var openWindow
    let item: ScreenshotItem
    @Environment(AppState.self) var appState
    @State private var thumbnailImage: NSImage?

    var body: some View {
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
            VStack(spacing: 4) {
                Color.secondary.opacity(0.1)
                    .aspectRatio(1.55, contentMode: .fit)
                    .overlay {
                        if let thumbnailImage {
                            Image(nsImage: thumbnailImage).resizable().scaledToFill()
                        }
                    }
                    .clipShape(.rect(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.1)) }
                Text(item.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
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
    }
}

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

#Preview {
    MainWindow()
        .environment(AppState())
}
