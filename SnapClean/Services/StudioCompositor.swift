import CoreImage
import CoreGraphics

struct StudioCompositor {
    let motion: StudioMotion
    let photo: CIImage?

    private static func color(_ rgb: UInt32) -> CIColor {
        CIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255)
    }

    private static func sprite(ring: Bool) -> CIImage {
        guard let context = CGContext(data: nil, width: 160, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .empty() }
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setLineWidth(8)
        if ring {
            context.strokeEllipse(in: CGRect(x: 6, y: 6, width: 148, height: 148))
        } else {
            context.setFillColor(gray: 0.06, alpha: 1)
            context.setLineJoin(.round)
            context.addLines(between: [CGPoint(x: 7, y: 153), CGPoint(x: 10, y: 34), CGPoint(x: 40, y: 62),
                                       CGPoint(x: 67, y: 7), CGPoint(x: 89, y: 18), CGPoint(x: 62, y: 72),
                                       CGPoint(x: 104, y: 75)])
            context.closePath()
            context.drawPath(using: .fillStroke)
        }
        guard let image = context.makeImage() else { return .empty() }
        return CIImage(cgImage: image)
    }

    private static let arrow = sprite(ring: false)
    private static let ring = sprite(ring: true)

    func render(_ source: CIImage, at time: Double) -> CIImage {
        let style = motion.style
        let frame = motion.frame(at: time)
        let bounds = source.extent
        let short = min(bounds.width, bounds.height)
        let inset = bounds.insetBy(dx: bounds.width * frame.padding, dy: bounds.height * frame.padding)
        let zoom = inset.width / (bounds.width * frame.crop.width)
        let transform = CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom,
            tx: inset.minX - (bounds.minX + frame.crop.minX * bounds.width) * zoom,
            ty: inset.minY - (bounds.minY + (1 - frame.crop.maxY) * bounds.height) * zoom)
        var video = source.clampedToExtent().transformed(by: transform).cropped(to: inset)
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: bounds.minX + p.x * bounds.width, y: bounds.maxY - p.y * bounds.height).applying(transform)
        }
        if let ripple = frame.ripple {
            let p = point(ripple.point)
            let size = short * (0.025 + 0.09 * ripple.age)
            let ring = Self.ring.transformed(by: CGAffineTransform(a: size / 160, b: 0, c: 0, d: size / 160,
                tx: p.x - size / 2, ty: p.y - size / 2)).applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1 - ripple.age)
                ])
            video = ring.composited(over: video)
        }
        if let cursor = frame.cursor, style.cursorSize > 0 {
            let p = point(cursor)
            let scale = short * 0.027 * style.cursorSize / 160
            let arrow = Self.arrow.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                tx: p.x - 7 * scale, ty: p.y - 153 * scale))
            video = arrow.composited(over: video)
        }
        let colors = style.colors
        var background = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: bounds.minX, y: bounds.maxY),
            "inputPoint1": CIVector(x: bounds.maxX, y: bounds.minY),
            "inputColor0": Self.color(colors.0), "inputColor1": Self.color(colors.1)
        ])?.outputImage?.cropped(to: bounds) ?? CIImage(color: .black).cropped(to: bounds)
        if let photo {
            let factor = max(bounds.width / photo.extent.width, bounds.height / photo.extent.height)
            let fill = CGAffineTransform(a: factor, b: 0, c: 0, d: factor,
                tx: bounds.midX - photo.extent.midX * factor, ty: bounds.midY - photo.extent.midY * factor)
            background = photo.transformed(by: fill).cropped(to: bounds).composited(over: background)
        }
        let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: inset), "inputRadius": short * style.radius, "inputColor": CIColor.white
        ])?.outputImage ?? CIImage(color: .white).cropped(to: inset)
        let shadow = mask.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: style.shadow)
        ]).transformed(by: CGAffineTransform(translationX: 0, y: -short * 0.016))
          .applyingGaussianBlur(sigma: short * 0.024)
        return video.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: shadow.composited(over: background),
            kCIInputMaskImageKey: mask
        ]).cropped(to: bounds)
    }
}
