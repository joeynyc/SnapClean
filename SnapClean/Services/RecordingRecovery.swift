import AVFoundation

/// Only movies from an earlier process are offered for recovery. A second
/// SnapClean instance must never export or remove an active recording.
enum RecordingRecovery {
    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "SnapClean/Recordings", directoryHint: .isDirectory)
    }

    static func makeURL() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("\(getpid())-\(UUID()).mov")
    }

    static func candidates(in folder: URL = directory) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])) ?? []
        return files.filter { url in
            guard url.pathExtension == "mov",
                  let pid = Int32(url.lastPathComponent.prefix(while: { $0.isNumber })), pid > 0,
                  kill(pid, 0) == -1, errno == ESRCH,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false else { return false }
            return true
        }
    }

    static func publish(_ original: URL, to destination: URL, removeOriginal: Bool = true) async throws -> URL {
        let asset = AVURLAsset(url: original)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw RecordingIssue.message("No complete video fragment was found.")
        }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: staging) }
        if tracks.count > 1 {
            try await VideoEncoder.encode(asset: asset, to: staging)
        } else {
            guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
                throw RecordingIssue.message("Couldn’t prepare the MP4 export.")
            }
            export.outputURL = staging
            export.outputFileType = .mp4
            await export.export()
            guard export.status == .completed else {
                throw export.error ?? RecordingIssue.message("Couldn’t export the recording.")
            }
        }
        try FileManager.default.moveItem(at: staging, to: destination)
        if removeOriginal { try? FileManager.default.removeItem(at: original) }
        return destination
    }
}
