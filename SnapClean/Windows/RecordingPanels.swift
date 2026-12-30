import SwiftUI

@MainActor
final class RecordingPanels {
    private var panels: [NSPanel] = []
    private var moveObserver: NSObjectProtocol?

    func show(for target: RecordingTarget, state: AppState, excludeControls: @escaping (CGRect) -> Void) {
        hide()
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        var screen = screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? primary
        var regionFrame: CGRect?
        if case .display(let frame, let region) = target {
            func cocoa(_ rect: CGRect) -> CGRect {
                CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
            }
            screen = screens.first { $0.frame == cocoa(frame) } ?? screen
            if let region {
                let bounds = cocoa(region)
                regionFrame = bounds
                let outline = panel(frame: bounds.insetBy(dx: -2, dy: -2))
                outline.ignoresMouseEvents = true
                outline.contentView = NSHostingView(rootView: RecordingOutline(state: state.recording))
                outline.orderFrontRegardless()
            }
        }
        let visible = screen.visibleFrame
        let size = CGSize(width: 232, height: 52)
        var origin = CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 20)
        if let regionFrame {
            origin.x = max(visible.minX, min(regionFrame.midX - size.width / 2, visible.maxX - size.width))
            if regionFrame.minY - size.height - 10 >= visible.minY {
                origin.y = regionFrame.minY - size.height - 10
            } else if regionFrame.maxY + 10 + size.height <= visible.maxY {
                origin.y = regionFrame.maxY + 10
            }
        }
        let controls = panel(frame: CGRect(origin: origin, size: size))
        controls.isMovableByWindowBackground = true
        controls.hasShadow = true
        controls.contentView = NSHostingView(rootView: RecordingBar(app: state))
        let primaryHeight = primary.frame.maxY
        excludeControls(CaptureGeometry.displayRect(fromCocoa: controls.frame, primaryScreenHeight: primaryHeight))
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification,
            object: controls, queue: .main) { [weak controls] _ in
                MainActor.assumeIsolated {
                    guard let controls else { return }
                    excludeControls(CaptureGeometry.displayRect(fromCocoa: controls.frame, primaryScreenHeight: primaryHeight))
                }
            }
        controls.orderFrontRegardless()
    }

    private func panel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panels.append(panel)
        return panel
    }

    func hide() {
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        moveObserver = nil
        for panel in panels {
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll()
    }
}

private struct RecordingOutline: View {
    let state: RecordingState
    var body: some View {
        Rectangle()
            .strokeBorder(state.phase == .paused ? Color.orange : .red,
                          style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
    }
}

private struct RecordingBar: View {
    let app: AppState

    var body: some View {
        let paused = app.recording.phase == .paused
        HStack(spacing: 12) {
            Image(systemName: "circle.grid.2x2.fill")
                .foregroundStyle(.secondary)
            Circle().fill(paused ? .orange : .red).frame(width: 9, height: 9)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(app.recording.clock.elapsed(at: RecordingClock.now))
                    .font(.system(.body, design: .monospaced).weight(.semibold))
            }
            Spacer(minLength: 0)
            Button { app.toggleRecordingPause() } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill").frame(width: 26, height: 30)
            }
            .help(paused ? "Resume recording" : "Pause recording")
            Button { app.stopRecording() } label: {
                Image(systemName: "stop.circle.fill").font(.title).foregroundStyle(.red)
            }
            .help("Stop and save")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(width: 232, height: 52)
        .background(.regularMaterial, in: Capsule())
    }
}
