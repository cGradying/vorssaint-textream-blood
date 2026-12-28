// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Fatih Kadir Akın (Textream), integrated into Vorssaint

import AppKit
import CoreText
import SwiftUI

enum TeleprompterFontSizePreset: String, CaseIterable, Identifiable {
    case xs, sm, lg, xl

    var id: String { rawValue }

    var label: String {
        switch self {
        case .xs: return "XS"
        case .sm: return "SM"
        case .lg: return "LG"
        case .xl: return "XL"
        }
    }

    var pointSize: CGFloat {
        switch self {
        case .xs: return 14
        case .sm: return 16
        case .lg: return 20
        case .xl: return 24
        }
    }
}

enum TeleprompterFontFamilyPreset: String, CaseIterable, Identifiable {
    case sans, serif, mono, dyslexia

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sans: return "Sans"
        case .serif: return "Serif"
        case .mono: return "Mono"
        case .dyslexia: return "Dyslexia"
        }
    }

    private static let registerOpenDyslexicOnce: Void = {
        guard let url = Bundle.main.url(forResource: "OpenDyslexic3-Regular", withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.main.url(forResource: "OpenDyslexic3-Regular", withExtension: "ttf") else {
            return
        }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }()

    func font(size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let descriptor = base.fontDescriptor
        switch self {
        case .sans:
            return base
        case .serif:
            if let designed = descriptor.withDesign(.serif) {
                return NSFont(descriptor: designed, size: size) ?? base
            }
            return base
        case .mono:
            if let designed = descriptor.withDesign(.monospaced) {
                return NSFont(descriptor: designed, size: size) ?? base
            }
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        case .dyslexia:
            _ = Self.registerOpenDyslexicOnce
            if let dyslexicFont = NSFont(name: "OpenDyslexic3", size: size) {
                return dyslexicFont
            }
            if let designed = descriptor.withDesign(.rounded) {
                return NSFont(descriptor: designed, size: size) ?? base
            }
            return base
        }
    }
}

enum TeleprompterFontColorPreset: String, CaseIterable, Identifiable {
    case white, yellow, green, blue, pink, orange

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .white: return .white
        case .yellow: return Color(red: 1.0, green: 0.84, blue: 0.04)
        case .green: return Color(red: 0.2, green: 0.84, blue: 0.29)
        case .blue: return Color(red: 0.31, green: 0.55, blue: 1.0)
        case .pink: return Color(red: 1.0, green: 0.38, blue: 0.57)
        case .orange: return Color(red: 1.0, green: 0.62, blue: 0.04)
        }
    }

    var label: String {
        switch self {
        case .white: return "White"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .blue: return "Blue"
        case .pink: return "Pink"
        case .orange: return "Orange"
        }
    }
}

enum TeleprompterCueBrightness: String, CaseIterable, Identifiable {
    case dim, low, medium, bright

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dim: return "Dim"
        case .low: return "Low"
        case .medium: return "Medium"
        case .bright: return "Bright"
        }
    }

    var unreadOpacity: Double {
        switch self {
        case .dim: return 0.2
        case .low: return 0.35
        case .medium: return 0.5
        case .bright: return 0.8
        }
    }

    var readOpacity: Double {
        switch self {
        case .dim: return 0.5
        case .low: return 0.6
        case .medium: return 0.7
        case .bright: return 1.0
        }
    }
}

enum TeleprompterOverlayMode: String, CaseIterable, Identifiable {
    case pinned, floating, fullscreen

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pinned: return "Pinned to Notch"
        case .floating: return "Floating Window"
        case .fullscreen: return "Fullscreen"
        }
    }

    var shortLabel: String {
        switch self {
        case .pinned: return "Notch"
        case .floating: return "Floating"
        case .fullscreen: return "Fullscreen"
        }
    }

    var description: String {
        switch self {
        case .pinned: return "Anchored below the notch at the top of your screen."
        case .floating: return "A draggable window you can place anywhere. Always on top."
        case .fullscreen: return "Fullscreen teleprompter on the selected display. Press Esc to stop."
        }
    }

    var icon: String {
        switch self {
        case .pinned: return "rectangle.topthird.inset.filled"
        case .floating: return "macwindow.on.rectangle"
        case .fullscreen: return "rectangle.fill"
        }
    }
}

enum TeleprompterDisplayMode: String, CaseIterable, Identifiable {
    case followMouse, fixedDisplay

    var id: String { rawValue }

