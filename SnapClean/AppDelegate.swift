import SwiftUI

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    /// Owned here rather than by a window so global hotkeys work even when the main window was never opened.
    let appState = AppState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        appState.onHotkeysChanged = { [weak self] in
            self?.registerHotkeys()
        }
        registerHotkeys()
        appState.recording.recoverable = RecordingRecovery.candidates()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard appState.recording.needsFinalization else {
            finishSavesThenReply(to: sender)
            return .terminateLater
        }
        appState.recording.onFinishedForQuit = { [self] isSaved in
            if isSaved {
                finishSavesThenReply(to: sender)
            } else {
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        appState.stopRecording()
        return .terminateLater
    }

    /// Saves run in the background, so quitting waits for them and their History entries. The wait
    /// is limited: a disk that stopped responding leads to a question instead of a hang.
    private func finishSavesThenReply(to sender: NSApplication) {
        appState.finishSavesBeforeQuit { [self] unsavedCount in
            let quits = unsavedCount == 0 || confirmQuit(losing: unsavedCount)
            if !quits {
                appState.cancelQuit()
            }
            sender.reply(toApplicationShouldTerminate: quits)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.unregisterAll()
    }

    private func confirmQuit(losing unsavedCount: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = unsavedCount == 1
            ? "A Screenshot Hasn’t Been Saved"
            : "\(unsavedCount) Screenshots Haven’t Been Saved"
        alert.informativeText = "SnapClean couldn’t save to \(appState.history.historyManager.saveDirectory.path). "
            + "If you quit now, unsaved screenshots are lost."
        alert.addButton(withTitle: "Don’t Quit")
        alert.addButton(withTitle: "Quit Anyway")
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func registerHotkeys() {
        HotkeyManager.shared.unregisterAll()
        guard !appState.isRecordingShortcut else { return }

        for mode in HotkeyAction.allCases {
            let shortcut = appState.shortcut(for: mode)
            HotkeyManager.shared.register(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
                Task { @MainActor in
                    guard let state = self?.appState else { return }
                    switch mode {
                    case .region: state.startCapture(mode: .region)
                    case .window: state.startCapture(mode: .window)
                    case .screen: state.startCapture(mode: .screen)
                    case .record:
                        if state.recording.canStop { state.stopRecording() }
                        else if !state.recording.isBusy && !state.capture.isCapturing {
                            state.recording.openSetup?()
                            NSApp.activate()
                        }
                    case .pause: state.toggleRecordingPause()
                    }
                }
            }
        }
    }
}
