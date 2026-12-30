import SwiftUI
import AppKit
import ScreenCaptureKit
import os

let appLogger = Logger(subsystem: "com.snapclean.app", category: "app")

// MARK: - AppState (Coordinator)

@Observable @MainActor
final class AppState {
    let recording = RecordingState()
    let capture: CaptureState
    let annotations: AnnotationState
    let history: HistoryState

    var showPinWindow = false {
        didSet { updatePinWindow() }
    }
    var pinnedImage: NSImage?
    /// File backing the pinned image: set when pinned from History or after the first save, nil for an unsaved editor image.
    private(set) var pinnedSourcePath: String?
    var isTransparentBackground = false {
        didSet { pinWindowController.setTransparentBackground(isTransparentBackground) }
    }

    // Preferences (stored properties synced to UserDefaults via didSet)
    var copyAfterCapture: Bool = false {
        didSet { UserDefaults.standard.set(copyAfterCapture, forKey: "copyAfterCapture") }
    }
    var showPreviewAfterCapture: Bool = true {
        didSet { UserDefaults.standard.set(showPreviewAfterCapture, forKey: "showPreviewAfterCapture") }
    }
    var timerDuration: Int = 3 {
        didSet { UserDefaults.standard.set(timerDuration, forKey: "timerDuration") }
    }
    /// Editor or floating thumbnail; only used while `showPreviewAfterCapture` is on.
    var afterCaptureAction: AfterCaptureAction = .openEditor {
        didSet { afterCaptureAction.store(in: .standard) }
    }
    /// The post-capture thumbnail shown when `afterCaptureAction` is `.floatingThumbnail`.
    let floatingThumbnail: FloatingThumbnailState
    /// Custom global shortcuts; modes without an entry use `HotkeyShortcut.defaultShortcut(for:)`.
    private(set) var shortcuts: [HotkeyAction: HotkeyShortcut] = [:]
    /// While true, global hotkeys are unregistered so the shortcut recorder receives every key press.
    var isRecordingShortcut = false {
        didSet { onHotkeysChanged?() }
    }
    /// Set by AppDelegate to re-register global hotkeys when shortcuts change.
    @ObservationIgnored var onHotkeysChanged: (() -> Void)?

    var historyLimit: Int = 50 {
        didSet {
            let clamped = min(max(historyLimit, 1), 1000)
            if historyLimit != clamped {
                historyLimit = clamped
                return
            }
            UserDefaults.standard.set(historyLimit, forKey: "historyLimit")
        }
    }

    /// Every save goes through this queue, so files and History entries land in capture order.
    let saveQueue = ScreenshotSaveQueue()
    /// Captures whose save failed, kept until the editor is free to show them.
    @ObservationIgnored private(set) var unsavedCaptures: [NSImage] = []
    @ObservationIgnored private var hasUnshownSaveError = false
    @ObservationIgnored private var saveFailureCount = 0
    /// Pinned image to show in Finder once its save lands.
    @ObservationIgnored private var imageToReveal: NSImage?
    @ObservationIgnored private(set) var isQuitting = false

    /// The launch-time history load (awaited by tests).
    @ObservationIgnored private(set) var historyLoadTask: Task<Void, Never>?
    @ObservationIgnored private var captureTimer: Timer?
    @ObservationIgnored private let pinWindowController = PinWindowController()

