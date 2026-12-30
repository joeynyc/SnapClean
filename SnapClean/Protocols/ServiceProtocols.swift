import AppKit
import CoreGraphics

// MARK: - Screen Capture Protocol

/// Abstracts screen capture operations for testability.
/// Inject a mock conforming to this protocol in tests.
protocol ScreenCapturing {
    func captureRegion(rect: CGRect) async -> NSImage?
    func captureFullScreen() async -> NSImage?
    func captureWindowByID(_ windowID: CGWindowID) async -> NSImage?
    func getWindowList() async -> [(id: CGWindowID, name: String, bounds: CGRect)]
    /// Encodes and writes a PNG named after `date`, returning its path or nil on failure.
    /// Called on a background thread (see `ScreenshotSaveQueue`).
    func saveImage(_ image: NSImage, to folder: URL?, date: Date) -> String?
    func copyToClipboard(_ image: NSImage)
    /// Same as `copyToClipboard(_:)` but encodes off the calling actor.
    func copyToClipboardInBackground(_ image: NSImage) async
    func openInFinder(_ path: String)
}

extension ScreenCapturing {
    // Default for conformers (e.g. test mocks) that have no background path.
    func copyToClipboardInBackground(_ image: NSImage) async {
        copyToClipboard(image)
    }
}

// MARK: - History Persistence Protocol

/// Abstracts screenshot history persistence for testability.
/// Inject a mock conforming to this protocol in tests.
protocol HistoryPersisting {
    var saveDirectory: URL { get }
    func saveHistory(_ history: [ScreenshotItem])
    /// True while a `saveHistory` call hasn't reached the disk yet.
    var hasUnwrittenHistory: Bool { get }
    func loadHistory() async -> [ScreenshotItem]
    /// Deletes files, skipping any outside the app-owned store (see `isPathAllowed`).
    func removeFiles(atPaths paths: [String])
    /// Moves a file to the Trash; used when the user explicitly deletes a history item.
    func trashFile(atPath path: String)
    func isPathAllowed(_ path: String) -> Bool
    /// Location of an item's JPEG thumbnail inside the store's `Thumbnails/` folder.
    func thumbnailURL(for id: UUID) -> URL
    /// Writes an item's thumbnail file; returns once it is on disk.
    func saveThumbnail(_ data: Data, for id: UUID) async
    func removeThumbnails(for ids: [UUID])
}

extension HistoryPersisting {
    // Default for conformers (e.g. test mocks) that write synchronously or not at all.
    var hasUnwrittenHistory: Bool { false }

    // Defaults for conformers (e.g. test mocks) that keep no thumbnails.
    func thumbnailURL(for id: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SnapCleanThumbnails/\(id.uuidString).jpg")
    }
    func saveThumbnail(_ data: Data, for id: UUID) async {}
    func removeThumbnails(for ids: [UUID]) {}
}

// MARK: - Hotkey Registration Protocol

/// Abstracts global hotkey registration for testability.
protocol HotkeyRegistering {
    func register(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, action: @escaping () -> Void)
    func unregister(keyCode: UInt16)
    func unregisterAll()
}
