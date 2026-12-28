// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation
import SystemConfiguration
import VorssaintRustCore

/// One network reading: instantaneous speed plus session totals.
struct NetworkReading {
    var downBytesPerSec: Double?   // nil until there is a previous sample
    var upBytesPerSec: Double?
    var totalDown: UInt64          // accumulated since the app started watching
    var totalUp: UInt64
}

/// Samples cumulative interface byte counters and derives speed + session totals.
/// State (previous counters, accumulated totals) is only touched from the
/// monitor's serial queue, so no extra synchronization is needed.
final class NetworkSampler {
    private var previous: (counters: NetworkCounters, time: TimeInterval)?
    private var totalDown: UInt64 = 0
    private var totalUp: UInt64 = 0
    private var counterFallback = NetworkCounterFallback()
    private var processDeltaTracker = NetworkProcessDeltaTracker(maxGap: 30)
    private let counterReader: () -> NetworkCounters?
    private let processReader: () -> [NetworkProcessSample]?

    /// After a gap longer than this (sampling was paused), the previous reading
    /// is treated as a fresh baseline instead of producing a misleading spike.
    private static let maxGap: TimeInterval = 10

    init(counterReader: @escaping () -> NetworkCounters? = NetworkSampler.readCounters,
         processReader: @escaping () -> [NetworkProcessSample]? = {
             NetworkProcessSupport.currentExternalActivitySamples()
         }) {
        self.counterReader = counterReader
        self.processReader = processReader
    }

    func sample(now: TimeInterval) -> NetworkReading {
        guard let counters = counterReader() else {
            return NetworkReading(downBytesPerSec: nil, upBytesPerSec: nil,
                                  totalDown: totalDown, totalUp: totalUp)
        }
        defer { previous = (counters, now) }

        guard let prev = previous, now > prev.time, now - prev.time <= Self.maxGap,
              prev.counters.interfaces == counters.interfaces else {
            counterFallback.reset()
            processDeltaTracker.reset()
            return NetworkReading(downBytesPerSec: nil, upBytesPerSec: nil,
                                  totalDown: totalDown, totalUp: totalUp)
        }

        let elapsed = now - prev.time
        let interfaceSpeed = MetricFormat.netSpeed(previous: prev.counters,
                                                   current: counters,
                                                   elapsed: elapsed)
        let fallback = counterFallback.observe(previous: prev.counters, current: counters)
        var processDown: Double?
        if fallback.sampleProcesses,
           let samples = processReader() {
            let hadBaseline = processDeltaTracker.hasBaseline(now: now)
            let rates = processDeltaTracker.rates(from: samples, now: now)
            if fallback.useProcessDownload, hadBaseline {
                processDown = rates.reduce(0) { $0 + $1.bytesIn }
            }
        } else if !fallback.useProcessDownload {
            processDeltaTracker.reset()
        }

        if let processDown {
            accumulate(rate: processDown, elapsed: elapsed, into: &totalDown)
        } else if counters.received >= prev.counters.received {
            totalDown += counters.received - prev.counters.received
        }
        if counters.sent >= prev.counters.sent {
            totalUp += counters.sent - prev.counters.sent
        }
        return NetworkReading(downBytesPerSec: processDown ?? interfaceSpeed.down,
                              upBytesPerSec: interfaceSpeed.up,
                              totalDown: totalDown, totalUp: totalUp)
    }

    private func accumulate(rate: Double, elapsed: TimeInterval, into total: inout UInt64) {
        let bytes = rate * elapsed
        guard bytes.isFinite, bytes > 0 else { return }
        guard bytes < Double(UInt64.max) else {
            total = UInt64.max
            return
        }
        let amount = UInt64(bytes.rounded(.down))
        let addition = total.addingReportingOverflow(amount)
        total = addition.overflow ? UInt64.max : addition.partialValue
    }

    /// Sums received/sent bytes across physical interfaces via Rust
    /// `NET_RT_IFLIST2` with a cached reusable socket buffer.
    static func readCounters() -> NetworkCounters? {
        let cap = 64
        var names = [UInt8](repeating: 0, count: cap * 16)
        var rx = [UInt64](repeating: 0, count: cap)
        var tx = [UInt64](repeating: 0, count: cap)
        let count = names.withUnsafeMutableBufferPointer { nb in
            rx.withUnsafeMutableBufferPointer { rb in
                tx.withUnsafeMutableBufferPointer { tb in
                    vrs_hw_net_counters(nb.baseAddress, rb.baseAddress, tb.baseAddress, cap)
                }
            }
        }
        guard count > 0 else { return nil }
        var perInterface: [String: (received: UInt64, sent: UInt64)] = [:]
        perInterface.reserveCapacity(count)
        for i in 0..<count {
            let base = i * 16
            var len = 0
            while len < 16 && names[base + len] != 0 { len += 1 }
            guard len > 0 else { continue }
            let name = String(decoding: names[base..<(base + len)], as: UTF8.self)
            perInterface[name] = (rx[i], tx[i])
        }
        var result = NetworkCounters()
        result.interfaces = MetricFormat.countedNetworkInterfaces(Array(perInterface.keys),
                                                                  primaries: primaryInterfaces())
        for name in result.interfaces {
            guard let counters = perInterface[name] else { continue }
            result.received += counters.received
            result.sent += counters.sent
        }
        return result
    }

    private static let store = SCDynamicStoreCreate(nil, "com.cgradying.alloybar.network-sampler" as CFString, nil, nil)

    /// The interfaces the system routes IPv4 and IPv6 through.
    private static func primaryInterfaces() -> [String] {
        guard let store else { return [] }
        return ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"].compactMap { key in
            (SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any])?["PrimaryInterface"] as? String
        }
    }
}
