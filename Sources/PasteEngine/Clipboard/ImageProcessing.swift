import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Image helpers for captured clipboard images. Everything here is synchronous and CPU-bound except
/// `recognizeText` — call the synchronous functions from a background task, never inside the
/// monitor or on the main thread for large images.
enum ImageProcessing {
    /// Formats stored as-is. Anything else (TIFF, BMP, PICT, …) is converted to PNG.
    static let passthroughTypes: Set<String> = [
        UTType.png.identifier, UTType.jpeg.identifier, UTType.heic.identifier,
        UTType.gif.identifier, UTType.webP.identifier,
    ]

    /// TIFF/BMP/other → PNG (first frame, metadata such as DPI and orientation preserved).
    /// PNG/JPEG/HEIC/GIF/WebP and undecodable data are returned unchanged.
    static func normalized(_ data: Data, uti: String) -> (data: Data, uti: String) {
        guard !data.isEmpty, !passthroughTypes.contains(uti),
              let source = makeSource(data) else { return (data, uti) }
        // The declared type can be wrong; trust what ImageIO actually sees.
        if let actual = CGImageSourceGetType(source) as String?, passthroughTypes.contains(actual) {
            return (data, actual)
        }
        guard let png = encode(source: source, as: .png) else { return (data, uti) }
        return (png, UTType.png.identifier)
    }

    /// Downscaled PNG whose longer side is at most `maxPixelSize` (never upscaled), orientation applied.
    static func thumbnailPNG(_ data: Data, maxPixelSize: Int = 360) -> Data? {
        guard maxPixelSize > 0, let source = makeSource(data) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(image: thumbnail, as: .png)
    }

    /// Pixel dimensions as displayed (EXIF orientations 5–8 swap width and height).
    static func pixelSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = makeSource(data),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
                as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    /// Recognized text (lines joined with "\n"), or nil when the image contains no text or cannot be
    /// read. Vision, accurate level, automatic language detection, language correction. Runs on a
    /// background task, never on the caller's actor.
    static func recognizeText(_ data: Data) async -> String? {
        guard !data.isEmpty else { return nil }
        return await Task.detached(priority: .utility) { () -> String? in
            guard !Task.isCancelled else { return nil }
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = true
            do {
                let observations = try await request.perform(on: data)
                let lines = observations
                    .compactMap { $0.topCandidates(1).first?.string }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let text = lines.joined(separator: "\n")
                return text.isEmpty ? nil : text
            } catch {
                let nsError = error as NSError
                Log.clipboard.error("Text recognition failed: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
                return nil
            }
        }.value
    }

    /// The image format ImageIO detects in `data`, if any.
    static func detectedType(_ data: Data) -> UTType? {
        guard let source = makeSource(data), let identifier = CGImageSourceGetType(source) as String? else { return nil }
        return UTType(identifier)
    }

    /// Re-encodes `data` as the given type (used for promised pasteboard representations).
    static func converted(_ data: Data, to type: UTType) -> Data? {
        guard let source = makeSource(data) else { return nil }
        if let actual = CGImageSourceGetType(source) as String?, actual == type.identifier { return data }
        return encode(source: source, as: type)
    }

    // MARK: Private

    private static func makeSource(_ data: Data) -> CGImageSource? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        return source
    }

    private static func encode(source: CGImageSource, as type: UTType) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [:]
        if type == .tiff {
            // LZW keeps pasteboard TIFFs a fraction of the uncompressed size; every reader supports it.
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5]
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, properties.isEmpty ? nil : properties as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length > 0 else { return nil }
        return output as Data
    }

    private static func encode(image: CGImage, as type: UTType) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), output.length > 0 else { return nil }
        return output as Data
    }
}
