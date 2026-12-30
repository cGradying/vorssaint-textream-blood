// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint (integrating Textream core, MIT)

import AppKit
import SwiftUI

struct TeleprompterSettingsWindowView: View {
    var body: some View {
        ScrollView {
            TeleprompterSettingsControls()
                .padding(20)
        }
        .frame(width: 460, height: 580)
    }
}

struct TeleprompterSettingsControls: View {
    @ObservedObject private var prompter = TeleprompterService.shared
    @State private var settings = TeleprompterSettings.shared
    @State private var mics: [AudioInputDevice] = []
    @State private var screens: [NSScreen] = NSScreen.screens

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                Button {
                    prompter.openEditorWindow()
                } label: {
                    Label("Open Script Editor", systemImage: "doc.text")
                }
                Button {
                    prompter.toggle()
                } label: {
                    Label(prompter.isRunning ? "Stop" : "Start Prompter",
                          systemImage: prompter.isRunning ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(prompter.isRunning ? .red : .accentColor)
            }

            Divider()

            section("Overlay & Placement") {
                Picker("Overlay mode", selection: $settings.overlayMode) {
                    ForEach(TeleprompterOverlayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Text(settings.overlayMode.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settings.overlayMode == .pinned {
                    Picker("Display placement", selection: $settings.notchDisplayMode) {
                        ForEach(TeleprompterDisplayMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    if settings.notchDisplayMode == .fixedDisplay {
                        screenPicker(selection: $settings.pinnedScreenID, title: "Pinned display")
                    }
                    Toggle("Translucent overlay", isOn: $settings.overlayTransparency)
                    if settings.overlayTransparency {
                        sliderRow("Opacity", value: $settings.overlayTransparencyOpacity, range: 0.35...1.0,
                                  label: "\(Int(settings.overlayTransparencyOpacity * 100))%")
                    }
                } else if settings.overlayMode == .floating {
                    Toggle("Follow cursor", isOn: $settings.followCursorWhenUndocked)
                    Toggle("Frosted glass background", isOn: $settings.floatingGlassEffect)
                    if settings.floatingGlassEffect {
                        sliderRow("Tint opacity", value: $settings.glassOpacity, range: 0.05...0.85,
                                  label: "\(Int(settings.glassOpacity * 100))%")
                    }
                } else if settings.overlayMode == .fullscreen {
                    screenPicker(selection: $settings.fullscreenScreenID, title: "Fullscreen display")
                }

                sliderRow("Width", value: Binding(
                    get: { Double(settings.notchWidth) },
                    set: { settings.notchWidth = CGFloat($0) }
                ), range: Double(TeleprompterSettings.minWidth)...Double(TeleprompterSettings.maxWidth),
                          label: "\(Int(settings.notchWidth)) pt")

                sliderRow("Height", value: Binding(
                    get: { Double(settings.textAreaHeight) },
                    set: { settings.textAreaHeight = CGFloat($0) }
                ), range: Double(TeleprompterSettings.minHeight)...Double(TeleprompterSettings.maxHeight),
                          label: "\(Int(settings.textAreaHeight)) pt")

                Toggle("Hide from screen share & recordings", isOn: $settings.hideFromScreenShare)
                Toggle("Keep screen awake while running", isOn: $settings.keepScreenAwake)
            }

            Divider()

            section("Guidance & Speech") {
                Picker("Listening mode", selection: $settings.listeningMode) {
                    ForEach(TeleprompterListeningMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Text(settings.listeningMode.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settings.listeningMode == .wordTracking {
                    Picker("Speech language", selection: $settings.speechLocale) {
                        ForEach(SpeechLocaleSupport.supportedLocales, id: \.identifier) { locale in
                            Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
                                .tag(locale.identifier)
                        }
                    }
                    Toggle("Show last spoken words", isOn: $settings.showLastSpokenWords)
                }

                if settings.listeningMode != .wordTracking {
                    sliderRow("Scroll speed", value: $settings.scrollSpeed, range: 0.5...8.0,
                              label: String(format: "%.1f wps", locale: MetricFormat.locale, settings.scrollSpeed))
                }

                if settings.listeningMode != .classic {
                    Picker("Microphone", selection: $settings.selectedMicUID) {
                        Text("System Default").tag("")
                        ForEach(mics) { mic in
                            Text(mic.name).tag(mic.uid)
                        }
                    }
                }
            }

            Divider()

            section("Text & Appearance") {
                Picker("Font size", selection: $settings.fontSizePreset) {
                    ForEach(TeleprompterFontSizePreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                Picker("Font family", selection: $settings.fontFamilyPreset) {
                    ForEach(TeleprompterFontFamilyPreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                Picker("Highlight color", selection: $settings.fontColorPreset) {
                    ForEach(TeleprompterFontColorPreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                Picker("Cue color", selection: $settings.cueColorPreset) {
                    ForEach(TeleprompterFontColorPreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                Picker("Cue brightness", selection: $settings.cueBrightness) {
                    ForEach(TeleprompterCueBrightness.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                Picker("Reading position", selection: $settings.readingPosition) {
                    ForEach(TeleprompterReadingPosition.allCases) { pos in
                        Text(pos.label).tag(pos)
                    }
                }
                Toggle("Show paragraph dividers", isOn: $settings.showParagraphDividers)
                Toggle("Show elapsed time", isOn: $settings.showElapsedTime)
                Toggle("Auto-advance to next page", isOn: $settings.autoNextPage)
                if settings.autoNextPage {
                    Picker("Next page delay", selection: $settings.autoNextPageDelay) {
                        ForEach([0, 1, 3, 5], id: \.self) { sec in
                            Text(sec == 0 ? "Immediate" : "\(sec)s").tag(sec)
                        }
                    }
                }
            }
        }
        .onAppear {
            mics = AudioInputDevice.allInputDevices()
            screens = NSScreen.screens
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content()
        }
    }

    private func screenPicker(selection: Binding<UInt32>, title: String) -> some View {
        Picker(title, selection: selection) {
            Text("Automatic").tag(UInt32(0))
            ForEach(screens, id: \.teleprompterDisplayID) { screen in
                Text(screen.localizedName).tag(screen.teleprompterDisplayID)
            }
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, label: String) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range)
            Text(label)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
    }
}
