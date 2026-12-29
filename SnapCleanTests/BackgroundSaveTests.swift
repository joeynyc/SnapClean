import XCTest
import AppKit
@testable import SnapClean

@MainActor
final class BackgroundSaveTests: XCTestCase {
    private var root: URL!
    private var saveFolder: URL { root.appendingPathComponent("saved", isDirectory: true) }
    private var storeFolder: URL { root.appendingPathComponent("store", isDirectory: true) }

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCleanSaveTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    /// Real encoding, writing and history in temporary folders.
    private func makeDiskState() async -> AppState {
        let state = AppState(
            screenCapture: ScreenCaptureService(),
            historyManager: ScreenshotHistoryManager(saveDirectory: saveFolder, storeDirectory: storeFolder),
            thumbnailPresenter: MockThumbnailPresenter()
        )
        await state.historyLoadTask?.value
        return state
    }

    private func makeState(_ capture: ScreenCapturing) async -> AppState {
        let state = AppState(screenCapture: capture, historyManager: ShareMockHistory(), thumbnailPresenter: MockThumbnailPresenter())
        await state.historyLoadTask?.value
        return state
    }

    /// Makes every save fail: the folder can't be created because its parent is a file.
    private func blockSaveFolder() throws {
        try? FileManager.default.removeItem(at: root)
        try Data().write(to: root)
    }

    private func image(width: Int) -> NSImage {
        makeTestImage(size: NSSize(width: width, height: 4))
    }

    private func pixelRatio(ofFileAt path: String) throws -> CGFloat {
        let size = try XCTUnwrap(NSImage(contentsOfFile: path)).size
        return size.width / size.height
    }

    // MARK: File names

    func testConcurrentSavesInTheSameSecondNeverOverwriteEachOther() async throws {
        let folder = saveFolder
        let date = Date()
        let source = SendableImage(copying: image(width: 8))
        let paths = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<5 {
                group.addTask { ScreenCaptureService().saveImage(source.image, to: folder, date: date) }
            }
            return await group.reduce(into: [String?]()) { $0.append($1) }
        }

