// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import SwiftUI
import VorssaintBloodCore
import VorssaintRustCore

/// Which per-app breakdown is expanded in the System section.
enum BreakdownKind {
    case cpu, gpu, memory, energy, network

    func processRefreshInterval(configuredMonitorInterval: Int) -> TimeInterval {
        switch self {
        case .cpu, .gpu, .energy:
            return TimeInterval(Defaults.sanitizedMonitorInterval(configuredMonitorInterval))
        case .memory, .network:
            return 4
        }
    }
}

/// The "System" section of the panel: component temperatures, hardware usage
/// and memory pressure, only the readings that matter, presented cleanly.
/// Tapping CPU, GPU or Memory expands the top consumers of that resource;
/// CPU also shows the load of each core.
struct SystemSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @Environment(\.colorScheme) private var colorScheme
    var collapsible = true
    let showConnectedDevices: () -> Void
    @Environment(\.notchPresentation) private var inNotch
    private static var kept: (expanded: BreakdownKind?, cpuApps: Bool)?
    @State private var expanded = kept?.expanded
    @State private var alertsExpanded = false
    @State private var cpuAppsExpanded = kept?.cpuApps ?? true
    @State private var breakdownRows: [ProcessUsage] = []
    @State private var breakdownIsLoading = false
    @State private var lastBreakdownRefresh = Date.distantPast
    @State private var breakdownSerial = 0
    private let breakdownLimit = 15
    @AppStorage(DefaultsKey.monitorInterval) private var monitorInterval = 2
    @AppStorage(DefaultsKey.monitorGraphCPU) private var graphCPU = true
    @AppStorage(DefaultsKey.monitorGraphGPU) private var graphGPU = true
    @AppStorage(DefaultsKey.monitorGraphMemory) private var graphMemory = true
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(DefaultsKey.monitorSysTemps) private var sysTemps = true
    @AppStorage(DefaultsKey.monitorSysCPU) private var sysCPU = true
    @AppStorage(DefaultsKey.monitorSysCPUCores) private var sysCPUCores = true
    @AppStorage(DefaultsKey.monitorSysGPU) private var sysGPU = true
    @AppStorage(DefaultsKey.monitorSysMemory) private var sysMemory = true
    @AppStorage(DefaultsKey.monitorSysAlerts) private var sysAlerts = true
    @AppStorage(DefaultsKey.monitorSysUptime) private var sysUptime = true
    @AppStorage(DefaultsKey.monitorSysConnectedDevices) private var sysConnectedDevices = true
    @AppStorage(DefaultsKey.panelSystemOrder) private var systemOrderRaw = ""
    @State private var draggingBlock: Block?

    var body: some View {
        PanelSection(.system, title: l10n.s.systemSection, collapsible: collapsible,
                     supportsEditing: true,
                     resetAction: resetPanelDefaults) { editing in
            VStack(alignment: .leading, spacing: 10) {
                let currentBlocks = blocks(editing: editing)
                ForEach(Array(currentBlocks.enumerated()), id: \.element) { index, block in
                    if index > 0 { Divider() }
                    PanelReorderableItem(item: block,
                                         isEnabled: editing,
                                         order: blockOrderBinding,
                                         dragging: $draggingBlock) {
                        HStack(alignment: .top, spacing: 8) {
                            if editing {
                                PanelDragHandle()
                            }
                            blockContent(block, editing: editing)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .panelCard()
        }
        .onReceive(monitor.$snapshot) { _ in
            guard let kind = expanded,
                  Date().timeIntervalSince(lastBreakdownRefresh) >= kind.processRefreshInterval(
                      configuredMonitorInterval: monitorInterval
                  ) * 0.8
            else { return }
            refreshBreakdown()
        }
        .onDisappear {
            Self.kept = MenuPanelFocus.keeps((expanded, cpuAppsExpanded), inNotch: inNotch)
            breakdownSerial &+= 1
            expanded = nil
            breakdownRows = []
            breakdownIsLoading = false
        }
    }

    /// Card subsections, in order, filtered by the per-item toggles (and whether a
    /// battery exists). Drives divider interleaving so only rendered blocks get one.
    private enum Block: String, PanelOrderItem { case temps, usage, memory, alerts, uptime, connectedDevices }

    // Hub availability per metric family: an unavailable metric leaves the
    // card entirely, including the edit-mode hidden rows.
    private var cpuAvailable: Bool { AppFeature.monitorCPU.isAvailable }
    private var gpuAvailable: Bool { AppFeature.monitorGPU.isAvailable }
    private var memoryAvailable: Bool { AppFeature.monitorMemory.isAvailable }

    private var usageVisible: Bool {
        (sysCPU && cpuAvailable) || (sysGPU && gpuAvailable)
    }

    private var visibleBlocks: [Block] {
        orderedBlocks.filter { isBlockAvailable($0) && isVisible($0) }
    }

    private func blocks(editing: Bool) -> [Block] {
        editing ? orderedBlocks.filter(isBlockAvailable) : visibleBlocks
    }

    private func isBlockAvailable(_ block: Block) -> Bool {
        switch block {
        case .temps, .usage: return cpuAvailable || gpuAvailable
        case .memory: return memoryAvailable
        case .connectedDevices: return AppFeature.connectedDevices.isAvailable
        case .alerts, .uptime: return true
        }
    }

    private var orderedBlocks: [Block] {
        _ = systemOrderRaw
        // Alert rules are configured in Settings. Keeping them out of the panel
        // avoids presenting the same controls twice.
        return PanelLayout.itemOrder(Block.self, key: DefaultsKey.panelSystemOrder).filter { $0 != .alerts }
    }

    private var blockOrderBinding: Binding<[Block]> {
        Binding {
            orderedBlocks
        } set: { newValue in
            PanelLayout.setItemOrder(newValue, key: DefaultsKey.panelSystemOrder)
        }
    }

    private func isVisible(_ block: Block) -> Bool {
        switch block {
        case .temps: return sysTemps
        case .usage: return usageVisible
        case .memory: return sysMemory
        case .alerts: return sysAlerts
        case .uptime: return sysUptime
        case .connectedDevices: return sysConnectedDevices
        }
    }

    private func resetPanelDefaults() {
        PanelLayout.resetItemOrder(key: DefaultsKey.panelSystemOrder)
        systemOrderRaw = ""
        sysTemps = true
        sysCPU = true
        sysCPUCores = true
        sysGPU = true
        sysMemory = true
        sysAlerts = true
        sysUptime = true
        sysConnectedDevices = true
    }

    @ViewBuilder
    private func blockContent(_ block: Block, editing: Bool) -> some View {
        switch block {
        case .temps: temperatureGrid(editing: editing)
        case .usage: usageRows(editing: editing)
        case .memory: memoryRows(editing: editing)
        case .alerts: alertRows(editing: editing)
        case .uptime: uptimeRow(editing: editing)
        case .connectedDevices: connectedDevicesRow(editing: editing)
        }
    }

    // MARK: Connected devices

    /// Opens the device list. While editing it is only a row to reorder or
    /// hide, like the usage rows, so a drag cannot open the detail.
    @ViewBuilder
    private func connectedDevicesRow(editing: Bool) -> some View {
        let strings = FeatureStrings.connectedDevices(l10n.language)
        if !sysConnectedDevices {
            PanelHiddenItemRow(title: strings.title, systemImage: "cable.connector",
                               isVisible: $sysConnectedDevices)
        } else if editing {
            connectedDevicesRowContent(title: strings.title, isInteractive: false) {
                PanelInlineHideButton(isVisible: $sysConnectedDevices)
            }
        } else {
            Button(action: showConnectedDevices) {
                connectedDevicesRowContent(title: strings.title, isInteractive: true) {
                    EmptyView()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.title)
            .accessibilityValue(strings.formattedCount(monitor.snapshot.connectedDevices.count))
        }
    }

    private func connectedDevicesRowContent<Trailing: View>(title: String, isInteractive: Bool,
                                                             @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: "cable.connector")
                .font(.system(size: 11, weight: .medium))
            Spacer(minLength: 0)
            Text("\(monitor.snapshot.connectedDevices.count)")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(isInteractive ? 1 : 0.35)
            trailing()
        }
    }

    // MARK: Per-app breakdown

    private func toggleBreakdown(_ kind: BreakdownKind) {
        if expanded == kind {
            breakdownSerial &+= 1
            expanded = nil
            breakdownRows = []
            breakdownIsLoading = false
        } else {
            expanded = kind
            breakdownRows = ProcessUsageService.shared.cachedTop(kind, limit: breakdownLimit) ?? []
            refreshBreakdown(burst: true)
        }
    }

    /// Opening the folded CPU apps list starts from the same recent reading
    /// expanding a row does, not from rows kept while it was folded.
    private func toggleCPUApps() {
        cpuAppsExpanded.toggle()
        if cpuAppsExpanded {
            breakdownRows = ProcessUsageService.shared.cachedTop(.cpu, limit: breakdownLimit) ?? []
        }
        refreshBreakdown(burst: true)
    }

    private func refreshBreakdown(burst: Bool = false, delay: TimeInterval = 0) {
        guard let kind = expanded, kind != .cpu || !sysCPUCores || cpuAppsExpanded else { return }
        breakdownSerial &+= 1
        let serial = breakdownSerial
        lastBreakdownRefresh = Date()
        breakdownIsLoading = breakdownRows.isEmpty
        let sampleInterval = percentageSampleInterval
        let limit = breakdownLimit
        let cpuPercentage = monitor.snapshot.cpuUsage.map { $0 * 100 }
        let gpuPercentage = monitor.snapshot.gpuUsage.map { $0 * 100 }
        let run = {
            guard self.breakdownSerial == serial, self.expanded == kind else { return }
            DispatchQueue.global(qos: .utility).async {
                let rows = ProcessUsageService.shared.top(kind,
                                                          limit: limit,
                                                          sampleInterval: sampleInterval,
                                                          cpuPercentage: cpuPercentage,
                                                          gpuPercentage: gpuPercentage,
                                                          allowShortBurst: burst)
                let needsBurst = rows.isEmpty && ProcessUsageService.shared.needsFastBurst(kind)
                DispatchQueue.main.async {
                    guard self.breakdownSerial == serial, self.expanded == kind else { return }
                    self.breakdownIsLoading = rows.isEmpty && needsBurst
                    if !rows.isEmpty || self.breakdownRows.isEmpty {
                        self.breakdownRows = rows
                    }
                    if rows.isEmpty && needsBurst {
                        self.refreshBreakdown(burst: true, delay: 0.28)
                    }
                }
            }
        }
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: run)
        } else {
            run()
        }
    }

    private var percentageSampleInterval: TimeInterval {
        TimeInterval(Defaults.sanitizedMonitorInterval(monitorInterval))
    }

    @ViewBuilder
    private func breakdownList(for kind: BreakdownKind) -> some View {
        if expanded == kind {
            VStack(alignment: .leading, spacing: 4) {
                if breakdownRows.isEmpty {
                    Text(breakdownIsLoading ? l10n.s.breakdownMeasuring : emptyBreakdownText(for: kind))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 38)
                } else {
                    ForEach(breakdownRows) { row in
                        ProcessUsageRow(row: row,
                                        value: breakdownValue(row, for: kind),
                                        iconSize: 14,
                                        leadingPadding: 38)
                    }
                }
            }
        }
    }

    private func emptyBreakdownText(for kind: BreakdownKind) -> String {
        kind == .energy ? l10n.s.energyAppsIdle : l10n.s.breakdownMeasuring
    }

    private func breakdownValue(_ row: ProcessUsage, for kind: BreakdownKind) -> String {
        kind == .memory ? formatMemory(UInt64(row.value))
                        : String(format: "%.1f%%", locale: MetricFormat.locale, row.value)
    }

    // MARK: Temperatures

    @ViewBuilder
    private func temperatureGrid(editing: Bool) -> some View {
        if !sysTemps {
            PanelHiddenItemRow(title: l10n.s.temperatures,
                               systemImage: "thermometer.medium",
                               isVisible: $sysTemps)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    subsectionLabel(l10n.s.temperatures)
                    Spacer(minLength: 0)
                    if editing {
                        PanelInlineHideButton(isVisible: $sysTemps)
                    }
                }
                HStack(spacing: 8) {
                    if cpuAvailable {
                        temperatureCell(icon: "cpu", label: l10n.s.cpuLabel,
                                        value: monitor.snapshot.cpuTemperature)
                    }
                    if gpuAvailable {
                        temperatureCell(icon: "memorychip", label: l10n.s.gpuLabel,
                                        value: monitor.snapshot.gpuTemperature)
                    }
                }
                if monitor.snapshot.cpuTemperature == nil,
                   monitor.snapshot.gpuTemperature == nil {
                    Text(l10n.s.monitorUnavailable)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func temperatureCell(icon: String, label: String, value: Double?) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Text(value.map { MetricFormat.temperature($0, unit: displayTemperatureUnit) } ?? "-")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    private var displayTemperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: temperatureUnit) ?? .celsius
    }

    // MARK: Hardware usage

    private func usageRows(editing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                subsectionLabel(l10n.s.usageSection)
                Spacer(minLength: 0)
                if !editing {
                    ActivityMonitorButton()
                }
            }
            if sysCPU, cpuAvailable {
                usageRow(label: l10n.s.cpuLabel, fraction: monitor.snapshot.cpuUsage,
                         kind: .cpu, editing: editing, visible: $sysCPU)
                if graphCPU, monitor.snapshot.cpuHistory.count >= 2 {
                    Sparkline(values: monitor.snapshot.cpuHistory,
                              color: .accentColor,
                              maxValue: 1,
                              showsZeroBaseline: true)
                        .frame(height: 30)
                        .graphCeilingLabel(MetricFormat.percent(1))
                }
                // The apps list folds only under the per-core bars; without
                // them CPU expands straight to its apps, like GPU and Memory.
                if sysCPUCores, expanded == .cpu {
                    if !monitor.snapshot.cpuCoreUsage.isEmpty {
                        CPUCoreMatrix(usage: monitor.snapshot.cpuCoreUsage)
                    }
                    Button {
                        toggleCPUApps()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(cpuAppsExpanded ? 90 : 0))
                            subsectionLabel(FeatureStrings.cpuCores(l10n.language).apps)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if !sysCPUCores || cpuAppsExpanded {
                    breakdownList(for: .cpu)
                }
            } else if editing, cpuAvailable {
                PanelHiddenItemRow(title: l10n.s.cpuLabel, systemImage: "cpu", isVisible: $sysCPU)
            }
            if sysGPU, gpuAvailable {
                usageRow(label: l10n.s.gpuLabel, fraction: monitor.snapshot.gpuUsage,
                         kind: .gpu, editing: editing, visible: $sysGPU)
                GPUCoreMatrixCard(
                    fraction: monitor.snapshot.gpuUsage,
                    history: monitor.snapshot.gpuHistory,
                    temperature: monitor.snapshot.gpuTemperature,
                    temperatureUnit: displayTemperatureUnit
                )
                .padding(.leading, 16)
                if graphGPU, monitor.snapshot.gpuHistory.count >= 2 {
                    Sparkline(values: monitor.snapshot.gpuHistory,
                              color: PanelMetricColor.cyan(for: colorScheme),
                              maxValue: 1,
                              showsZeroBaseline: true)
                        .frame(height: 30)
                        .graphCeilingLabel(MetricFormat.percent(1))
                }
                breakdownList(for: .gpu)
            } else if editing, gpuAvailable {
                PanelHiddenItemRow(title: l10n.s.gpuLabel, systemImage: "memorychip", isVisible: $sysGPU)
            }
        }
    }

    // MARK: Uptime

    @ViewBuilder
    private func uptimeRow(editing: Bool) -> some View {
        if !sysUptime {
            PanelHiddenItemRow(title: l10n.s.monitorItemUptime, systemImage: "clock", isVisible: $sysUptime)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                Text("\(l10n.s.systemUptime) \(Self.uptimeString())")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if editing {
                    PanelInlineHideButton(isVisible: $sysUptime)
                }
            }
        }
    }

    static func uptimeString() -> String {
        let total = SystemInfo.wallClockUptimeSeconds() ?? Int(ProcessInfo.processInfo.systemUptime)
        return MetricFormat.uptime(total)
    }

    private static let memoryFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()

    private func usageRow(label: String, fraction: Double?, kind: BreakdownKind,
                          editing: Bool, visible: Binding<Bool>) -> some View {
        Group {
            if editing {
                usageRowContent(label: label, fraction: fraction, kind: kind, isInteractive: false) {
                    PanelInlineHideButton(isVisible: visible)
                }
            } else {
                Button {
                    toggleBreakdown(kind)
                } label: {
                    usageRowContent(label: label, fraction: fraction, kind: kind, isInteractive: true) {
                        EmptyView()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func usageRowContent<Trailing: View>(label: String, fraction: Double?,
                                                 kind: BreakdownKind, isInteractive: Bool,
                                                 @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded == kind ? 90 : 0))
                .opacity(isInteractive ? 1 : 0.35)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 52, alignment: .leading)
            UsageBar(fraction: fraction ?? 0)
            Text(fraction.map { String(format: "%.0f%%", locale: MetricFormat.locale, $0 * 100) } ?? "-")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .frame(width: 38, alignment: .trailing)
            trailing()
        }
    }

    // MARK: Memory

    @ViewBuilder
    private func memoryRows(editing: Bool) -> some View {
        if !sysMemory {
            PanelHiddenItemRow(title: l10n.s.memorySection,
                               systemImage: "memorychip.fill",
                               isVisible: $sysMemory)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    subsectionLabel(l10n.s.memorySection)
                    Spacer(minLength: 0)
                    if editing {
                        PanelInlineHideButton(isVisible: $sysMemory)
                    }
                }
                if editing {
                    memoryRowContent(isInteractive: false)
                } else {
                    Button {
                        toggleBreakdown(.memory)
                    } label: {
                        memoryRowContent(isInteractive: true)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                memorySecondaryRow(l10n.s.memoryCompressed, monitor.snapshot.memoryCompressed)
                memorySecondaryRow(l10n.s.memoryCachedFiles, monitor.snapshot.memoryCached)
                memorySecondaryRow(l10n.s.memorySwapUsed, monitor.snapshot.memorySwapUsed)
                if let total = monitor.snapshot.memoryTotal, total > 0 {
                    MemoryWaferCard(
                        appBytes: monitor.snapshot.memoryAppUsed ?? 0,
                        wiredBytes: monitor.snapshot.memoryWired ?? 0,
                        compressedBytes: monitor.snapshot.memoryCompressed ?? 0,
                        cachedBytes: monitor.snapshot.memoryCached ?? 0,
                        totalBytes: total,
                        swapBytes: monitor.snapshot.memorySwapUsed
                    )
                    .padding(.leading, 16)
                }
                let memoryHistory = MonitorMemoryMetric.current.history(in: monitor.snapshot)
                if graphMemory, memoryHistory.count >= 2 {
                    Sparkline(values: memoryHistory,
                              color: PanelMetricColor.mint(for: colorScheme),
                              maxValue: 1,
                              showsZeroBaseline: true)
                        .frame(height: 30)
                        .graphCeilingLabel(MetricFormat.percent(1))
                }
                breakdownList(for: .memory)
            }
        }
    }

    @ViewBuilder
    private func memorySecondaryRow(_ title: String, _ bytes: UInt64?) -> some View {
        if let bytes {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(formatMemory(bytes))
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 16)
        }
    }

    private func memoryRowContent(isInteractive: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded == .memory ? 90 : 0))
                .opacity(isInteractive ? 1 : 0.35)
            Text(l10n.s.memoryPressure)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            PressureIndicator(pressure: monitor.snapshot.memoryPressure)
            Spacer()
            let memoryValue = MonitorMemoryMetric.current.value(in: monitor.snapshot)
            if let used = memoryValue, let total = monitor.snapshot.memoryTotal {
                Text("\(formatMemory(used)) / \(formatMemory(total))")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func subsectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func alertRows(editing: Bool) -> some View {
        let text = FeatureStrings.monitorAlerts(l10n.language)
        if !sysAlerts {
            PanelHiddenItemRow(title: text.section,
                               systemImage: "bell.badge",
                               isVisible: $sysAlerts)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Button {
                        alertsExpanded.toggle()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(alertsExpanded ? 90 : 0))
                            subsectionLabel(text.section)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if editing {
                        PanelInlineHideButton(isVisible: $sysAlerts)
                    }
                }
                if alertsExpanded {
                    MonitorAlertsControls(compact: true)
                }
            }
        }
    }

    private func formatMemory(_ bytes: UInt64) -> String {
        Self.memoryFormatter.string(fromByteCount: Int64(bytes))
    }
}

