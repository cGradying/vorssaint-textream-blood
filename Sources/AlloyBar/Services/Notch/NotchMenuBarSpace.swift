// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices

/// Geometry only: never reads menu titles, opens menus or requests permission.
/// Run off-main. Missing geometry fails closed rather than covering a menu.
enum NotchMenuBarSpace {
    /// Main-thread snapshot of AlloyBar's own visible status items, which
    /// requires no Accessibility permission.
    static var ownStatusItemFrames: ((CGRect, CGFloat) -> [CGRect])?

    struct SideRoomReading {
        let rooms: NotchMenuBarSideRooms
        let hasMenuItems: Bool
    }

    static var defaultUnreadableModernStatusItems: Bool {
        if #available(macOS 27, *) { return true }
        return false
    }

    /// Independent leading/trailing clearance around the camera.
    /// On macOS 27 this reads `com.apple.MenuBarAgent` slots directly AND
    /// best-effort owner extras so a background process spawning never causes
    /// `NotchStatusItemOwners` to fail closed.
    /// When `allowPartialWithoutAccessibility` is true:
    /// - On macOS 27 (`unreadableModernStatusItems == true`), WindowServer merges
    ///   all third-party status items into one `Menubar` window, so without AX
    ///   permission they cannot be read — fail safe with `trailing == 0` so
    ///   compact strips pack onto the open left side instead of covering icons.
    /// - On earlier macOS, AlloyBar's own status items and CG status windows
    ///   still protect the right wing.
    static func measureSideRooms(pid: pid_t?, geometry: NotchGeometry, primaryTop: CGFloat,
                                 ownWindow: Int, ownStatusItems: [CGRect] = [],
                                 allowPartialWithoutAccessibility: Bool = false,
                                 unreadableModernStatusItems: Bool = defaultUnreadableModernStatusItems,
                                 hasAccessibility: () -> Bool = AXIsProcessTrusted) -> SideRoomReading? {
        let bar = CGRect(x: geometry.screen.minX, y: geometry.screen.maxY - geometry.menuBarHeight,
                         width: geometry.screen.width, height: geometry.menuBarHeight)
        var statusItems = ownStatusItems
        if let cg = clickableStatusItems(screen: geometry.screen, barHeight: geometry.menuBarHeight,
                                         primaryTop: primaryTop, ownWindow: ownWindow,
                                         physicalCamera: geometry.physicalCamera) {
            statusItems += cg.map(\.frame)
        }
        guard hasAccessibility() else {
            guard allowPartialWithoutAccessibility else { return nil }
            if unreadableModernStatusItems {
                let cameraMinX = geometry.screen.midX - geometry.cameraWidth / 2
                let leading = max(0, min(300, cameraMinX - geometry.screen.minX - 8))
                return SideRoomReading(rooms: NotchMenuBarSideRooms(leading: leading, trailing: 0),
                                       hasMenuItems: false)
            }
            guard let rooms = NotchMenuBarLayout.measuredSideRooms(
                screen: geometry.screen, cameraWidth: geometry.cameraWidth,
                barHeight: geometry.menuBarHeight, menuItems: [],
                statusItems: statusItems, physicalCamera: geometry.physicalCamera,
                requireMenuItems: false) else { return nil }
            return SideRoomReading(rooms: rooms, hasMenuItems: false)
        }
        let reader = NotchMenuBarAXReader(primaryTop: primaryTop)
        var menuItems: [CGRect] = []
        if let pid {
            let app = AXUIElementCreateApplication(pid)
            if let menu = reader.element(app, kAXMenuBarAttribute),
               let items = reader.children(menu), !items.isEmpty,
               let frames = NotchMenuBarLayout.completeFrames(items, limit: 64, read: reader.frame) {
                menuItems = frames
            }
        }
        let hasMenuItems = menuItems.contains(where: { !$0.intersection(bar).isEmpty })
        let requiresExtras: Bool
        if #available(macOS 27, *) { requiresExtras = true } else { requiresExtras = false }
        var modernAXStatusCount = 0
        if requiresExtras {
            let hosted = hostedStatusItemsForSideRooms(bar: bar, primaryTop: primaryTop, reader: reader)
            let ownerExtras = NotchStatusItemOwners.shared.bestEffortFrames(reader: reader)
            modernAXStatusCount = hosted.count + ownerExtras.count
            statusItems += hosted + ownerExtras
        } else if let extras = NotchStatusItemOwners.shared.frames(reader: reader, modernBar: nil) {
            statusItems += extras
        }
        if !hasMenuItems && !allowPartialWithoutAccessibility { return nil }
        guard var rooms = NotchMenuBarLayout.measuredSideRooms(
            screen: geometry.screen, cameraWidth: geometry.cameraWidth,
            barHeight: geometry.menuBarHeight, menuItems: menuItems,
            statusItems: statusItems, physicalCamera: geometry.physicalCamera,
            requireMenuItems: !allowPartialWithoutAccessibility) else {
            if unreadableModernStatusItems && allowPartialWithoutAccessibility && modernAXStatusCount == 0 {
                let cameraMinX = geometry.screen.midX - geometry.cameraWidth / 2
                let leading = max(0, min(300, cameraMinX - geometry.screen.minX - 8))
                return SideRoomReading(rooms: NotchMenuBarSideRooms(leading: leading, trailing: 0),
                                       hasMenuItems: hasMenuItems)
            }
            return nil
        }
        if unreadableModernStatusItems && allowPartialWithoutAccessibility && modernAXStatusCount == 0 {
            rooms.trailing = 0
        }
        return SideRoomReading(rooms: rooms, hasMenuItems: hasMenuItems)
    }

