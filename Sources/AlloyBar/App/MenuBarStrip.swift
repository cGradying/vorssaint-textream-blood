// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import IOSurface
import VorssaintBloodCore
import VorssaintRustCore

/// The Arch appearance's menu bar pills.
///
/// Blood lays a pill out and Rust paints it straight into memory the window
/// server reads; AppKit only draws each text once, as a mask. The status
/// item's title carries a placeholder per pill, the same object for as long as
/// the width holds, so a new reading never makes AppKit measure or lay out the
/// item. `MenuBarStripOverlay` shows the pills over those placeholders.
enum MenuBarStrip {
    /// The raw values are the kinds of `menu_strip.blood`.
    enum Meter: UInt8 {
        case waterfall, cores, battery, banks, sectors
    }

    struct Reading: Equatable {
        /// Also tells the pills of a menu bar apart.
        var label: String
        var meter: Meter
        var fraction: Double?
        /// What the meter shows beyond the reading: the load of each core,
        /// `firstCluster` of them in the first cluster; the last eight loads;
        /// the cells of app, wired, compressed and cached memory; or the used
        /// and purgeable cells and whether the disk is reading and writing.
        var detail: [Double?] = []
        var firstCluster = 0
        var isLarge: Bool
        /// `0xRRGGBB` for the normal, elevated and critical levels.
        var colors: [UInt32]
        var mediumPercent: Int
        var highPercent: Int
        /// Colour of the memory pressure dot, when that option is on.
        var dot: UInt32?
        var charging = false
        var plugged = false
        /// Gives the pill's edge the battery's colour.
        var warning = false

        var valueText: String { fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "--" }
        fileprivate var height: CGFloat { isLarge ? 20 : 18 }
    }

    // ponytail: painted at 2x only, so a 1x display gets it downsampled.
    // Render per backing scale if that ever looks soft.
    private static let scale: CGFloat = 2
    /// Room for 16 cores of four boxes and everything around them.
    private static let maxShapes = 90
    private static let maskWidth = 64

    private struct Plan: Equatable {
        var shapes: [Double]
        var width: Int
    }

    /// One pill's place in the menu bar. Touched on the main thread.
    final class Pill {
        /// The placeholder in the title. It draws the pill itself wherever no
        /// layer does.
        private(set) var image = NSImage()
        /// The view whose layer shows this pill, while one does.
        weak var overlay: NSView?
        /// Counts the visible changes.
        private(set) var version = 0
        private var reading: Reading
        private var plan: Plan
        private var surfaces: [IOSurface] = []
        private var latest: IOSurface?

        fileprivate init?(_ reading: Reading) {
            guard let plan = MenuBarStrip.plan(reading) else { return nil }
            (self.reading, self.plan) = (reading, plan)
            let size = NSSize(width: CGFloat(plan.width), height: reading.height)
            image = NSImage(size: size, flipped: false) { [weak self] rect in
                if let self, self.overlay == nil, let resting = self.resting {
                    NSGraphicsContext.current?.cgContext.draw(resting, in: rect)
                }
                return true
            }
            image.cacheMode = .never
        }

        /// Takes a new reading in place. False when it needs another size or
        /// could not be laid out.
        fileprivate func update(_ next: Reading) -> Bool {
            guard next != reading else { return true }
            guard next.isLarge == reading.isLarge, let plan = MenuBarStrip.plan(next), plan.width == self.plan.width else {
                return false
            }
            if plan != self.plan || next.valueText != reading.valueText || next.colors != reading.colors
                || next.dot != reading.dot {
                version += 1
            }
            self.plan = plan
            reading = next
            return true
        }

        private var pixelWidth: Int { plan.width * Int(scale) }
        private var pixelHeight: Int { Int(reading.height * scale) }

        /// The pill as it stands, for drawing outside a layer.
        var resting: CGImage? {
            guard let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight,
                                          bitsPerComponent: 8, bytesPerRow: pixelWidth * 4, space: sRGB,
                                          bitmapInfo: bgra),
                  let pixels = context.data, paint(into: pixels, stride: pixelWidth * 4) else { return nil }
            return context.makeImage()
        }

        /// The pill as it stands, for a layer. No copy and no colour
        /// conversion happens between Rust and the window server.
        func surface() -> IOSurface? {
            guard let surface = freeSurface() else { return nil }
            surface.lock(options: [], seed: nil)
            defer { surface.unlock(options: [], seed: nil) }
            guard paint(into: surface.baseAddress, stride: surface.bytesPerRow) else { return nil }
            latest = surface
            return surface
        }

