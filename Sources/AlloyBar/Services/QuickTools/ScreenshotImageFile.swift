// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation
import ImageIO
import VorssaintBloodCore

/// One payload and extension for every editor file output; clipboard images stay PNG/TIFF.
struct ScreenshotImageFile {
    let data: Data
    let format: MediaImageFormat

    private static let supportedIdentifiers: Set<String> = Set(
        CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
    )

    static func resolvedFormat(for export: ScreenshotRenderer.Export,
                               preferredFormat: MediaImageFormat) -> MediaImageFormat {
        if [.jpeg, .heic].contains(preferredFormat),
           supportedIdentifiers.contains(preferredFormat.contentType.identifier),
           !hasTransparency(export.image) {
            return preferredFormat
        }
        return .png
    }

    /// Streams encoded image bytes straight to a sibling temp file via ImageIO
    /// and atomically replaces `url`, avoiding buffering multi-MB exports in RAM.
    /// Returns the actual format written (`.png` if lossy encoding falls back).
    static func write(_ export: ScreenshotRenderer.Export,
                      preferredFormat: MediaImageFormat,
                      to url: URL) -> (format: MediaImageFormat, finalURL: URL)? {
        let targetFormat = resolvedFormat(for: export, preferredFormat: preferredFormat)
        if targetFormat != .png {
            let tempURL = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
            if let destination = CGImageDestinationCreateWithURL(
                tempURL as CFURL, targetFormat.contentType.identifier as CFString, 1, nil) {
                let properties = [
                    kCGImageDestinationLossyCompressionQuality: 1.0,
                    kCGImagePropertyDPIWidth: Double(export.scale) * 72,
                    kCGImagePropertyDPIHeight: Double(export.scale) * 72
                ] as CFDictionary
                CGImageDestinationAddImage(destination, export.image, properties)
                if CGImageDestinationFinalize(destination) {
                    let renamed = tempURL.withUnsafeFileSystemRepresentation { src in
                        url.withUnsafeFileSystemRepresentation { dst in
                            guard let src, let dst else { return Int32(-1) }
                            return rename(src, dst)
                        }
                    }
                    if renamed == 0 {
                        return (targetFormat, url)
                    }
                }
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
        let pngURL = url.pathExtension.lowercased() == MediaImageFormat.png.fileExtension
            ? url
            : url.deletingPathExtension().appendingPathExtension(MediaImageFormat.png.fileExtension)
        guard ScreenshotRenderer.writePNG(from: export.image, scale: export.scale, to: pngURL) else {
            return nil
        }
        return (.png, pngURL)
    }

    static func encode(_ export: ScreenshotRenderer.Export,
                       preferredFormat: MediaImageFormat) -> ScreenshotImageFile? {
        let targetFormat = resolvedFormat(for: export, preferredFormat: preferredFormat)
        if targetFormat != .png {
            let data = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(
                data, targetFormat.contentType.identifier as CFString, 1, nil) {
                let properties = [
                    kCGImageDestinationLossyCompressionQuality: 1.0,
                    kCGImagePropertyDPIWidth: Double(export.scale) * 72,
                    kCGImagePropertyDPIHeight: Double(export.scale) * 72
                ] as CFDictionary
                CGImageDestinationAddImage(destination, export.image, properties)
                if CGImageDestinationFinalize(destination) {
                    return ScreenshotImageFile(data: data as Data, format: targetFormat)
                }
            }
        }
        guard let data = ScreenshotRenderer.pngData(from: export.image, scale: export.scale) else { return nil }
        return ScreenshotImageFile(data: data, format: .png)
    }

    private static func hasTransparency(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              image.height > 0,
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              image.bytesPerRow <= CFDataGetLength(data) / image.height else { return true }
        var offset: Int
        switch image.alphaInfo {
        case .first, .premultipliedFirst: offset = 0
        case .last, .premultipliedLast: offset = 3
        default: return true
        }
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        if order == .byteOrder32Little { offset = 3 - offset }
        else if order != .byteOrderDefault && order != .byteOrder32Big { return true }
        let res = vcore_img_has_transparency_rgba32(
            bytes,
            CFDataGetLength(data),
            UInt64(image.width),
            UInt64(image.height),
            UInt64(image.bytesPerRow),
            UInt64(offset)
        )
        if vcore_last_trap_code() == 0 {
            return res != 0
        }
        for row in 0..<image.height {
            for column in 0..<image.width {
                if bytes[row * image.bytesPerRow + column * 4 + offset] != 255 { return true }
            }
        }
        return false
    }
}
