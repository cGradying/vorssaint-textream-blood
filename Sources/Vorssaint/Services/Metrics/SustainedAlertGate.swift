// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import VorssaintBloodCore

/// Decides when a reading over its limit deserves a notification.
///
/// A single sample proves nothing: a short burst can push the hottest core
/// sensor or the CPU load past the limit and be gone again before the panel
/// is even open. The alert waits for the reading to hold across separate
/// samples, one gate per metric.
struct SustainedAlertGate {
    /// How long the reading has to hold.
    static let sustainedSeconds: TimeInterval = 12

    private var heldSince: TimeInterval?
    private var lastReadingAt: TimeInterval?

    /// `readAt` is when the metric was actually read. The monitor keeps
    /// serving the last reading in between reads, and counting those repeats
    /// would let one burst age into an alert on its own. It comes from the
    /// system uptime clock, which stops while the Mac sleeps, so a sleep in
    /// the middle cannot pass for a long sustained stretch either.
    mutating func shouldAlert(reading: Double?,
                              threshold: Double,
                              readAt: TimeInterval?) -> Bool {
        var hasSince: UInt8 = heldSince != nil ? 1 : 0
        var sinceVal: Double = heldSince ?? 0
        var hasLast: UInt8 = lastReadingAt != nil ? 1 : 0
        var lastVal: Double = lastReadingAt ?? 0
        let res = vcore_sustained_alert_step(
            reading ?? 0,
            reading != nil ? 1 : 0,
            threshold,
            readAt ?? 0,
            readAt != nil ? 1 : 0,
            Self.sustainedSeconds,
            &hasSince, 1,
            &sinceVal, 1,
            &hasLast, 1,
            &lastVal, 1
        )
        if vcore_last_trap_code() == 0 {
            heldSince = hasSince != 0 ? sinceVal : nil
            lastReadingAt = hasLast != 0 ? lastVal : nil
            return res != 0
        }
        guard let reading, let readAt, reading >= threshold else {
            reset()
            return false
        }
        guard readAt != lastReadingAt else { return false }
        lastReadingAt = readAt
        guard let since = heldSince else {
            heldSince = readAt
            return false
        }
        return readAt - since >= Self.sustainedSeconds
    }

    mutating func reset() {
        heldSince = nil
        lastReadingAt = nil
    }
}
