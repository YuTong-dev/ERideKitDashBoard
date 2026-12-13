import CoreGraphics
import ERideDomain
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum CustomWallpaperError: LocalizedError, Equatable, Sendable {
    case unsupportedTheme
    case emptyImageData
    case unsupportedFormat
    case imageTooSmall
    case encodeFailed

    public var errorDescription: String? {
        switch self {
        case .unsupportedTheme: return "当前主题未声明支持自定义静态壁纸"
        case .emptyImageData: return "所选图片为空，请重新选择"
        case .unsupportedFormat: return "无法解码所选图片，请选择 JPG / PNG / HEIC / WebP 静态照片"
        case .imageTooSmall: return "图片尺寸过小，请选择更清晰的照片"
        case .encodeFailed: return "壁纸处理保存失败，请检查存储空间后重试"
        }
    }
}

public struct SanitizedWallpaperImage {
    public let cgImage: CGImage
    public let jpegData: Data
    public let luminance: Double
    public let width: Int
    public let height: Int
}

/// Thread-safe per-theme app-private storage & sanitization pipeline for static custom wallpapers.
/// Stores downsampled, EXIF-stripped, alpha-flattened `<theme_id>.jpg` (`<= 1600 px`) under `ERideDash/custom_wallpapers`.
public final class CustomWallpaperStore: @unchecked Sendable {
    public static let maxPixelDimension: Int = 1600
    public static let minPixelDimension: Int = 16
    public static let jpegQuality: CGFloat = 0.90

    private let baseDirectory: URL
    private let lock = NSLock()
    private var cachedConfigs: [String: CustomWallpaperConfig] = [:]

    public static func defaultDirectory() -> URL {
        let fm = FileManager.default
        let appSupport = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        return appSupport
            .appendingPathComponent("ERideDash", isDirectory: true)
            .appendingPathComponent("custom_wallpapers", isDirectory: true)
    }

    public init(baseDirectory: URL = CustomWallpaperStore.defaultDirectory()) {
        self.baseDirectory = baseDirectory
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        self.cachedConfigs = Self.readConfigsFile(at: baseDirectory.appendingPathComponent("configs.json"))
    }

    private static func safeFileStem(for themeID: String) -> String {
        themeID.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
    }

    public func imageURL(forThemeID themeID: String) -> URL {
        baseDirectory.appendingPathComponent("\(Self.safeFileStem(for: themeID)).jpg")
    }

    public func config(forThemeID themeID: String) -> CustomWallpaperConfig {
        lock.withLock { (cachedConfigs[themeID] ?? CustomWallpaperConfig()).clamped() }
    }

    public func hasImage(forThemeID themeID: String) -> Bool {
        FileManager.default.fileExists(atPath: imageURL(forThemeID: themeID).path)
    }

    public func loadImage(forThemeID themeID: String) -> CGImage? {
        let url = imageURL(forThemeID: themeID)
        guard FileManager.default.fileExists(atPath: url.path),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        return cg
    }

    public func saveConfig(_ config: CustomWallpaperConfig, forThemeID themeID: String) {
        let clamped = config.clamped()
        lock.withLock {
            cachedConfigs[themeID] = clamped
            Self.writeConfigsFile(cachedConfigs, to: baseDirectory.appendingPathComponent("configs.json"))
        }
    }

    @discardableResult
    public func saveWallpaper(
        rawData: Data,
        forThemeID themeID: String,
        supportsCustomWallpaper: Bool = true
    ) throws -> SanitizedWallpaperImage {
        guard supportsCustomWallpaper else { throw CustomWallpaperError.unsupportedTheme }
        guard !rawData.isEmpty else { throw CustomWallpaperError.emptyImageData }

        let sanitized = try Self.sanitizeImageData(rawData)
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try sanitized.jpegData.write(to: imageURL(forThemeID: themeID), options: [.atomic])

        var cfg = config(forThemeID: themeID)
        cfg.isEnabled = true
        cfg.imageLuminance = sanitized.luminance
        saveConfig(cfg, forThemeID: themeID)
        return sanitized
    }

    public func removeWallpaper(forThemeID themeID: String) {
        try? FileManager.default.removeItem(at: imageURL(forThemeID: themeID))
        var cfg = config(forThemeID: themeID)
        cfg.isEnabled = false
        saveConfig(cfg, forThemeID: themeID)
    }

    public static func sanitizeImageData(_ rawData: Data) throws -> SanitizedWallpaperImage {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            throw CustomWallpaperError.unsupportedFormat
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CustomWallpaperError.unsupportedFormat
        }
        guard decoded.width >= minPixelDimension && decoded.height >= minPixelDimension else {
            throw CustomWallpaperError.imageTooSmall
        }

        let w = decoded.width
        let h = decoded.height
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: bitmapInfo) else {
            throw CustomWallpaperError.encodeFailed
        }
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let flattened = ctx.makeImage() else {
            throw CustomWallpaperError.encodeFailed
        }

        let luma = estimateAverageLuminance(flattened)
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CustomWallpaperError.encodeFailed
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: jpegQuality]
        CGImageDestinationAddImage(dest, flattened, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw CustomWallpaperError.encodeFailed
        }

        return SanitizedWallpaperImage(
            cgImage: flattened,
            jpegData: outData as Data,
            luminance: luma,
            width: w,
            height: h
        )
    }

    private static func estimateAverageLuminance(_ image: CGImage) -> Double {
        let sampleW = 32
        let sampleH = 18
        let cs = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: sampleW, height: sampleH, bitsPerComponent: 8, bytesPerRow: sampleW * 4, space: cs, bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            return true
        }
        guard ok else { return 0.45 }
        var sum = 0.0
        let count = sampleW * sampleH
        for i in 0..<count {
            let r = Double(pixels[i * 4]) / 255.0
            let g = Double(pixels[i * 4 + 1]) / 255.0
            let b = Double(pixels[i * 4 + 2]) / 255.0
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return dClamp(sum / Double(max(1, count)), 0.0, 1.0)
    }

    private static func readConfigsFile(at url: URL) -> [String: CustomWallpaperConfig] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: CustomWallpaperConfig].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func writeConfigsFile(_ map: [String: CustomWallpaperConfig], to url: URL) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}
