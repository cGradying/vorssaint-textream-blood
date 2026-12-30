// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint (integrating Textream core, MIT)

import AppKit
import SwiftUI

struct TeleprompterEditorView: View {
    @ObservedObject var service: TeleprompterService
    @State private var settings = TeleprompterSettings.shared
    @State private var languageSuggestion: SpeechLanguageSuggestion?
    @State private var dismissedSuggestionLocale: String?

    private var currentWordCount: Int {
        service.currentPageText.split(whereSeparator: { $0.isWhitespace }).count
    }

    private var estimatedMinutesText: String {
        guard currentWordCount > 0 else { return "" }
        let seconds = max(1, Int((Double(currentWordCount) / 140.0 * 60.0).rounded()))
        if seconds < 60 {
            return "~\(seconds)s read"
        }
        let mins = seconds / 60
        let rem = seconds % 60
        return rem > 0 ? "~\(mins)m \(rem)s read" : "~\(mins)m read"
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if service.pages.count > 1 {
                pageTabBar
                Divider()
            }
            if let suggestion = languageSuggestion,
               suggestion.localeIdentifier != dismissedSuggestionLocale,
               settings.listeningMode == .wordTracking {
                languageBanner(suggestion)
                Divider()
            }
            editorArea
            Divider()
            footer
        }
        .frame(minWidth: 480, minHeight: 360)
        .onChange(of: service.currentPageText) { _, _ in
            refreshLanguageSuggestion()
        }
        .onChange(of: settings.speechLocale) { _, _ in
            refreshLanguageSuggestion()
        }
        .onAppear {
            refreshLanguageSuggestion()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("Mode", selection: $settings.overlayMode) {
                ForEach(TeleprompterOverlayMode.allCases) { mode in
                    Label(mode.shortLabel, systemImage: mode.icon).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 260)

            Picker("Guidance", selection: $settings.listeningMode) {
                ForEach(TeleprompterListeningMode.allCases) { mode in
                    Label(mode.shortLabel, systemImage: mode.icon).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)

            Spacer()

            Button {
                service.addPage()
            } label: {
                Image(systemName: "plus.rectangle.on.rectangle")
            }
            .help("Add page")

            Button {
                service.openScriptFile()
            } label: {
                Image(systemName: "folder")
            }
            .help("Open .txt, .md, or .textream script")

            Button {
                service.saveScriptFile()
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .help("Save script")

            Button {
                service.openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Teleprompter settings")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var pageTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(service.pages.indices, id: \.self) { index in
                    let isSelected = index == service.currentPageIndex
                    let isRead = service.readPages.contains(index)
                    HStack(spacing: 4) {
                        Button {
                            service.currentPageIndex = index
                        } label: {
                            HStack(spacing: 4) {
                                if isRead {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.green)
                                }
                                Text("Page \(index + 1)")
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                            }
                            .padding(.leading, 8)
                            .padding(.trailing, service.pages.count > 1 ? 2 : 8)
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)

                        if service.pages.count > 1 {
                            Button {
                                service.removePage(at: index)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, 7)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05),
                                in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    private func languageBanner(_ suggestion: SpeechLanguageSuggestion) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "globe")
                .foregroundStyle(.secondary)
            Text("Detected \(suggestion.localeName) script.")
                .font(.system(size: 12))
            Spacer()
            Button("Switch Speech Language") {
                settings.speechLocale = suggestion.localeIdentifier
                languageSuggestion = nil
            }
            .controlSize(.small)
            Button {
                dismissedSuggestionLocale = suggestion.localeIdentifier
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.08))
    }

    private var editorArea: some View {
        ZStack(alignment: .topLeading) {
            TeleprompterHighlightingEditor(
                text: service.currentPageBinding,
                font: .systemFont(ofSize: 16, weight: .regular),
                textColor: .labelColor,
                cueColor: .secondaryLabelColor,
                textContainerInset: NSSize(width: 14, height: 14),
                showsVerticalScroller: true
            )

            if service.currentPageText.isEmpty {
                Text("Paste or write your script here.\nUse [brackets] for stage cues or notes that shouldn't be tracked.")
                    .font(.system(size: 16))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 19)
                    .padding(.vertical, 14)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(currentWordCount == 0 ? "0 words" : "\(currentWordCount) words" + (estimatedMinutesText.isEmpty ? "" : " · \(estimatedMinutesText)"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            if settings.listeningMode != .wordTracking {
                Text("· \(String(format: "%.1f", locale: MetricFormat.locale, settings.scrollSpeed)) wps")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                Text("· \(Locale.current.localizedString(forIdentifier: settings.speechLocale) ?? settings.speechLocale)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                service.toggle()
            } label: {
                Label(service.isRunning ? "Stop" : "Start Prompter",
                      systemImage: service.isRunning ? "stop.fill" : "play.fill")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .tint(service.isRunning ? .red : .accentColor)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func refreshLanguageSuggestion() {
        let text = service.currentPageText
        let currentLocale = settings.speechLocale
        guard text.count >= 24 else {
            languageSuggestion = nil
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let suggestion = SpeechLanguageDetector.suggestion(for: text, currentLocaleIdentifier: currentLocale)
            DispatchQueue.main.async {
                guard service.currentPageText == text, settings.speechLocale == currentLocale else { return }
                languageSuggestion = suggestion
            }
        }
    }
}
