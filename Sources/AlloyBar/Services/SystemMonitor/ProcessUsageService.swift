// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Foundation
import IOKit
import VorssaintRustCore

/// One row of the per-app breakdown shown when a System stat is expanded.
struct ProcessUsage: Identifiable, Equatable {
    let pid: pid_t
    let name: String
    /// CPU/GPU/energy: percentage (0–100). Memory: bytes. Network: total bytes/s.
    let value: Double
    let networkDownBytesPerSec: Double?
    let networkUpBytesPerSec: Double?
    /// Kernel start time of the responsible process; a PID can be reused while this row is cached.
    let startedAt: UInt64?

    var id: pid_t { pid }

    init(pid: pid_t,
         name: String,
         value: Double,
         networkDownBytesPerSec: Double? = nil,
         networkUpBytesPerSec: Double? = nil,
         startedAt: UInt64? = nil) {
        self.pid = pid
        self.name = name
        self.value = value
        self.networkDownBytesPerSec = networkDownBytesPerSec
        self.networkUpBytesPerSec = networkUpBytesPerSec
        self.startedAt = startedAt
    }
}

/// Answers "which apps are eating this resource?" for the panel's System
/// section. CPU, GPU, and memory all run directly in Rust (`libproc` /
/// `IOAccelerator` / CoreFoundation) with stateful monotonic baselines so
/// opening a breakdown returns near-instantly without `/bin/ps` fork/exec.
/// Helper processes are consolidated under the app responsible for them, so one
/// app shows up once instead of as a pile of helper rows.
final class ProcessUsageService {
    static let shared = ProcessUsageService()

    private struct CachedRows {
        var rows: [ProcessUsage]
        var updatedAt: TimeInterval
    }

    private let cacheLock = NSLock()
    private let cacheFreshSeconds: TimeInterval = 5
    private let memoryCacheFreshSeconds: TimeInterval = 8
    private let staleCacheSeconds: TimeInterval = 18
    private let maximumCachedRows = 60
    private var cpuCache: CachedRows?
    private var memoryCache: CachedRows?
    private var gpuCache: CachedRows?
    private var energyCache: CachedRows?
    private var networkCache: CachedRows?
    private var cpuLoading = false
    private var memoryLoading = false
    private var gpuLoading = false
    private var energyLoading = false
    private var networkLoading = false
    private var networkLeaseExpiresAt: TimeInterval = 0
    private var networkDeltaTracker = NetworkProcessDeltaTracker()
    private let networkSamplerLock = NSLock()
    private var networkSamplerRunning = false
    private var networkSamplerGeneration = 0

    private init() {}

    func cachedTop(_ kind: BreakdownKind, limit: Int, maxAge: TimeInterval = 18) -> [ProcessUsage]? {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let cache: CachedRows?
        switch kind {
        case .cpu: cache = cpuCache
        case .gpu: cache = gpuCache
        case .memory: cache = memoryCache
        case .energy: cache = energyCache
        case .network: cache = networkCache
        }
        return limitedRows(cache, limit: limit, now: now, maxAge: maxAge)
    }

    func top(_ kind: BreakdownKind,
             limit: Int,
             sampleInterval: TimeInterval = 2,
             cpuPercentage: Double? = nil,
             gpuPercentage: Double? = nil,
             allowShortBurst: Bool = false) -> [ProcessUsage] {
        switch kind {
        case .cpu:
            return topCPU(limit: limit,
                          sampleInterval: sampleInterval,
                          aggregatePercentage: cpuPercentage,
                          allowShortBurst: allowShortBurst)
        case .gpu:
            return topGPU(limit: limit,
                          sampleInterval: sampleInterval,
                          aggregatePercentage: gpuPercentage,
                          allowShortBurst: allowShortBurst)
        case .memory: return topMemory(limit: limit)
        case .energy:
            return topEnergy(limit: limit,
                             sampleInterval: sampleInterval,
                             cpuPercentage: cpuPercentage,
                             gpuPercentage: gpuPercentage)
        case .network: return topNetwork(limit: limit)
        }
    }

