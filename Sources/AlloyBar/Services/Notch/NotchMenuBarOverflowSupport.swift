// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

/// A menu bar status item discovered on another process that may be covered
/// by the Dynamic Island's right wing or pushed behind the hardware notch.
struct NotchOverflowStatusItem: Equatable, Identifiable {
    let id: String
    let pid: pid_t
    let bundleIdentifier: String?
    let appName: String
    let label: String
    let frame: CGRect
    /// `true` when read from an app's `kAXExtrasMenuBarAttribute`, `false`
    /// when read from a `com.apple.MenuBarAgent` hosted window slot.
    let isFromExtrasBar: Bool
}

/// Pure geometry, filtering, deduplication, and symbol mapping for mirroring
/// covered third-party menu bar icons into the open space left of the island.
enum NotchMenuBarOverflowLayout {
    static let slotWidth: CGFloat = 24
    static let slotSpacing: CGFloat = 2
    static let horizontalPadding: CGFloat = 4
    static let maxTrayHeight: CGFloat = 28
    static let islandGap: CGFloat = 8
    static let menuGap: CGFloat = 10

    private static let systemSymbolBundleIDs: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.Spotlight",
        "com.apple.Siri",
        "com.apple.TextInputMenuAgent"
    ]

    /// Returns deduplicated, left-to-right sorted third-party items that are
    /// occluded by `islandFrame` or pushed behind `physicalCamera`.
    static func coveredItems(_ items: [NotchOverflowStatusItem],
                             islandFrame: CGRect,
                             physicalCamera: CGRect?,
                             screen: CGRect,
                             barHeight: CGFloat,
                             ownPID: pid_t,
                             menuBarOwnerPID: pid_t? = nil) -> [NotchOverflowStatusItem] {
        guard islandFrame.width > 0, islandFrame.height > 0, barHeight > 0 else { return [] }
        let bar = CGRect(x: screen.minX, y: screen.maxY - barHeight,
                         width: screen.width, height: barHeight)
        let coveredZone = physicalCamera.map { islandFrame.union($0) } ?? islandFrame

        var candidates: [NotchOverflowStatusItem] = []
        for item in items {
            guard item.pid != ownPID else { continue }
            let rect = item.frame
            guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite,
                  rect.width > 0, rect.width < screen.width - 2,
                  rect.height > 0, rect.height <= barHeight + 4 else { continue }
            let mid = CGPoint(x: rect.midX, y: rect.midY)
            guard bar.contains(mid) || !rect.intersection(bar).isEmpty else { continue }

            if item.isFromExtrasBar {
                guard rect.minX < coveredZone.maxX + 2 else { continue }
            } else {
                guard item.pid != menuBarOwnerPID, rect.intersects(coveredZone) else { continue }
            }
            candidates.append(item)
        }

        // Deduplicate entries representing the same visual slot (e.g., an app's
        // extras bar item and its corresponding MenuBarAgent hosted slot).
        var deduped: [NotchOverflowStatusItem] = []
        for item in candidates {
            if let index = deduped.firstIndex(where: { existing in
                abs(existing.frame.midX - item.frame.midX) <= 4
                    && existing.frame.minX < item.frame.maxX
                    && item.frame.minX < existing.frame.maxX
            }) {
                let existing = deduped[index]
                let itemScore = (item.isFromExtrasBar ? 2 : 0) + (item.bundleIdentifier != nil ? 1 : 0)
                let existingScore = (existing.isFromExtrasBar ? 2 : 0) + (existing.bundleIdentifier != nil ? 1 : 0)
                if itemScore > existingScore {
                    deduped[index] = item
                }
            } else {
                deduped.append(item)
            }
        }

        return deduped.sorted {
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            return $0.id < $1.id
        }
    }

    /// Computes a menu-bar-aligned tray frame right-aligned against
    /// `islandFrame.minX - islandGap`, stopping cleanly after the active app's
    /// left-side menus. Returns `nil` if there isn't room for even one slot.
    static func trayFrame(itemCount: Int,
                          screen: CGRect,
                          barHeight: CGFloat,
                          islandFrame: CGRect,
                          menuItems: [CGRect]) -> (frame: CGRect, visibleCount: Int)? {
        guard itemCount > 0, barHeight > 0 else { return nil }
        let bar = CGRect(x: screen.minX, y: screen.maxY - barHeight,
                         width: screen.width, height: barHeight)
        var leftBound = screen.minX + 12
        for menu in menuItems where !menu.intersection(bar).isEmpty && menu.maxX <= islandFrame.minX {
            leftBound = max(leftBound, menu.maxX + menuGap)
        }
        let rightBound = islandFrame.minX - islandGap
        let available = rightBound - leftBound
        let minimumWidth = slotWidth + horizontalPadding * 2
        guard available >= minimumWidth else { return nil }

        let maxSlots = Int(((available - horizontalPadding * 2 + slotSpacing) / (slotWidth + slotSpacing)).rounded(.down))
        let visibleCount = min(itemCount, max(1, maxSlots))
        let width = horizontalPadding * 2 + CGFloat(visibleCount) * slotWidth
            + CGFloat(max(0, visibleCount - 1)) * slotSpacing
        let height = min(barHeight, maxTrayHeight)
        let x = (rightBound - width).rounded()
        let y = (screen.maxY - barHeight + (barHeight - height) / 2).rounded()
        return (CGRect(x: x, y: y, width: width, height: height), visibleCount)
    }

    /// Maps known system menu-bar items to SF Symbols. Returns `nil` for
    /// third-party apps so they render their crisp app icon.
    static func systemSymbol(bundleID: String?, label: String) -> String? {
        guard let bundleID, systemSymbolBundleIDs.contains(bundleID) else { return nil }
        let lower = label.lowercased()
        if lower.contains("wi-fi") || lower.contains("wifi") { return "wifi" }
        if lower.contains("bluetooth") { return "bluetooth" }
        if lower.contains("sound") || lower.contains("volume") || lower.contains("audio") { return "speaker.wave.2.fill" }
        if lower.contains("battery") { return "battery.100" }
        if lower.contains("focus") || lower.contains("do not disturb") { return "moon.fill" }
        if lower.contains("spotlight") { return "magnifyingglass" }
        if lower.contains("control center") { return "switch.2" }
        if lower.contains("clock") { return "clock" }
        if lower.contains("input") || lower.contains("keyboard") { return "globe" }
        if lower.contains("airplay") || lower.contains("screen mirroring") { return "airplayvideo" }
        if lower.contains("timemachine") || lower.contains("time machine") { return "clock.arrow.circlepath" }
        return nil
    }
}
