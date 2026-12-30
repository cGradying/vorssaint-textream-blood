// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

struct TeleprompterFeatureStrings {
    let pageTitle: String
    let hubDescription: String
    let startAction: String
    let stopAction: String
    let openEditor: String
    let openSettings: String
    let placeholder: String
    let runningLabel: String
    let emptyScript: String
    let pageFormat: String
    let summary: String
}

extension FeatureStrings {
    static func teleprompter(_ language: AppLanguage) -> TeleprompterFeatureStrings {
        switch language {
        case .nl:
            return .nl
        case .enUS, .ptBR, .tr, .ru, .es, .ca, .sk, .cs, .de, .fr, .it, .ja, .ko, .zhHans, .zhTW, .zhHK, .uk:
            return .enUS
        }
    }
}

extension TeleprompterFeatureStrings {
    static let enUS = TeleprompterFeatureStrings(
        pageTitle: "Teleprompter",
        hubDescription: "Textream-powered teleprompter with speech word tracking",
        startAction: "Start",
        stopAction: "Stop",
        openEditor: "Open Editor",
        openSettings: "Settings",
        placeholder: "Paste or write your script here. Use [brackets] for cues that won’t be tracked.",
        runningLabel: "Teleprompter is running",
        emptyScript: "Add script text before starting.",
        pageFormat: "Page %d of %d",
        summary: "Read scripts near the camera with word tracking, voice-activated or classic scroll."
    )

    static let nl = TeleprompterFeatureStrings(
        pageTitle: "Autocue",
        hubDescription: "Autocue op basis van Textream die je gesproken woorden volgt",
        startAction: "Start",
        stopAction: "Stop",
        openEditor: "Open editor",
        openSettings: "Instellingen",
        placeholder: "Plak of schrijf hier je script. Gebruik [haakjes] voor aanwijzingen die niet worden gevolgd.",
        runningLabel: "Autocue is actief",
        emptyScript: "Voeg eerst scripttekst toe.",
        pageFormat: "Pagina %d van %d",
        summary: "Lees scripts vlak bij de camera, met woordvolging, scrollen op je stem of klassiek scrollen."
    )
}