    func clearCachedRows() {
        cacheLock.lock()
        cpuCache = nil
        memoryCache = nil
        gpuCache = nil
        energyCache = nil
        networkCache = nil
        cacheLock.unlock()
    }

    func startNetworkMonitoring() {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        networkLeaseExpiresAt = NetworkProcessSamplingPolicy.renewedLease(now: now)
        if networkCache?.rows.isEmpty ?? true {
            networkLoading = true
        }
        cacheLock.unlock()
        startNetworkSampler()
    }

    func stopNetworkMonitoring(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        if force {
            networkLeaseExpiresAt = 0
            networkLoading = false
            networkDeltaTracker.reset()
        } else {
            networkLeaseExpiresAt = NetworkProcessSamplingPolicy.shortenedLease(
                currentExpiresAt: networkLeaseExpiresAt,
                now: now
            )
        }
        cacheLock.unlock()
        if force {
            stopNetworkSampler()
        }
    }

    var networkMonitoringIsWarmingUp: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let hasCachedRows = networkCache?.rows.isEmpty == false
        return networkMonitoringActive(now: now) && networkLoading && !hasCachedRows
    }

    func canActivate(_ row: ProcessUsage) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: row.pid),
              app.activationPolicy == .regular,
              !app.isTerminated
        else { return false }
        return true
    }

    /// CPU/GPU rows may be named "pid N"; check the executable as well as the
    /// cached process identity before offering a destructive action.
    func canForceQuit(_ row: ProcessUsage) -> Bool {
        guard AppFeature.killProcess.isAvailable,
              let startedAt = row.startedAt,
              KillProcessService.startTime(for: row.pid) == startedAt,
              let executable = Self.executableName(row.pid) else { return false }
        return !KillProcessSupport.isProtected(pid: row.pid, name: executable)
            && !KillProcessSupport.isProtected(pid: row.pid, name: row.name)
    }

    func confirmForceQuit(_ row: ProcessUsage, inNotch: Bool) {
        guard canForceQuit(row), let startedAt = row.startedAt else { return }
        let strings = FeatureStrings.killProcess(L10n.shared.language)
        let title = String(format: strings.confirmForceKillFormat, row.name)
        let cancel = L10n.shared.s.uninstallerCancel
        if inNotch {
            DispatchQueue.main.async { [weak self] in
                guard NSAlert.confirmAboveIsland(title, message: "", action: strings.forceKillButton,
                                                 destructive: true, cancel: cancel) else { return }
                self?.forceQuit(row, startedAt: startedAt)
            }
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.addButton(withTitle: strings.forceKillButton).hasDestructiveAction = true
        // Escape cancels in every language, as in the island's confirmation.
        alert.addButton(withTitle: cancel).keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        forceQuit(row, startedAt: startedAt)
    }

    private func forceQuit(_ row: ProcessUsage, startedAt: UInt64) {
        guard canForceQuit(row) else { return }
        KillProcessService.shared.kill(pid: row.pid, name: row.name, startedAt: startedAt, force: true)
    }

    private static func executableName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    func activate(_ row: ProcessUsage) {
        guard canActivate(row),
              let app = NSRunningApplication(processIdentifier: row.pid)
        else { return }
        ActivationHandoff.yield(to: app)
        if !app.activate(from: NSRunningApplication.current, options: []) {
            app.activate(options: [])
        }
    }

    // MARK: - Energy

    /// macOS does not expose Activity Monitor's Energy Impact as a `ps` column.
    /// For the live battery list, combine the current CPU and GPU app shares and
    /// keep only rows that are meaningfully active right now.
    func topEnergy(limit: Int = 5,
                   sampleInterval: TimeInterval = 2,
                   cpuPercentage: Double? = nil,
                   gpuPercentage: Double? = nil) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        let freshness = max(0.5, sampleInterval * 0.8)
        cacheLock.lock()
        if let cached = limitedRows(energyCache, limit: limit, now: now, maxAge: freshness) {
            cacheLock.unlock()
            return cached
        }
        if energyLoading {
            let cached = limitedRows(energyCache, limit: limit, now: now, maxAge: staleCacheSeconds) ?? []
            cacheLock.unlock()
            return cached
        }
        energyLoading = true
        cacheLock.unlock()

        let sampleLimit = max(limit * 3, 12)
        let cpuRows = topCPU(limit: sampleLimit,
                             sampleInterval: sampleInterval,
                             aggregatePercentage: cpuPercentage)
        let gpuRows = topGPU(limit: sampleLimit,
                             sampleInterval: sampleInterval,
                             aggregatePercentage: gpuPercentage)
        var scores: [pid_t: (name: String, value: Double, startedAt: UInt64?)] = [:]

        for row in cpuRows + gpuRows {
            var score = scores[row.pid] ?? (row.name, 0, row.startedAt)
            score.value += row.value
            if score.name.hasPrefix("pid ") { score.name = row.name }
            if score.startedAt != row.startedAt { score.startedAt = nil }
            scores[row.pid] = score
        }

        let rows = scores
            .filter { _, score in score.value >= 2 }
            .sorted { $0.value.value > $1.value.value }
            .map { pid, score in
                ProcessUsage(pid: pid,
                             name: score.name,
                             value: MetricFormat.boundedPercentage(score.value),
                             startedAt: score.startedAt)
            }
        cacheLock.lock()
        energyCache = cachedRows(from: rows)
        energyLoading = false
        cacheLock.unlock()
        return Array(rows.prefix(limit))
    }

    // MARK: - Network

    func topNetwork(limit: Int = 5) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        let monitoring = networkMonitoringActive(now: now)
        if monitoring {
            networkLeaseExpiresAt = NetworkProcessSamplingPolicy.renewedLease(now: now)
        }
        if let cached = limitedRows(networkCache, limit: limit, now: now, maxAge: monitoring ? staleCacheSeconds : cacheFreshSeconds) {
            cacheLock.unlock()
            return cached
        }
        if monitoring {
            networkLoading = true
            cacheLock.unlock()
            startNetworkSampler()
            return []
        }
        cacheLock.unlock()
        return []
    }

    private func startNetworkSampler() {
        networkSamplerLock.lock()
        guard !networkSamplerRunning else {
            networkSamplerLock.unlock()
            return
        }
        networkSamplerRunning = true
        networkSamplerGeneration &+= 1
        let generation = networkSamplerGeneration
        networkSamplerLock.unlock()
        scheduleNetworkSample(generation: generation, delay: 0)
    }

    private func stopNetworkSampler() {
        networkSamplerLock.lock()
        networkSamplerRunning = false
        networkSamplerGeneration &+= 1
        networkSamplerLock.unlock()
    }

    private func scheduleNetworkSample(generation: Int, delay: TimeInterval) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.networkSamplerIsCurrent(generation) else { return }
            guard self.networkLeaseIsCurrent() else {
                self.stopNetworkSampler()
                return
            }
            let sampleStartedAt: UInt64? = AppFeature.killProcess.isAvailable ? mach_absolute_time() : nil
            let samples = NetworkProcessSupport.currentActivitySamples()
            guard self.networkSamplerIsCurrent(generation) else { return }
            guard self.networkLeaseIsCurrent() else {
                self.stopNetworkSampler()
                return
            }
            self.publishNetworkSamples(samples, sampleStartedAt: sampleStartedAt)
            guard self.networkLeaseIsCurrent() else {
                self.stopNetworkSampler()
                return
            }
            self.scheduleNetworkSample(generation: generation,
                                       delay: NetworkProcessSamplingPolicy.sampleInterval)
        }
    }

    private func networkSamplerIsCurrent(_ generation: Int) -> Bool {
        networkSamplerLock.lock()
        let current = networkSamplerRunning && networkSamplerGeneration == generation
        networkSamplerLock.unlock()
        return current
    }

    private func networkLeaseIsCurrent() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        let current = networkMonitoringActive(now: now)
        if !current {
            networkLoading = false
            networkDeltaTracker.reset()
        }
        cacheLock.unlock()
        return current
    }

    private func publishNetworkSamples(_ samples: [NetworkProcessSample], sampleStartedAt: UInt64?) {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        // A priming sample only records the baseline and yields no rates; keep
        // the warming-up state until a real delta exists, or the UI would show
        // "no activity" for the first ~5 s even during a heavy download.
        let hadBaseline = networkDeltaTracker.hasBaseline(now: now)
        let rateSamples = networkDeltaTracker.rates(from: samples, now: now)
        if hadBaseline {
            networkLoading = false
        }
        cacheLock.unlock()

        let rows = groupedNetworkByApp(rateSamples, sampleStartedAt: sampleStartedAt)

        cacheLock.lock()
        if rows.isEmpty,
           let cache = networkCache,
           !cache.rows.isEmpty,
           now - cache.updatedAt <= cacheFreshSeconds {
            cacheLock.unlock()
            return
        }
        networkCache = cachedRows(from: rows)
        cacheLock.unlock()
    }

    private func networkMonitoringActive(now: TimeInterval) -> Bool {
        NetworkProcessSamplingPolicy.leaseIsActive(expiresAt: networkLeaseExpiresAt,
                                                   now: now)
    }

    // MARK: - CPU

    private var cpuPrimed = false
    private var gpuPrimed = false
    private var lastPrimeAttempt: TimeInterval = 0
    private var cpuNeedsBurst = false
    private var gpuNeedsBurst = false
    private let cpuSampleLock = NSLock()

    /// Lightweight baseline prime invoked when the menu panel or Settings
    /// appears (`< 0.8 ms` off main thread, zero cost when closed) so clicking
    /// "Apps using CPU/GPU" returns live deltas immediately instead of waiting
    /// for a full `monitorIntervalSeconds` tick.
    func primeCPUGPUBaselines() {
        let now = ProcessInfo.processInfo.systemUptime
        cpuSampleLock.lock()
        guard now - lastPrimeAttempt >= 0.4 else {
            cpuSampleLock.unlock()
            return
        }
        lastPrimeAttempt = now
        let needCPU = !cpuPrimed || (cpuCache.map { now - $0.updatedAt > 20 } ?? true)
        let needGPU = !gpuPrimed || (gpuCache.map { now - $0.updatedAt > 20 } ?? true)
        cpuSampleLock.unlock()
        guard needCPU || needGPU else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            if needCPU {
                let ok = vrs_hw_proc_cpu_prime() == 1
                self.cpuSampleLock.lock()
                if ok { self.cpuPrimed = true }
                self.cpuSampleLock.unlock()
            }
            if needGPU {
                let ok = vrs_hw_proc_gpu_prime() == 1
                self.cpuSampleLock.lock()
                if ok { self.gpuPrimed = true }
                self.cpuSampleLock.unlock()
            }
        }
    }

    /// True when a breakdown just primed its baseline (or is still within the
    /// quick burst window) so UI callers trigger a 280 ms follow-up sample
    /// instead of waiting for a 2 s / 5 s monitor tick.
    func needsFastBurst(_ kind: BreakdownKind) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        switch kind {
        case .cpu: return cpuNeedsBurst
        case .gpu: return gpuNeedsBurst
        case .energy: return cpuNeedsBurst || gpuNeedsBurst
        case .memory, .network: return false
        }
    }

    func topCPU(limit: Int = 5,
                sampleInterval: TimeInterval = 2,
                aggregatePercentage: Double? = nil,
                allowShortBurst: Bool = false) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        let minElapsedNs: UInt64 = allowShortBurst ? 180_000_000 : UInt64(max(0.25, sampleInterval * 0.4) * 1_000_000_000)
        let maxAgeNs: UInt64 = UInt64(max(45, sampleInterval * 8) * 1_000_000_000)

        cacheLock.lock()
        if cpuLoading {
            let cached = limitedRows(cpuCache, limit: limit, now: now, maxAge: staleCacheSeconds) ?? []
            cacheLock.unlock()
            return cached
        }
        cpuLoading = true
        cacheLock.unlock()

        let sampleStartedAt: UInt64? = AppFeature.killProcess.isAvailable ? mach_absolute_time() : nil
        let rawLimit = rawProcessRowLimit(for: limit)
        let processorCount = UInt32(max(1, ProcessInfo.processInfo.activeProcessorCount))
        var pids = [Int32](repeating: 0, count: rawLimit)
        var pcts = [Double](repeating: 0, count: rawLimit)
        var starts = [UInt64](repeating: 0, count: rawLimit)
        var primed: UInt8 = 0
        var tooSoon: UInt8 = 0
        let count = pids.withUnsafeMutableBufferPointer { pBuf in
            pcts.withUnsafeMutableBufferPointer { pcBuf in
                starts.withUnsafeMutableBufferPointer { sBuf in
                    vrs_hw_proc_cpu_delta_top(
                        rawLimit, 0.01, processorCount, minElapsedNs, maxAgeNs,
                        pBuf.baseAddress, pcBuf.baseAddress, sBuf.baseAddress,
                        &primed, &tooSoon, rawLimit
                    )
                }
            }
        }

        if tooSoon == 1 {
            cacheLock.lock()
            let cached = limitedRows(cpuCache, limit: limit, now: now, maxAge: staleCacheSeconds)
            cpuNeedsBurst = cached?.isEmpty ?? true
            cpuLoading = false
            cacheLock.unlock()
            return cached ?? []
        }

        if primed == 1 {
            cpuSampleLock.lock()
            cpuPrimed = true
            cpuSampleLock.unlock()
            cacheLock.lock()
            cpuNeedsBurst = true
            cacheLock.unlock()
            return finishCPU(nil, limit: limit)
        }

        cpuSampleLock.lock()
        cpuPrimed = true
        cpuSampleLock.unlock()
        cacheLock.lock()
        cpuNeedsBurst = false
        cacheLock.unlock()

        var rows: [ProcessUsage] = []
        rows.reserveCapacity(count)
        var nameBuf = [UInt8](repeating: 0, count: 64)
        for i in 0..<count {
            let pid = pids[i]
            let nLen = nameBuf.withUnsafeMutableBufferPointer { buf in
                vrs_hw_proc_name(pid, buf.baseAddress, buf.count)
            }
            let fallback = nLen > 0
                ? String(decoding: nameBuf[0..<nLen], as: UTF8.self)
                : "pid \(pid)"
            rows.append(ProcessUsage(pid: pid, name: fallback, value: pcts[i]))
        }
        return finishCPU(reconciledUsageRows(groupedByApp(rows, sampleStartedAt: sampleStartedAt),
                                             aggregatePercentage: aggregatePercentage),
                         limit: limit)
    }

    // MARK: - Memory

    func topMemory(limit: Int = 5) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        if let cached = limitedRows(memoryCache, limit: limit, now: now, maxAge: memoryCacheFreshSeconds) {
            cacheLock.unlock()
            return cached
        }
        if memoryLoading {
            let cached = limitedRows(memoryCache, limit: limit, now: now, maxAge: staleCacheSeconds) ?? []
            cacheLock.unlock()
            return cached
        }
        memoryLoading = true
        cacheLock.unlock()

        let sampleStartedAt: UInt64? = AppFeature.killProcess.isAvailable ? mach_absolute_time() : nil
        // Collect top-K kernel physical footprints directly in Rust via
        // `proc_listallpids` + `proc_pid_rusage`, avoiding `/bin/ps` fork/exec.
        let rawLimit = rawProcessRowLimit(for: limit)
        var pids = [Int32](repeating: 0, count: rawLimit)
        var bytes = [UInt64](repeating: 0, count: rawLimit)
        let count = pids.withUnsafeMutableBufferPointer { pBuf in
            bytes.withUnsafeMutableBufferPointer { bBuf in
                vrs_hw_proc_top_memory(rawLimit, pBuf.baseAddress, bBuf.baseAddress, rawLimit)
            }
        }
        var rawRows: [ProcessUsage] = []
        rawRows.reserveCapacity(count)
        var nameBuf = [UInt8](repeating: 0, count: 64)
        for i in 0..<count {
            let pid = pids[i]
            let nLen = nameBuf.withUnsafeMutableBufferPointer { buf in
                vrs_hw_proc_name(pid, buf.baseAddress, buf.count)
            }
            let fallback = nLen > 0
                ? String(decoding: nameBuf[0..<nLen], as: UTF8.self)
                : "pid \(pid)"
            rawRows.append(ProcessUsage(pid: pid, name: fallback, value: Double(bytes[i])))
        }
        let rows: [ProcessUsage]? = count > 0
            ? groupedByApp(rawRows, sampleStartedAt: sampleStartedAt)
            : nil
        return finishMemory(rows, limit: limit)
    }

    /// The kernel's physical memory footprint of a process, readable for any
    /// process without special privileges. Returns nil when the process died
    /// between the ps snapshot and this call.
    private static func physicalFootprint(of pid: pid_t) -> Double? {
        var info = rusage_info_current()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
            }
        }
        guard status == 0, info.ri_phys_footprint > 0 else { return nil }
        return Double(info.ri_phys_footprint)
    }

    /// Lines look like "  437  12.5 WindowServer" (value column varies).
    private func parsePS(_ output: String, maxRows: Int, transform: (String) -> Double) -> [ProcessUsage] {
        var rows: [ProcessUsage] = []
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard columns.count == 3, let pid = pid_t(columns[0]) else { continue }
            let value = transform(String(columns[1]))
            guard value > 0 else { continue }
            rows.append(ProcessUsage(pid: pid,
                                     name: String(columns[2]).trimmingCharacters(in: .whitespaces),
                                     value: value))
            if rows.count >= maxRows { break }
        }
        return rows
    }

    private func rawProcessRowLimit(for limit: Int) -> Int {
        max(limit * 10, 120)
    }

    // MARK: - Consolidation

    /// Sums per-process values under each process's responsible app and keeps
    /// the heaviest `limit` rows. The row's pid becomes the responsible pid,
    /// so the app's proper name and icon are shown.
    private func groupedByApp(_ rows: [ProcessUsage], sampleStartedAt: UInt64?) -> [ProcessUsage] {
        var totals: [pid_t: Double] = [:]
        var fallbackNames: [pid_t: String] = [:]
        var unsafeOwners: Set<pid_t> = []
        let identityCutoff = AppFeature.killProcess.isAvailable ? sampleStartedAt : nil

        for row in rows {
            let owner = ResponsibleProcess.owner(of: row.pid)
            if let identityCutoff, !Self.processExisted(row.pid, before: identityCutoff) {
                unsafeOwners.insert(owner)
            }
            totals[owner, default: 0] += row.value
            if fallbackNames[owner] == nil {
                fallbackNames[owner] = row.name
            }
        }

        let grouped = totals
            .sorted { $0.value > $1.value }
            .map { owner, value in
                ProcessUsage(pid: owner,
                             name: ResponsibleProcess.displayName(pid: owner,
                                                                  fallback: fallbackNames[owner] ?? "pid \(owner)"),
                             value: value)
            }
        return withForceQuitIdentity(grouped, sampleStartedAt: identityCutoff, unsafeOwners: unsafeOwners)
    }

    private func reconciledUsageRows(_ rows: [ProcessUsage],
                                     aggregatePercentage: Double?) -> [ProcessUsage] {
        let sampledTotal = rows.reduce(0) { $0 + $1.value }
        let scale = MetricFormat.processReconciliationScale(sampledTotal: sampledTotal,
                                                             aggregatePercentage: aggregatePercentage)
        return rows.map { row in
            ProcessUsage(pid: row.pid,
                         name: row.name,
                         value: MetricFormat.boundedPercentage(row.value * scale),
                         startedAt: row.startedAt)
        }
    }

    private func groupedNetworkByApp(_ samples: [NetworkProcessSample], sampleStartedAt: UInt64?) -> [ProcessUsage] {
        var totals: [pid_t: (down: Double, up: Double)] = [:]
        var fallbackNames: [pid_t: String] = [:]
        var unsafeOwners: Set<pid_t> = []
        let identityCutoff = AppFeature.killProcess.isAvailable ? sampleStartedAt : nil

        for sample in samples {
            let owner = ResponsibleProcess.owner(of: sample.pid)
            if let identityCutoff, !Self.processExisted(sample.pid, before: identityCutoff) {
                unsafeOwners.insert(owner)
            }
            var total = totals[owner] ?? (0, 0)
            total.down += sample.bytesIn
            total.up += sample.bytesOut
            totals[owner] = total
            if fallbackNames[owner] == nil {
                fallbackNames[owner] = sample.name
            }
        }

        let grouped = totals
            .map { owner, value in
                ProcessUsage(pid: owner,
                             name: ResponsibleProcess.displayName(pid: owner,
                                                                  fallback: fallbackNames[owner] ?? "pid \(owner)"),
                             value: value.down + value.up,
                             networkDownBytesPerSec: value.down,
                             networkUpBytesPerSec: value.up)
            }
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
        return withForceQuitIdentity(grouped, sampleStartedAt: identityCutoff, unsafeOwners: unsafeOwners)
    }

    /// Bind only processes that existed before sampling began. A new process
    /// holding a sampled PID must never supply the cached row's kill identity.
    private func withForceQuitIdentity(_ rows: [ProcessUsage],
                                       sampleStartedAt: UInt64?,
                                       unsafeOwners: Set<pid_t>) -> [ProcessUsage] {
        guard AppFeature.killProcess.isAvailable, let sampleStartedAt else { return rows }
        return rows.enumerated().map { index, row in
            guard index < maximumCachedRows, !unsafeOwners.contains(row.pid),
                  let startedAt = KillProcessService.startTime(for: row.pid),
                  Self.processExisted(row.pid, before: sampleStartedAt) else { return row }
            return ProcessUsage(pid: row.pid, name: row.name, value: row.value,
                                networkDownBytesPerSec: row.networkDownBytesPerSec,
                                networkUpBytesPerSec: row.networkUpBytesPerSec,
                                startedAt: startedAt)
        }
    }

    /// Kernel boot-relative time avoids wall-clock changes during a sample.
    private static func processExisted(_ pid: pid_t, before sampleStartedAt: UInt64) -> Bool {
        var info = rusage_info_current()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
            }
        }
        return status == 0 && info.ri_proc_start_abstime > 0
            && info.ri_proc_start_abstime <= sampleStartedAt
    }

    // MARK: - GPU

    /// Per-process GPU share since the previous call, computed directly in
    /// Rust with a cached monotonic baseline and O(N) partial sort.
    func topGPU(limit: Int = 5,
                sampleInterval: TimeInterval = 2,
                aggregatePercentage: Double? = nil,
                allowShortBurst: Bool = false) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        let minElapsedNs: UInt64 = allowShortBurst ? 180_000_000 : UInt64(max(0.25, sampleInterval * 0.4) * 1_000_000_000)
        let maxAgeNs: UInt64 = UInt64(max(45, sampleInterval * 8) * 1_000_000_000)

        cacheLock.lock()
        if gpuLoading {
            let cached = limitedRows(gpuCache, limit: limit, now: now, maxAge: staleCacheSeconds) ?? []
            cacheLock.unlock()
            return cached
        }
        gpuLoading = true
        cacheLock.unlock()

        let sampleStartedAt: UInt64? = AppFeature.killProcess.isAvailable ? mach_absolute_time() : nil
        let rawLimit = rawProcessRowLimit(for: limit)
        var pids = [Int32](repeating: 0, count: rawLimit)
        var pcts = [Double](repeating: 0, count: rawLimit)
        var primed: UInt8 = 0
        var tooSoon: UInt8 = 0
        let count = pids.withUnsafeMutableBufferPointer { pBuf in
            pcts.withUnsafeMutableBufferPointer { pcBuf in
                vrs_hw_proc_gpu_delta_top(
                    rawLimit, 0.05, minElapsedNs, maxAgeNs,
                    pBuf.baseAddress, pcBuf.baseAddress,
                    &primed, &tooSoon, rawLimit
                )
            }
        }
        if tooSoon == 1 {
            cacheLock.lock()
            let cached = limitedRows(gpuCache, limit: limit, now: now, maxAge: staleCacheSeconds)
            gpuNeedsBurst = cached?.isEmpty ?? true
            gpuLoading = false
            cacheLock.unlock()
            return cached ?? []
        }
        if primed == 1 {
            cpuSampleLock.lock()
            gpuPrimed = true
            cpuSampleLock.unlock()
            cacheLock.lock()
            gpuNeedsBurst = true
            cacheLock.unlock()
            return finishGPU(nil, limit: limit)
        }
        cpuSampleLock.lock()
        gpuPrimed = true
        cpuSampleLock.unlock()
        cacheLock.lock()
        gpuNeedsBurst = false
        cacheLock.unlock()

        var rows: [ProcessUsage] = []
        rows.reserveCapacity(count)
        var nameBuf = [UInt8](repeating: 0, count: 64)
        for i in 0..<count {
            let pid = pids[i]
            let nLen = nameBuf.withUnsafeMutableBufferPointer { buf in
                vrs_hw_proc_name(pid, buf.baseAddress, buf.count)
            }
            let fallback = nLen > 0
                ? String(decoding: nameBuf[0..<nLen], as: UTF8.self)
                : "pid \(pid)"
            rows.append(ProcessUsage(pid: pid, name: fallback, value: pcts[i]))
        }
        let groupedRows = reconciledUsageRows(groupedByApp(rows, sampleStartedAt: sampleStartedAt),
                                               aggregatePercentage: aggregatePercentage)
        return finishGPU(groupedRows, limit: limit)
    }

    private func finishCPU(_ rows: [ProcessUsage]?, limit: Int) -> [ProcessUsage] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        cpuLoading = false
        if let rows {
            cpuCache = cachedRows(from: rows)
            return Array(rows.prefix(limit))
        }
        return limitedRows(cpuCache, limit: limit, now: ProcessInfo.processInfo.systemUptime, maxAge: staleCacheSeconds) ?? []
    }

    private func finishMemory(_ rows: [ProcessUsage]?, limit: Int) -> [ProcessUsage] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        memoryLoading = false
        if let rows {
            memoryCache = cachedRows(from: rows)
            return Array(rows.prefix(limit))
        }
        return limitedRows(memoryCache, limit: limit, now: ProcessInfo.processInfo.systemUptime, maxAge: staleCacheSeconds) ?? []
    }

    private func finishGPU(_ rows: [ProcessUsage]?, limit: Int) -> [ProcessUsage] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        gpuLoading = false
        if let rows {
            gpuCache = cachedRows(from: rows)
            return Array(rows.prefix(limit))
        }
        return limitedRows(gpuCache, limit: limit, now: ProcessInfo.processInfo.systemUptime, maxAge: staleCacheSeconds) ?? []
    }

    private func cachedRows(from rows: [ProcessUsage]) -> CachedRows {
        CachedRows(rows: Array(rows.prefix(maximumCachedRows)),
                   updatedAt: ProcessInfo.processInfo.systemUptime)
    }

    private func limitedRows(_ cache: CachedRows?, limit: Int, now: TimeInterval, maxAge: TimeInterval) -> [ProcessUsage]? {
        guard let cache, now - cache.updatedAt <= maxAge else { return nil }
        return Array(cache.rows.prefix(limit))
    }

    /// Sums `accumulatedGPUTime` per process directly in Rust via cached
    /// `IOAccelerator` handle(s) and CoreFoundation (zero Swift dict/array bridge).
    private static func gpuTimePerPid() -> [pid_t: Double] {
        let cap = 2048
        var pids = [Int32](repeating: 0, count: cap)
        var ns = [Double](repeating: 0, count: cap)
        let count = pids.withUnsafeMutableBufferPointer { pBuf in
            ns.withUnsafeMutableBufferPointer { nBuf in
                vrs_hw_gpu_time_per_pid(pBuf.baseAddress, nBuf.baseAddress, cap)
            }
        }
        guard count > 0 else { return [:] }
        var perPid: [pid_t: Double] = [:]
        perPid.reserveCapacity(count)
        for i in 0..<count {
            perPid[pids[i]] = ns[i]
        }
        return perPid
    }

    /// "pid 437, WindowServer" → 437
    private static func pid(fromCreator creator: String) -> pid_t? {
        guard creator.hasPrefix("pid ") else { return nil }
        let digits = creator.dropFirst(4).prefix { $0.isNumber }
        return pid_t(digits)
    }

}
