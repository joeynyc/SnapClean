import CoreMedia
import Foundation

struct RecordingClock {
    static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    let start: CMTime
    private(set) var pausedAt: CMTime?
    private(set) var offset = CMTime.zero
    private(set) var resumedAt: CMTime?

    init(start: CMTime = Self.now) { self.start = start }

    mutating func setPaused(_ paused: Bool, at time: CMTime) {
        if paused, pausedAt == nil {
            pausedAt = time
        } else if !paused, let pausedAt {
            offset = offset + (time - pausedAt)
            resumedAt = time
            self.pausedAt = nil
        }
    }

    func mediaTime(at time: CMTime) -> CMTime { (pausedAt ?? time) - offset }

    func elapsed(at time: CMTime) -> String {
        Self.formatted((mediaTime(at: time) - start).seconds)
    }

    static func formatted(_ seconds: Double) -> String {
        let value = seconds.isFinite ? Int(max(0, min(seconds, 1e10))) : 0
        let tail = String(format: "%02d:%02d", value / 60 % 60, value % 60)
        return value >= 3600 ? "\(value / 3600):" + tail : tail
    }
}