    /// Reads status item slots from every `com.apple.MenuBarAgent` window
    /// intersecting `bar`, including one level of `kAXGroupRole` containers.
    private static func hostedStatusItemsForSideRooms(bar: CGRect, primaryTop: CGFloat,
                                                        reader: NotchMenuBarAXReader) -> [CGRect] {
        var result: [CGRect] = []
        let limit = 128
        for host in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent") {
            let app = AXUIElementCreateApplication(host.processIdentifier)
            guard let windows = reader.children(app, attribute: kAXWindowsAttribute), windows.count <= 32 else { continue }
            for window in windows {
                guard let bounds = reader.frame(window),
                      bounds.intersects(bar),
                      bounds.height <= bar.height + 4,
                      let children = reader.children(window), children.count <= limit else { continue }
                for child in children where result.count < limit {
                    guard let frame = reader.frame(child) else { continue }
                    let role = reader.value(child, kAXRoleAttribute) as? String
                    if role == kAXGroupRole as String,
                       let nested = reader.children(child), !nested.isEmpty, nested.count <= limit {
                        var addedNested = false
                        for item in nested where result.count < limit {
                            guard let nestedFrame = reader.frame(item),
                                  NotchMenuBarLayout.isClickableStatusItem(
                                      width: nestedFrame.width, height: nestedFrame.height, alpha: 1,
                                      screen: bar, barHeight: bar.height),
                                  bar.contains(CGPoint(x: nestedFrame.midX, y: nestedFrame.midY)) else { continue }
                            result.append(nestedFrame.intersection(bar))
                            addedNested = true
                        }
                        if addedNested { continue }
                    }
                    if NotchMenuBarLayout.isClickableStatusItem(
                        width: frame.width, height: frame.height, alpha: 1,
                        screen: bar, barHeight: bar.height),
                       bar.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                        result.append(frame.intersection(bar))
                    }
                }
            }
        }
        return result
    }

    static func measure(pid: pid_t, geometry: NotchGeometry, primaryTop: CGFloat,
                        ownWindow: Int, hasAccessibility: () -> Bool = AXIsProcessTrusted) -> CGFloat? {
        guard hasAccessibility() else { return nil }
        let reader = NotchMenuBarAXReader(primaryTop: primaryTop)
        let app = AXUIElementCreateApplication(pid)
        guard let menu = reader.element(app, kAXMenuBarAttribute),
              let items = reader.children(menu), !items.isEmpty,
              let menuItems = NotchMenuBarLayout.completeFrames(items, limit: 64, read: reader.frame)
        else { return nil }
        var statusItems: [CGRect] = []
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard let number = window[kCGWindowNumber as String] as? Int, number != ownWindow,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer >= Int(CGWindowLevelForKey(.statusWindow)),
                  layer <= Int(CGWindowLevelForKey(.statusWindow)) + 1,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"],
                  width > 0, width < geometry.screen.width - 2,
                  height > 0, height <= geometry.menuBarHeight + 2 else { continue }
            statusItems.append(CGRect(x: x, y: primaryTop - y - height, width: width, height: height))
        }
        let requiresExtras: Bool
        if #available(macOS 27, *) { requiresExtras = true } else { requiresExtras = false }
        guard let measured = NotchMenuBarLayout.statusFrames(
            screen: geometry.screen, barHeight: geometry.menuBarHeight, windows: statusItems,
            requiresExtras: requiresExtras, extras: { bar in
                NotchStatusItemOwners.shared.frames(reader: reader, modernBar: requiresExtras ? bar : nil)
            }),
              reader.timeRemaining > 0 else { return nil }
        return NotchMenuBarLayout.measuredSideRoom(screen: geometry.screen, cameraWidth: geometry.cameraWidth,
                                                   barHeight: geometry.menuBarHeight, menuItems: menuItems,
                                                   statusItems: measured, physicalCamera: geometry.physicalCamera)
    }

    /// On modern systems Window Server may expose a single window for the bar.
    /// Its AX host has a direct child for each slot. Read each bar once, keeping
    /// individual positive results even if a different slot cannot be measured.
    static func hostedStatusItems(bars: [CGDirectDisplayID: CGRect], primaryTop: CGFloat) -> [CGDirectDisplayID: [CGRect]] {
        let reader = NotchMenuBarAXReader(primaryTop: primaryTop)
        var result: [CGDirectDisplayID: [CGRect]] = [:]
        for host in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent") {
            let app = AXUIElementCreateApplication(host.processIdentifier)
            guard let windows = reader.children(app, attribute: kAXWindowsAttribute), windows.count <= 32 else { continue }
            for window in windows {
                guard let bounds = reader.frame(window),
                      let (id, bar) = bars.first(where: { (_, bar) in
                          abs(bounds.minX - bar.minX) <= 1 && abs(bounds.maxX - bar.maxX) <= 1
                              && abs(bounds.maxY - bar.maxY) <= 1 && bounds.minY <= bar.midY
                              && bounds.height <= bar.height + 2
                      }),
                      let slots = reader.children(window), slots.count <= 128 else { continue }
                for slot in slots {
                    guard let frame = reader.frame(slot),
                          NotchMenuBarLayout.isClickableStatusItem(width: frame.width, height: frame.height, alpha: 1,
                                                                  screen: bar, barHeight: bar.height),
                          bar.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
                    result[id, default: []].append(frame.intersection(bar))
                }
            }
        }
        return result
    }

    /// The visible status items that cover `frame`, or nil when the windows
    /// cannot be listed. CG-only, so an idle island can react before the AX
    /// menu measurement runs again.
    /// `physicalCamera` hides a whole window; `cutout` is what the island
    /// keeps over the bar at rest.
    static func coveringStatusItems(_ frame: CGRect, screen: CGRect, barHeight: CGFloat,
                                    primaryTop: CGFloat, ownWindow: Int, physicalCamera: CGRect? = nil,
                                    cutout: CGRect? = nil) -> [CGRect]? {
        guard let items = clickableStatusItems(screen: screen, barHeight: barHeight, primaryTop: primaryTop,
                                               ownWindow: ownWindow, physicalCamera: physicalCamera) else { return nil }
        return NotchMenuBarLayout.coveringStatusItems(frame, statusItems: items.map { $0.frame }, cutout: cutout)
    }

    /// The window number of the clickable status item under `point`, or nil.
    /// CG-only, like `coveringStatusItems`.
    static func statusItem(at point: CGPoint, screen: CGRect, barHeight: CGFloat,
                           primaryTop: CGFloat, ownWindow: Int, physicalCamera: CGRect? = nil) -> Int? {
        guard physicalCamera?.contains(point) != true else { return nil }
        return clickableStatusItems(screen: screen, barHeight: barHeight, primaryTop: primaryTop,
                             ownWindow: ownWindow, physicalCamera: physicalCamera)?.first { $0.frame.contains(point) }?.window
    }

    /// On-screen status windows that can take a click, in screen coordinates.
    /// The same filters serve both the footprint check and the click check.
    private static func clickableStatusItems(screen: CGRect, barHeight: CGFloat,
                                             primaryTop: CGFloat, ownWindow: Int, physicalCamera: CGRect?) -> [(window: Int, frame: CGRect)]? {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        var statusItems: [(window: Int, frame: CGRect)] = []
        for window in windows {
            guard let number = window[kCGWindowNumber as String] as? Int, number != ownWindow,
                  let layer = window[kCGWindowLayer as String] as? Int, layer == statusLevel,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"],
                  NotchMenuBarLayout.isClickableStatusItem(
                      width: width, height: height,
                      alpha: (window[kCGWindowAlpha as String] as? Double) ?? 1,
                      screen: screen, barHeight: barHeight)
            else { continue }
            let rect = CGRect(x: x, y: primaryTop - y - height, width: width, height: height)
            if let visible = NotchMenuBarLayout.visibleStatusItem(rect, screen: screen, barHeight: barHeight,
                                                                  physicalCamera: physicalCamera) {
                statusItems.append((number, visible))
            }
        }
        return statusItems
    }
}

