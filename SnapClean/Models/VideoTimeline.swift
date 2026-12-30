import Foundation

struct VideoMask: Identifiable, Equatable, Codable {
    enum Style: String, CaseIterable, Codable { case blur = "Blur", pixelate = "Pixelate", cover = "Cover" }
    private(set) var id = UUID()
    let style: Style
    /// Normalized to the displayed video, with a top-left origin.
    let rect: CGRect
    var interval: Range<Double>
}

struct VideoTimeline: Equatable, Codable {
    var studio: StudioStyle?
    /// Source intervals, in playback order. Mask times are relative to the edited movie.
    private(set) var clips: [Range<Double>]
    var masks: [VideoMask] = []
    var duration: Double { clips.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } }

    init(duration: Double) { clips = [0..<duration] }

    mutating func keep(_ selection: Range<Double>) {
        guard selection.lowerBound >= 0, selection.upperBound <= duration, !selection.isEmpty else { return }
        retain([selection])
    }

    mutating func cut(_ selection: Range<Double>) {
        guard selection.lowerBound >= 0, selection.upperBound <= duration, !selection.isEmpty,
              selection.lowerBound > 0 || selection.upperBound < duration else { return }
        retain([0..<selection.lowerBound, selection.upperBound..<duration])
    }

    private mutating func retain(_ ranges: [Range<Double>]) {
        var position = 0.0
        var result: [Range<Double>] = []
        for clip in clips {
            let end = position + (clip.upperBound - clip.lowerBound)
            for range in ranges {
                let overlap = range.clamped(to: position..<end)
                if !overlap.isEmpty {
                    let start = clip.lowerBound + (overlap.lowerBound - position)
                    result.append(start..<(clip.lowerBound + (overlap.upperBound - position)))
                }
            }
            position = end
        }
        clips = result
        // Removing footage collapses every time in that gap to the same edit point.
        func mapped(_ time: Double) -> Double {
            ranges.reduce(0) { $0 + max(0, min(time, $1.upperBound) - $1.lowerBound) }
        }
        masks = masks.compactMap { mask in
            var updated = mask
            updated.interval = mapped(mask.interval.lowerBound)..<mapped(mask.interval.upperBound)
            return updated.interval.isEmpty ? nil : updated
        }
    }
}