    var label: String {
        switch self {
        case .followMouse: return "Follow Mouse"
        case .fixedDisplay: return "Fixed Display"
        }
    }

    var description: String {
        switch self {
        case .followMouse: return "The notch overlay moves to whichever display your mouse cursor is on."
        case .fixedDisplay: return "Keep the notch overlay pinned to a specific display."
        }
    }
}

enum TeleprompterListeningMode: String, CaseIterable, Identifiable {
    case wordTracking, silencePaused, classic

    var id: String { rawValue }

    var label: String {
        switch self {
        case .wordTracking: return "Word Tracking"
        case .silencePaused: return "Voice-Activated"
        case .classic: return "Classic"
        }
    }

    var shortLabel: String {
        switch self {
        case .wordTracking: return "Word"
        case .silencePaused: return "Voice"
        case .classic: return "Classic"
        }
    }

    var description: String {
        switch self {
        case .wordTracking: return "Follows your speech and highlights each word as you read it."
        case .silencePaused: return "Scrolls at a steady pace while you speak and pauses when silent."
        case .classic: return "Auto-scrolls continuously at a fixed speed. No microphone needed."
        }
    }

    var icon: String {
        switch self {
        case .wordTracking: return "text.word.spacing"
        case .silencePaused: return "waveform.badge.mic"
        case .classic: return "play.fill"
        }
    }
}

enum TeleprompterReadingPosition: String, CaseIterable, Identifiable {
    case nearTop, centered

    var id: String { rawValue }

    var label: String {
        switch self {
        case .nearTop: return "Top"
        case .centered: return "Centered"
        }
    }

    var description: String {
        switch self {
        case .nearTop: return "Keep the current line near the top edge, closer to the camera."
        case .centered: return "Keep the current line vertically centered in the view."
        }
    }
}

@Observable
final class TeleprompterSettings {
    static let shared = TeleprompterSettings()

    private enum Key {
        static let notchWidth = "teleprompter.notchWidth"
        static let textAreaHeight = "teleprompter.textAreaHeight"
        static let speechLocale = "teleprompter.speechLocale"
        static let fontSizePreset = "teleprompter.fontSizePreset"
        static let fontFamilyPreset = "teleprompter.fontFamilyPreset"
        static let fontColorPreset = "teleprompter.fontColorPreset"
        static let cueColorPreset = "teleprompter.cueColorPreset"
        static let cueBrightness = "teleprompter.cueBrightness"
        static let overlayMode = "teleprompter.overlayMode"
        static let notchDisplayMode = "teleprompter.notchDisplayMode"
        static let pinnedScreenID = "teleprompter.pinnedScreenID"
        static let floatingGlassEffect = "teleprompter.floatingGlassEffect"
        static let glassOpacity = "teleprompter.glassOpacity"
        static let overlayTransparency = "teleprompter.overlayTransparency"
        static let overlayTransparencyOpacity = "teleprompter.overlayTransparencyOpacity"
        static let followCursorWhenUndocked = "teleprompter.followCursorWhenUndocked"
        static let listeningMode = "teleprompter.listeningMode"
        static let scrollSpeed = "teleprompter.scrollSpeed"
        static let hideFromScreenShare = "teleprompter.hideFromScreenShare"
        static let showElapsedTime = "teleprompter.showElapsedTime"
        static let keepScreenAwake = "teleprompter.keepScreenAwake"
        static let readingPosition = "teleprompter.readingPosition"
        static let showParagraphDividers = "teleprompter.showParagraphDividers"
        static let showLastSpokenWords = "teleprompter.showLastSpokenWords"
        static let selectedMicUID = "teleprompter.selectedMicUID"
        static let autoNextPage = "teleprompter.autoNextPage"
        static let autoNextPageDelay = "teleprompter.autoNextPageDelay"
        static let fullscreenScreenID = "teleprompter.fullscreenScreenID"
    }

    var notchWidth: CGFloat {
        didSet { UserDefaults.standard.set(Double(notchWidth), forKey: Key.notchWidth) }
    }

    var textAreaHeight: CGFloat {
        didSet { UserDefaults.standard.set(Double(textAreaHeight), forKey: Key.textAreaHeight) }
    }

    var speechLocale: String {
        didSet { UserDefaults.standard.set(speechLocale, forKey: Key.speechLocale) }
    }

    var fontSizePreset: TeleprompterFontSizePreset {
        didSet { UserDefaults.standard.set(fontSizePreset.rawValue, forKey: Key.fontSizePreset) }
    }

