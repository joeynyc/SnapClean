import Foundation

/// Unit coordinates in the top-left coordinate system of the original screen.
struct StudioFrame {
    let crop: CGRect
    let padding: Double
    let cursor: CGPoint?
    let ripple: (point: CGPoint, age: Double)?

    func sourceRect(_ displayed: CGRect) -> CGRect? {
        let width = 1 - 2 * padding
        let clipped = displayed.intersection(CGRect(x: padding, y: padding, width: width, height: width))
        guard !clipped.isEmpty else { return nil }
        return CGRect(x: crop.minX + (clipped.minX - padding) * crop.width / width,
                      y: crop.minY + (clipped.minY - padding) * crop.height / width,
                      width: clipped.width * crop.width / width, height: clipped.height * crop.height / width)
    }
}

struct StudioMotion {
    let style: StudioStyle
    let clips: [Range<Double>]
    let samples: [PointerSample]
    let clicks: [PointerSample]

    init(style: StudioStyle, clips: [Range<Double>], samples: [PointerSample]) {
        self.style = style
        self.clips = clips
        self.samples = samples
        clicks = samples.filter { $0.click && $0.point != nil }
    }

    private func lowerBound(_ time: Double, in events: [PointerSample]) -> Int {
        var lo = 0, hi = events.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if events[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func pointer(at time: Double, clip: Range<Double>) -> CGPoint? {
        func raw(_ t: Double) -> CGPoint? {
            let index = lowerBound(t.nextUp, in: samples)
            return index > 0 ? samples[index - 1].point : nil
        }
        guard let current = raw(time), style.smoothing else { return raw(time) }
        var x = 0.0, y = 0.0, total = 0.0
        // A symmetric kernel smooths motion without introducing a time lag.
        for i in -5...5 {
            let t = time + Double(i) / 75
            guard clip.contains(t), let point = raw(t) else { continue }
            let weight = Double(6 - abs(i))
            x += point.x * weight
            y += point.y * weight
            total += weight
        }
        return total > 0 ? CGPoint(x: x / total, y: y / total) : current
    }

    func frame(at editedTime: Double) -> StudioFrame {
        var remaining = max(0, editedTime)
        var active = clips.last ?? 0..<0
        for clip in clips {
            let length = clip.upperBound - clip.lowerBound
            if remaining < length || clip == clips.last { active = clip; break }
            remaining -= length
        }
        let time = min(active.upperBound.nextDown, active.lowerBound + remaining)
        func ease(_ value: Double) -> Double {
            let t = max(0, min(1, value))
            return t * t * (3 - 2 * t)
        }
        var strength = 0.0, weight = 0.0, x = 0.0, y = 0.0
        var ripple: (CGPoint, Double)?
        let index = lowerBound(max(active.lowerBound, time - style.hold - 0.6), in: clicks)
        for event in clicks[index...] {
            guard event.time < active.upperBound, event.time <= time + 0.32 else { break }
            guard let point = event.point else { continue }
            let age = time - event.time
            if style.ripples, age >= 0, age < 0.45 { ripple = (point, age / 0.45) }
            guard !style.disabledClicks.contains(event.time) else { continue }
            let amplitude = ease((age + 0.32) / 0.38) * ease((style.hold + 0.55 - age) / 0.55)
            strength = max(strength, amplitude)
            let influence = amplitude * exp(-abs(age) * 3)
            x += point.x * influence
            y += point.y * influence
            weight += influence
        }
        let span = 1 / (1 + strength * (style.zoom - 1))
        func origin(_ value: Double) -> Double {
            guard weight > 0 else { return 0 }
            return min(1 - span, max(0, value / weight - span / 2))
        }
        return StudioFrame(crop: CGRect(x: origin(x), y: origin(y), width: span, height: span),
                           padding: style.padding, cursor: pointer(at: time, clip: active), ripple: ripple)
    }

    var markers: [(source: Double, edited: Double)] {
        var result: [(Double, Double)] = []
        var position = 0.0
        for clip in clips {
            let start = lowerBound(clip.lowerBound, in: clicks)
            for click in clicks[start...] {
                if click.time >= clip.upperBound { break }
                result.append((click.time, position + (click.time - clip.lowerBound)))
            }
            position += clip.upperBound - clip.lowerBound
        }
        return result
    }
}
