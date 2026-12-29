// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 cGradying (AlloyBar personal fork; originally Vorssaint)

import Darwin
import SwiftUI
import VorssaintBloodCore

/// Arch / btop-inspired segmented per-core CPU matrix tailored to Apple Silicon
/// (e.g., Apple M5 4 Super + 6 Efficiency cores). Reads chip identity once via
/// `sysctlbyname` and aggregates cluster statistics in one Blood kernel pass.
struct CPUCoreMatrix: View {
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var width: CGFloat = 280
    @State private var peakCells: [Int] = []
    let usage: [Double?]
    private let pixelRows = 8

    private static let chipSpecBadge: String = {
        func sysctlString(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
            var buf = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
            return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let brand = sysctlString("machdep.cpu.brand_string")?
            .replacingOccurrences(of: "Apple ", with: "") ?? "CPU"
        let groups = CPUCoreTopology.groups
        let topo = groups.map { "\($0.indices.count)\($0.name.prefix(1).uppercased())" }.joined(separator: "+")
        let gb = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
        return topo.isEmpty ? "\(brand) · \(gb)GB" : "\(brand) · \(topo) · \(gb)GB"
    }()

    var body: some View {
        let strings = FeatureStrings.cpuCores(l10n.language)
        let groups = CPUCoreTopology.groups(for: usage.count)
        let layout: [[CPUCoreSegment]] = CPUCoreLayout.rows(groups: groups, width: max(70, width - 18))
        let summary = computeClusterSummary(groups: groups)
        let rowCount = CGFloat(layout.count)
        let height: CGFloat = 24 + rowCount * 92 + max(0, rowCount - 1) * 10 + 18
        GeometryReader { proxy in
            grid(layout, summary: summary, strings: strings)
                .onAppear {
                    width = proxy.size.width
                    updatePeakCells()
                }
                .onChange(of: proxy.size.width) { _, value in width = value }
                .onChange(of: usage) { _, _ in updatePeakCells() }
        }
        .frame(height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(strings.title)
        .accessibilityHint(strings.hint)
    }

    private struct ClusterSummary {
        var superAvg: Double?
        var effAvg: Double?
        var peak: Double?
        var active: Int = 0
        var total: Int = 0
    }

    private func computeClusterSummary(groups: [CPUCoreGroup]) -> ClusterSummary {
        guard !usage.isEmpty else { return ClusterSummary() }
        var flat = [Double](repeating: -1, count: usage.count)
        var ids = [UInt8](repeating: 1, count: usage.count)
        for group in groups {
            let lower = group.name.lowercased()
            let cid: UInt8 = (lower == "super" || lower == "performance") ? 0 : 1
            for idx in group.indices where idx < usage.count {
                ids[idx] = cid
            }
        }
        for i in 0..<usage.count {
            if let v = usage[i] { flat[i] = v }
        }
        var out = [Double](repeating: -1, count: 5)
        let ok = flat.withUnsafeBufferPointer { fb in
            ids.withUnsafeBufferPointer { ib in
                out.withUnsafeMutableBufferPointer { ob in
                    guard let fp = fb.baseAddress, let ip = ib.baseAddress, let op = ob.baseAddress else { return UInt8(0) }
                    return vcore_metric_cpu_core_summary(fp, fb.count, ip, ib.count, op, ob.count)
                }
            }
        }
        guard ok == 1 else { return ClusterSummary(total: usage.count) }
        return ClusterSummary(
            superAvg: out[0] >= 0 ? out[0] : nil,
            effAvg: out[1] >= 0 ? out[1] : nil,
            peak: out[2] >= 0 ? out[2] : nil,
            active: Int(out[3].rounded()),
            total: usage.count
        )
    }

    private func grid(_ layout: [[CPUCoreSegment]], summary: ClusterSummary, strings: CPUCoreFeatureStrings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(Self.chipSpecBadge)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.9))
                Spacer(minLength: 4)
                if let s = summary.superAvg {
                    statChip("S", value: "\(Int((s * 100).rounded()))%", fraction: s)
                }
                if let e = summary.effAvg {
                    statChip("E", value: "\(Int((e * 100).rounded()))%", fraction: e)
                }
                if let p = summary.peak {
                    statChip("PK", value: "\(Int((p * 100).rounded()))%", fraction: p)
                }
            }
            .padding(.bottom, 2)