    var fontFamilyPreset: TeleprompterFontFamilyPreset {
        didSet { UserDefaults.standard.set(fontFamilyPreset.rawValue, forKey: Key.fontFamilyPreset) }
    }

    var fontColorPreset: TeleprompterFontColorPreset {
        didSet { UserDefaults.standard.set(fontColorPreset.rawValue, forKey: Key.fontColorPreset) }
    }

    var cueColorPreset: TeleprompterFontColorPreset {
        didSet { UserDefaults.standard.set(cueColorPreset.rawValue, forKey: Key.cueColorPreset) }
    }

    var cueBrightness: TeleprompterCueBrightness {
        didSet { UserDefaults.standard.set(cueBrightness.rawValue, forKey: Key.cueBrightness) }
    }

    var overlayMode: TeleprompterOverlayMode {
        didSet { UserDefaults.standard.set(overlayMode.rawValue, forKey: Key.overlayMode) }
    }

    var notchDisplayMode: TeleprompterDisplayMode {
        didSet { UserDefaults.standard.set(notchDisplayMode.rawValue, forKey: Key.notchDisplayMode) }
    }

    var pinnedScreenID: UInt32 {
        didSet { UserDefaults.standard.set(Int(pinnedScreenID), forKey: Key.pinnedScreenID) }
    }

    var floatingGlassEffect: Bool {
        didSet { UserDefaults.standard.set(floatingGlassEffect, forKey: Key.floatingGlassEffect) }
    }

    var glassOpacity: Double {
        didSet { UserDefaults.standard.set(glassOpacity, forKey: Key.glassOpacity) }
    }

    var overlayTransparency: Bool {
        didSet { UserDefaults.standard.set(overlayTransparency, forKey: Key.overlayTransparency) }
    }

    var overlayTransparencyOpacity: Double {
        didSet { UserDefaults.standard.set(overlayTransparencyOpacity, forKey: Key.overlayTransparencyOpacity) }
    }

    var followCursorWhenUndocked: Bool {
        didSet { UserDefaults.standard.set(followCursorWhenUndocked, forKey: Key.followCursorWhenUndocked) }
    }

    var listeningMode: TeleprompterListeningMode {
        didSet { UserDefaults.standard.set(listeningMode.rawValue, forKey: Key.listeningMode) }
    }

    var scrollSpeed: Double {
        didSet { UserDefaults.standard.set(scrollSpeed, forKey: Key.scrollSpeed) }
    }

    var hideFromScreenShare: Bool {
        didSet { UserDefaults.standard.set(hideFromScreenShare, forKey: Key.hideFromScreenShare) }
    }

    var showElapsedTime: Bool {
        didSet { UserDefaults.standard.set(showElapsedTime, forKey: Key.showElapsedTime) }
    }

