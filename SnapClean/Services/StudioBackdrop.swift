import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum StudioBackdrop {
    private static func file(_ id: UUID, in project: URL) -> URL {
        project.appendingPathComponent("Background-\(id.uuidString).png")
    }

    /// Copy only the oriented pixels so the original file, metadata and
    /// security-scoped access are not needed on subsequent launches.
    static func store(_ source: URL, in project: URL) async throws -> UUID {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let id = UUID()
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(input, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary),
              let destination = CGImageDestinationCreateWithURL(file(id, in: project) as CFURL,
                UTType.png.identifier as CFString, 1, nil) else {
            throw RecordingIssue.message("Couldn’t open this background image.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw RecordingIssue.message("Couldn’t save the background in this project.")
        }
        return id
    }

    static func load(_ id: UUID, from project: URL) throws -> CIImage {
        guard let image = CIImage(contentsOf: file(id, in: project)), !image.extent.isEmpty else {
            throw RecordingIssue.message("The background image is missing from the Studio project.")
        }
        return image
    }
}
