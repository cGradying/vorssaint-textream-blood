// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ImageIO
import UniformTypeIdentifiers

/// AppKit can read the original NSURL directly. Its Swift overlay takes a path URL.
@objc private protocol ScreenshotFileImageReader {
    @objc(imageRepsWithContentsOfURL:)
    static func representationsForFile(_ file: NSURL) -> [NSImageRep]?
}

/// Reads encoded dimensions before decoding, so declining a large file allocates no bitmap.
struct ScreenshotImageImport {
    static let maximumDimension = 6_000
    private let source: CGImageSource?
    private let sourceIndex: Int
    private let predecodedImage: (CGImage, CGFloat)?
    let pixelSize: CGSize
    let sourceFormat: MediaImageFormat
    private let scale: CGFloat

    var requiresSizeChoice: Bool {
        max(pixelSize.width, pixelSize.height) > CGFloat(Self.maximumDimension)
    }

    var reducedMaximumDimension: Int {
        let size = MediaImageResizeMode.maxDimension(Self.maximumDimension).targetSize(for: pixelSize)
        return Int(max(size.width, size.height))
    }

    private init?(source: CGImageSource) {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as NSDictionary?,
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0 else { return nil }
        self.source = source
        sourceIndex = index
        predecodedImage = nil
        let type = CGImageSourceGetType(source) as String?
        sourceFormat = CGImageSourceGetCount(source) == 1
            ? [MediaImageFormat.jpeg, .png, .heic].first(where: { $0.contentType.identifier == type }) ?? .png : .png
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        pixelSize = CGSize(width: rotated ? height.doubleValue : width.doubleValue,
                           height: rotated ? width.doubleValue : height.doubleValue)
        let dpiX = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let dpiY = (properties[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
        scale = ScreenshotSupport.clipboardImageScale(
            pixelSize: CGSize(width: width.doubleValue, height: height.doubleValue),
            pointSize: CGSize(width: width.doubleValue * 72 / dpiX,
                              height: height.doubleValue * 72 / dpiY))
    }

    private init(image: NSImage, cgImage: CGImage) {
        source = nil
        sourceIndex = 0
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        pixelSize = size
        sourceFormat = .png
        scale = ScreenshotSupport.clipboardImageScale(pixelSize: size, pointSize: image.size)
        predecodedImage = (cgImage, scale)
    }

    init?(url: URL) {
        self.init(file: url as NSURL)
    }

    init?(file: NSURL) {
        if let source = CGImageSourceCreateWithURL(file as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary),
           let input = Self(source: source) {
            self = input
        } else {
            let image: NSImage?
            if file.isFileReferenceURL() {
                // Avoid copying the entire file just to find out whether AppKit can read it.
                let reader: AnyClass = NSImageRep.self
                guard let reps = reader.representationsForFile?(file), let first = reps.first else { return nil }
                let result = NSImage(size: first.size)
                result.addRepresentations(reps)
                image = result
            } else {
                image = NSImage(contentsOf: file as URL)
            }
            if let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                self.init(image: image, cgImage: cg)
                return
            }
            guard let data = image?.tiffRepresentation else { return nil }
            self.init(data: data)
        }
    }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        self.init(source: source)
    }

    init?(pasteboard: NSPasteboard) {
        if let url = Self.fileURL(from: pasteboard), let input = Self(url: url) {
            self = input
            return
        }
        // AppKit may synthesize TIFF by decoding the full JPEG or HEIC.
        // Read encoded formats first so the size choice precedes that work.
        let types: [NSPasteboard.PasteboardType] = [
            .png, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier), .tiff
        ]
        for type in types {
            if let data = pasteboard.data(forType: type), let input = Self(data: data) {
                self = input
                return
            }
        }
        guard let image = NSImage(pasteboard: pasteboard) else { return nil }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            self.init(image: image, cgImage: cg)
            return
        }
        guard let data = image.tiffRepresentation else { return nil }
        self.init(data: data)
    }

    static func fileURL(from pasteboard: NSPasteboard) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [NSURL])?.first as URL?
    }

    func decode() -> (image: CGImage, scale: CGFloat)? {
        if let predecodedImage {
            if requiresSizeChoice, max(predecodedImage.0.width, predecodedImage.0.height) > reducedMaximumDimension {
                let target = MediaImageResizeMode.maxDimension(Self.maximumDimension).targetSize(for: pixelSize)
                let w = max(1, Int(target.width.rounded()))
                let h = max(1, Int(target.height.rounded()))
                if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    ctx.interpolationQuality = .high
                    ctx.draw(predecodedImage.0, in: CGRect(x: 0, y: 0, width: w, height: h))
                    if let scaled = ctx.makeImage() { return (scaled, predecodedImage.1) }
                }
            }
            return predecodedImage
        }
        guard let source,
              let image = MediaImageProcessing.decode(source, at: sourceIndex,
                                                      maximumDimension: reducedMaximumDimension) else { return nil }
        return (image, scale)
    }
}
