import XCTest
import AppKit
import zlib
@testable import SnapClean

/// The parallel encoder must produce the same picture and metadata as `NSBitmapImageRep`.
final class PNGEncoderTests: XCTestCase {
    private static let rgba = CGImageAlphaInfo.premultipliedLast.rawValue
    private static let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private enum Content { case opaque, transparentCorners, translucent }

    /// Deterministic noisy gradient. Transparent pixels are valid premultiplied values.
    private func makeImage(
        width: Int, height: Int, content: Content = .opaque, info: UInt32 = rgba,
        space: CFString = CGColorSpace.sRGB, rowPadding: Int = 0
    ) throws -> CGImage {
        let bytesPerRow = width * 4 + rowPadding
        var bytes = [UInt8](repeating: 0xA5, count: bytesPerRow * height) // padding must never leak into the file
        var seed: UInt32 = 7
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let alpha: Int
                switch content {
                case .opaque: alpha = 255
                case .transparentCorners: alpha = min(x + y, width - 1 - x + y) < 12 ? min(x + y, width - 1 - x + y) * 20 : 255
                case .translucent: alpha = Int(seed >> 24)
                }
                let i = y * bytesPerRow + x * 4
                bytes[i] = UInt8((x + Int(seed >> 28)) % 256 * alpha / 255)
                bytes[i + 1] = UInt8(y % 256 * alpha / 255)
                bytes[i + 2] = UInt8((x + y) % 256 * alpha / 255)
                bytes[i + 3] = UInt8(alpha)
            }
        }
        return try makeImage(bytes, width: width, height: height, bytesPerRow: bytesPerRow, info: info, space: space)
    }

    private func makeImage(
        _ bytes: [UInt8], width: Int, height: Int, bytesPerRow: Int, bitsPerComponent: Int = 8, bitsPerPixel: Int = 32,
        info: UInt32, space: CFString
    ) throws -> CGImage {
        try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel,
            bytesPerRow: bytesPerRow, space: XCTUnwrap(CGColorSpace(name: space)), bitmapInfo: CGBitmapInfo(rawValue: info),
            provider: XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData)), decode: nil, shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    private func assertMatchesSystem(
        _ image: CGImage, pointSize: CGSize? = nil, _ label: String = "", file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let fast = try XCTUnwrap(PNGEncoder.parallelData(for: image, pointSize: pointSize), "not handled: \(label)", file: file, line: line)
        let system = try XCTUnwrap(PNGEncoder.systemData(for: image, pointSize: pointSize), file: file, line: line)
        let (a, b) = (try DecodedPNG(fast), try DecodedPNG(system))
        XCTAssertEqual(a.width, b.width, label, file: file, line: line)
        XCTAssertEqual(a.height, b.height, label, file: file, line: line)
        XCTAssertTrue(a.rgba == b.rgba, "pixels differ: \(label)", file: file, line: line)
        XCTAssertEqual(a.metadata, b.metadata, label, file: file, line: line)
        XCTAssertTrue(try imageIOPixels(fast) == imageIOPixels(system), "ImageIO pixels differ: \(label)", file: file, line: line)
    }

    private func imageIOPixels(_ png: Data) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: XCTUnwrap(image.colorSpace), bitmapInfo: Self.rgba
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try XCTUnwrap(context.data), count: image.width * image.height * 4)
    }

    func testMatchesSystemEncoderAcrossSeveralStrips() throws {
        // 300 px rows give strips of 873 rows, so these sizes end in a partial strip, or one row past a full one.
        try assertMatchesSystem(makeImage(width: 300, height: 1999), "RGBA opaque")
        try assertMatchesSystem(makeImage(width: 300, height: 874, content: .transparentCorners, info: Self.bgra,
                                          space: CGColorSpace.displayP3, rowPadding: 64), "window capture")
        try assertMatchesSystem(makeImage(width: 300, height: 1000, content: .translucent), "translucent")
    }

    func testMatchesSystemEncoderAtSmallSizes() throws {
        for (width, height) in [(1, 1), (1, 9), (9, 1), (17, 13)] {
            for content in [Content.opaque, .translucent] {
                try assertMatchesSystem(makeImage(width: width, height: height, content: content), "\(width)x\(height) \(content)")
            }
        }
    }

    func testMatchesSystemEncoderForEveryPixelLayoutAndColorSpace() throws {
        let little = CGBitmapInfo.byteOrder32Little.rawValue, big = CGBitmapInfo.byteOrder32Big.rawValue
        let layouts: [UInt32] = [
            Self.rgba, Self.rgba | big, CGImageAlphaInfo.last.rawValue, CGImageAlphaInfo.noneSkipLast.rawValue,
            Self.bgra, CGImageAlphaInfo.first.rawValue | little, CGImageAlphaInfo.noneSkipFirst.rawValue | little
        ]
        for info in layouts {
            for space in [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998, CGColorSpace.linearSRGB] {
                let image = try makeImage(width: 61, height: 40, content: .translucent, info: info, space: space, rowPadding: 12)
                try assertMatchesSystem(image, "info \(info) \(space)")
            }
        }
    }

    /// Includes colour values above alpha, which are invalid but can reach the encoder.
    func testUnpremultipliesEveryColorAndAlphaLikeTheSystem() throws {
        var bytes = [UInt8]()
        for alpha in 0..<256 {
            for color in 0..<256 { bytes += [UInt8(color), UInt8(255 - color), UInt8(color), UInt8(alpha)] }
        }
        for info in [Self.rgba, Self.bgra] {
            try assertMatchesSystem(makeImage(bytes, width: 256, height: 256, bytesPerRow: 1024, info: info, space: CGColorSpace.sRGB))
        }
    }

    func testKeepsDPILikeTheSystem() throws {
        let image = try makeImage(width: 301, height: 200)
        for scale in [1, 1.7, 2, 3] {
            try assertMatchesSystem(image, pointSize: CGSize(width: 301 / scale, height: 200 / scale), "\(scale)x")
        }
        try assertMatchesSystem(image, pointSize: CGSize(width: 151, height: 100), "rounded point size")
    }

    func testWritesAlphaWheneverTheImageHasAnAlphaChannel() throws {
        let little = CGBitmapInfo.byteOrder32Little.rawValue
        let expected: [(info: UInt32, channels: Int)] = [
            (Self.rgba, 4), (Self.bgra, 4), (CGImageAlphaInfo.last.rawValue, 4),
            (CGImageAlphaInfo.noneSkipLast.rawValue, 3), (CGImageAlphaInfo.noneSkipFirst.rawValue | little, 3)
        ]
        for (info, channels) in expected {
            let opaque = try makeImage(width: 40, height: 30, info: info)
            let fast = try DecodedPNG(XCTUnwrap(PNGEncoder.parallelData(for: opaque, pointSize: nil)))
            let system = try DecodedPNG(XCTUnwrap(PNGEncoder.systemData(for: opaque, pointSize: nil)))
            XCTAssertEqual(fast.channels, channels, "info \(info)")
            XCTAssertEqual(system.channels, channels, "info \(info)")
        }
    }

    func testUnusualFormatsUseTheSystemEncoder() throws {
        let bytes = [UInt8](repeating: 0x40, count: 16 * 16 * 16)
        let float = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let palette = try XCTUnwrap(CGColorSpace(indexedBaseSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), last: 255,
                                                 colorTable: [UInt8](repeating: 80, count: 768)))
        let indexed = try XCTUnwrap(CGImage(
            width: 16, height: 16, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 16, space: palette, bitmapInfo: [],
            provider: XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let images: [(String, CGImage)] = [
            ("indexed", indexed),
            ("gray", try makeImage(bytes, width: 16, height: 16, bytesPerRow: 16, bitsPerPixel: 8, info: 0, space: CGColorSpace.genericGrayGamma2_2)),
            ("CMYK", try makeImage(bytes, width: 16, height: 16, bytesPerRow: 64, info: 0, space: CGColorSpace.genericCMYK)),
            ("RGB24", try makeImage(bytes, width: 16, height: 16, bytesPerRow: 48, bitsPerPixel: 24, info: 0, space: CGColorSpace.sRGB)),
            ("16-bit", try makeImage(bytes, width: 16, height: 16, bytesPerRow: 128, bitsPerComponent: 16, bitsPerPixel: 64, info: Self.rgba, space: CGColorSpace.sRGB)),
            ("float", try makeImage(bytes, width: 16, height: 16, bytesPerRow: 256, bitsPerComponent: 32, bitsPerPixel: 128, info: float, space: CGColorSpace.extendedLinearSRGB)),
            ("HDR", try makeImage(bytes, width: 16, height: 16, bytesPerRow: 64, info: Self.rgba, space: CGColorSpace.itur_2100_PQ)),
            ("ARGB", try makeImage(bytes, width: 16, height: 16, bytesPerRow: 64, info: CGImageAlphaInfo.premultipliedFirst.rawValue, space: CGColorSpace.sRGB)),
            ("extended range", try makeImage(bytes, width: 16, height: 16, bytesPerRow: 64, info: Self.rgba, space: CGColorSpace.extendedSRGB))
        ]
        for (label, image) in images {
            XCTAssertNil(PNGEncoder.parallelData(for: image, pointSize: nil), label)
            XCTAssertNotNil(PNGEncoder.data(for: image), label)
            XCTAssertEqual(PNGEncoder.data(for: image), PNGEncoder.systemData(for: image, pointSize: nil), label)
        }
    }
}