/// Data-functional GPU oscilloscope card sharing `CPUCoreMatrix`'s obsidian
/// pixel-box aesthetic. Displays dynamic chip/core badge (Rust `vrs_hw_gpu_core_count`),
/// Blood `vcore_chart_stats` AVG/PK chips, and a 20×6 rolling pixel-box waterfall.
struct GPUCoreMatrixCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    let fraction: Double?
    var history: [Double] = []
    var temperature: Double? = nil
    var temperatureUnit: TemperatureUnit = .celsius

    private let cols = 20
    private let rows = 6

    private static let hardwareCoreCount: Int = {
        let detected = Int(vrs_hw_gpu_core_count())
        return detected > 0 ? min(32, max(4, detected)) : 0
    }()

    private static let gpuBadge: String = {
        var size = 0
        var brand: String?
        if sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 {
            var buf = [CChar](repeating: 0, count: size)
            if sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 {
                brand = String(cString: buf)
                    .replacingOccurrences(of: "Apple ", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let cores = hardwareCoreCount
        if let brand, !brand.isEmpty, cores > 0 {
            return "\(brand) · \(cores)-CORE GPU"
        }
        if cores > 0 { return "\(cores)-CORE GPU" }
        return brand.map { "\($0) GPU" } ?? "GPU"
    }()

    private var samples: [Double] {
        if !history.isEmpty {
            return Array(history.suffix(cols))
        }
        if let fraction { return [fraction] }
        return []
    }

    private var stats: (avg: Double, peak: Double)? {
        let s = samples
        guard !s.isEmpty else { return nil }
        var out = [Double](repeating: 0, count: 4)
        let ok = s.withUnsafeBufferPointer { sb in
            out.withUnsafeMutableBufferPointer { ob in
                guard let sp = sb.baseAddress, let op = ob.baseAddress else { return UInt8(0) }
                return vcore_chart_stats(sp, sb.count, op, ob.count)
            }
        }
        guard ok == 1 else { return nil }
        return (out[2], out[1])
    }

    private var quantizedColumns: [Int] {
        let s = samples
        let pad = max(0, cols - s.count)
        var padded = [Double](repeating: -1.0, count: cols)
        for (i, v) in s.enumerated() {
            padded[pad + i] = min(1.0, max(0.0, v))
        }
        var out = [UInt8](repeating: 255, count: cols)
        _ = padded.withUnsafeBufferPointer { pb in
            out.withUnsafeMutableBufferPointer { ob in
                guard let pp = pb.baseAddress, let op = ob.baseAddress else { return UInt64(0) }
                return vcore_metric_arch_cpu_cells(pp, pb.count, UInt64(rows), op, ob.count)
            }
        }
        return out.map { $0 == 255 ? -1 : Int($0) }
    }

    private func loadColor(for f: Double) -> Color {
        if MenuBarMetricAppearance.current == .arch {
            let hex = MenuBarUsageBarSupport.currentColorHex(for: MenuBarUsageBarSupport.currentLevel(for: f))
            let rgb = MenuBarUsageBarSupport.rgb(for: hex, fallback: MenuBarUsageBarSupport.defaultNormalColor)
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return PanelMetricColor.cyan(for: colorScheme)
    }

    var body: some View {
        let levels = quantizedColumns
        let summary = stats

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(Self.gpuBadge)
                    .font(.system(size: 8.4, weight: .bold, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(1)
                if let temperature {
                    Text(MetricFormat.temperature(temperature, unit: temperatureUnit))
                        .font(.system(size: 7.8, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                if let summary {
                    statChip("AVG", fraction: summary.avg)
                    statChip("PK", fraction: summary.peak)
                }
            }

            HStack(spacing: 2.0) {
                ForEach(0..<cols, id: \.self) { col in
                    let q = col < levels.count ? levels[col] : -1
                    let recency = 0.42 + 0.58 * Double(col) / Double(max(1, cols - 1))
                    let colColor = q >= 0 ? loadColor(for: Double(q) / Double(rows)) : .secondary
                    VStack(spacing: 1.8) {
                        ForEach((0..<rows).reversed(), id: \.self) { row in
                            let isLit = q > row
                            let rowBoost = 0.72 + 0.28 * Double(row + 1) / Double(rows)
                            RoundedRectangle(cornerRadius: 0.9, style: .continuous)
                                .fill(isLit ? colColor.opacity(min(1.0, recency * rowBoost)) : Color.primary.opacity(0.08))
                                .frame(height: 5.0)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .animation(reduceMotion ? nil : .interpolatingSpring(stiffness: 260, damping: 24),
                       value: levels)

            HStack {
                Text("HIST")
                Spacer()
                Text("NOW")
            }
            .font(.system(size: 7.2, weight: .semibold, design: .monospaced))
            .foregroundStyle(.tertiary)
        }
        .padding(8)
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.14), lineWidth: 0.75)
        )
    }

    private func statChip(_ tag: String, fraction: Double) -> some View {
        let color = loadColor(for: fraction)
        return HStack(spacing: 2) {
            Text(tag)
                .font(.system(size: 7.4, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
            Text("\(Int((fraction * 100).rounded()))%")
                .font(.system(size: 7.8, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(color)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
    }
}

/// Data-functional 48-cell (`24×2`) Unified Memory allocation card matching
/// `CPUCoreMatrix`'s obsidian pixel-box aesthetic. Powered by Blood
/// `vcore_metric_memory_segments` with exact kernel App / Wired / Compressed / Cached / Free counts.
struct MemoryWaferCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    let appBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let cachedBytes: UInt64
    let totalBytes: UInt64
    var swapBytes: UInt64? = nil

    private let cols = 24
    private let rows = 2
    private var slots: Int { cols * rows } // 48

    private var segments: (app: Int, wired: Int, compressed: Int, cached: Int) {
        var counts: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        let ok = withUnsafeMutableBytes(of: &counts) { raw -> UInt8 in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt64.self) else { return 0 }
            return vcore_metric_memory_segments(appBytes, wiredBytes, compressedBytes, cachedBytes,
                                                totalBytes, UInt64(slots), ptr, 4)
        }
        guard ok == 1 else { return (0, 0, 0, 0) }
        return (Int(counts.0), Int(counts.1), Int(counts.2), Int(counts.3))
    }

    private var appColor: Color {
        if MenuBarMetricAppearance.current == .arch {
            let hex = MenuBarUsageBarSupport.currentColorHex(for: .normal)
            let rgb = MenuBarUsageBarSupport.rgb(for: hex, fallback: MenuBarUsageBarSupport.defaultNormalColor)
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return PanelMetricColor.green(for: colorScheme)
    }

    private var compressedColor: Color {
        if MenuBarMetricAppearance.current == .arch {
            let hex = MenuBarUsageBarSupport.currentColorHex(for: .elevated)
            let rgb = MenuBarUsageBarSupport.rgb(for: hex, fallback: MenuBarUsageBarSupport.defaultElevatedColor)
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return PanelMetricColor.yellow(for: colorScheme)
    }

    private var cachedColor: Color {
        if MenuBarMetricAppearance.current == .arch {
            let hex = MenuBarUsageBarSupport.currentColorHex(for: .critical)
            let rgb = MenuBarUsageBarSupport.rgb(for: hex, fallback: MenuBarUsageBarSupport.defaultCriticalColor)
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return Color.accentColor.opacity(0.72)
    }

    private var wiredColor: Color {
        Color(red: 0.22, green: 0.74, blue: 0.97)
    }

    var body: some View {
        let seg = segments
        let freeColor = Color.primary.opacity(0.08)
        let totalGB = Int((Double(totalBytes) / 1_073_741_824.0).rounded())
        let accounted = appBytes + wiredBytes + compressedBytes + cachedBytes
        let freeBytes = totalBytes > accounted ? totalBytes - accounted : 0

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text("UNIFIED MEMORY · \(totalGB)GB")
                    .font(.system(size: 8.2, weight: .bold, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let swap = swapBytes, swap > 0 {
                    Text("SWAP \(shortGB(swap))")
                        .font(.system(size: 7.4, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(PanelMetricColor.yellow(for: colorScheme))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(PanelMetricColor.yellow(for: colorScheme).opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                Text("\(shortGB(freeBytes)) FREE")
                    .font(.system(size: 7.6, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            }

            VStack(spacing: 2.0) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 1.8) {
                        ForEach(0..<cols, id: \.self) { col in
                            let idx = col * rows + row
                            RoundedRectangle(cornerRadius: 0.9, style: .continuous)
                                .fill(cellColor(idx: idx, seg: seg, freeColor: freeColor))
                                .frame(height: 6.2)
                        }
                    }
                }
            }
            .animation(reduceMotion ? nil : .interpolatingSpring(stiffness: 260, damping: 24),
                       value: "\(seg.app)-\(seg.wired)-\(seg.compressed)-\(seg.cached)")

            HStack(spacing: 8) {
                legendChip("APP", color: appColor, bytes: appBytes)
                legendChip("WIR", color: wiredColor, bytes: wiredBytes)
                legendChip("CMP", color: compressedColor, bytes: compressedBytes)
                legendChip("CSH", color: cachedColor, bytes: cachedBytes)
            }
        }
        .padding(8)
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.14), lineWidth: 0.75)
        )
    }

    private func cellColor(idx: Int, seg: (app: Int, wired: Int, compressed: Int, cached: Int), freeColor: Color) -> Color {
        if idx < seg.app { return appColor }
        if idx < seg.app + seg.wired { return wiredColor }
        if idx < seg.app + seg.wired + seg.compressed { return compressedColor }
        if idx < seg.app + seg.wired + seg.compressed + seg.cached { return cachedColor }
        return freeColor
    }

    private func legendChip(_ tag: String, color: Color, bytes: UInt64) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                .fill(color)
                .frame(width: 5, height: 5)
            Text(tag)
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(shortGB(bytes))
                .font(.system(size: 7.8, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
    }

    private func shortGB(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1.0 { return String(format: "%.1fG", locale: MetricFormat.locale, gb) }
        let mb = Double(bytes) / 1_048_576.0
        return String(format: "%.0fM", locale: MetricFormat.locale, max(0, mb))
    }
}

/// Thin capacity bar for CPU/GPU usage.
struct UsageBar: View {
    @Environment(\.colorScheme) private var colorScheme
    let fraction: Double
    var tint: Color? = nil

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(tint ?? barColor)
                    .frame(width: max(3, proxy.size.width * min(1, fraction)))
            }
        }
        .frame(height: 5)
    }

    private var barColor: Color {
        if MenuBarMetricAppearance.current == .arch {
            let hex = MenuBarUsageBarSupport.currentColorHex(for: MenuBarUsageBarSupport.currentLevel(for: fraction))
            let rgb = MenuBarUsageBarSupport.rgb(for: hex, fallback: MenuBarUsageBarSupport.defaultNormalColor)
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        switch fraction {
        case ..<0.6: return .accentColor
        case ..<0.85: return PanelMetricColor.yellow(for: colorScheme)
        default: return PanelMetricColor.red(for: colorScheme)
        }
    }
}

/// Traffic-light pill for memory pressure: green = normal, yellow = caution,
/// red = critical.
struct PressureIndicator: View {
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme
    let pressure: MemoryPressure

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .shadow(color: color.opacity(0.6), radius: 2)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.13)))
    }

    private var color: Color {
        switch pressure {
        case .normal: return PanelMetricColor.green(for: colorScheme)
        case .warning: return PanelMetricColor.yellow(for: colorScheme)
        case .critical: return PanelMetricColor.red(for: colorScheme)
        case .unknown: return .secondary
        }
    }

    private var label: String {
        switch pressure {
        case .normal: return l10n.s.pressureNormal
        case .warning: return l10n.s.pressureWarning
        case .critical: return l10n.s.pressureCritical
        case .unknown: return "-"
        }
    }
}
