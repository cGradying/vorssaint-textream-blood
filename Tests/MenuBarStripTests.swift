// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import IOSurface

/// The menu bar pills, through the same Blood layout and Rust painter the app
/// links.
enum MenuBarStripTests {
    private static func reading(_ fraction: Double?, _ meter: MenuBarStrip.Meter = .waterfall,
                                label: String = "TST", isLarge: Bool = false) -> MenuBarStrip.Reading {
        MenuBarStrip.Reading(label: label, meter: meter, fraction: fraction, isLarge: isLarge,
                             colors: [0x00FF00, 0x0000FF, 0xFF0000], mediumPercent: 70, highPercent: 90)
    }

    /// RGBA, top row first.
    private static func pixels(_ image: CGImage) -> [UInt8] {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeRawBufferPointer(start: context.data!, count: image.width * image.height * 4))
    }

    /// What the window server reads, in the same order.
    private static func pixels(_ surface: IOSurface) -> [UInt8] {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let bytes = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
        var result: [UInt8] = []
        for row in 0..<surface.height {
            for column in 0..<surface.width {
                let at = row * surface.bytesPerRow + column * 4
                for channel in [2, 1, 0, 3] { result.append(bytes[at + channel]) }
            }
        }
        return result
    }

    private static func count(_ image: CGImage?, channel: Int) -> Int {
        guard let image else { return 0 }
        let bytes = pixels(image)
        var found = 0
        for at in stride(from: 0, to: bytes.count, by: 4) {
            let strong = bytes[at + channel] > 180
            let others = (0..<3).filter { $0 != channel && bytes[at + $0] >= 60 }
            if strong && others.isEmpty { found += 1 }
        }
        return found
    }

    static func run(_ suite: TestSuite) {
        for meter in [MenuBarStrip.Meter.waterfall, .cores, .battery, .banks, .sectors] {
            for isLarge in [false, true] {
                func lit(_ load: Double) -> Int {
                    var next = reading(load, meter, label: "\(meter)", isLarge: isLarge)
                    switch meter {
                    case .waterfall: next.detail = Array(repeating: load, count: 8)
                    case .cores: next.detail = Array(repeating: load, count: 24)
                    case .banks: next.detail = [(load * 16).rounded(), 1, 1, 1]
                    case .sectors: next.detail = [(load * 16).rounded(), 1, 1, 0]
                    case .battery: break
                    }
                    return count(MenuBarStrip.pill(for: next)?.resting, channel: 1)
                }
                let low = lit(0.11)
                suite.expect(low > 0 && lit(0.61) > low, "the \(meter) meter fills with its reading, large \(isLarge)")
            }
        }

        guard let pill = MenuBarStrip.pill(for: reading(0.42)), let first = pill.resting else {
            suite.expect(false, "the native kernels draw a pill")
            return
        }
        let placeholder = pill.image, version = pill.version
        suite.expect(placeholder.size.height == 18 && first.width == Int(placeholder.size.width) * 2,
                     "a pill is painted at twice its size in points")
        suite.expect(MenuBarStrip.pill(for: reading(0.4200001)) === pill && pill.version == version,
                     "a change too small to see is no change")
        suite.expect(MenuBarStrip.pill(for: reading(0.43)) === pill && pill.version == version + 1,
                     "a change of only the number is one")
        suite.expect(MenuBarStrip.pill(for: reading(0.95)) === pill && pill.image === placeholder,
                     "a new reading keeps the title's placeholder, so nothing is laid out again")
        suite.expect(count(first, channel: 1) > 0 && count(pill.resting, channel: 1) == 0
                        && count(pill.resting, channel: 0) > 0, "a pill takes the colour of its level")
        let shown = pill.surface()
        suite.expect(shown.map(pixels) == pill.resting.map(pixels), "a layer and a placeholder show the same pill")
        suite.expect(shown != nil && pill.surface() !== shown, "the surface last handed out is not painted over")
        for fraction in [nil, 0, 1] as [Double?] {
            suite.expect(MenuBarStrip.pill(for: reading(fraction)) === pill, "no reading changes a pill's width")
        }
        suite.expect(MenuBarStrip.pill(showing: placeholder) === pill, "a placeholder leads back to its pill")
        suite.expect(MenuBarStrip.pill(for: reading(0.42, isLarge: true)) !== pill, "another size is another pill")

        func isDrawn(_ image: NSImage) -> Bool {
            var rect = CGRect(origin: .zero, size: image.size)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
                .map { pixels($0).contains { $0 > 0 } } ?? false
        }
        suite.expect(isDrawn(placeholder), "a placeholder draws the pill where no layer does")
        let overlay = NSView()
        pill.overlay = overlay
        suite.expect(!isDrawn(placeholder), "and leaves it to the layer where one does")
        pill.overlay = nil

        var battery = reading(0.8, .battery, label: "BAT")
        let idle = MenuBarStrip.pill(for: battery)?.resting.map(pixels)
        battery.plugged = true
        let plugged = MenuBarStrip.pill(for: battery)?.resting.map(pixels)
        battery.charging = true
        let charging = MenuBarStrip.pill(for: battery)?.resting.map(pixels)
        suite.expect(idle != nil && idle != plugged && plugged != charging && idle != charging,
                     "idle, plugged and charging batteries look different")
    }
}