/// Geometry-only reads, all sharing one deadline across every app, child and attribute.
struct NotchMenuBarAXReader {
    typealias CopyAttribute = (AXUIElement, CFString, UnsafeMutablePointer<CFTypeRef?>) -> AXError

    let primaryTop: CGFloat
    let deadline: TimeInterval
    private let copyAttribute: CopyAttribute

    init(primaryTop: CGFloat, deadline: TimeInterval = ProcessInfo.processInfo.systemUptime + 0.30,
         copyAttribute: @escaping CopyAttribute = AXUIElementCopyAttributeValue) {
        self.primaryTop = primaryTop
        self.deadline = deadline
        self.copyAttribute = copyAttribute
    }
    var timeRemaining: TimeInterval { deadline - ProcessInfo.processInfo.systemUptime }

    private func read(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
        let remaining = timeRemaining
        guard remaining > 0.001 else { return (.cannotComplete, nil) }
        AXUIElementSetMessagingTimeout(element, Float(min(0.05, remaining)))
        var result: CFTypeRef?
        let status = copyAttribute(element, attribute as CFString, &result)
        return timeRemaining > 0 ? (status, result) : (.cannotComplete, nil)
    }

    func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        let (status, value) = read(element, attribute)
        return status == .success ? value : nil
    }

    func extras(_ app: AXUIElement) -> [AXUIElement]? {
        let (status, value) = read(app, kAXExtrasMenuBarAttribute)
        if status == .attributeUnsupported || status == .noValue { return [] }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return children(unsafeBitCast(value, to: AXUIElement.self))
    }

    func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = value(parent, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    func children(_ parent: AXUIElement, attribute: String = kAXChildrenAttribute) -> [AXUIElement]? {
        guard let raw = value(parent, attribute), CFGetTypeID(raw) == CFArrayGetTypeID() else { return nil }
        return raw as? [AXUIElement]
    }

    func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &p),
              AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &s),
              p.x.isFinite, p.y.isFinite, s.width.isFinite, s.height.isFinite, s.width > 0, s.height > 0
        else { return nil }
        return CGRect(x: p.x, y: primaryTop - p.y - s.height, width: s.width, height: s.height)
    }
}

