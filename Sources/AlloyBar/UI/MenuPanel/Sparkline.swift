// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI
import VorssaintBloodCore

/// A small history graph: a filled area under a smooth polyline. Hand-drawn with
/// `Path` so the app needs no charting framework (and stays clear of the SwiftUI
/// macro plugins the Command Line Tools cannot load).
///
/// `maxValue` fixes the vertical scale (CPU/memory use 1.0 for an absolute 0–100%
/// reading); when nil the graph auto-scales to its own peak (network, power).
struct Sparkline: View {
    var values: [Double]
    var color: Color
    var maxValue: Double? = nil
    var fillOpacity: Double = 0.16
    var lineWidth: CGFloat = 1.5
    var showsZeroBaseline = false

    var body: some View {
        GeometryReader { geometry in
            let baselineY = max(0.5, geometry.size.height - 0.5)
            let maxPoints = max(4, min(values.count, Int(ceil(geometry.size.width * 2))))
            if values.count >= 2 {
                let coords = buildPoints(width: Double(geometry.size.width),
                                         topY: 0.5,
                                         baselineY: Double(baselineY),
                                         maxPoints: maxPoints)
                if coords.count >= 2 {
                    ZStack {
                        Path { path in
                            path.move(to: CGPoint(x: coords.xs[0], y: baselineY))
                            for i in 0..<coords.count {
                                path.addLine(to: CGPoint(x: coords.xs[i], y: coords.ys[i]))
                            }
                            path.addLine(to: CGPoint(x: coords.xs[coords.count - 1], y: baselineY))
                            path.closeSubpath()
                        }
                        .fill(
                            LinearGradient(colors: [color.opacity(fillOpacity), color.opacity(0)],
                                           startPoint: .top, endPoint: .bottom)
                        )
                        if showsZeroBaseline {
                            Path { path in
                                path.move(to: CGPoint(x: 0, y: baselineY))
                                path.addLine(to: CGPoint(x: geometry.size.width, y: baselineY))
                            }
                            .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
                        }
                        Path { path in
                            path.move(to: CGPoint(x: coords.xs[0], y: coords.ys[0]))
                            for i in 1..<coords.count {
                                path.addLine(to: CGPoint(x: coords.xs[i], y: coords.ys[i]))
                            }
                        }
                        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    }
                }
            }
        }
    }

    /// Computes peak, normalizes, and min-max decimates in one Blood kernel pass.
    private func buildPoints(width: Double, topY: Double, baselineY: Double, maxPoints: Int) -> (xs: [Double], ys: [Double], count: Int) {
        let cap = max(2, maxPoints)
        var xs = [Double](repeating: 0, count: cap)
        var ys = [Double](repeating: 0, count: cap)
        let produced: UInt64 = values.withUnsafeBufferPointer { vBuf in
            xs.withUnsafeMutableBufferPointer { xBuf in
                ys.withUnsafeMutableBufferPointer { yBuf in
                    guard let vp = vBuf.baseAddress, let xp = xBuf.baseAddress, let yp = yBuf.baseAddress else { return 0 }
                    return vcore_chart_build_points(
                        vp, vBuf.count,
                        maxValue ?? 0, maxValue != nil ? 1 : 0,
                        width, topY, baselineY,
                        UInt64(cap),
                        xp, xBuf.count,
                        yp, yBuf.count
                    )
                }
            }
        }
        return (xs, ys, Int(produced))
    }
}

extension View {
    /// Marks the top of a graph with a dashed rule and names its value on that
    /// rule, so the number reads as the scale and not as a sample.
    func graphCeilingLabel(_ text: String) -> some View {
        modifier(GraphCeilingLabel(text: text))
    }
}

private struct GraphCeilingLabel: ViewModifier {
    @AppStorage(DefaultsKey.monitorGraphScale) private var visible = true
    let text: String

    func body(content: Content) -> some View {
        if visible {
            content
                .overlay {
                    GeometryReader { geometry in
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 0.5))
                            path.addLine(to: CGPoint(x: geometry.size.width, y: 0.5))
                        }
                        .stroke(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                    .allowsHitTesting(false)
                }
                // Over the oldest samples, so the newest stay clear.
                .overlay(alignment: .topLeading) {
                    Text(text)
                        .font(.system(size: 9))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 3)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 3))
                        .alignmentGuide(.top) { $0[VerticalAlignment.center] }
                        .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}
