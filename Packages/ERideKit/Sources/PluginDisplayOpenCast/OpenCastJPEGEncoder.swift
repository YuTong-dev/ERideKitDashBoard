// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room CVPixelBuffer unwrap, [UInt8] pixelData swizzle, and pure-CPU CoreGraphics/ImageIO JPEG encoder.

import CoreGraphics
import CoreVideo
import ERideDomain
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class OpenCastJPEGEncoder: @unchecked Sendable {
    public static let minDimension = 16
    public static let maxDimension = 4096

    private let encodeLock = NSLock()
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    public init() {}

    /// Unwraps `DisplayFrame.nativeBuffer` (`CVPixelBuffer`) zero-copy or converts `pixelData` (`.bgra32`/`.rgba32`)
    /// with overflow guards and strict `[UInt8](pixelData)` indexing.
    public static func extractPixelBuffer(from frame: DisplayFrame) -> CVPixelBuffer? {
        if let native = frame.nativeBuffer {
            let cfObject = native as CFTypeRef
            if CFGetTypeID(cfObject) == CVPixelBufferGetTypeID() {
                return unsafeBitCast(cfObject, to: CVPixelBuffer.self)
            }
        }

        guard let pixelData = frame.pixelData,
              frame.width > 0,
              frame.height > 0,
              frame.width <= maxDimension,
              frame.height <= maxDimension else {
            return nil
        }

        let (rowByteCount, rowOverflow) = frame.width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow, frame.bytesPerRow >= rowByteCount else {
            return nil
        }
        let (requiredBytes, totalOverflow) = frame.bytesPerRow.multipliedReportingOverflow(by: frame.height)
        guard !totalOverflow, pixelData.count >= requiredBytes else {
            return nil
        }

        let sourceBytes = [UInt8](pixelData)
        guard sourceBytes.count >= requiredBytes else { return nil }

        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            frame.width,
            frame.height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let destBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let destPtr = baseAddress.assumingMemoryBound(to: UInt8.self)

        for row in 0..<frame.height {
            let srcRowStart = row * frame.bytesPerRow
            let dstRowPtr = destPtr.advanced(by: row * destBytesPerRow)
            switch frame.pixelFormat {
            case .bgra32:
                sourceBytes.withUnsafeBufferPointer { buf in
                    guard let srcBase = buf.baseAddress else { return }
                    dstRowPtr.update(from: srcBase.advanced(by: srcRowStart), count: min(rowByteCount, destBytesPerRow))
                }
            case .rgba32:
                for col in 0..<frame.width {
                    let s = srcRowStart + col * 4
                    let d = col * 4
                    dstRowPtr[d + 0] = sourceBytes[s + 2]
                    dstRowPtr[d + 1] = sourceBytes[s + 1]
                    dstRowPtr[d + 2] = sourceBytes[s + 0]
                    dstRowPtr[d + 3] = sourceBytes[s + 3]
                }
            }
        }
        return pixelBuffer
    }

    public func encodeJPEG(
        frame: DisplayFrame,
        targetWidth: Int,
        targetHeight: Int,
        quality: Double
    ) -> Data? {
        guard let pixelBuffer = Self.extractPixelBuffer(from: frame) else {
            return nil
        }
        let safeW = max(Self.minDimension, min(Self.maxDimension, targetWidth))
        let safeH = max(Self.minDimension, min(Self.maxDimension, targetHeight))
        let safeQuality = OpenCastDisplayConfig.sanitizeQuality(quality)

        return encodeLock.withLock {
            autoreleasepool { () -> Data? in
                func encodeCGImage(_ image: CGImage) -> Data? {
                    let outData = NSMutableData()
                    guard let dest = CGImageDestinationCreateWithData(
                        outData as CFMutableData,
                        UTType.jpeg.identifier as CFString,
                        1,
                        nil
                    ) else {
                        return nil
                    }
                    let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: CGFloat(safeQuality)]
                    CGImageDestinationAddImage(dest, image, opts as CFDictionary)
                    guard CGImageDestinationFinalize(dest) else { return nil }
                    return outData as Data
                }

                if CVPixelBufferGetWidth(pixelBuffer) == safeW && CVPixelBufferGetHeight(pixelBuffer) == safeH {
                    return Self.withLockedCGImage(from: pixelBuffer, colorSpace: colorSpace, alphaInfo: .noneSkipFirst) { directImage -> Data? in
                        encodeCGImage(directImage)
                    }
                }

                let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                guard let ctx = CGContext(
                    data: nil,
                    width: safeW,
                    height: safeH,
                    bitsPerComponent: 8,
                    bytesPerRow: safeW * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else {
                    return nil
                }
                ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: safeW, height: safeH))
                let drew = Self.withLockedCGImage(from: pixelBuffer, colorSpace: colorSpace) { srcImage -> Bool? in
                    let srcW = CGFloat(srcImage.width)
                    let srcH = CGFloat(srcImage.height)
                    let dstW = CGFloat(safeW)
                    let dstH = CGFloat(safeH)
                    let scale = min(dstW / srcW, dstH / srcH)
                    let drawW = srcW * scale
                    let drawH = srcH * scale
                    let dx = (dstW - drawW) * 0.5
                    let dy = (dstH - drawH) * 0.5
                    ctx.interpolationQuality = .medium
                    ctx.draw(srcImage, in: CGRect(x: dx, y: dy, width: drawW, height: drawH))
                    return true
                }
                guard drew == true, let outputImage = ctx.makeImage() else { return nil }
                return encodeCGImage(outputImage)
            }
        }
    }

    private static func withLockedCGImage<T>(
        from pixelBuffer: CVPixelBuffer,
        colorSpace: CGColorSpace,
        alphaInfo: CGImageAlphaInfo = .premultipliedFirst,
        _ body: (CGImage) -> T?
    ) -> T? {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) == 0,
              CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return nil
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else {
            return nil
        }
        let (minRowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow else { return nil }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard bytesPerRow >= minRowBytes else { return nil }
        let bitmapInfo = alphaInfo.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ),
        let image = ctx.makeImage(),
        image.width > 0,
        image.height > 0 else {
            return nil
        }
        return body(image)
    }
}