/// Minimal PNG reader, independent of ImageIO. Throws on a bad CRC or zlib checksum.
private struct DecodedPNG {
    let width: Int, height: Int, channels: Int
    /// Straight-alpha RGBA.
    let rgba: [UInt8]
    /// Every chunk except IHDR, IDAT and IEND, in order.
    let metadata: [String]

    struct Invalid: Error { let reason: String }

    init(_ data: Data) throws {
        let file = [UInt8](data)
        func number(_ offset: Int) -> Int { file[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) } }
        guard file.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { throw Invalid(reason: "signature") }

        var compressed = [UInt8](), metadata = [String](), offset = 8, lastType = ""
        while offset < file.count {
            let length = number(offset)
            let body = file[(offset + 8)..<(offset + 8 + length)]
            let checked = Array(file[(offset + 4)..<(offset + 8 + length)])
            guard Int(crc32(0, checked, uInt(checked.count))) == number(offset + 8 + length) else { throw Invalid(reason: "CRC") }
            lastType = String(decoding: checked[0..<4], as: UTF8.self)
            switch lastType {
            case "IHDR", "IEND": break
            case "IDAT": compressed += body
            default: metadata.append(lastType + Data(body).base64EncodedString())
            }
            offset += 12 + length
        }
        guard lastType == "IEND", file[24] == 8, file[25] == 2 || file[25] == 6, file[28] == 0 else { throw Invalid(reason: "format") }
        self.metadata = metadata
        width = number(16)
        height = number(20)
        channels = file[25] == 6 ? 4 : 3