/// Which running apps own status items, and where those items are now.
/// Finding the owners asks every running app over AX and takes seconds when
/// some answer slowly, so that search runs on its own queue now and then;
/// each measurement asks only the owners already found. Until the first
/// search finishes there are no frames, and the measurement fails closed.
final class NotchStatusItemOwners: @unchecked Sendable {
    static let shared = NotchStatusItemOwners()

    /// Rare enough to keep the full search cheap, frequent enough that an
    /// item added by an app that was already running is found soon.
    private static let refreshInterval: TimeInterval = 15
    /// Apps that come and go in bursts do not restart the search every tick.
    private static let minimumSearchInterval: TimeInterval = 3
    private static let messagingTimeout: Float = 0.05

    private static let windowHostBundleID = "com.apple.MenuBarAgent"
    private let lock = NSLock()
    private var discovery: Discovery?
    private var searchedRunning: Set<pid_t> = []
    private var searchedAt = Date.distantPast
    private var searching = false
    private let queue = DispatchQueue(label: "com.cgradying.alloybar.notch.status-item-owners", qos: .utility)

    /// Status item frames from the latest discovered owners without failing
    /// closed when unrelated background processes start or exit. Triggers a
    /// background refresh when discovery is missing or stale.
    fileprivate func bestEffortFrames(reader: NotchMenuBarAXReader) -> [CGRect] {
        let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        let snapshot: Discovery?
        lock.lock()
        let elapsed = Date().timeIntervalSince(searchedAt)
        let stale = discovery == nil || elapsed > Self.refreshInterval
            || (running != searchedRunning && elapsed > Self.minimumSearchInterval)
        if stale, !searching {
            searching = true
            queue.async { [self] in search() }
        }
        snapshot = discovery
        lock.unlock()
        guard let snapshot else { return [] }
        var frames: [CGRect] = []
        for pid in snapshot.owners where reader.timeRemaining > 0.005 {
            guard let items = reader.extras(AXUIElementCreateApplication(pid)) else { continue }
            for item in items.prefix(128) where reader.timeRemaining > 0.005 {
                if let rect = reader.frame(item) { frames.append(rect) }
            }
        }
        return frames
    }

