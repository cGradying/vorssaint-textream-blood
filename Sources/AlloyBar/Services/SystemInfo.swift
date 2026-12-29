// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation
import IOKit.ps
import VorssaintBloodCore

struct BatteryInfo: Equatable {
    let percent: Int
    let isCharging: Bool
    let isOnBattery: Bool
    /// Read from the power source state rather than taken as the opposite of
    /// `isOnBattery`: a description that omits the key answers neither.
    let isOnExternalPower: Bool
}

/// Point-in-time system facts that need no special permissions.
/// The battery snapshot feeds the keep-awake battery protection; the memory
/// reading feeds the system monitor.
enum SystemInfo {
    static func wallClockUptimeSeconds(now: Date = Date()) -> Int? {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 else { return nil }
        guard bootTime.tv_sec > 0 else { return nil }

        let bootSeconds = Double(bootTime.tv_sec) + Double(bootTime.tv_usec) / 1_000_000
        let elapsed = now.timeIntervalSince1970 - bootSeconds
        guard elapsed.isFinite, elapsed >= 0 else { return nil }
        return Int(elapsed.rounded(.down))
    }

    static func batterySnapshot() -> BatteryInfo? {
        guard PowerSampler.hasInternalBattery else { return nil }
        guard let blobRef = IOPSCopyPowerSourcesInfo() else { return nil }
        let blob = blobRef.takeRetainedValue()
        guard let listRef = IOPSCopyPowerSourcesList(blob) else { return nil }
        let list = listRef.takeRetainedValue() as [AnyObject]
        guard let first = list.first,
              let descRef = IOPSGetPowerSourceDescription(blob, first),
              let desc = descRef.takeUnretainedValue() as? [String: Any]
        else { return nil }

        let current = desc["Current Capacity"] as? Int ?? 0
        let max = desc["Max Capacity"] as? Int ?? 100
        let percent = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
        let charging = desc["Is Charging"] as? Bool ?? false
        let state = desc["Power Source State"] as? String ?? ""
        return BatteryInfo(percent: percent,
                           isCharging: charging,
                           isOnBattery: state == "Battery Power",
                           isOnExternalPower: state == "AC Power")
    }

    static func memoryUsage() -> (used: UInt64, appUsed: UInt64, wired: UInt64, total: UInt64, compressed: UInt64, cached: UInt64, swapUsed: UInt64?)? {
        guard let stats = VMStatisticsDecoder.read() else { return nil }
        let total = ProcessInfo.processInfo.physicalMemory
        let pageSize = UInt64(vm_kernel_page_size)
        let tagStoragePages = VMStatisticsDecoder.validatedTagStoragePages(
            stats.tagStoragePages,
            totalBytes: total,
            pageSize: pageSize)
        var quad: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        withUnsafeMutableBytes(of: &quad) { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt64.self) else { return }
            vcore_metric_memory_bundle(
                total, pageSize,
                stats.wiredPages, stats.purgeablePages, stats.compressorPages,
                stats.externalPages, stats.internalPages, tagStoragePages,
                ptr, 4
            )
        }
        let (appUsed, used, compressed, cached) = quad
        let wiredRaw = stats.wiredPages.multipliedReportingOverflow(by: pageSize)
        let wired = wiredRaw.overflow ? 0 : min(total, wiredRaw.partialValue)
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.stride
        let swapUsed = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0
            ? swap.xsu_used
            : nil
        return (used, appUsed, wired, total, compressed, cached, swapUsed)
    }
}
