import AVFoundation

enum VideoCodec: String, CaseIterable {
    case h264 = "H.264", hevc = "HEVC"

    func settings(size: CGSize, fps: Int, mbps: Int) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: mbps * 1_000_000,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalDurationKey: 1
        ]
        if self == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        return [
            AVVideoCodecKey: self == .h264 ? AVVideoCodecType.h264 : .hevc,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
    }
}

struct CaptureQuality: Equatable {
    enum Resolution: String, CaseIterable {
        case native = "Native", ultra = "4K", high = "1440p", standard = "1080p"
    }
    var resolution = Resolution.native
    var fps = 30
    var codec = VideoCodec.h264

    func output(for pixels: CGSize) -> CGSize {
        let long = max(pixels.width, pixels.height)
        let short = min(pixels.width, pixels.height)
        let factor: CGFloat
        switch resolution {
        case .native: factor = min(1, (codec == .h264 ? 4096 : 7680) / long)
        case .ultra: factor = min(1, 3840 / long, 2160 / short)
        case .high: factor = min(1, 2560 / long, 1440 / short)
        case .standard: factor = min(1, 1920 / long, 1080 / short)
        }
        func even(_ n: CGFloat) -> CGFloat { max(2, floor(n * factor / 2) * 2) }
        return CGSize(width: even(pixels.width), height: even(pixels.height))
    }

    func bitrate(for size: CGSize) -> Int {
        let megapixels = size.width * size.height / 1_000_000
        let rate = megapixels * (fps == 60 ? 10 : 7.5) * (codec == .hevc ? 0.75 : 1)
        return min(180, max(4, Int(rate.rounded())))
    }
}

extension CGSize {
    var pixelLabel: String { "\(Int(width)) × \(Int(height))" }
}

struct ShareProfile: Equatable {
    enum Preset: String, CaseIterable {
        case x = "X Premium", youtube = "YouTube 4K", tiktok = "TikTok", reels = "Instagram Reels"
        case original = "Original Quality", custom = "Custom"
    }
    var preset = Preset.x
    var width = 1920
    var height = 1080
    var fps = 30
    var mbps = 18
    var codec = VideoCodec.h264
    var clarity = false

    static func standard(_ preset: Preset, duration: Double, source: CGSize, sourceFPS: Int, sourceCodec: VideoCodec) -> Self {
        var profile = Self(preset: preset)
        switch preset {
        case .x:
            if duration > 7200 {
                profile.width = 1280
                profile.height = 720
            }
            // Leave room for AAC and muxing overhead under the 16 GB Premium limit.
            let budget = Int(124_000 / max(1, duration) - 0.192)
            profile.mbps = min(duration > 7200 ? 10 : 18, max(1, budget))
        case .youtube:
            profile.width = 3840
            profile.height = 2160
            profile.fps = 60
            profile.mbps = 60
        case .tiktok, .reels:
            profile.width = 1080
            profile.height = 1920
            profile.mbps = 15
        case .original:
            profile.width = Int(source.width)
            profile.height = Int(source.height)
            profile.fps = sourceFPS
            profile.codec = sourceCodec
            profile.mbps = CaptureQuality(fps: sourceFPS, codec: sourceCodec).bitrate(for: source)
        case .custom: break
        }
        return profile
    }

    var size: CGSize { CGSize(width: width, height: height) }

    func estimatedBytes(seconds: Double) -> Int64 {
        Int64((Double(mbps) + 0.192) * 125_000 * seconds * 1.01)
    }

    func issue(duration: Double) -> String? {
        let limit = codec == .h264 ? 4096 : 7680
        guard (64...limit).contains(width), (64...limit).contains(height),
              width.isMultiple(of: 2), height.isMultiple(of: 2) else {
            return "Use even dimensions between 64 and \(limit) pixels for \(codec.rawValue)."
        }
        guard (1...180).contains(mbps), [30, 60].contains(fps) else { return "Choose a valid frame rate and bitrate." }
        guard preset == .x else { return nil }
        if duration >= 14400 { return "Trim the recording to under four hours for X Premium." }
        if estimatedBytes(seconds: duration) > 16_000_000_000 { return "Estimated file exceeds X’s 16 GB limit." }
        if fps > 40 || mbps >= 25 || width > 1920 || height > (duration > 7200 ? 720 : 1080) {
            return "These settings exceed X’s web upload limits."
        }
        return nil
    }
}
