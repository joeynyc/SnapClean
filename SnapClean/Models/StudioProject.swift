import Foundation

struct StudioStyle: Codable, Equatable {
    enum Background: String, Codable, CaseIterable {
        case dusk = "Dusk", ocean = "Ocean", ember = "Ember", solid = "Solid", gradient = "Custom gradient", photo = "Image"
    }
    var background = Background.dusk
    var photoID: UUID?
    var firstColor: UInt32 = 0x382677
    var secondColor: UInt32 = 0xFF9494
    var padding = 0.075
    var radius = 0.035
    var shadow = 0.55
    var cursorSize = 1.5
    var smoothing = true
    var ripples = true
    var zoom = 1.65
    var hold = 1.1
    var disabledClicks: Set<Double> = []

    var colors: (UInt32, UInt32) {
        switch background {
        case .dusk: (0x21154F, 0xB77CED)
        case .ocean: (0x04295C, 0x28CEC4)
        case .ember: (0x7E164D, 0xFFAD65)
        case .solid, .photo: (firstColor, firstColor)
        case .gradient: (firstColor, secondColor)
        }
    }
}

struct PointerSample: Codable, Equatable {
    let time: Double
    let point: CGPoint?
    let click: Bool
}

enum StudioProject {
    static func isProject(_ url: URL) -> Bool { url.pathExtension.lowercased() == "snaprec" }

    static func movie(_ url: URL) -> URL {
        isProject(url) ? url.appendingPathComponent("Original.mp4") : url
    }

    static func publish(_ original: URL, samples: [PointerSample], to destination: URL) async throws -> URL {
        // Stage alongside the destination. A failed export never replaces a previous project.
        let folder = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID()).snaprec", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            try JSONEncoder().encode(samples).write(to: folder.appendingPathComponent("Pointer.json"), options: .atomic)
            _ = try await RecordingRecovery.publish(original, to: movie(folder), removeOriginal: false)
            try FileManager.default.moveItem(at: folder, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        try? FileManager.default.removeItem(at: original)
        return destination
    }

    static func load(_ url: URL, duration: Double) async throws -> (VideoTimeline, [PointerSample]) {
        var timeline = VideoTimeline(duration: duration)
        guard isProject(url) else { return (timeline, []) }
        let data = try Data(contentsOf: url.appendingPathComponent("Pointer.json"))
        let samples = try JSONDecoder().decode([PointerSample].self, from: data)
        let edits = url.appendingPathComponent("Edits.json")
        if FileManager.default.fileExists(atPath: edits.path) {
            timeline = try JSONDecoder().decode(VideoTimeline.self, from: Data(contentsOf: edits))
        } else {
            timeline.studio = StudioStyle()
        }
        guard let style = timeline.studio, (0...0.3).contains(style.padding),
              (0...0.25).contains(style.radius), (0...1).contains(style.shadow),
              (0...5).contains(style.cursorSize), (1...4).contains(style.zoom), (0...5).contains(style.hold),
              !timeline.clips.isEmpty, timeline.duration <= duration + 0.001,
              timeline.clips.allSatisfy({ !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= duration + 0.001 }),
              samples.allSatisfy({ sample in
                  sample.time >= 0 && (sample.point.map { (0...1).contains($0.x) && (0...1).contains($0.y) } ?? true)
              }),
              zip(samples, samples.dropFirst()).allSatisfy({ $0.time <= $1.time }) else {
            throw RecordingIssue.message("This Studio project contains invalid edit or pointer data.")
        }
        return (timeline, samples)
    }

    static func save(_ timeline: VideoTimeline, in url: URL) throws {
        guard isProject(url) else { return }
        try JSONEncoder().encode(timeline).write(to: url.appendingPathComponent("Edits.json"), options: .atomic)
    }
}
