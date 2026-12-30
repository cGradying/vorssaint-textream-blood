// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine

/// The model running on this Mac in DeepSeek Harness. That app says when its
/// state changes and takes its orders as links, so nothing here polls.
enum LocalAI: String {
    case off, loading, ready, failed

    // ponytail: one app, one model, in English like the app itself. Read the
    // name from the app once it can run another model.
    static let model = "Qwen4 35B"
    private static let bundleID = "com.cgradying.dsharness"

    /// Every change of state, for as long as something listens.
    static let changes = DistributedNotificationCenter.default()
        .publisher(for: Notification.Name("com.cgradying.dsharness.state"))
        .compactMap { ($0.object as? String).flatMap(LocalAI.init) }

    private static var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    /// Where it stands now, or nil while the app is not installed.
    static func current() -> LocalAI? {
        guard app != nil else { return nil }
        let file = URL.applicationSupportDirectory.appending(path: "DeepSeek Harness/state")
        return resolve(isRunning: !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
                       word: try? String(contentsOf: file, encoding: .utf8))
    }

    /// An app that was killed leaves its last word behind, so the file only
    /// counts while the app runs.
    static func resolve(isRunning: Bool, word: String?) -> LocalAI {
        guard isRunning, let word else { return .off }
        return LocalAI(rawValue: word.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .off
    }

    /// Hands the link to that app only, whoever else claims its scheme.
    static func send(_ order: String, activates: Bool) {
        guard let app, let link = URL(string: "dsharness://\(order)") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        NSWorkspace.shared.open([link], withApplicationAt: app, configuration: configuration)
    }

    var canStop: Bool { self == .loading || self == .ready }

    var title: String {
        switch self {
        case .off: return "Off"
        case .loading: return "Loading"
        case .ready: return "Ready"
        case .failed: return "Could not start"
        }
    }

    /// The app's own mark, a ring holding a dot, told apart by shape.
    var symbol: String {
        switch self {
        case .off: return "circle"
        case .loading: return "circle.dotted"
        case .ready: return "circle.inset.filled"
        case .failed: return "exclamationmark.circle"
        }
    }
}
