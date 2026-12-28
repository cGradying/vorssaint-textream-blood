// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import VorssaintBloodCore

enum BatteryTimeSupport {
    static func remainingSeconds(timeToEmptyMinutes: Int?,
                                 externalConnected: Bool,
                                 isCharging: Bool) -> TimeInterval? {
        let res = vcore_battery_remaining_seconds(
            Int64(timeToEmptyMinutes ?? 0),
            timeToEmptyMinutes != nil ? 1 : 0,
            externalConnected ? 1 : 0,
            isCharging ? 1 : 0
        )
        if vcore_last_trap_code() == 0 {
            return res >= 0 ? TimeInterval(res) : nil
        }
        guard !externalConnected,
              !isCharging,
              let minutes = timeToEmptyMinutes,
              (1..<(7 * 24 * 60)).contains(minutes) else { return nil }
        return TimeInterval(minutes * 60)
    }

    static func formatted(seconds: TimeInterval) -> String? {
        var hm = [Int64](repeating: 0, count: 2)
        let ok = hm.withUnsafeMutableBufferPointer { op in
            vcore_battery_formatted_parts(seconds, op.baseAddress, op.count)
        }
        if vcore_last_trap_code() == 0 {
            guard ok != 0 else { return nil }
            return "\(hm[0])h \(hm[1])m"
        }
        guard seconds.isFinite, seconds > 0, seconds / 60 < Double(Int.max) else { return nil }
        let totalMinutes = max(1, Int(seconds / 60))
        return "\(totalMinutes / 60)h \(totalMinutes % 60)m"
    }
}