        let rowLength = width * channels
        var raw = [UInt8](repeating: 0, count: (rowLength + 1) * height)
        var rawLength = uLongf(raw.count)
        guard uncompress(&raw, &rawLength, compressed, uLong(compressed.count)) == Z_OK, Int(rawLength) == raw.count else {
            throw Invalid(reason: "zlib stream")
        }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let (width, height, channels) = (width, height, channels)
        raw.withUnsafeMutableBufferPointer { raw in
            pixels.withUnsafeMutableBufferPointer { pixels in
                for y in 0..<height {
                    let start = y * (rowLength + 1) + 1
                    let filter = raw[start - 1]
                    for i in 0..<rowLength {
                        let left = i >= channels ? Int(raw[start + i - channels]) : 0
                        let up = y > 0 ? Int(raw[start + i - rowLength - 1]) : 0
                        let corner = i >= channels && y > 0 ? Int(raw[start + i - rowLength - 1 - channels]) : 0
                        let prediction: Int
                        switch filter {
                        case 1: prediction = left
                        case 2: prediction = up
                        case 3: prediction = (left + up) / 2
                        case 4:
                            let (a, b, c) = (abs(up - corner), abs(left - corner), abs(left + up - 2 * corner))
                            prediction = a <= b && a <= c ? left : (b <= c ? up : corner)
                        default: prediction = 0
                        }
                        raw[start + i] &+= UInt8(prediction)
                        pixels[(y * width + i / channels) * 4 + i % channels] = raw[start + i]
                    }
                }
            }
        }
        rgba = pixels
    }
}
