import Accelerate
import AppKit
import zlib

/// Writes the same PNG that `NSBitmapImageRep` would (same pixels, colour profile, DPI and Exif), but filters
/// and deflates strips of rows on all cores. An alpha channel is only written when some pixel needs it.
/// Only 8-bit RGB with an alpha or padding byte is handled; everything else goes to `NSBitmapImageRep`.
enum PNGEncoder {
    /// Uncompressed bytes per strip. Small enough to share out evenly, large enough that restarting
    /// deflate at each strip costs almost nothing in file size.
    private static let stripBytes = 1 << 20
    /// libpng's default limit; larger files would not open in many apps.
    private static let maxDimension = 1_000_000

    /// `pointSize` sets the DPI; without it the image is written as one point per pixel.
    static func data(for image: CGImage, pointSize: CGSize? = nil) -> Data? {
        parallelData(for: image, pointSize: pointSize) ?? systemData(for: image, pointSize: pointSize)
    }

    static func systemData(for image: CGImage, pointSize: CGSize?) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        if let pointSize { rep.size = pointSize }
        return rep.representation(using: .png, properties: [:])
    }

    /// Nil when the image isn't one the parallel encoder handles exactly, or memory runs out.
    static func parallelData(for image: CGImage, pointSize: CGSize?) -> Data? {
        guard let layout = PixelLayout(image),
              image.width <= maxDimension, image.height <= maxDimension,
              let metadata = metadataChunks(for: image, pointSize: pointSize),
              let pixels = image.dataProvider?.data, let base = CFDataGetBytePtr(pixels),
              CFDataGetLength(pixels) >= image.bytesPerRow * (image.height - 1) + image.width * 4 else { return nil }

        return withExtendedLifetime(pixels) {
            let height = image.height
            let rowsPerStrip = max(stripBytes / (image.width * 4), 1)
            let stripCount = (height + rowsPerStrip - 1) / rowsPerStrip
            func rows(_ strip: Int) -> Range<Int> {
                strip * rowsPerStrip..<min((strip + 1) * rowsPerStrip, height)
            }
            var source = Source(base: base, bytesPerRow: image.bytesPerRow, width: image.width, layout: layout)

            var strips = [Strip](repeating: Strip(), count: stripCount)
            return strips.withUnsafeMutableBufferPointer { strips -> Data? in
                let strips = strips
                defer { strips.forEach { free($0.chunk) } }

                if layout.alpha != .ignored {
                    DispatchQueue.concurrentPerform(iterations: stripCount) { index in
                        strips[index].isOpaque = rows(index).allSatisfy(source.isRowOpaque)
                    }
                    if strips.allSatisfy(\.isOpaque) { source.layout.alpha = .ignored }
                }
                let finalSource = source
                DispatchQueue.concurrentPerform(iterations: stripCount) { index in
                    strips[index].compress(rows(index), of: finalSource, isLast: index == stripCount - 1)
                }
                guard strips.allSatisfy({ $0.chunk != nil }) else { return nil }
                return assemble(strips, width: image.width, height: height, channels: finalSource.channels, metadata: metadata)
            }
        }
    }

    /// Joins the strips into one file, freeing each as it is copied.
    private static func assemble(
        _ strips: UnsafeMutableBufferPointer<Strip>, width: Int, height: Int, channels: Int, metadata: Data
    ) -> Data? {
        var header = Data()
        header.appendBigEndian(UInt32(width))
        header.appendBigEndian(UInt32(height))
        header.append(contentsOf: [8, channels == 4 ? 6 : 2, 0, 0, 0]) // 8-bit RGBA or RGB, not interlaced

        var start = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        start.append(chunk("IHDR", header))
        start.append(metadata)
        start.append(chunk("IDAT", Data([0x78, 0x01]))) // zlib header; the strips are raw deflate

        var checksum = strips[0].adler
        for strip in strips.dropFirst() {
            checksum = adler32_combine(checksum, strip.adler, strip.uncompressedLength)
        }
        var trailer = Data()
        trailer.appendBigEndian(UInt32(truncatingIfNeeded: checksum))
        var end = chunk("IDAT", trailer)
        end.append(chunk("IEND", Data()))

        let total = start.count + strips.reduce(0) { $0 + $1.chunkLength } + end.count
        guard let file = malloc(total) else { return nil }
        var offset = 0
        func write(_ bytes: UnsafeRawPointer, _ count: Int) {
            memcpy(file + offset, bytes, count)
            offset += count
        }
        start.withUnsafeBytes { write($0.baseAddress!, $0.count) }
        for index in strips.indices {
            write(strips[index].chunk!, strips[index].chunkLength)
            free(strips[index].chunk)
            strips[index].chunk = nil
        }
        end.withUnsafeBytes { write($0.baseAddress!, $0.count) }
        return Data(bytesNoCopy: file, count: total, deallocator: .free)
    }

    private static func chunk(_ type: String, _ body: Data) -> Data {
        var chunk = Data()
        chunk.appendBigEndian(UInt32(body.count))
        chunk.append(contentsOf: type.utf8)
        chunk.append(body)
        chunk.appendBigEndian(checksum(chunk.dropFirst(4)))
        return chunk
    }

    private static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(truncatingIfNeeded: crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))) }
    }

    /// The colour, DPI and Exif chunks the system writes for `image`, taken from a 1x1 PNG with the same properties.
    private static func metadataChunks(for image: CGImage, pointSize: CGSize?) -> Data? {
        guard let space = image.colorSpace,
              let provider = CGDataProvider(data: Data(count: 4) as CFData),
              let pixel = CGImage(
                width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4, space: space,
                bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false,
                intent: image.renderingIntent
              ) else { return nil }
        let pixelSize = pointSize.map {
            CGSize(width: $0.width / CGFloat(image.width), height: $0.height / CGFloat(image.height))
        }
        guard let png = systemData(for: pixel, pointSize: pixelSize) else { return nil }

        var kept = Data()
        var offset = 8
        while offset + 12 <= png.count {
            let length = png[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            guard offset + 12 + length <= png.count else { return nil }
            let type = String(decoding: png[offset + 4..<offset + 8], as: UTF8.self)
            var body = Data(png[offset + 8..<offset + 8 + length])
            switch type {
            case "IHDR", "IDAT", "IEND":
                break
            case "eXIf":
                // PixelXDimension and PixelYDimension: tag, type LONG, count 1, value.
                for (tag, value) in [(UInt8(0x02), image.width), (0x03, image.height)] {
                    guard let entry = body.range(of: Data([0xA0, tag, 0, 4, 0, 0, 0, 1])),
                          entry.upperBound + 4 <= body.count else { return nil }
                    var bytes = Data()
                    bytes.appendBigEndian(UInt32(value))
                    body.replaceSubrange(entry.upperBound..<entry.upperBound + 4, with: bytes)
                }
                kept.append(chunk(type, body))
            default:
                kept.append(chunk(type, body))
            }
            offset += 12 + length
        }
        return kept
    }

    // MARK: Pixels

    /// How the four bytes of a pixel are stored. Alpha or padding is always the last byte in memory.
    private struct PixelLayout {
        enum Alpha { case ignored, straight, premultiplied }
        let isBGR: Bool
        var alpha: Alpha

        init?(_ image: CGImage) {
            guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, !image.isMask, image.decode == nil,
                  !image.bitmapInfo.contains(.floatComponents),
                  let space = image.colorSpace, space.model == .rgb,
                  !CGColorSpaceUsesExtendedRange(space), !CGColorSpaceUsesITUR_2100TF(space) else { return nil }
            switch (image.alphaInfo, image.byteOrderInfo) {
            case (.premultipliedLast, .orderDefault), (.premultipliedLast, .order32Big): (isBGR, alpha) = (false, .premultiplied)
            case (.last, .orderDefault), (.last, .order32Big): (isBGR, alpha) = (false, .straight)
            case (.noneSkipLast, .orderDefault), (.noneSkipLast, .order32Big): (isBGR, alpha) = (false, .ignored)
            case (.premultipliedFirst, .order32Little): (isBGR, alpha) = (true, .premultiplied)
            case (.first, .order32Little): (isBGR, alpha) = (true, .straight)
            case (.noneSkipFirst, .order32Little): (isBGR, alpha) = (true, .ignored)
            default: return nil
            }
        }
    }

    private struct Source {
        let base: UnsafePointer<UInt8>
        let bytesPerRow: Int
        let width: Int
        var layout: PixelLayout
        var channels: Int { layout.alpha == .ignored ? 3 : 4 }

        func isRowOpaque(_ row: Int) -> Bool {
            let pixels = UnsafeRawPointer(base + row * bytesPerRow)
            var combined = UInt32.max
            for x in 0..<width { combined &= pixels.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self) }
            return UInt32(littleEndian: combined) >> 24 == 0xFF
        }

        /// Writes one row as RGB, or RGBA with straight alpha.
        func copyRow(_ row: Int, to output: UnsafeMutablePointer<UInt8>) {
            var input = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: base + row * bytesPerRow),
                height: 1, width: vImagePixelCount(width), rowBytes: width * 4
            )
            var result = vImage_Buffer(data: output, height: 1, width: vImagePixelCount(width), rowBytes: width * channels)
            let flags = vImage_Flags(kvImageDoNotTile)
            guard layout.alpha != .ignored else {
                if layout.isBGR {
                    vImageConvert_BGRA8888toRGB888(&input, &result, flags)
                } else {
                    vImageConvert_RGBA8888toRGB888(&input, &result, flags)
                }
                return
            }
            if layout.isBGR {
                vImagePermuteChannels_ARGB8888(&input, &result, [2, 1, 0, 3], flags)
            } else {
                memcpy(output, input.data, width * 4)
            }
            if layout.alpha == .premultiplied {
                vImageUnpremultiplyData_RGBA8888(&result, &result, flags)
            }
        }
    }

    // MARK: Strips

    private struct Strip {
        var isOpaque = false
        /// A complete IDAT chunk (malloc), or nil if compression failed.
        var chunk: UnsafeMutablePointer<UInt8>?
        var chunkLength = 0
        var adler: uLong = 1
        var uncompressedLength = 0

        /// Filters and deflates row by row, so only the compressed bytes are held in memory.
        mutating func compress(_ rows: Range<Int>, of source: Source, isLast: Bool) {
            let rowLength = source.width * source.channels
            uncompressedLength = (rowLength + 1) * rows.count

            // zlib keeps a pointer back to the stream, so it needs a stable address.
            let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
            stream.initialize(to: z_stream())
            defer { stream.deallocate() }
            // Level 1 with the Up filter: larger levels save little on screenshots and take several times longer.
            // Negative window bits mean raw deflate, so strips can be joined.
            guard deflateInit2_(stream, 1, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                                ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return }
            defer { deflateEnd(stream) }

            let capacity = Int(deflateBound(stream, uLong(uncompressedLength))) + 64
            // Previous row, current row, and the filtered row with its leading filter type byte.
            guard let scratch = calloc(3, rowLength + 1) else { return }
            defer { free(scratch) }
            guard let output = malloc(capacity + 12) else { return }
            var isComplete = false
            defer { if !isComplete { free(output) } }

            let bytes = output.assumingMemoryBound(to: UInt8.self)
            var previous = scratch.assumingMemoryBound(to: UInt8.self)
            var current = previous + rowLength
            let filtered = current + rowLength
            filtered[0] = 2 // Up
            if rows.lowerBound > 0 { source.copyRow(rows.lowerBound - 1, to: previous) }

            stream.pointee.next_out = bytes + 8
            stream.pointee.avail_out = uInt(capacity)
            for row in rows {
                source.copyRow(row, to: current)
                for i in 0..<rowLength { filtered[i + 1] = current[i] &- previous[i] }
                adler = adler32(adler, filtered, uInt(rowLength + 1))
                stream.pointee.next_in = filtered
                stream.pointee.avail_in = uInt(rowLength + 1)
                // A sync flush ends the strip on a byte boundary without ending the stream.
                let isLastRow = row == rows.upperBound - 1
                let flush = isLastRow ? (isLast ? Z_FINISH : Z_SYNC_FLUSH) : Z_NO_FLUSH
                guard deflate(stream, flush) == (flush == Z_FINISH ? Z_STREAM_END : Z_OK),
                      stream.pointee.avail_in == 0, stream.pointee.avail_out > 0 else { return }
                swap(&previous, &current)
            }

            let length = Int(stream.pointee.total_out)
            output.storeBytes(of: UInt32(length).bigEndian, as: UInt32.self)
            memcpy(output + 4, "IDAT", 4)
            let crc = UInt32(truncatingIfNeeded: crc32(0, bytes + 4, uInt(length + 4)))
            (output + 8 + length).storeBytes(of: crc.bigEndian, as: UInt32.self)
            chunk = bytes
            chunkLength = length + 12
            isComplete = true
        }
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
