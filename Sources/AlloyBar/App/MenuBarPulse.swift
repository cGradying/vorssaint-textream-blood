// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import VorssaintRustCore

/// A light, quick beat for the menu bar pills: processor and graphics load
/// only, read straight through Rust once a second. Everything else the monitor
/// samples (disks, battery, sensors, network) keeps to the chosen interval, so
/// livelier pills do not make the heavy reads any more frequent.
final class MenuBarPulse {
    struct Beat {
        var cpu: Double?
        var cores: [Double?] = []
        var gpu: Double?
        /// The last eight graphics loads, this one included.
        var gpuHistory: [Double] = []
    }

    static let interval: TimeInterval = 1

    private let queue = DispatchQueue(label: "com.cgradying.alloybar.menu-bar-pulse", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var wanted = (cpu: false, gpu: false)
    private let deliver: (Beat) -> Void

    /// `deliver` is called on the main queue.
    init(deliver: @escaping (Beat) -> Void) {
        self.deliver = deliver
    }

    /// The monitor's snapshot with this beat's fresher processor and graphics
    /// readings.
    static func merge(_ beat: Beat?, into snapshot: SystemSnapshot) -> SystemSnapshot {
        guard let beat else { return snapshot }
        var merged = snapshot
        merged.cpuUsage = beat.cpu ?? snapshot.cpuUsage
        merged.gpuUsage = beat.gpu ?? snapshot.gpuUsage
        if !beat.gpuHistory.isEmpty { merged.gpuMenuBarHistory = beat.gpuHistory }
        if beat.cpu != nil { merged.cpuCoreUsage = beat.cores }
        return merged
    }

    deinit { timer?.cancel() }

    var isRunning: Bool { timer != nil }

    func setActive(cpu: Bool, gpu: Bool) {
        guard (cpu || gpu) != isRunning || wanted != (cpu, gpu) else { return }
        wanted = (cpu, gpu)
        timer?.cancel()
        timer = nil
        guard cpu || gpu else { return }
        // Owned by the timer's handler, so a restart begins from a fresh
        // baseline and nothing is shared between queues.
        let sampler = CPUCoreSampler()
        var lastGPU: Double?
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(80))
        timer.setEventHandler { [weak self] in
            var beat = Beat()
            if cpu {
                beat.cores = sampler.sample(now: ProcessInfo.processInfo.systemUptime)
                let loads = beat.cores.compactMap { $0 }
                beat.cpu = loads.isEmpty ? nil : loads.reduce(0, +) / Double(loads.count)
            }
            var percent = 0.0
            if gpu, vrs_hw_gpu_utilization(&percent) == 1 {
                lastGPU = MetricFormat.stabilizedGPUUsage(previous: lastGPU, current: percent)
                beat.gpu = lastGPU
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.deliver(beat)
            }
        }
        self.timer = timer
        timer.resume()
    }

}
