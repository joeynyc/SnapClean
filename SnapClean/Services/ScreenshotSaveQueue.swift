import AppKit
import os

/// Encodes and writes screenshots off the main thread, one at a time and in the order they were
/// requested, so files from the same second are numbered in capture order.
@Observable @MainActor
final class ScreenshotSaveQueue {
    private struct Save {
        let image: NSImage
        let completion: (String?) -> Void
    }

    /// Requested saves whose completion hasn't run yet, oldest first.
    private var pending: [Save] = []
    @ObservationIgnored private let queue = DispatchQueue(label: "com.snapclean.save", qos: .userInitiated)
    /// Results not yet delivered, in the same order as `pending`. Nil is a failed save.
    @ObservationIgnored private let results = OSAllocatedUnfairLock(initialState: [String?]())

    var pendingCount: Int { pending.count }

    func isSaving(_ image: NSImage) -> Bool {
        pending.contains { $0.image === image }
    }

    /// `completion` runs on the main thread with the file's path, or nil if the save failed.
    func save(
        _ image: NSImage,
        to folder: URL,
        date: Date,
        using screenCapture: ScreenCapturing,
        completion: @escaping (String?) -> Void
    ) {
        pending.append(Save(image: image, completion: completion))
        let source = SendableImage(copying: image)
        queue.async { [self, results] in
            let path = autoreleasepool { screenCapture.saveImage(source.image, to: folder, date: date) }
            results.withLock { $0.append(path) }
            DispatchQueue.main.async { self.deliverResults() }
        }
    }

    /// Runs the completions of finished saves. Quitting calls this directly, so it never depends on
    /// the main queue being serviced.
    func deliverResults() {
        while let path = results.withLock({ $0.isEmpty ? nil : .some($0.removeFirst()) }) {
            pending.removeFirst().completion(path)
        }
    }
}