        /// One that nothing on screen is reading: two usually take turns. The
        /// latest may not be marked in use yet, so it is never one of them.
        private func freeSurface() -> IOSurface? {
            if let free = surfaces.first(where: { !$0.isInUse && $0 !== latest }) { return free }
            guard let surface = IOSurface(properties: [
                .width: pixelWidth, .height: pixelHeight, .bytesPerElement: 4,
                .bytesPerRow: (pixelWidth * 4 + 63) & ~63, .pixelFormat: kCVPixelFormatType_32BGRA,
            ]) else { return nil }
            if let profile = sRGB.copyPropertyList() {
                IOSurfaceSetValue(unsafeBitCast(surface, to: IOSurfaceRef.self), kIOSurfaceColorSpace, profile)
            }
            if surfaces.count > 2 { surfaces.removeFirst() }
            surfaces.append(surface)
            return surface
        }

        private func paint(into pixels: UnsafeMutableRawPointer, stride: Int) -> Bool {
            let masks = MenuBarStrip.masks(for: reading)
            // In the order of the inks in `menu_strip.blood`.
            let dot: UInt32 = reading.dot ?? 0
            let fixed: [UInt32] = [0xFFFFFF, 0, 0x0E1316, dot, 0x38BDF7, 0xFFB340, 0xF472B6]
            let inks: [UInt32] = reading.colors + fixed
            var palette: [UInt8] = []
            for ink in inks {
                palette.append(UInt8(ink >> 16 & 255))
                palette.append(UInt8(ink >> 8 & 255))
                palette.append(UInt8(ink & 255))
            }
            return vrs_strip_raster(plan.shapes, plan.shapes.count, Double(scale), palette, palette.count,
                                    masks, masks.count, maskWidth,
                                    pixels.assumingMemoryBound(to: UInt8.self), stride * pixelHeight,
                                    pixelWidth, pixelHeight, stride) == 1
        }
    }

    private static var pills: [String: Pill] = [:]
    /// Counts the pills that could not take a reading in place, each of which
    /// needs a new title.
    private(set) static var replacements = 0

    /// Nil when a native kernel could not lay the reading out.
    static func pill(for reading: Reading) -> Pill? {
        if let known = pills[reading.label], known.update(reading) { return known }
        let pill = Pill(reading)
        pills[reading.label] = pill
        replacements += 1
        return pill
    }

    /// The pill a title's placeholder stands for.
    static func pill(showing image: NSImage) -> Pill? {
        pills.values.first { $0.image === image }
    }

    private static func plan(_ reading: Reading) -> Plan? {
        let values = [reading.fraction ?? -1] + reading.detail.map { $0 ?? -1 }
        var flags: UInt64 = reading.isLarge ? 1 : 0
        if reading.dot != nil { flags |= 2 }
        if reading.charging { flags |= 4 }
        if reading.plugged { flags |= 8 }
        if reading.warning { flags |= 16 }
        let text = [text(reading.label, isValue: false, isLarge: reading.isLarge).width,
                    text(reading.valueText, isValue: true, isLarge: reading.isLarge).width,
                    text("100%", isValue: true, isLarge: reading.isLarge).width]
        var width = 0.0
        let shapes = [Double](unsafeUninitializedCapacity: maxShapes * 10) { buffer, used in
            let count = vcore_strip_plan(reading.meter.rawValue, values, values.count,
                                         UInt64(max(0, reading.firstCluster)), flags,
                                         Double(reading.mediumPercent), Double(reading.highPercent),
                                         text, text.count, buffer.baseAddress, buffer.count, &width, 1)
            used = vcore_last_trap_code() == 0 ? Int(count) * 10 : 0
        }
        return shapes.isEmpty || width < 1 ? nil : Plan(shapes: shapes, width: Int(width))
    }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    // MARK: - Masks

    private struct Text {
        var width: Double
        var mask: [UInt8]
    }

    /// Bounded by the labels and the readings from 0 to 100%.
    private static var texts: [String: Text] = [:]
    private static var bolts: [Bool: [UInt8]] = [:]

    private static func text(_ string: String, isValue: Bool, isLarge: Bool) -> Text {
        let key = "\(isValue)|\(isLarge)|\(string)"
        if let known = texts[key] { return known }
        let font = isValue
            ? NSFont.monospacedDigitSystemFont(ofSize: isLarge ? 9.2 : 8.5, weight: .semibold)
            : NSFont.monospacedSystemFont(ofSize: isLarge ? 7.8 : 7.2, weight: .bold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let height: CGFloat = isLarge ? 20 : 18
        let text = Text(width: Double((string as NSString).size(withAttributes: attributes).width),
                        mask: mask(height: height) {
                            // Centred by cap height rather than by line box.
                            let y = (height - font.capHeight) / 2 + font.descender
                            (string as NSString).draw(at: NSPoint(x: 0, y: y), withAttributes: attributes)
                        })
        texts[key] = text
        return text
    }

    /// Label, value and charging bolt, in the order of the masks in
    /// `menu_strip.blood`.
    private static func masks(for reading: Reading) -> [UInt8] {
        var masks = text(reading.label, isValue: false, isLarge: reading.isLarge).mask
            + text(reading.valueText, isValue: true, isLarge: reading.isLarge).mask
        guard reading.charging else { return masks }
        if let known = bolts[reading.isLarge] { return masks + known }
        // The middle of the battery's body, as `menu_strip.blood` places it.
        let middle = reading.isLarge ? NSPoint(x: 15, y: 10.25) : NSPoint(x: 14, y: 9.25)
        let bolt = NSBezierPath()
        for (index, point) in [(0.9, 3.2), (-2.0, -0.3), (0.1, -0.3), (-0.9, -3.2), (2.0, 0.3), (-0.1, 0.3)].enumerated() {
            let corner = NSPoint(x: middle.x + point.0, y: middle.y + point.1)
            index == 0 ? bolt.move(to: corner) : bolt.line(to: corner)
        }
        bolt.close()
        bolt.lineWidth = 1
        let drawn = mask(height: reading.height) { NSColor.white.set(); bolt.fill() }
            + mask(height: reading.height) { NSColor.white.set(); bolt.stroke() }
        bolts[reading.isLarge] = drawn
        masks += drawn
        return masks
    }

    /// The coverage of what `draw` draws in white, top row first.
    private static func mask(height: CGFloat, _ draw: () -> Void) -> [UInt8] {
        let rows = Int(height * scale)
        guard let context = CGContext(data: nil, width: maskWidth, height: rows, bitsPerComponent: 8,
                                      bytesPerRow: maskWidth * 4, space: sRGB, bitmapInfo: bgra),
              let data = context.data else { return [UInt8](repeating: 0, count: maskWidth * rows) }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        return (0..<maskWidth * rows).map { pixels[$0 * 4 + 3] }
    }
}

