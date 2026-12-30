import SwiftUI
import AVFoundation

// MARK: - HistoryState

@Observable @MainActor
final class HistoryState {
    var screenshotHistory: [ScreenshotItem] = []
    let historyManager: HistoryPersisting
    /// Bumped when an item's thumbnail file is written, so views reload it.
    private(set) var thumbnailRevisions: [UUID: Int] = [:]
    @ObservationIgnored private var thumbnailTasks: [UUID: Task<Void, Never>] = [:]

    init(historyManager: HistoryPersisting = ScreenshotHistoryManager()) {
        self.historyManager = historyManager
    }

    var hasPendingThumbnails: Bool { !thumbnailTasks.isEmpty }

    func addToHistory(path: String, image: NSImage, date: Date = Date(), limit: Int) {
        insert(ScreenshotItem(date: date, filePath: path), image: image, limit: limit)
    }

    func addRecording(_ url: URL, limit: Int) async {
        let asset = AVURLAsset(url: StudioProject.movie(url))
        let duration = try? await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 300, height: 200)
        let frame = try? await generator.image(at: .zero)
        let image = frame.map { NSImage(cgImage: $0.image, size: .zero) }
        let item = ScreenshotItem(filePath: url.path, duration: duration?.isFinite == true ? duration : nil)
        insert(item, image: image, limit: limit)
        await thumbnailTasks[item.id]?.value
    }

    private func insert(_ item: ScreenshotItem, image: NSImage?, limit: Int) {
        let itemID = item.id
        screenshotHistory.insert(item, at: 0)
        let removed = trimHistoryToLimit(limit: limit)
        // history.json holds metadata only, so it is written once per capture.
        historyManager.saveHistory(screenshotHistory)
        if !removed.isEmpty {
            historyManager.removeFiles(atPaths: removed.map(\.filePath))
            historyManager.removeThumbnails(for: removed.map(\.id))
        }

        guard let image else { return }
        let source = SendableImage(image: image)
        thumbnailTasks[itemID] = Task { @MainActor [weak self] in
            let data = await Task.detached(priority: .utility) {
                source.image.jpegThumbnailData(maxSize: NSSize(width: 300, height: 200))
            }.value
            guard let self else { return }
            defer { self.thumbnailTasks[itemID] = nil }
            guard let data, self.screenshotHistory.contains(where: { $0.id == itemID }) else { return }
            await self.historyManager.saveThumbnail(data, for: itemID)
            // The item may have been trimmed or deleted while the file was being written.
            if self.screenshotHistory.contains(where: { $0.id == itemID }) {
                self.thumbnailRevisions[itemID, default: 0] += 1
            } else {
                self.historyManager.removeThumbnails(for: [itemID])
            }
        }
    }

    /// Waits for in-flight thumbnail generation (used by tests).
    func waitForPendingThumbnails() async {
        for task in Array(thumbnailTasks.values) { await task.value }
    }

    func loadHistory(limit: Int) async {
        screenshotHistory = await historyManager.loadHistory()
        let removed = trimHistoryToLimit(limit: limit)
        historyManager.saveHistory(screenshotHistory)
        if !removed.isEmpty {
            historyManager.removeFiles(atPaths: removed.map(\.filePath))
            historyManager.removeThumbnails(for: removed.map(\.id))
        }
    }

    func clearHistory() {
        let removed = screenshotHistory
        screenshotHistory.removeAll()
        historyManager.saveHistory([])
        historyManager.removeFiles(atPaths: removed.map(\.filePath))
        historyManager.removeThumbnails(for: removed.map(\.id))
    }

    func deleteHistoryItem(_ item: ScreenshotItem) {
        screenshotHistory.removeAll { $0.id == item.id }
        historyManager.saveHistory(screenshotHistory)
        historyManager.trashFile(atPath: item.filePath)
        historyManager.removeThumbnails(for: [item.id])
    }

    private func trimHistoryToLimit(limit: Int) -> [ScreenshotItem] {
        guard screenshotHistory.count > limit else { return [] }
        let overflow = Array(screenshotHistory.suffix(from: limit))
        screenshotHistory.removeLast(overflow.count)
        return overflow
    }
}

/// Hands an NSImage to a background task; the image is only read there.
struct SendableImage: @unchecked Sendable {
    let image: NSImage

    init(image: NSImage) {
        self.image = image
    }

    /// Wraps the same pixels in a new NSImage, so the background work can't race with views that are
    /// drawing `original`. Falls back to `original` when it has no pixels.
    init(copying original: NSImage) {
        let cgImage = original.cgImage(forProposedRect: nil, context: nil, hints: nil)
        image = cgImage.map { NSImage(cgImage: $0, size: original.size) } ?? original
    }
}