    /// Status item frames in the same flipped coordinates as the menus, or
    /// nil while the owners are unknown or a read runs out of time.
    fileprivate func frames(reader: NotchMenuBarAXReader, modernBar: CGRect?) -> [CGRect]? {
        guard let discovery = currentOwners() else { return nil }
        var hostWindows: [AXUIElement] = []
        for pid in discovery.hosts {
            let app = AXUIElementCreateApplication(pid)
            guard let windows = reader.children(app, attribute: kAXWindowsAttribute), windows.count <= 32 else { return nil }
            hostWindows += windows
        }
        return discovery.frames(windows: hostWindows, modernBar: modernBar,
            extras: { reader.extras(AXUIElementCreateApplication($0)) },
            children: { reader.children($0) }, frame: reader.frame,
            role: { reader.value($0, kAXRoleAttribute) as? String })
    }

    struct Discovery {
        private(set) var owners: [pid_t] = []
        private(set) var hosts: Set<pid_t> = []
        private var hasUnresolvedApps = false

        mutating func record(pid: pid_t, isHost: Bool, result: AXError, hasBar: Bool, previous: Set<pid_t>) {
            if isHost { hosts.insert(pid) }
            if isHost || (result == .success && hasBar) {
                owners.append(pid)
            } else if result != .attributeUnsupported && result != .noValue {
                if previous.contains(pid) { owners.append(pid) }
                else { hasUnresolvedApps = true }
            }
        }

        func frames<Item>(windows: [Item], modernBar: CGRect?, extras: (pid_t) -> [Item]?,
                          children: (Item) -> [Item]?, frame: (Item) -> CGRect?, role: (Item) -> String?) -> [CGRect]? {
            var needsHostBar = hasUnresolvedApps
            var frames: [CGRect] = []
            for pid in owners {
                guard let items = extras(pid) else {
                    guard modernBar != nil else { return nil }
                    needsHostBar = true
                    continue
                }
                // Once an owner lists its items, each one must be accounted for.
                guard let measured = NotchMenuBarLayout.completeFrames(items, limit: 128, read: frame) else { return nil }
                frames += measured
            }
            let requiredBar = needsHostBar ? modernBar : nil
            var measuredBar = false
            for window in windows {
                let bounds = requiredBar == nil ? nil : frame(window)
                if let bar = requiredBar, let bounds, !bounds.intersects(bar) { continue }
                guard let items = children(window), items.count <= 128 else { return nil }
                if let bar = requiredBar, !items.isEmpty {
                    guard let bounds else { return nil }
                    if abs(bounds.minX - bar.minX) <= 1, abs(bounds.maxX - bar.maxX) <= 1,
                       abs(bounds.maxY - bar.maxY) <= 1, bounds.minY <= bar.midY, bounds.height <= bar.height + 2 {
                        // The host lays out one direct child per slot, including items
                        // whose app did not answer. A slot can be a group or have no role.
                        guard let slots = NotchMenuBarLayout.completeFrames(items, limit: 128, read: frame) else { return nil }
                        if slots.contains(where: { bar.contains(CGPoint(x: $0.midX, y: $0.midY)) }) { measuredBar = true }
                        frames += slots
                        continue
                    }
                }
                // Live Activities can also appear as menu bar items in the agent's windows.
                for item in items {
                    guard let itemRole = role(item) else { return nil }
                    if itemRole == kAXMenuBarItemRole as String {
                        guard let rect = frame(item) else { return nil }
                        frames.append(rect)
                    }
                }
            }
            // A readable owner's extras alone cannot vouch for an app that timed out.
            guard requiredBar == nil || measuredBar else { return nil }
            return frames
        }
    }

    private func currentOwners() -> Discovery? {
        let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        lock.lock(); defer { lock.unlock() }
        let elapsed = Date().timeIntervalSince(searchedAt)
        let stale = elapsed > Self.refreshInterval
            || (running != searchedRunning && elapsed > Self.minimumSearchInterval)
        if stale, !searching {
            searching = true
            queue.async { [self] in search() }
        }
        guard running == searchedRunning else { return nil }
        return discovery
    }

    private func search() {
        let apps = NSWorkspace.shared.runningApplications
        let previous = lock.withLock { Set(discovery?.owners ?? []) }
        var found = Discovery()
        for app in apps where !app.isTerminated {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
            var bar: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, kAXExtrasMenuBarAttribute as CFString, &bar)
            found.record(pid: app.processIdentifier, isHost: app.bundleIdentifier == Self.windowHostBundleID,
                         result: result, hasBar: bar != nil, previous: previous)
        }
        lock.lock()
        discovery = found
        searchedRunning = Set(apps.map(\.processIdentifier))
        searchedAt = Date()
        searching = false
        lock.unlock()
    }
}
