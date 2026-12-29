// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// The local model in the AI page's top row: its state, and a menu to open it
/// or stop it and take its memory back.
struct NotchLocalAIMenu: View {
    let state: LocalAI

    var body: some View {
        NotchMenuButton(title: "\(LocalAI.model), \(state.title)", items: [
            NotchMenuItem(title: "\(LocalAI.model), this Mac: \(state.title)", enabled: false),
            .separator,
            NotchMenuItem(title: state == .failed ? "Try Again" : "Open", symbol: "macwindow") {
                LocalAI.send("open", activates: true)
            },
            NotchMenuItem(title: "Stop and Free Memory", symbol: "stop.fill", enabled: state.canStop) {
                LocalAI.send("stop", activates: false)
            },
        ], cornerRadius: 9) {
            NotchBandMenuLabel(title: LocalAI.model, symbol: state.symbol)
        }
        .help("\(LocalAI.model): \(state.title)")
    }
}
