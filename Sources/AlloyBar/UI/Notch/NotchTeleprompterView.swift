// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Compact Teleprompter control surface inside Vorssaint's Dynamic Island.
/// Lets the user draft or paste a quick script, pick overlay & guidance modes,
/// jump to the full multi-page editor, or start/stop the live prompter overlay.
struct NotchTeleprompterView: View {
    @ObservedObject var service: NotchService
    @ObservedObject private var prompter = TeleprompterService.shared
    @ObservedObject private var l10n = L10n.shared
    @State private var settings = TeleprompterSettings.shared
    private var text: TeleprompterFeatureStrings { FeatureStrings.teleprompter(l10n.language) }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(TeleprompterOverlayMode.allCases) { mode in
                    chip(title: mode.shortLabel, icon: mode.icon, active: settings.overlayMode == mode) {
                        settings.overlayMode = mode
                    }
                }
                Spacer(minLength: 4)
                ForEach(TeleprompterListeningMode.allCases) { mode in
                    chip(title: mode.shortLabel, icon: mode.icon, active: settings.listeningMode == mode) {
                        settings.listeningMode = mode
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                TeleprompterHighlightingEditor(
                    text: prompter.currentPageBinding,
                    font: .systemFont(ofSize: 12.5, weight: .regular),
                    textColor: .white.withAlphaComponent(0.92),
                    cueColor: .white.withAlphaComponent(0.45),
                    insertionPointColor: .white,
                    textContainerInset: NSSize(width: 8, height: 6),
                    showsVerticalScroller: false
                )

                if prompter.currentPageText.isEmpty {
                    Text(text.placeholder)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(NotchControlSurface(cornerRadius: 12, interactive: false))

            HStack(spacing: 8) {
                if prompter.pages.count > 1 {
                    HStack(spacing: 4) {
                        Button {
                            if prompter.currentPageIndex > 0 { prompter.currentPageIndex -= 1 }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .disabled(prompter.currentPageIndex == 0)

                        Text(String(format: text.pageFormat, prompter.currentPageIndex + 1, prompter.pages.count))
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.7))

                        Button {
                            if prompter.currentPageIndex + 1 < prompter.pages.count { prompter.currentPageIndex += 1 }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .disabled(prompter.currentPageIndex + 1 >= prompter.pages.count)
                    }
                    .foregroundStyle(.white.opacity(0.7))
                } else {
                    let words = prompter.currentPageText.split(whereSeparator: { $0.isWhitespace }).count
                    Text(words == 0 ? text.emptyScript : "\(words) words")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                }

                Spacer()

                NotchPillButton(title: text.openEditor, prominent: false) {
                    service.collapse()
                    prompter.openEditorWindow()
                }

                Button {
                    prompter.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: prompter.isRunning ? "stop.fill" : "play.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text(prompter.isRunning ? text.stopAction : text.startAction)
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(prompter.isRunning ? Color.red.opacity(0.85) : Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .notchBand(leading: {
            Text(text.pageTitle)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
        }, trailing: {
            HStack(spacing: 4) {
                NotchIconButton(symbol: "slider.horizontal.3", title: text.openSettings) {
                    service.collapse()
                    prompter.openSettingsWindow()
                }
                NotchIconButton(symbol: "arrow.up.left.and.arrow.down.right", title: text.openEditor) {
                    service.collapse()
                    prompter.openEditorWindow()
                }
            }
        })
    }

    private func chip(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(active ? .white : .white.opacity(0.55))
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(.white.opacity(active ? 0.16 : 0.05), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
