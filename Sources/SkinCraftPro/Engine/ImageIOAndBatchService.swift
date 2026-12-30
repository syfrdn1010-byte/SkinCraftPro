import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg = "JPEG"
    case png = "PNG"
    case tiff = "TIFF (Lossless)"
    case heic = "HEIC"

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .tiff: return "tiff"
        case .heic: return "heic"
        }
    }

    public var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        case .tiff: return .tiff
        case .heic: return .heic
        }
    }
}

public struct ExportOptions: Sendable {
    public var format: ExportFormat = .jpeg
    public var jpegQuality: Double = 0.94
    public var filenameSuffix: String = "_retouched"

    public var utType: UTType { format.utType }
    public var fileExtension: String { format.fileExtension }

    public init() {}
}

public enum ImageIOError: LocalizedError {
    case failedToLoad(URL)
    case failedToWrite(URL)

    public var errorDescription: String? {
        switch self {
        case .failedToLoad(let url):
            return "Could not decode image at \(url.lastPathComponent)."
        case .failedToWrite(let url):
            return "Could not save exported image to \(url.lastPathComponent)."
        }
    }
}

/// Handles single-image high-resolution export and multi-photo batch retouching (SkinFiner Batch style).
public final class ImageIOAndBatchService {
    /// Loads JPEG, PNG, HEIC, TIFF, or Camera RAW respecting EXIF orientation.
    public static func loadOrientedCGImage(from url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageIOError.failedToLoad(url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return cg
        }
        guard let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ImageIOError.failedToLoad(url)
        }
        return cg
    }

    public static func save(cgImage: CGImage, to url: URL, options: ExportOptions) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            options.format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageIOError.failedToWrite(url)
        }

        var props: [CFString: Any] = [:]
        if options.format == .jpeg || options.format == .heic {
            props[kCGImageDestinationLossyCompressionQuality] = options.jpegQuality
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ImageIOError.failedToWrite(url)
        }
    }

    /// Processes a folder/list of portraits automatically using Vision Auto-Skin + current RetouchSettings.
    public static func runBatchRetouch(
        inputURLs: [URL],
        outputDirectory: URL,
        settings: RetouchSettings,
        exportOptions: ExportOptions,
        faceEngine: FaceDetectionEngine,
        renderer: MetalRetouchRenderer,
        onProgress: @MainActor @escaping (Int, Int, String) -> Void
    ) async throws -> Int {
        var successCount = 0
        let total = inputURLs.count

        // Batch clears per-image manual spots since coordinates are photo-specific
        var batchSettings = settings
        batchSettings.blemish.manualSpots = []

        for (index, url) in inputURLs.enumerated() {
            await onProgress(index, total, url.lastPathComponent)
            let cgImage = try loadOrientedCGImage(from: url)
            let analysis = try await faceEngine.analyze(image: cgImage, blushStyle: batchSettings.makeup.blushStyle)
            let rendered = try renderer.renderFullResolutionExport(
                sourceImage: cgImage,
                analysis: analysis,
                settings: batchSettings
            )

            let baseName = url.deletingPathExtension().lastPathComponent
            let outURL = outputDirectory.appendingPathComponent("\(baseName)\(exportOptions.filenameSuffix).\(exportOptions.format.fileExtension)")
            try save(cgImage: rendered, to: outURL, options: exportOptions)
            successCount += 1
        }

        await onProgress(total, total, "Completed")
        return successCount
    }
}