/// Shows the pills over their placeholders, one layer each.
///
/// A new reading only swaps a layer's contents; the title and its layout are
/// left alone. With more than one display the menu bar shows copies AppKit
/// draws from the title, so there the placeholders draw the pills.
final class MenuBarStripOverlay: NSView {
    private struct Place {
        let pill: MenuBarStrip.Pill
        let layer: CALayer
        var version = -1
    }

    private var places: [Place] = []
    /// Where the title was when the places were laid out.
    private var laidOut = CGRect.null

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Brings the pills on `button` up to date. Call after every refresh, and
    /// say whether that wrote a new title.
    static func sync(_ button: NSStatusBarButton, titleChanged: Bool) {
        var overlay = button.subviews.lazy.compactMap { $0 as? MenuBarStripOverlay }.first
        if overlay == nil, titleChanged {
            let created = MenuBarStripOverlay(frame: button.bounds)
            created.autoresizingMask = [.width, .height]
            created.wantsLayer = true
            button.addSubview(created)
            overlay = created
        }
        overlay?.sync(button, titleChanged: titleChanged)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let button = superview as? NSStatusBarButton { sync(button, titleChanged: false) }
    }

    private func sync(_ button: NSStatusBarButton, titleChanged: Bool) {
        let layered = NSScreen.screens.count <= 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let text = (button.cell as? NSButtonCell)?.titleRect(forBounds: button.bounds) ?? .null
        if titleChanged || laidOut != text {
            laidOut = text
            layOut(button.attributedTitle, in: text)
        }
        for index in places.indices {
            let pill = places[index].pill, layer = places[index].layer
            if (pill.overlay === self) != layered {
                pill.overlay = layered ? self : nil
                layer.isHidden = !layered
                places[index].version = -1
                button.needsDisplay = true
            }
            guard places[index].version != pill.version else { continue }
            places[index].version = pill.version
            guard layered else {
                button.needsDisplay = true
                continue
            }
            layer.contents = pill.surface()
        }
    }

    /// Puts one layer over each placeholder. Only a new title or size gets
    /// here, never a new reading.
    private func layOut(_ title: NSAttributedString, in text: CGRect) {
        var next: [Place] = []
        title.enumerateAttribute(.attachment, in: NSRange(location: 0, length: title.length)) { value, range, _ in
            guard let image = (value as? NSTextAttachment)?.image,
                  let pill = MenuBarStrip.pill(showing: image) else { return }
            var place = places.first { $0.pill === pill } ?? Place(pill: pill, layer: CALayer())
            if place.layer.superlayer == nil {
                place.version = -1
                layer?.addSublayer(place.layer)
            }
            let lead = title.attributedSubstring(from: NSRange(location: 0, length: range.location)).size().width
            // On whole pixels: the text around the pills is not.
            place.layer.frame = CGRect(x: ((text.minX + lead) * 2).rounded() / 2,
                                       y: ((text.midY - image.size.height / 2) * 2).rounded() / 2,
                                       width: image.size.width, height: image.size.height)
            next.append(place)
        }
        for old in places where !next.contains(where: { $0.pill === old.pill }) {
            // Another button may have taken the pill over already.
            if old.pill.overlay === self { old.pill.overlay = nil }
            old.layer.removeFromSuperlayer()
        }
        places = next
    }
}
