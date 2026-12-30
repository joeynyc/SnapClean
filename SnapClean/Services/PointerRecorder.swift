import CoreGraphics
import CoreMedia
import Foundation

/// Owned by the writer's sample queue. No keyboard events or outside coordinates are retained.
struct PointerRecorder {
    private var bounds: CGRect
    private let window: CGWindowID?
    private var lastWindowCheck = -Double.infinity
    private var wasDown: Bool?
    var controls = CGRect.null
    private(set) var samples: [PointerSample] = []

    init(target: RecordingTarget) {
        switch target {
        case .display(let frame, let region):
            bounds = region ?? frame
            window = nil
        case .window(let id):
            bounds = .zero
            window = id
        }
    }

    mutating func sample(at time: Double) {
        if let window, time - lastWindowCheck > 0.08 {
            lastWindowCheck = time
            let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]]
            if let raw = info?.first?[kCGWindowBounds as String] as? NSDictionary,
               let frame = CGRect(dictionaryRepresentation: raw) {
                bounds = frame
            } else {
                bounds = .zero
            }
        }
        let down = CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
        append(at: time, location: CGEvent(source: nil)?.location, down: down)
    }

    mutating func append(at time: Double, location: CGPoint?, down: Bool) {
        guard time >= 0, time >= (samples.last?.time ?? 0) else { return }
        let point: CGPoint? = location.flatMap { p in
            guard !bounds.isEmpty, bounds.contains(p), !controls.contains(p) else { return nil }
            return CGPoint(x: (p.x - bounds.minX) / bounds.width, y: (p.y - bounds.minY) / bounds.height)
        }
        let click = down && wasDown == false && point != nil
        wasDown = down
        guard samples.isEmpty || samples.last?.point != point || click else { return }
        samples.append(PointerSample(time: time, point: point, click: click))
    }

    mutating func pause() { wasDown = nil }
}