    var keepScreenAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenAwake, forKey: Key.keepScreenAwake)
            TeleprompterService.shared.updateKeepAwakeActivity(enabled: keepScreenAwake)
        }
    }

    var readingPosition: TeleprompterReadingPosition {
        didSet { UserDefaults.standard.set(readingPosition.rawValue, forKey: Key.readingPosition) }
    }

    var showParagraphDividers: Bool {
        didSet { UserDefaults.standard.set(showParagraphDividers, forKey: Key.showParagraphDividers) }
    }

    var showLastSpokenWords: Bool {
        didSet { UserDefaults.standard.set(showLastSpokenWords, forKey: Key.showLastSpokenWords) }
    }

    var selectedMicUID: String {
        didSet { UserDefaults.standard.set(selectedMicUID, forKey: Key.selectedMicUID) }
    }

    var autoNextPage: Bool {
        didSet { UserDefaults.standard.set(autoNextPage, forKey: Key.autoNextPage) }
    }

    var autoNextPageDelay: Int {
        didSet { UserDefaults.standard.set(autoNextPageDelay, forKey: Key.autoNextPageDelay) }
    }

    var fullscreenScreenID: UInt32 {
        didSet { UserDefaults.standard.set(Int(fullscreenScreenID), forKey: Key.fullscreenScreenID) }
    }

    var font: NSFont {
        fontFamilyPreset.font(size: fontSizePreset.pointSize)
    }

    static let defaultWidth: CGFloat = 340
    static let defaultHeight: CGFloat = 150
    static let defaultLocale: String = SpeechLocaleSupport.closestSupportedLocale(to: Locale.current.identifier)?.identifier
        ?? Locale.current.identifier

    static let minWidth: CGFloat = 310
    static let maxWidth: CGFloat = 500
    static let minHeight: CGFloat = 100
    static let maxHeight: CGFloat = 400

    init() {
        let defaults = UserDefaults.standard
        let savedWidth = defaults.double(forKey: Key.notchWidth)
        let savedHeight = defaults.double(forKey: Key.textAreaHeight)
        self.notchWidth = savedWidth > 0 ? CGFloat(savedWidth) : Self.defaultWidth
        self.textAreaHeight = savedHeight > 0 ? CGFloat(savedHeight) : Self.defaultHeight
        let preferredSpeechLocale = defaults.string(forKey: Key.speechLocale) ?? Self.defaultLocale
        self.speechLocale = SpeechLocaleSupport.closestSupportedLocale(to: preferredSpeechLocale)?.identifier
            ?? Self.defaultLocale
        self.fontSizePreset = TeleprompterFontSizePreset(rawValue: defaults.string(forKey: Key.fontSizePreset) ?? "") ?? .lg
        self.fontFamilyPreset = TeleprompterFontFamilyPreset(rawValue: defaults.string(forKey: Key.fontFamilyPreset) ?? "") ?? .sans
        self.fontColorPreset = TeleprompterFontColorPreset(rawValue: defaults.string(forKey: Key.fontColorPreset) ?? "") ?? .white
        self.cueColorPreset = TeleprompterFontColorPreset(rawValue: defaults.string(forKey: Key.cueColorPreset) ?? "") ?? .white
        self.cueBrightness = TeleprompterCueBrightness(rawValue: defaults.string(forKey: Key.cueBrightness) ?? "") ?? .dim
        self.overlayMode = TeleprompterOverlayMode(rawValue: defaults.string(forKey: Key.overlayMode) ?? "") ?? .pinned
        self.notchDisplayMode = TeleprompterDisplayMode(rawValue: defaults.string(forKey: Key.notchDisplayMode) ?? "") ?? .followMouse
        self.pinnedScreenID = UInt32(max(0, defaults.integer(forKey: Key.pinnedScreenID)))
        self.floatingGlassEffect = defaults.object(forKey: Key.floatingGlassEffect) as? Bool ?? false
        let savedOpacity = defaults.double(forKey: Key.glassOpacity)
        self.glassOpacity = savedOpacity > 0 ? savedOpacity : 0.15
        self.overlayTransparency = defaults.object(forKey: Key.overlayTransparency) as? Bool ?? false
        let savedTransparencyOpacity = defaults.double(forKey: Key.overlayTransparencyOpacity)
        self.overlayTransparencyOpacity = savedTransparencyOpacity > 0 ? savedTransparencyOpacity : 0.85
        self.followCursorWhenUndocked = defaults.object(forKey: Key.followCursorWhenUndocked) as? Bool ?? false
        self.listeningMode = TeleprompterListeningMode(rawValue: defaults.string(forKey: Key.listeningMode) ?? "") ?? .wordTracking
        let savedSpeed = defaults.double(forKey: Key.scrollSpeed)
        self.scrollSpeed = savedSpeed > 0 ? savedSpeed : 3
        self.hideFromScreenShare = defaults.object(forKey: Key.hideFromScreenShare) as? Bool ?? true
        self.showElapsedTime = defaults.object(forKey: Key.showElapsedTime) as? Bool ?? true
        self.keepScreenAwake = defaults.object(forKey: Key.keepScreenAwake) as? Bool ?? false
        self.readingPosition = TeleprompterReadingPosition(rawValue: defaults.string(forKey: Key.readingPosition) ?? "") ?? .centered
        self.showParagraphDividers = defaults.object(forKey: Key.showParagraphDividers) as? Bool ?? false
        self.showLastSpokenWords = defaults.object(forKey: Key.showLastSpokenWords) as? Bool ?? true
        self.selectedMicUID = defaults.string(forKey: Key.selectedMicUID) ?? ""
        self.autoNextPage = defaults.object(forKey: Key.autoNextPage) as? Bool ?? false
        let savedDelay = defaults.integer(forKey: Key.autoNextPageDelay)
        self.autoNextPageDelay = ([0, 1, 3, 5].contains(savedDelay) && defaults.object(forKey: Key.autoNextPageDelay) != nil)
            ? savedDelay
            : 3
        self.fullscreenScreenID = UInt32(max(0, defaults.integer(forKey: Key.fullscreenScreenID)))
    }
}
