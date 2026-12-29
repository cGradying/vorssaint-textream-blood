// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import SwiftUI

/// Mirrors third-party menu bar status items occluded by the Dynamic Island
/// (or pushed behind the hardware camera notch) into a sleek transparent
/// clickable tray in the open menu-bar space immediately left of the island.
final class NotchMenuBarOverflowService: ObservableObject {
    static let shared = NotchMenuBarOverflowService()

    struct Context: Equatable {
        let active: Bool
        let screen: CGRect
        let barHeight: CGFloat
        let islandFrame: CGRect
        let physicalCamera: CGRect?
        let showsInCaptures: Bool
    }

    @Published private(set) var visibleItems: [NotchOverflowStatusItem] = []

    private static let systemExtraBundleIDs: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.MenuBarAgent",
        "com.apple.Spotlight",
        "com.apple.Siri",
        "com.apple.TextInputMenuAgent"
    ]
    private static let ownerCacheInterval: TimeInterval = 12

    private var context: Context?
    private var timer: Timer?
    private var reading = false
    private var generation = 0
    private var elements: [String: AXUIElement] = [:]
    private var panel: NSPanel?
    private var cachedOwners: [pid_t] = []
    private var cachedRunningPIDs: Set<pid_t> = []
    private var ownersScannedAt = Date.distantPast
    private let queue = DispatchQueue(label: "com.cgradying.alloybar.notch.overflow-tray", qos: .utility)

    private init() {}

    func update(_ newContext: Context) {
        let enabled = UserDefaults.standard.object(forKey: DefaultsKey.notchRelocateCoveredIcons) as? Bool ?? true
        guard newContext.active, enabled, AXIsProcessTrusted() else {
            stop()
            return
        }
        let changed = context != newContext
        context = newContext
        if timer == nil {
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.refresh() }
            timer.tolerance = 0.25
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
            refresh()
        } else if changed {
            refresh()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        generation += 1
        reading = false
        context = nil
        elements.removeAll()
        if !visibleItems.isEmpty { visibleItems = [] }
        panel?.orderOut(nil)
    }

    func activate(_ item: NotchOverflowStatusItem) {
        guard let element = elements[item.id] else {
            NSRunningApplication(processIdentifier: item.pid)?.activate()
            return
        }
        let pid = item.pid
        queue.async {
            AXUIElementSetMessagingTimeout(element, 0.5)
            let press = AXUIElementPerformAction(element, kAXPressAction as CFString)
            if press == .success { return }
            let menu = AXUIElementPerformAction(element, kAXShowMenuAction as CFString)
            if menu == .success { return }
            DispatchQueue.main.async {
                NSRunningApplication(processIdentifier: pid)?.activate()
            }
        }
    }

    private func refresh() {
        guard timer != nil, !reading, let context else { return }
        reading = true
        let generation = self.generation
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? context.screen.maxY
        let ownPID = getpid()
        let ownerPID = NSWorkspace.shared.menuBarOwningApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
        let currentPIDs = Set(apps.map(\.processIdentifier))
        var appLookup: [pid_t: (bundleID: String?, name: String)] = [:]
        var scanCandidates: [pid_t] = []
        for app in apps where !app.isTerminated {
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier
            let name = app.localizedName ?? bundleID ?? "App"
            appLookup[pid] = (bundleID, name)
            if pid != ownPID,
               app.activationPolicy != .prohibited || bundleID.map(Self.systemExtraBundleIDs.contains) == true {
                scanCandidates.append(pid)
            }
        }
        let needsOwnerScan = cachedOwners.isEmpty
            || currentPIDs != cachedRunningPIDs
            || Date().timeIntervalSince(ownersScannedAt) > Self.ownerCacheInterval
        let previousOwners = cachedOwners

        queue.async { [weak self] in
            guard let self else { return }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.35
            let reader = NotchMenuBarAXReader(primaryTop: primaryTop, deadline: deadline)

            let owners: [pid_t]
            if needsOwnerScan {
                var found: [pid_t] = []
                for pid in scanCandidates where reader.timeRemaining > 0.02 {
                    let app = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(app, 0.05)
                    var bar: CFTypeRef?
                    let result = AXUIElementCopyAttributeValue(app, kAXExtrasMenuBarAttribute as CFString, &bar)
                    if result == .success && bar != nil {
                        found.append(pid)
                    } else if result != .attributeUnsupported && result != .noValue && previousOwners.contains(pid) {
                        found.append(pid)
                    }
                }
                owners = found
            } else {
                owners = previousOwners
            }

            let bar = CGRect(x: context.screen.minX, y: context.screen.maxY - context.barHeight,
                             width: context.screen.width, height: context.barHeight)
            var menuItems: [CGRect] = []
            if let ownerPID,
               let menuBar = reader.element(AXUIElementCreateApplication(ownerPID), kAXMenuBarAttribute),
               let children = reader.children(menuBar) {
                for child in children.prefix(64) where reader.timeRemaining > 0.01 {
                    if let frame = reader.frame(child) { menuItems.append(frame) }
                }
            }

            var discovered: [NotchOverflowStatusItem] = []
            var elementMap: [String: AXUIElement] = [:]

            for pid in owners where pid != ownPID && reader.timeRemaining > 0.01 {
                guard let children = reader.extras(AXUIElementCreateApplication(pid)) else { continue }
                let info = appLookup[pid] ?? (nil, "App")
                for (index, item) in children.prefix(64).enumerated() where reader.timeRemaining > 0.005 {
                    guard let frame = reader.frame(item) else { continue }
                    let label = Self.label(for: item, fallback: info.name, reader: reader)
                    let id = "ext:\(pid):\(index)"
                    discovered.append(NotchOverflowStatusItem(
                        id: id, pid: pid, bundleIdentifier: info.bundleID,
                        appName: info.name, label: label, frame: frame, isFromExtrasBar: true))
                    elementMap[id] = item
                }
            }

            if #available(macOS 27, *), reader.timeRemaining > 0.01 {
                let hosted = Self.hostedSlots(bar: bar, reader: reader, appLookup: appLookup, ownPID: ownPID)
                for (item, element) in hosted {
                    discovered.append(item)
                    elementMap[item.id] = element
                }
            }

            let covered = NotchMenuBarOverflowLayout.coveredItems(
                discovered,
                islandFrame: context.islandFrame,
                physicalCamera: context.physicalCamera,
                screen: context.screen,
                barHeight: context.barHeight,
                ownPID: ownPID,
                menuBarOwnerPID: ownerPID)

            let placement = NotchMenuBarOverflowLayout.trayFrame(
                itemCount: covered.count,
                screen: context.screen,
                barHeight: context.barHeight,
                islandFrame: context.islandFrame,
                menuItems: menuItems)

            DispatchQueue.main.async {
                self.reading = false
                if needsOwnerScan {
                    self.cachedOwners = owners
                    self.cachedRunningPIDs = currentPIDs
                    self.ownersScannedAt = Date()
                }
                guard self.timer != nil, self.generation == generation,
                      let liveContext = self.context else { return }
                guard let placement, !covered.isEmpty else {
                    self.elements.removeAll()
                    if !self.visibleItems.isEmpty { self.visibleItems = [] }
                    self.panel?.orderOut(nil)
                    return
                }
                let shown = Array(covered.prefix(placement.visibleCount))
                var nextElements: [String: AXUIElement] = [:]
                for item in shown {
                    if let el = elementMap[item.id] { nextElements[item.id] = el }
                }
                self.elements = nextElements
                if self.visibleItems != shown { self.visibleItems = shown }
                self.showPanel(at: placement.frame, showsInCaptures: liveContext.showsInCaptures)
            }
        }
    }

    private static func hostedSlots(bar: CGRect,
                                    reader: NotchMenuBarAXReader,
                                    appLookup: [pid_t: (bundleID: String?, name: String)],
                                    ownPID: pid_t) -> [(NotchOverflowStatusItem, AXUIElement)] {
        var out: [(NotchOverflowStatusItem, AXUIElement)] = []
        let limit = 128
        for host in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent") {
            let app = AXUIElementCreateApplication(host.processIdentifier)
            guard let windows = reader.children(app, attribute: kAXWindowsAttribute), windows.count <= 32 else { continue }
            for window in windows where reader.timeRemaining > 0.005 {
                guard let bounds = reader.frame(window),
                      bounds.intersects(bar),
                      bounds.height <= bar.height + 4,
                      let children = reader.children(window), children.count <= limit else { continue }
                for child in children where out.count < limit && reader.timeRemaining > 0.005 {
                    let role = reader.value(child, kAXRoleAttribute) as? String
                    if role == kAXGroupRole as String,
                       let nested = reader.children(child), !nested.isEmpty, nested.count <= limit {
                        for slot in nested where out.count < limit && reader.timeRemaining > 0.005 {
                            if let pair = makeHostedItem(slot, index: out.count, bar: bar, reader: reader,
                                                         appLookup: appLookup, ownPID: ownPID) {
                                out.append(pair)
                            }
                        }
                    } else if let pair = makeHostedItem(child, index: out.count, bar: bar, reader: reader,
                                                        appLookup: appLookup, ownPID: ownPID) {
                        out.append(pair)
                    }
                }
            }
        }
        return out
    }

    private static func makeHostedItem(_ element: AXUIElement,
                                       index: Int,
                                       bar: CGRect,
                                       reader: NotchMenuBarAXReader,
                                       appLookup: [pid_t: (bundleID: String?, name: String)],
                                       ownPID: pid_t) -> (NotchOverflowStatusItem, AXUIElement)? {
        guard let frame = reader.frame(element),
              NotchMenuBarLayout.isClickableStatusItem(width: frame.width, height: frame.height, alpha: 1,
                                                       screen: bar, barHeight: bar.height),
              bar.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
        var slotPID: pid_t = 0
        AXUIElementGetPid(element, &slotPID)
        guard slotPID != ownPID else { return nil }
        let info = appLookup[slotPID] ?? (nil, "Menu Bar Item")
        let label = Self.label(for: element, fallback: info.name, reader: reader)
        let id = "host:\(slotPID):\(index)"
        let item = NotchOverflowStatusItem(
            id: id, pid: slotPID, bundleIdentifier: info.bundleID,
            appName: info.name, label: label, frame: frame.intersection(bar), isFromExtrasBar: false)
        return (item, element)
    }

    private static func label(for element: AXUIElement, fallback: String, reader: NotchMenuBarAXReader) -> String {
        for attr in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
            if let value = reader.value(element, attr) as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return fallback
    }

    private func showPanel(at frame: CGRect, showsInCaptures: Bool) {
        let target: NSPanel
        if let existing = panel {
            target = existing
        } else {
            let created = NSPanel(contentRect: frame,
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.hidesOnDeactivate = false
            created.isReleasedWhenClosed = false
            created.animationBehavior = .none
            created.level = NotchPanel.restingLevel
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            created.contentView = NSHostingView(rootView: NotchMenuBarOverflowView(service: self))
            panel = created
            target = created
        }
        let sharing: NSWindow.SharingType = showsInCaptures ? .readOnly : .none
        if target.sharingType != sharing { target.sharingType = sharing }
        if target.frame != frame { target.setFrame(frame, display: true) }
        if !target.isVisible { target.orderFrontRegardless() }
    }
}

private struct NotchMenuBarOverflowView: View {
    @ObservedObject var service: NotchMenuBarOverflowService

    var body: some View {
        HStack(spacing: NotchMenuBarOverflowLayout.slotSpacing) {
            ForEach(service.visibleItems) { item in
                OverflowIconButton(item: item) {
                    service.activate(item)
                }
            }
        }
        .padding(.horizontal, NotchMenuBarOverflowLayout.horizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct OverflowIconButton: View {
    let item: NotchOverflowStatusItem
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            icon
                .frame(width: NotchMenuBarOverflowLayout.slotWidth,
                       height: NotchMenuBarOverflowLayout.slotWidth)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(hovered ? 0.14 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(item.label)
        .accessibilityLabel(item.label)
    }

    @ViewBuilder private var icon: some View {
        if let symbol = NotchMenuBarOverflowLayout.systemSymbol(bundleID: item.bundleIdentifier, label: item.label) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
        } else if let appIcon = NSRunningApplication(processIdentifier: item.pid)?.icon {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
        }
    }
}