    init(screenCapture: ScreenCapturing = ScreenCaptureService(),
         historyManager: HistoryPersisting = ScreenshotHistoryManager(),
         thumbnailPresenter: FloatingThumbnailPresenting? = nil) {
        self.capture = CaptureState(screenCapture: screenCapture)
        self.annotations = AnnotationState()
        self.history = HistoryState(historyManager: historyManager)
        self.floatingThumbnail = FloatingThumbnailState(
            presenter: thumbnailPresenter ?? FloatingThumbnailWindowController()
        )

        // Load preferences from UserDefaults
        self.copyAfterCapture = UserDefaults.standard.bool(forKey: "copyAfterCapture")
        self.showPreviewAfterCapture = UserDefaults.standard.object(forKey: "showPreviewAfterCapture") == nil
            ? true : UserDefaults.standard.bool(forKey: "showPreviewAfterCapture")
        self.timerDuration = UserDefaults.standard.object(forKey: "timerDuration") == nil
            ? 3 : max(UserDefaults.standard.integer(forKey: "timerDuration"), 0)
        self.afterCaptureAction = AfterCaptureAction.load(from: .standard)
        let rawLimit = UserDefaults.standard.integer(forKey: "historyLimit")
        self.historyLimit = rawLimit > 0 ? rawLimit : 50
        for mode in HotkeyAction.allCases {
            if let data = UserDefaults.standard.data(forKey: Self.shortcutDefaultsKey(for: mode)),
               let shortcut = try? JSONDecoder().decode(HotkeyShortcut.self, from: data) {
                shortcuts[mode] = shortcut
            }
        }

        // A screenshot shortcut saved before recording existed may own F4 or F5.
        // Keep the user's binding and give only the new action a free combination.
        for action in [HotkeyAction.record, .pause] where shortcuts[action] == nil {
            let preferred = shortcut(for: action)
            let taken = HotkeyAction.allCases.filter { $0 != action }.map { shortcut(for: $0) }
            guard taken.contains(where: { $0.keyCode == preferred.keyCode && $0.modifiers == preferred.modifiers }) else { continue }
            for modifiers: NSEvent.ModifierFlags in [[.control, .shift], [.option, .shift], [.command, .option], [.control, .command]] {
                if !taken.contains(where: { $0.keyCode == preferred.keyCode && $0.modifiers == modifiers }) {
                    shortcuts[action] = HotkeyShortcut(keyCode: preferred.keyCode, modifiers: modifiers, key: preferred.key)
                    break
                }
            }
        }

        historyLoadTask = Task { @MainActor in
            await history.loadHistory(limit: historyLimit)
        }
        setupNotifications()
        capture.refreshScreenCapturePermissionStatus()
        pinWindowController.onClose = { [weak self] in
            self?.closePinnedImage()
        }
        pinWindowController.setTransparentBackground(isTransparentBackground)
        floatingThumbnail.actions = self
        capture.onCaptureOrEditorEnded = { [weak self] in
            // Later, because a finished capture is about to open the editor itself.
            DispatchQueue.main.async { self?.showUnsavedCaptures() }
        }
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.capture.refreshScreenCapturePermissionStatus()
            }
        }
    }

    // MARK: - Shortcuts

    func shortcut(for mode: HotkeyAction) -> HotkeyShortcut {
        shortcuts[mode] ?? HotkeyShortcut.defaultShortcut(for: mode)
    }

    /// Assigns a shortcut, returning false if another capture mode already uses it.
    @discardableResult
    func setShortcut(_ shortcut: HotkeyShortcut, for mode: HotkeyAction) -> Bool {
        let isTaken = HotkeyAction.allCases.contains { other in
            other != mode
                && self.shortcut(for: other).keyCode == shortcut.keyCode
                && self.shortcut(for: other).modifiers == shortcut.modifiers
        }
        guard !isTaken else { return false }

        shortcuts[mode] = shortcut
        if let data = try? JSONEncoder().encode(shortcut) {
            UserDefaults.standard.set(data, forKey: Self.shortcutDefaultsKey(for: mode))
        }
        onHotkeysChanged?()
        return true
    }

    func resetShortcuts() {
        shortcuts.removeAll()
        for mode in HotkeyAction.allCases {
            UserDefaults.standard.removeObject(forKey: Self.shortcutDefaultsKey(for: mode))
        }
        onHotkeysChanged?()
    }

    private static func shortcutDefaultsKey(for mode: HotkeyAction) -> String {
        "hotkey.\(mode.rawValue)"
    }

    // MARK: - Cross-cutting Methods

    func startCapture(mode: CaptureMode) {
        guard !recording.isBusy, !isQuitting else { return }
        Task { @MainActor in
            await startCaptureAfterPermissionCheck(mode: mode)
        }
    }

    private func startCaptureAfterPermissionCheck(mode: CaptureMode) async {
        if await capture.hasUsableScreenCaptureAccess() {
            beginCapture(mode: mode)
            return
        }

        if !capture.requestScreenCaptureAccess() {
            capture.lastCaptureError = .permissionDenied
            appLogger.warning("Screen capture permission denied")
            capture.revealMainWindowForPermissionGuidance()
            return
        }

        beginCapture(mode: mode)
    }

    func handleCapturedImage(_ image: NSImage) {
        if AfterCaptureOutcome(showPreview: showPreviewAfterCapture, action: afterCaptureAction) == .showFloatingThumbnail {
            showFloatingThumbnail(for: image)
            return
        }
        if showPreviewAfterCapture {
            capture.capturedImage = image
            // Annotations are normalized, so the previous shot's would be drawn over this one.
            annotations.resetAnnotationState()
        }
        let shouldShowMainWindow = showPreviewAfterCapture || capture.wasMainWindowVisibleBeforeCapture
        captureTimer?.invalidate()
        captureTimer = nil
        capture.endCapture(showMainWindow: shouldShowMainWindow)

        if copyAfterCapture {
            capture.screenCapture.copyToClipboard(image)
        }

        if showPreviewAfterCapture {
            capture.showAnnotationCanvas = true
        } else {
            saveCapture(image)
        }
    }

    func cancelCapture() {
        if recording.isBusy {
            cancelRecordingSelection()
            return
        }
        captureTimer?.invalidate()
        captureTimer = nil
        capture.captureCountdown = 0
        capture.endCapture(showMainWindow: capture.wasMainWindowVisibleBeforeCapture)
    }

    /// Ends a capture that produced no image. Pass `failure` to show it to the user; the main
    /// window is then revealed even if it was closed, so the alert has somewhere to appear.
    func endCaptureRestoringWindow(failure: CaptureError? = nil) {
        captureTimer?.invalidate()
        captureTimer = nil
        if let failure {
            capture.lastCaptureError = failure
            appLogger.error("Capture ended with error: \(failure.localizedDescription, privacy: .public)")
        }
        capture.endCapture(showMainWindow: failure != nil || capture.wasMainWindowVisibleBeforeCapture)
    }

    /// True while an editor save is encoding and writing; further save requests are ignored.
    private(set) var isSaving = false
    @ObservationIgnored private(set) var saveTask: Task<Void, Never>?

    /// Saves the annotated image. Rendering stays on the main actor; PNG encoding and effects run in the background.
    func saveAnnotation() {
        guard !isSaving else { return }
        isSaving = true
        let date = Date()
        saveTask = Task { @MainActor in
            await performSaveAnnotation(requestedAt: date)
            isSaving = false
        }
    }

    private func performSaveAnnotation(requestedAt date: Date) async {
        let sourceImage = capture.capturedImage
        guard let imageToSave = await currentEditableImageAsync() else { return }
        let isSaved = await withCheckedContinuation { continuation in
            saveToHistory(imageToSave, requestedAt: date) { continuation.resume(returning: $0) }
        }
        guard isSaved else { return }
        // A new capture may have replaced the editor's image while saving; leave that one alone.
        guard capture.capturedImage === sourceImage else { return }
        annotations.resetAnnotationState()
        capture.showAnnotationCanvas = false
    }

    /// Copies the annotated image, doing the PNG encoding off the main thread.
    func copyEditableImage() {
        Task { @MainActor in
            guard let image = await currentEditableImageAsync() else { return }
            await capture.screenCapture.copyToClipboardInBackground(image)
        }
    }

    // MARK: - Saving

    /// Encodes and writes `image` in the background, then records it in History or reports the
    /// error. A pin still showing this image gets the file's path.
    private func saveToHistory(_ image: NSImage, requestedAt date: Date = Date(), completion: @escaping (Bool) -> Void) {
        let folder = history.historyManager.saveDirectory
        saveQueue.save(image, to: folder, date: date, using: capture.screenCapture) { [self] path in
            if let path {
                history.addToHistory(path: path, image: image, date: date, limit: historyLimit)
                if pinnedImage === image {
                    pinnedSourcePath = path
                }
                if imageToReveal === image {
                    capture.screenCapture.openInFinder(path)
                }
            } else {
                saveFailureCount += 1
                capture.lastCaptureError = .saveFailed(folder.path)
                appLogger.error("Failed to save screenshot to \(folder.path, privacy: .public)")
            }
            if imageToReveal === image {
                imageToReveal = nil
            }
            completion(path != nil)
        }
    }

    /// Saves an image that is, or soon will be, no longer on screen. If that fails the image is kept
    /// and opened in the editor, unless it is still pinned and can be saved again from there.
    func saveCapture(_ image: NSImage) {
        saveToHistory(image) { [self] isSaved in
            guard !isSaved else { return }
            if pinnedImage !== image {
                unsavedCaptures.append(image)
            }
            hasUnshownSaveError = true
            showUnsavedCaptures()
        }
    }

    /// Reveals the main window for a failed save and opens the oldest unsaved capture in the editor.
    /// Waits for a running capture to end, and never replaces an image already open in the editor:
    /// the next capture opens when the editor closes.
    private func showUnsavedCaptures() {
        guard !capture.isCapturing, !isQuitting else { return }
        if hasUnshownSaveError {
            hasUnshownSaveError = false
            capture.revealMainWindow()
        }
        if !capture.showAnnotationCanvas, !unsavedCaptures.isEmpty {
            openEditor(with: unsavedCaptures.removeFirst())
        }
    }

    /// Saves the floating thumbnail, then waits until every pending save, its History entry and its
    /// thumbnail are on disk, but no longer than `timeout`. `completion` gets the number of
    /// screenshots that would be lost by quitting now. Call `cancelQuit()` if the app keeps running.
    ///
    /// Polls from a run loop timer: AppKit keeps those running while it waits for the reply to
    /// `terminateLater`, even when `terminate(_:)` was called from a main-queue block.
    func finishSavesBeforeQuit(timeout: TimeInterval = 10, completion: @escaping (_ unsavedCount: Int) -> Void) {
        isQuitting = true
        floatingThumbnail.finish(.appTerminating)
        let failuresBefore = saveFailureCount
        let unsavedBefore = unsavedCaptures.count
        let start = ProcessInfo.processInfo.systemUptime
        // History shows a blank tile for a missing thumbnail, so those get a shorter wait.
        let thumbnailTimeout = min(timeout, 2)
        let timer = Timer(timeInterval: 0.01, repeats: true) { [self] timer in
            MainActor.assumeIsolated {
                saveQueue.deliverResults()
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let isWaiting = isSaving || saveQueue.pendingCount > 0 || history.historyManager.hasUnwrittenHistory
                    || (history.hasPendingThumbnails && elapsed < thumbnailTimeout)
                guard !isWaiting || elapsed >= timeout else { return }
                timer.invalidate()
                completion(saveQueue.pendingCount + unsavedBefore + saveFailureCount - failuresBefore)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    func cancelQuit() {
        isQuitting = false
        showUnsavedCaptures()
    }

    // MARK: - Pinning

    /// Pins an image. Pass `sourcePath` when the image was loaded from an existing file (e.g. History).
    func pinToScreen(_ image: NSImage, sourcePath: String? = nil) {
        pinnedImage = image
        pinnedSourcePath = sourcePath
        showPinWindow = true
    }

    func closePinnedImage() {
        showPinWindow = false
        pinnedImage = nil
        pinnedSourcePath = nil
    }

    var isSavingPinnedImage: Bool {
        pinnedImage.map(saveQueue.isSaving) ?? false
    }

    /// Saves the pinned image once and records it in History. No-op if it already has a file or is
    /// being saved.
    func savePinnedImage() {
        guard let image = pinnedImage, pinnedSourcePath == nil, !isSavingPinnedImage else { return }
        saveCapture(image)
    }

    /// Reveals the pinned image's file in Finder. An image without a file is saved first, or its
    /// running save awaited, and then revealed.
    func revealPinnedImage() {
        if let path = pinnedSourcePath {
            capture.screenCapture.openInFinder(path)
            return
        }
        imageToReveal = pinnedImage
        savePinnedImage()
    }

    /// The captured image with annotations applied, or the captured image itself when nothing is drawn.
    /// Commits any open text box first, so Copy, Save and Pin include text that is still being typed.
    func currentEditableImage() -> NSImage? {
        annotations.commitTextDraft()
        guard let plan = exportPlan() else { return capture.capturedImage }
        let base = ImageEffects.apply(plan.effects, to: plan.cgImage, pointSize: plan.size)
        return renderAnnotatedImage(plan, base: base) ?? capture.capturedImage
    }

    /// Like `currentEditableImage()`, but blur and pixelate run off the main thread.
    func currentEditableImageAsync() async -> NSImage? {
        annotations.commitTextDraft()
        guard let plan = exportPlan() else { return capture.capturedImage }
        let base = await Task.detached(priority: .userInitiated) {
            ImageEffects.apply(plan.effects, to: plan.cgImage, pointSize: plan.size)
        }.value
        return renderAnnotatedImage(plan, base: base) ?? capture.capturedImage
    }

    // MARK: - Private Helpers

    private func updatePinWindow() {
        if showPinWindow, let pinnedImage {
            pinWindowController.show(image: pinnedImage, appState: self)
        } else {
            pinWindowController.hide()
        }
    }

    private struct ExportPlan: @unchecked Sendable {
        let cgImage: CGImage
        let size: CGSize
        let effects: [RegionEffect]
        let visibleAnnotations: [AnnotationElement]
    }

    /// Nil when there is nothing to draw, so callers use the captured image as it is.
    private func exportPlan() -> ExportPlan? {
        guard let image = capture.capturedImage, !annotations.elements.isEmpty else { return nil }
        let exportSize = image.size
        guard exportSize.width > 0, exportSize.height > 0,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }

        let exportRect = CGRect(origin: .zero, size: exportSize)
        let scaled = annotations.elements.map { $0.denormalized(in: exportRect) }
        let effects = scaled.compactMap(\.regionEffect)
        let visibleAnnotations = scaled.filter { !$0.tool.isEffect }
        guard !effects.isEmpty || !visibleAnnotations.isEmpty else { return nil }
        return ExportPlan(
            cgImage: cgImage,
            size: exportSize,
            effects: effects,
            visibleAnnotations: visibleAnnotations
        )
    }

    /// Draws the visible annotations over the effect-processed base. ImageRenderer needs the main actor.
    /// The layout is in source pixels at scale 1: any other scale can round to a different pixel size
    /// and resample the screenshot when the scale isn't a whole number.
    private func renderAnnotatedImage(_ plan: ExportPlan, base: CGImage?) -> NSImage? {
        let pixelSize = CGSize(width: plan.cgImage.width, height: plan.cgImage.height)
        let content = AnnotationExportView(
            image: NSImage(cgImage: base ?? plan.cgImage, size: pixelSize),
            annotations: plan.visibleAnnotations,
            annotationSize: plan.size
        )
        .frame(width: pixelSize.width, height: pixelSize.height)

        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        return renderer.cgImage.map { NSImage(cgImage: $0, size: plan.size) }
    }

    private func beginCapture(mode: CaptureMode) {
        guard !recording.isBusy else { return }
        capture.currentCaptureMode = mode
        capture.isCapturing = true
        capture.captureCountdown = 0
        capture.wasMainWindowVisibleBeforeCapture = capture.mainWindow?.isVisible ?? false
        capture.mainWindow?.orderOut(nil)
        capture.captureOverlayController.show(mode: mode, appState: self)

        if mode == .screen {
            startScreenCountdown()
        }
    }

    private func startScreenCountdown() {
        captureTimer?.invalidate()

        guard timerDuration > 0 else {
            capture.captureCountdown = 0
            Task { @MainActor in
                // Give the main window a moment to finish ordering out before capturing.
                try? await Task.sleep(for: .milliseconds(150))
                await performFullScreenCapture()
            }
            return
        }

        capture.captureCountdown = timerDuration
        captureTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.capture.captureCountdown > 1 {
                    self.capture.captureCountdown -= 1
                    return
                }

                self.capture.captureCountdown = 0
                self.captureTimer?.invalidate()
                self.captureTimer = nil
                await self.performFullScreenCapture()
            }
        }
    }

    private func performFullScreenCapture() async {
        guard capture.isCapturing else { return }
        if let image = await capture.screenCapture.captureFullScreen() {
            handleCapturedImage(image)
        } else {
            endCaptureRestoringWindow(failure: .captureFailed(.screen))
        }
    }
}
