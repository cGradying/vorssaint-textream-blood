// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// A faithful, live miniature of the menu bar corner. It uses the same compact
/// lines the real status item renders, so choices in Settings have an immediate
/// visual cost before they occupy the actual menu bar.
struct MenuBarMetricsPreview: View {
    @ObservedObject private var monitor = SystemMonitor.shared
    @AppStorage(DefaultsKey.menuBarCPU) private var cpu = false
    @AppStorage(DefaultsKey.menuBarGPU) private var gpu = false
    @AppStorage(DefaultsKey.menuBarMemory) private var memory = false
    @AppStorage(DefaultsKey.menuBarCPUTemperature) private var cpuTemperature = false
    @AppStorage(DefaultsKey.menuBarGPUTemperature) private var gpuTemperature = false
    @AppStorage(DefaultsKey.menuBarBatteryTemperature) private var batteryTemperature = false
    @AppStorage(DefaultsKey.menuBarNetwork) private var network = false
    @AppStorage(DefaultsKey.menuBarDiskUsage) private var diskUsage = false
    @AppStorage(DiskMenuBarStyle.defaultsKey) private var diskStyle = DiskMenuBarStyle.percent
    @AppStorage(DefaultsKey.menuBarDiskActivity) private var diskActivity = false
    @AppStorage(DefaultsKey.menuBarBattery) private var battery = false
    @AppStorage(DefaultsKey.menuBarBatteryTime) private var batteryTime = false
    @AppStorage(DefaultsKey.menuBarPeripheralBattery) private var peripheralBattery = false
    @AppStorage(DefaultsKey.menuBarPower) private var power = false
    @AppStorage(DefaultsKey.menuBarFanSpeed) private var fanSpeed = false
    @AppStorage(DefaultsKey.menuBarConnectedDevices) private var connectedDevices = false
    @AppStorage(DefaultsKey.menuBarMetricOrder) private var metricOrder = ""
    @AppStorage(DefaultsKey.menuBarCombineTemperatures) private var combineTemperatures = true
    @AppStorage(DefaultsKey.menuBarMetricAppearance) private var metricAppearance = "values"
    @AppStorage(DefaultsKey.menuBarUsageBarNormalColor) private var usageBarNormalColor = "#64D2FF"
    @AppStorage(DefaultsKey.menuBarUsageBarElevatedColor) private var usageBarElevatedColor = "#FFD60A"
    @AppStorage(DefaultsKey.menuBarUsageBarCriticalColor) private var usageBarCriticalColor = "#FF453A"
    @AppStorage(DefaultsKey.menuBarUsageBarMediumThreshold) private var usageBarMediumThreshold = 70
    @AppStorage(DefaultsKey.menuBarUsageBarHighThreshold) private var usageBarHighThreshold = 90
    @AppStorage(DefaultsKey.menuBarLabelStyle) private var labelStyle = "compact"
    @AppStorage(DefaultsKey.menuBarNetworkUploadFirst) private var networkUploadFirst = false
    @AppStorage(DefaultsKey.menuBarMemoryStyle) private var memoryStyle = "percent"
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(DefaultsKey.networkSpeedUnit) private var networkSpeedUnit = NetworkSpeedUnit.bytes
    @AppStorage(DefaultsKey.menuBarMetricSpacing) private var metricSpacing = "standard"
    @AppStorage(DefaultsKey.menuBarHideIconWithMetrics) private var hideIconWithMetrics = false
    @AppStorage(DefaultsKey.menuBarSeparateMetrics) private var separateMetrics = false
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        let _ = metricOrder
        let _ = combineTemperatures
        let _ = metricAppearance
        let _ = usageBarNormalColor
        let _ = usageBarElevatedColor
        let _ = usageBarCriticalColor
        let _ = usageBarMediumThreshold
        let _ = usageBarHighThreshold
        let _ = labelStyle
        let _ = networkUploadFirst
        let _ = memoryStyle
        let _ = diskStyle
        let _ = temperatureUnit
        let _ = networkSpeedUnit
        let _ = metricSpacing
        let metrics = activeMetrics
        let lines = separateMetrics ? [] : MenuBarRenderer.lines(for: monitor.snapshot, metrics: metrics)
        // Separate items are their own status items, which macOS seats to
        // the left of the one that was there first.
        let items = separateMetrics
            ? StatusItemController.metricStatusGroups(for: metrics, strings: l10n.s)
                .map { MenuBarRenderer.lines(for: monitor.snapshot, metrics: $0.metrics) }
                .filter { !$0.isEmpty }
            : []
        // The steady state of the hide option: a pending update, a running
        // Keep Awake or a muted microphone brings the real icon back, and the
        // preview does not pretend to know about any of them.
        let iconHidden = hideIconWithMetrics && (!lines.isEmpty || !items.isEmpty)