            ForEach(layout.indices, id: \.self) { row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(layout[row].indices, id: \.self) { index in
                        coreGroup(layout[row][index], strings: strings)
                    }
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.14), lineWidth: 0.75)
        )
    }

    private func statChip(_ tag: String, value: String, fraction: Double) -> some View {
        let color = loadColor(for: fraction)
        return HStack(spacing: 2) {
            Text(tag)
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1.5)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    private func coreGroup(_ segment: CPUCoreSegment, strings: CPUCoreFeatureStrings) -> some View {
        let name = switch segment.group.name.lowercased() {
        case "super": strings.superCores
        case "performance": strings.performanceCores
        case "efficiency": strings.efficiencyCores
        default: segment.group.name
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                ForEach(segment.group.indices, id: \.self) { index in
                    coreBar(index, width: segment.barWidth, strings: strings)
                }
            }
            Text("\(name.uppercased()) ×\(segment.group.indices.count)")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(height: 12, alignment: .leading)
        }
        .frame(width: segment.width, alignment: .leading)
    }

    private func quantizedCells() -> [UInt8] {
        guard !usage.isEmpty else { return [] }
        let flat = usage.map { $0 ?? -1.0 }
        var out = [UInt8](repeating: 255, count: usage.count)
        let _ = flat.withUnsafeBufferPointer { fb in
            out.withUnsafeMutableBufferPointer { ob in
                guard let fp = fb.baseAddress, let op = ob.baseAddress else { return UInt64(0) }
                return vcore_metric_arch_cpu_cells(fp, fb.count, UInt64(pixelRows), op, ob.count)
            }
        }
        return out
    }

    private func updatePeakCells() {
        let cells = quantizedCells()
        if peakCells.count != cells.count {
            peakCells = cells.map { $0 == 255 ? 0 : Int($0) }
            return
        }
        for i in 0..<cells.count {
            let cur = cells[i] == 255 ? 0 : Int(cells[i])
            if cur >= peakCells[i] {
                peakCells[i] = cur
            } else if peakCells[i] > 0 {
                peakCells[i] -= 1
            }
        }
    }

    private func coreBar(_ index: Int, width: Double, strings: CPUCoreFeatureStrings) -> some View {
        let value: Double? = usage[index]
        let cellByte: UInt8 = value.map { v in
            var out: UInt8 = 0
            let src = [v]
            _ = src.withUnsafeBufferPointer { sb in
                withUnsafeMutablePointer(to: &out) { op in
                    vcore_metric_arch_cpu_cells(sb.baseAddress, 1, UInt64(pixelRows), op, 1)
                }
            }
            return out
        } ?? 255
        let litCount = cellByte == 255 ? 0 : Int(cellByte)
        let peakRow = (index < peakCells.count && peakCells[index] > litCount) ? peakCells[index] - 1 : -1
        let color = value.map(loadColor(for:)) ?? .secondary
        let cellSide = max(4.0, min(6.2, width - 4.0))
        return VStack(spacing: 3) {
            VStack(spacing: 2.0) {
                ForEach((0..<pixelRows).reversed(), id: \.self) { row in
                    let isLit = value != nil && row < litCount
                    let isPeak = value != nil && row == peakRow
                    RoundedRectangle(cornerRadius: 0.9, style: .continuous)
                        .fill(isLit ? color.opacity(0.68 + 0.32 * Double(row + 1) / Double(pixelRows))
                                    : (isPeak ? color.opacity(0.42) : Color.primary.opacity(0.08)))
                        .frame(width: cellSide, height: cellSide)
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 3)
            .frame(width: width)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.5 : 0.14),
                                  style: StrokeStyle(lineWidth: 0.65, dash: value == nil ? [2, 2] : []))
            )
            .animation(reduceMotion ? nil : .interpolatingSpring(stiffness: 280, damping: 24), value: litCount)

            Text(value.map { "\(Int(($0 * 100).rounded()))" } ?? "–")
                .font(.system(size: 8.2, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(value == nil ? .secondary : color.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: strings.coreFormat, index + 1))
        .accessibilityValue(value.map(MetricFormat.percent) ?? "–")
    }

    /// Reuses the user's configured load ramp (#00FF00 -> #F1E5FA -> #8C6BF3 on this Mac).
    private func loadColor(for fraction: Double) -> Color {
        let hex = MenuBarUsageBarSupport.currentColorHex(for: MenuBarUsageBarSupport.currentLevel(for: fraction))
        let rgb = MenuBarUsageBarSupport.rgb(for: hex, fallback: MenuBarUsageBarSupport.defaultNormalColor)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
