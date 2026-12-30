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
    }

    /// Saves run in the background, so quitting waits for them and their History entries. The wait
    /// is limited: a disk that stopped responding leads to a question instead of a hang.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        appState.finishSavesBeforeQuit { [self] unsavedCount in
            let quits = unsavedCount == 0 || confirmQuit(losing: unsavedCount)
            if !quits {
                appState.cancelQuit()
            }
            sender.reply(toApplicationShouldTerminate: quits)
        }
        return .terminateLater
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

        for mode in CaptureMode.allCases {
            let shortcut = appState.shortcut(for: mode)
            HotkeyManager.shared.register(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
                Task { @MainActor in
                    self?.appState.startCapture(mode: mode)
                }
            }
        }
    }
}