        let base = ScreenshotFileNaming.baseName(for: date)
        let expected = Set(["\(base).png", "\(base) 2.png", "\(base) 3.png", "\(base) 4.png", "\(base) 5.png"])
        XCTAssertEqual(Set(paths.compactMap { $0.map { ($0 as NSString).lastPathComponent } }), expected)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), expected)
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("\(base).png").path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }

    func testSaveIsDatedWhenItWasRequested() async throws {
        let capture = GatedCapture()
        let state = await makeState(capture)
        let before = Date()
        state.saveCapture(makeTestImage())
        let after = Date()
        try await Task.sleep(for: .milliseconds(50))
        capture.release(1)
        await state.waitForSaves()

        let date = try XCTUnwrap(capture.dates.first)
        XCTAssertTrue((before...after).contains(date))
        XCTAssertEqual(state.history.screenshotHistory.first?.date, date)
    }

    // MARK: Order

    func testBurstKeepsEveryCaptureInOrder() async throws {
        let state = await makeDiskState()
        for width in 1...5 {
            state.floatingThumbnail.present(image(width: width * 4), near: nil)
        }
        state.floatingThumbnail.save()
        await state.waitForSaves()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: saveFolder.path).count, 5)
        // Newest first.
        XCTAssertEqual(try state.history.screenshotHistory.map { try pixelRatio(ofFileAt: $0.filePath) }, [5, 4, 3, 2, 1])
    }

    // MARK: Pin

    func testPinShowsAtOnceAndGetsItsPathWhenTheSaveLands() async {
        let capture = GatedCapture()
        let state = await makeState(capture)
        let image = makeTestImage()
        state.floatingThumbnail.present(image, near: nil)
        state.floatingThumbnail.pin()
        defer { state.closePinnedImage() }

        XCTAssertTrue(state.pinnedImage === image)
        XCTAssertNil(state.pinnedSourcePath)
        XCTAssertTrue(state.isSavingPinnedImage)

        state.savePinnedImage()
        state.revealPinnedImage()
        state.savePinnedImage()
        XCTAssertTrue(capture.revealed.isEmpty)

        capture.release(3)
        await state.waitForSaves()
        XCTAssertEqual(capture.dates.count, 1, "one file for one capture")
        XCTAssertEqual(state.pinnedSourcePath, "/tmp/gated-1.png")
        XCTAssertEqual(capture.revealed, ["/tmp/gated-1.png"])
        XCTAssertFalse(state.isSavingPinnedImage)
    }

    func testNewPinDoesNotGetThePathOfAnOlderSave() async {
        let capture = GatedCapture()
        let state = await makeState(capture)
        state.floatingThumbnail.present(makeTestImage(), near: nil)
        state.floatingThumbnail.pin()
        state.pinToScreen(makeTestImage())
        defer { state.closePinnedImage() }

        XCTAssertFalse(state.isSavingPinnedImage)
        capture.release(1)
        await state.waitForSaves()
        XCTAssertNil(state.pinnedSourcePath)
        XCTAssertEqual(state.history.screenshotHistory.count, 1, "the older capture is still saved")
    }

    // MARK: Failures

    func testFailedSavesOpenInTheEditorOneAfterAnother() async throws {
        let state = await makeDiskState()
        try blockSaveFolder()
        let first = makeTestImage(), second = makeTestImage()
        state.floatingThumbnail.present(first, near: nil)
        state.floatingThumbnail.present(second, near: nil)
        state.floatingThumbnail.save()
        await state.waitForSaves()

        XCTAssertEqual(state.capture.lastCaptureError, .saveFailed(saveFolder.path))
        XCTAssertTrue(state.history.screenshotHistory.isEmpty)
        XCTAssertTrue(state.capture.showAnnotationCanvas)
        XCTAssertTrue(state.capture.capturedImage === first)

        state.capture.showAnnotationCanvas = false
        await state.settle()
        XCTAssertTrue(state.capture.showAnnotationCanvas)
        XCTAssertTrue(state.capture.capturedImage === second)

        state.capture.showAnnotationCanvas = false
        await state.settle()
        XCTAssertFalse(state.capture.showAnnotationCanvas)
    }

    func testFailedSaveWaitsForOpenEditorWork() async {
        let capture = ShareMockCapture()
        capture.saveSucceeds = false
        let state = await makeState(capture)
        let editing = makeTestImage(), lost = makeTestImage()
        state.openEditor(with: editing)
        state.annotations.addAnnotation(AnnotationElement(tool: .line, startPoint: .zero, endPoint: CGPoint(x: 1, y: 1)))

        state.saveCapture(lost)
        await state.waitForSaves()
        XCTAssertEqual(state.capture.lastCaptureError, .saveFailed("/tmp/SnapCleanTests"))
        XCTAssertTrue(state.capture.capturedImage === editing)
        XCTAssertEqual(state.annotations.elements.count, 1)

        state.capture.showAnnotationCanvas = false
        await state.settle()
        XCTAssertTrue(state.capture.capturedImage === lost)
        XCTAssertTrue(state.annotations.elements.isEmpty)
    }

    func testFailedSaveWaitsForARunningCapture() async {
        let capture = ShareMockCapture()
        capture.saveSucceeds = false
        let state = await makeState(capture)
        let lost = makeTestImage()
        state.capture.isCapturing = true
        state.saveCapture(lost)
        await state.waitForSaves()
        XCTAssertFalse(state.capture.showAnnotationCanvas)

        state.cancelCapture()
        await state.settle()
        XCTAssertTrue(state.capture.showAnnotationCanvas)
        XCTAssertTrue(state.capture.capturedImage === lost)
    }

    func testFailedPinSaveKeepsThePinAndCanBeRetried() async {
        let capture = ShareMockCapture()
        capture.saveSucceeds = false
        let state = await makeState(capture)
        state.pinToScreen(makeTestImage())
        defer { state.closePinnedImage() }
        state.savePinnedImage()
        await state.waitForSaves()
        XCTAssertNil(state.pinnedSourcePath)
        XCTAssertFalse(state.capture.showAnnotationCanvas, "the pin still shows the image")

        capture.saveSucceeds = true
        state.savePinnedImage()
        await state.waitForSaves()
        XCTAssertEqual(state.pinnedSourcePath, "/tmp/share-saved-1.png")
    }

    // MARK: Quit

    func testQuitDuringABurstLosesNothing() async throws {
        let state = await makeDiskState()
        for width in 1...5 {
            state.floatingThumbnail.present(image(width: width * 4), near: nil)
        }
        let done = expectation(description: "ready to quit")
        state.finishSavesBeforeQuit { unsavedCount in
            XCTAssertEqual(unsavedCount, 0)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 15)

        // What a relaunch would find.
        let data = try Data(contentsOf: storeFolder.appendingPathComponent("history.json"))
        let items = try JSONDecoder().decode([ScreenshotItem].self, from: data)
        XCTAssertEqual(try items.map { try pixelRatio(ofFileAt: $0.filePath) }, [5, 4, 3, 2, 1])
        let thumbnails = try FileManager.default.contentsOfDirectory(atPath: storeFolder.appendingPathComponent("Thumbnails").path)
        XCTAssertEqual(thumbnails.count, 5)
    }

    func testQuitFinishesSavesWhileTheMainQueueIsBlocked() async {
        let state = await makeState(ShareMockCapture())
        state.saveCapture(makeTestImage())
        XCTAssertEqual(finishSavesWithoutMainQueue(state, timeout: 5), 0)
        XCTAssertEqual(state.history.screenshotHistory.count, 1)
    }

    func testQuitGivesUpOnADeadDisk() async {
        let capture = GatedCapture()
        let state = await makeState(capture)
        state.saveCapture(makeTestImage())
        state.saveCapture(makeTestImage())
        XCTAssertEqual(finishSavesWithoutMainQueue(state, timeout: 0.1), 2)

        // The user kept the app running and the disk came back.
        state.cancelQuit()
        capture.release(2)
        await state.waitForSaves()
        XCTAssertEqual(capture.dates.count, 2)
    }

    func testFailedSaveAtQuitIsReportedAndRecoverable() async {
        let capture = ShareMockCapture()
        capture.saveSucceeds = false
        let state = await makeState(capture)
        let image = makeTestImage()
        state.floatingThumbnail.present(image, near: nil)
        XCTAssertEqual(finishSavesWithoutMainQueue(state, timeout: 5), 1)

        state.cancelQuit()
        XCTAssertTrue(state.capture.showAnnotationCanvas)
        XCTAssertTrue(state.capture.capturedImage === image)
    }

    /// Runs a nested run loop from a main-actor job, so main-queue blocks can't run until it returns:
    /// the worst case for `terminateLater`.
    private func finishSavesWithoutMainQueue(_ state: AppState, timeout: TimeInterval) -> Int? {
        var result: Int?
        state.finishSavesBeforeQuit(timeout: timeout) { result = $0 }
        let limit = Date().addingTimeInterval(timeout + 5)
        while result == nil, Date() < limit {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return result
    }

    // MARK: Share

    func testRepeatedShareClicksExportOnce() async {
        let anchor = SharingAnchor()
        var exports = 0
        let ignored = expectation(description: "ignored click finishes")
        let finished = expectation(description: "share finishes")
        let export: () async -> URL? = {
            exports += 1
            await Task.yield()
            return URL(fileURLWithPath: "/tmp/share.png")
        }
        // The anchor has no view, as after its window closed: no picker, but the hold is released.
        anchor.share(export: export) { finished.fulfill() }
        anchor.share(export: export) { ignored.fulfill() }
        await fulfillment(of: [ignored, finished], timeout: 5)
        XCTAssertEqual(exports, 1)
    }

    func testEditorShareIsDroppedWhenTheEditorMovesOn() async {
        let state = await makeState(ShareMockCapture())
        state.capture.capturedImage = makeTestImage()
        let export = Task { await state.exportEditorImageForSharing() }
        await Task.yield()
        state.capture.capturedImage = makeTestImage()
        let url = await export.value
        XCTAssertNil(url)
    }
}

extension AppState {
    /// Waits until every requested save has been recorded or reported.
    func waitForSaves() async {
        while saveQueue.pendingCount > 0 { try? await Task.sleep(for: .milliseconds(1)) }
    }

    /// Lets work queued on the main queue run.
    func settle() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

/// A disk that doesn't answer until `release` is called.
private final class GatedCapture: ScreenCapturing, @unchecked Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var savedDates: [Date] = []
    var revealed: [String] = []
    var dates: [Date] { lock.withLock { savedDates } }

    func release(_ count: Int) { for _ in 0..<count { gate.signal() } }

    func saveImage(_ image: NSImage, to folder: URL?, date: Date) -> String? {
        gate.wait()
        return lock.withLock {
            savedDates.append(date)
            return "/tmp/gated-\(savedDates.count).png"
        }
    }
    func captureRegion(rect: CGRect) async -> NSImage? { nil }
    func captureFullScreen() async -> NSImage? { nil }
    func captureWindowByID(_ windowID: CGWindowID) async -> NSImage? { nil }
    func getWindowList() async -> [(id: CGWindowID, name: String, bounds: CGRect)] { [] }
    func copyToClipboard(_ image: NSImage) {}
    func openInFinder(_ path: String) { revealed.append(path) }
}