        HStack(spacing: 12) {
            Spacer()
            Image(systemName: "wifi")
                .foregroundStyle(.white.opacity(0.5))
            if PowerSampler.hasInternalBattery {
                Image(systemName: "battery.75")
                    .foregroundStyle(.white.opacity(0.5))
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                linesView(item)
            }
            if !iconHidden || !lines.isEmpty {
                HStack(spacing: 5) {
                    if !iconHidden {
                        glyph
                            .frame(width: BlackHoleGlyph.pointSize.width,
                                   height: BlackHoleGlyph.pointSize.height)
                    }
                    if !lines.isEmpty {
                        linesView(lines)
                    }
                }
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .frame(height: 32)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.82))
        )
    }

    private func linesView(_ lines: [[MenuBarSegment]]) -> some View {
        let stacked = lines.count > 1
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 0) {
                    ForEach(Array(line.enumerated()), id: \.offset) { _, segment in
                        segmentView(segment, stacked: stacked)
                    }
                }
                .frame(height: MenuBarRenderer.statusLineHeight(stacked: stacked))
            }
        }
    }

    private var activeMetrics: [MenuBarMetric] {
        let _ = cpu
        let _ = gpu
        let _ = memory
        let _ = cpuTemperature
        let _ = gpuTemperature
        let _ = batteryTemperature
        let _ = network
        let _ = diskUsage
        let _ = diskActivity
        let _ = battery
        let _ = batteryTime
        let _ = peripheralBattery
        let _ = power
        let _ = fanSpeed
        let _ = connectedDevices
        return MenuBarMetric.enabled(in: .standard)
    }

    @ViewBuilder
    private func segmentView(_ segment: MenuBarSegment, stacked: Bool) -> some View {
        switch segment {
        case let .text(string):
            Text(string)
                .font(.system(size: MenuBarRenderer.statusFontSize(stacked: stacked),
                              weight: stacked ? .semibold : .medium,
                              design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        case let .symbol(name):
            Image(systemName: name)
                .font(.system(size: stacked ? 8.8 : 10.8, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: stacked ? 9.2 : 11.4, height: stacked ? 9.2 : 11.4)
        case let .largeSymbol(name):
            Image(systemName: name)
                .font(.system(size: 13.6, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 14.2, height: 14.2)
        case let .metricBlock(label, value, minimumValue, style, pressure, warning):
            metricBlock(label: label,
                        value: value,
                        minimumValue: minimumValue,
                        style: style,
                        pressure: pressure,
                        warning: warning)
        case let .usageBarBlock(label, fraction, style, pressure):
            usageBarBlock(label: label,
                          fraction: fraction,
                          style: style,
                          pressure: pressure)
        case let .archBlock(label, fraction, coreUsage, superCount, gpuHistory, memSegments, diskUsed, diskPurge, diskReading, diskWriting, _, pressure):
            archBlockPreview(label: label,
                             fraction: fraction,
                             coreUsage: coreUsage,
                             superCount: superCount,
                             gpuHistory: gpuHistory,
                             memSegments: memSegments,
                             diskUsed: diskUsed,
                             diskPurge: diskPurge,
                             diskReading: diskReading,
                             diskWriting: diskWriting,
                             pressure: pressure)
        case let .archBatteryBlock(percent, isCharging, externalConnected, warning, _):
            archBatteryPreview(percent: percent,
                               isCharging: isCharging,
                               externalConnected: externalConnected,
                               warning: warning)
        case let .networkBlock(down, up, style):
            let rows = networkUploadFirst ? [("↑", up), ("↓", down)] : [("↓", down), ("↑", up)]
            VStack(alignment: .trailing, spacing: -0.6) {
                Text(rows[0].0 + rows[0].1)
                    .lineLimit(1)
                Text(rows[1].0 + rows[1].1)
                    .lineLimit(1)
            }
            .font(.system(size: MenuBarRenderer.networkBlockFontSize(style: style),
                          weight: .semibold,
                          design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: MenuBarRenderer.rateBlockWidth(style: style),
                   height: style == .readable ? 22 : 20,
                   alignment: .center)
        case let .diskActivityBlock(read, write, style):
            VStack(alignment: .trailing, spacing: -0.6) {
                Text("R\(read)")
                    .lineLimit(1)
                Text("W\(write)")
                    .lineLimit(1)
            }
            .font(.system(size: MenuBarRenderer.networkBlockFontSize(style: style),
                          weight: .semibold,
                          design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: MenuBarRenderer.rateBlockWidth(style: style),
                   height: style == .readable ? 22 : 20,
                   alignment: .center)
        case let .batteryBlock(percent, isCharging, externalConnected, warning, style):
            HStack(spacing: style == .readable ? 5 : 4) {
                Image(systemName: BatteryPowerSupport.menuBarSymbol(percent: percent,
                                                                    isCharging: isCharging,
                                                                    externalConnected: externalConnected))
                    .font(.system(size: style == .readable ? 17 : 15.5, weight: .regular))
                Text("\(max(0, min(100, percent)))%")
                    .font(.system(size: style == .readable ? 13 : 12,
                                  weight: .semibold,
                                  design: .monospaced))
                    .frame(minWidth: style == .readable ? 33 : 30, alignment: .leading)
            }
            .foregroundStyle(MenuBarRenderer.nsColor(for: warning).map { Color(nsColor: $0) } ?? .white)
            .fixedSize(horizontal: true, vertical: true)
        case let .dot(pressure):
            Circle()
                .fill(dotColor(pressure))
                .frame(width: stacked ? 5.5 : 7.5, height: stacked ? 5.5 : 7.5)
        case .separator:
            Text("│")
                .font(.system(size: MenuBarRenderer.statusFontSize(stacked: stacked),
                              weight: .medium,
                              design: .monospaced))
                .foregroundStyle(.white.opacity(0.28))
                .padding(.horizontal, 5)
        }
    }

    private func metricBlock(label: String,
                             value: String,
                             minimumValue: String,
                             style: MenuBarBlockStyle,
                             pressure: MemoryPressure?,
                             warning: BatteryWarning) -> some View {
        VStack(spacing: -1) {
            Text(label)
                .font(.system(size: style == .readable ? 7.2 : 6.6, weight: .medium))
            HStack(spacing: pressure == nil || value.isEmpty ? 0 : 4) {
                if let pressure {
                    Circle()
                        .fill(dotColor(pressure))
                        .frame(width: style == .readable ? 5.2 : 4.8,
                               height: style == .readable ? 5.2 : 4.8)
                }
                if !value.isEmpty {
                    Text(value)
                        .foregroundStyle(MenuBarRenderer.nsColor(for: warning).map { Color(nsColor: $0) } ?? .white)
                        .font(.system(size: style == .readable ? 13 : 12,
                                      weight: .semibold,
                                      design: .monospaced))
                        .frame(minWidth: metricValueMinWidth(minimumValue: minimumValue, style: style),
                               alignment: .center)
                }
            }
        }
        .foregroundStyle(.white)
        .fixedSize(horizontal: true, vertical: true)
    }

    private func archBlockPreview(label: String,
                                  fraction: Double?,
                                  coreUsage: [Double?],
                                  superCount: Int,
                                  gpuHistory: [Double],
                                  memSegments: [Int],
                                  diskUsed: Int,
                                  diskPurge: Int,
                                  diskReading: Bool,
                                  diskWriting: Bool,
                                  pressure: MemoryPressure?) -> some View {
        let clamped = fraction.map(MenuBarUsageBarSupport.clampedFraction)
        let pctText = clamped.map { "\(Int(($0 * 100).rounded()))%" } ?? "--"
        let tint = clamped.map(usageBarColor(for:)) ?? .white.opacity(0.55)
        let hasCores = label == "CPU" && coreUsage.count >= 2 && coreUsage.contains { $0 != nil }
        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 7.2, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.74))
            if let pressure {
                Circle()
                    .fill(dotColor(pressure))
                    .frame(width: 4, height: 4)
            }
            if hasCores {
                HStack(spacing: 1.0) {
                    ForEach(0..<min(16, coreUsage.count), id: \.self) { i in
                        if superCount > 0 && i == superCount {
                            Rectangle().fill(Color.white.opacity(0.24)).frame(width: 0.5, height: 10.0).padding(.horizontal, 1.5)
                        }
                        let lit = coreUsage[i].map { Int((MenuBarUsageBarSupport.clampedFraction($0) * 4.0).rounded()) } ?? 0
                        let coreCol = coreUsage[i].map(usageBarColor(for:)) ?? .white.opacity(0.2)
                        VStack(spacing: 1.0) {
                            ForEach((0..<4).reversed(), id: \.self) { r in
                                RoundedRectangle(cornerRadius: 0.4)
                                    .fill(r < lit ? coreCol.opacity(0.72 + 0.28 * Double(r + 1) / 4.0) : Color.white.opacity(0.11))
                                    .frame(width: 2.0, height: 2.0)
                            }
                        }
                    }
                }
            } else if label == "RAM" {
                let fallbackLit = clamped.map { Int(($0 * 16.0).rounded()) } ?? 0
                let seg = memSegments.count == 4 ? memSegments : [fallbackLit, 0, 0, 0]
                let normalHex = MenuBarUsageBarSupport.currentColorHex(for: .normal)
                let elevHex = MenuBarUsageBarSupport.currentColorHex(for: .elevated)
                let critHex = MenuBarUsageBarSupport.currentColorHex(for: .critical)
                let appRGB = MenuBarUsageBarSupport.rgb(for: normalHex, fallback: MenuBarUsageBarSupport.defaultNormalColor)
                let elevRGB = MenuBarUsageBarSupport.rgb(for: elevHex, fallback: MenuBarUsageBarSupport.defaultElevatedColor)
                let critRGB = MenuBarUsageBarSupport.rgb(for: critHex, fallback: MenuBarUsageBarSupport.defaultCriticalColor)
                let appColor = Color(red: appRGB.red, green: appRGB.green, blue: appRGB.blue)
                let wiredColor = Color(red: 0.22, green: 0.74, blue: 0.97)
                let compColor = Color(red: elevRGB.red, green: elevRGB.green, blue: elevRGB.blue)
                let cacheColor = Color(red: critRGB.red, green: critRGB.green, blue: critRGB.blue)
                HStack(spacing: 1.0) {
                    ForEach(0..<8, id: \.self) { col in
                        VStack(spacing: 1.0) {
                            ForEach((0..<2).reversed(), id: \.self) { row in
                                let slot = col * 2 + row
                                let colColor: Color = slot < seg[0] ? appColor
                                    : (slot < seg[0] + seg[1] ? wiredColor
                                       : (slot < seg[0] + seg[1] + seg[2] ? compColor
                                          : (slot < seg[0] + seg[1] + seg[2] + seg[3] ? cacheColor : Color.white.opacity(0.11))))
                                RoundedRectangle(cornerRadius: 0.45)
                                    .fill(colColor)
                                    .frame(width: 2.2, height: 2.2)
                            }
                        }
                    }
                }
            } else if label == "DSK" {
                let usedSlots = (diskUsed > 0 || diskPurge > 0) ? diskUsed : (clamped.map { Int(($0 * 16.0).rounded()) } ?? 0)
                let purgeSlots = (diskUsed > 0 || diskPurge > 0) ? diskPurge : 0
                let purgeColor = Color(red: 1.0, green: 0.70, blue: 0.25)
                let readColor = diskReading ? Color(red: 0.22, green: 0.74, blue: 0.97) : Color.white.opacity(0.14)
                let writeColor = diskWriting ? Color(red: 0.957, green: 0.447, blue: 0.714) : Color.white.opacity(0.14)
                HStack(spacing: 1.0) {
                    ForEach(0..<8, id: \.self) { col in
                        VStack(spacing: 1.0) {
                            ForEach((0..<2).reversed(), id: \.self) { row in
                                let slot = col * 2 + row
                                let cellCol: Color = slot < usedSlots ? tint
                                    : (slot < usedSlots + purgeSlots ? purgeColor : Color.white.opacity(0.11))
                                RoundedRectangle(cornerRadius: 0.45)
                                    .fill(cellCol)
                                    .frame(width: 2.2, height: 2.2)
                            }
                        }
                    }
                    Rectangle()
                        .fill(Color.white.opacity(0.24))
                        .frame(width: 0.5, height: 5.0)
                        .padding(.horizontal, 1.2)
                    VStack(spacing: 1.0) {
                        RoundedRectangle(cornerRadius: 0.45).fill(readColor).frame(width: 2.2, height: 2.2)
                        RoundedRectangle(cornerRadius: 0.45).fill(writeColor).frame(width: 2.2, height: 2.2)
                    }
                }
            } else {
                // GPU: 8x4 live rolling activity waterfall
                let cols = 8
                let samples = gpuHistory.isEmpty ? (clamped.map { [$0] } ?? []) : Array(gpuHistory.suffix(cols))
                let pad = max(0, cols - samples.count)
                HStack(spacing: 1.0) {
                    ForEach(0..<cols, id: \.self) { col in
                        let val: Double? = col >= pad ? MenuBarUsageBarSupport.clampedFraction(samples[col - pad]) : nil
                        let lit = val.map { Int(($0 * 4.0).rounded()) } ?? 0
                        let recency = 0.48 + 0.52 * Double(col) / Double(max(1, cols - 1))
                        let colTint = val.map(usageBarColor(for:)) ?? .white.opacity(0.1)
                        VStack(spacing: 1.0) {
                            ForEach((0..<4).reversed(), id: \.self) { r in
                                let rowBoost = 0.76 + 0.24 * Double(r + 1) / 4.0
                                RoundedRectangle(cornerRadius: 0.4)
                                    .fill(r < lit ? colTint.opacity(min(1.0, recency * rowBoost)) : Color.white.opacity(0.10))
                                    .frame(width: 2.0, height: 2.0)
                            }
                        }
                    }
                }
            }
            Text(pctText)
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint)
                .frame(minWidth: 22, alignment: .trailing)
        }
        .padding(.horizontal, 5)
        .frame(height: 18)
        .background(Color(red: 0.055, green: 0.075, blue: 0.085).opacity(0.84), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .strokeBorder(clamped.map { MenuBarUsageBarSupport.currentLevel(for: $0) == .normal ? Color.white.opacity(0.22) : tint.opacity(0.72) } ?? Color.white.opacity(0.18),
                              lineWidth: 0.8)
        )
        .fixedSize(horizontal: true, vertical: true)
    }

    private func archBatteryPreview(percent: Int,
                                    isCharging: Bool,
                                    externalConnected: Bool,
                                    warning: BatteryWarning) -> some View {
        let clamped = max(0, min(100, percent))
        let normalHex = MenuBarUsageBarSupport.currentColorHex(for: .normal)
        let rgb = MenuBarUsageBarSupport.rgb(for: normalHex, fallback: MenuBarUsageBarSupport.defaultNormalColor)
        let tint: Color = MenuBarRenderer.nsColor(for: warning).map { Color(nsColor: $0) }
            ?? (clamped < 20 ? .red : (clamped < 40 ? .orange : Color(red: rgb.red, green: rgb.green, blue: rgb.blue)))
        let lit = Int((Double(clamped) / 100.0 * 5.0).rounded())
        return HStack(spacing: 4) {
            HStack(spacing: 0.6) {
                HStack(spacing: 0.9) {
                    ForEach(0..<5, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 0.45)
                            .fill((i < lit || (clamped > 0 && i == 0)) ? tint : Color.white.opacity(0.12))
                            .frame(width: 2.2, height: 5.8)
                    }
                }
                .padding(1.5)
                .overlay(RoundedRectangle(cornerRadius: 1.8).strokeBorder(Color.white.opacity(0.45), lineWidth: 0.85))
                .overlay {
                    if isCharging {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 6.5, weight: .black))
                            .foregroundStyle(.white)
                    } else if externalConnected {
                        Circle().fill(Color.white.opacity(0.9)).frame(width: 2.2, height: 2.2)
                    }
                }
                RoundedRectangle(cornerRadius: 0.6).fill(Color.white.opacity(0.48)).frame(width: 1.5, height: 4.0)
            }
            Text("\(clamped)%")
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint)
                .frame(minWidth: 22, alignment: .trailing)
        }
        .padding(.horizontal, 5)
        .frame(height: 18)
        .background(Color(red: 0.055, green: 0.075, blue: 0.085).opacity(0.84), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .strokeBorder(warning == .none ? Color.white.opacity(0.22) : tint.opacity(0.75), lineWidth: 0.8)
        )
        .fixedSize(horizontal: true, vertical: true)
    }

    private func usageBarBlock(label: String,
                               fraction: Double?,
                               style: MenuBarBlockStyle,
                               pressure: MemoryPressure?) -> some View {
        let size = MenuBarRenderer.usageBarSize(style: style, showsPressure: pressure != nil)
        let barWidth: CGFloat = style == .readable ? 10 : 9
        let barHeight: CGFloat = style == .readable ? 20 : 18
        let innerHeight = barHeight - 4.2
        let clamped = fraction.map(MenuBarUsageBarSupport.clampedFraction)

        return HStack(spacing: 2) {
            VStack(spacing: -1.8) {
                ForEach(Array(label.prefix(3).enumerated()), id: \.offset) { _, character in
                    Text(String(character))
                        .font(.system(size: style == .readable ? 6.5 : 6.1,
                                      weight: .semibold))
                        .frame(height: (size.height - 2) / 3)
                }
            }
            .frame(width: style == .readable ? 6.5 : 6)

            if let pressure {
                Circle()
                    .fill(dotColor(pressure))
                    .frame(width: style == .readable ? 4.8 : 4.4,
                           height: style == .readable ? 4.8 : 4.4)
                    .padding(.trailing, 0.2)
            }

            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                    .stroke(Color.white, lineWidth: 1.15)
                if let clamped, clamped > 0 {
                    RoundedRectangle(cornerRadius: 1.2, style: .continuous)
                        .fill(usageBarColor(for: clamped))
                        .frame(width: barWidth - 4.2,
                               height: max(1, innerHeight * clamped))
                        .padding(.bottom, 2.1)
                } else if clamped == nil {
                    Rectangle()
                        .fill(Color.white.opacity(0.55))
                        .frame(width: barWidth - 4.8, height: 1)
                }
            }
            .frame(width: barWidth, height: barHeight)
        }
        .foregroundStyle(.white)
        .frame(width: size.width, height: size.height)
        .fixedSize(horizontal: true, vertical: true)
    }

    private func usageBarColor(for fraction: Double) -> Color {
        let level = MenuBarUsageBarSupport.currentLevel(for: fraction)
        let hex = MenuBarUsageBarSupport.currentColorHex(for: level)
        let rgb = MenuBarUsageBarSupport.rgb(for: hex,
                                             fallback: MenuBarUsageBarSupport.defaultNormalColor)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    private func metricValueMinWidth(minimumValue: String, style: MenuBarBlockStyle) -> CGFloat {
        switch minimumValue {
        case "100% 999°":
            return style == .readable ? 62 : 56
        case "100%", "999°":
            return style == .readable ? 33 : 30
        case "99W":
            return style == .readable ? 28 : 25
        case "100%+9":
            return style == .readable ? 50 : 46
        default:
            return 0
        }
    }

    private func dotColor(_ pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal: return .green
        case .warning: return .yellow
        case .critical: return .red
        case .unknown: return .gray
        }
    }

    private var glyph: some View {
        Group {
            if let image = BlackHoleGlyph.image(active: true) {
                Image(nsImage: image).renderingMode(.template)
            } else {
                Image(systemName: "circle.fill")
            }
        }
        .foregroundStyle(.white)
    }
}
