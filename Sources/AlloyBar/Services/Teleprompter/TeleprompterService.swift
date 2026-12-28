// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint (integrating Textream core, MIT)

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

private struct TeleprompterStoredDocument: Codable {
    var pages: [String]
    var currentPageIndex: Int
}

final class TeleprompterService: ObservableObject {
    static let shared = TeleprompterService()

    let overlayController = TeleprompterOverlayController()

    @Published var pages: [String] = [""] {
        didSet { scheduleSave() }
    }
    @Published var currentPageIndex: Int = 0 {
        didSet { scheduleSave() }
    }
    @Published var readPages: Set<Int> = []
    @Published private(set) var isRunning = false
    @Published private(set) var currentFileURL: URL?
    @Published private(set) var editorWindowOpen = false

    private var editorWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var saveWorkItem: DispatchWorkItem?
    private var isLoading = false

    private static var storeURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("com.cgradying.alloybar", isDirectory: true)
        return dir.appendingPathComponent("teleprompter.json")
    }

    private static var legacyStoreURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("Vorssaint", isDirectory: true)
            .appendingPathComponent("teleprompter.json")
    }

    private init() {
        load()
    }

    var currentPageText: String {
        guard pages.indices.contains(currentPageIndex) else { return "" }
        return pages[currentPageIndex]
    }

    var currentPageBinding: Binding<String> {
        Binding(
            get: { [weak self] in
                guard let self, self.pages.indices.contains(self.currentPageIndex) else { return "" }
                return self.pages[self.currentPageIndex]
            },
            set: { [weak self] newValue in
                guard let self, self.pages.indices.contains(self.currentPageIndex) else { return }
                self.pages[self.currentPageIndex] = newValue
            }
        )
    }

    var hasNextPage: Bool {
        guard currentPageIndex + 1 < pages.count else { return false }
        for i in (currentPageIndex + 1)..<pages.count {
            if !pages[i].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
        }
        return false
    }

    var hasAnyContent: Bool {
        pages.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func syncWithPreferences() {
        if !AppFeature.teleprompter.isAvailable {
            shutdown()
        }
    }

    func shutdown() {
        saveNow()
        if isRunning || overlayController.isShowing {
            overlayController.stopImmediately()
            isRunning = false
        }
        editorWindow?.orderOut(nil)
        editorWindow = nil
        editorWindowOpen = false
        settingsWindow?.orderOut(nil)
        settingsWindow = nil
    }

    func start() {
        guard AppFeature.teleprompter.isAvailable else { return }
        let trimmed = currentPageText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if let firstNonEmpty = pages.firstIndex(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                currentPageIndex = firstNonEmpty
                start()
            } else {
                openEditorWindow()
            }
            return
        }

        readPages.removeAll()
        if AppFeature.notch.isAvailable {
            NotchService.shared.collapse()
        }

        isRunning = true
        overlayController.show(text: trimmed, hasNextPage: hasNextPage) { [weak self] in
            DispatchQueue.main.async {
                self?.isRunning = false
            }
        }
        updatePageInfo()
    }

    func stop() {
        overlayController.dismiss()
    }

    func toggle() {
        if isRunning || overlayController.isShowing {
            stop()
        } else {
            start()
        }
    }

    func advanceToNextPage() {
        guard isRunning || overlayController.isShowing else { return }
        for i in (currentPageIndex + 1)..<pages.count {
            let trimmed = pages[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                readPages.insert(currentPageIndex)
                currentPageIndex = i
                overlayController.updateContent(text: trimmed, hasNextPage: hasNextPage)
                updatePageInfo()
                return
            }
        }
        stop()
    }

    func jumpToPage(index: Int) {
        guard pages.indices.contains(index) else { return }
        let trimmed = pages[index].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        currentPageIndex = index
        if isRunning || overlayController.isShowing {
            overlayController.updateContent(text: trimmed, hasNextPage: hasNextPage)
            updatePageInfo()
        }
    }

    func addPage() {
        pages.append("")
        currentPageIndex = pages.count - 1
    }

    func removePage(at index: Int) {
        guard pages.count > 1, pages.indices.contains(index) else { return }
        pages.remove(at: index)
        if currentPageIndex >= pages.count {
            currentPageIndex = pages.count - 1
        }
        updatePageInfo()
    }

    func updateKeepAwakeActivity(enabled: Bool) {
        overlayController.updateKeepAwakeActivity(enabled: enabled)
    }

    func updatePageInfo() {
        let content = overlayController.overlayContent
        content.pageCount = pages.count
        content.currentPageIndex = currentPageIndex
        content.hasNextPage = hasNextPage
        content.pagePreviews = pages.map { page in
            let trimmed = page.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = trimmed.split(whereSeparator: { $0.isWhitespace }).prefix(8)
            return words.joined(separator: " ")
        }
    }

    // MARK: - File Import / Export

    func openScriptFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            .plainText,
            UTType(filenameExtension: "md") ?? .plainText,
            UTType(filenameExtension: "textream") ?? .json
        ]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = currentFileURL?.deletingLastPathComponent()

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.loadScript(from: url)
        }
    }

    func loadScript(from url: URL) {
        do {
            let data = try Data(contentsOf: url)
            if url.pathExtension.lowercased() == "textream",
               let loaded = try? JSONDecoder().decode([String].self, from: data),
               !loaded.isEmpty {
                pages = loaded
            } else if let text = String(data: data, encoding: .utf8) {
                pages = [text]
            } else {
                return
            }
            currentPageIndex = 0
            readPages.removeAll()
            currentFileURL = url
            saveNow()
            updatePageInfo()
        } catch {
            presentAlert(title: "Failed to open script", message: error.localizedDescription)
        }
    }

    func saveScriptFile() {
        let panel = NSSavePanel()
        let textreamType = UTType(filenameExtension: "textream") ?? .json
        panel.allowedContentTypes = pages.count > 1 ? [textreamType, .plainText] : [.plainText, textreamType]
        panel.nameFieldStringValue = currentFileURL?.lastPathComponent ?? (pages.count > 1 ? "Script.textream" : "Script.txt")
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                let data: Data
                if url.pathExtension.lowercased() == "textream" {
                    data = try JSONEncoder().encode(self.pages)
                } else {
                    let combined = self.pages.joined(separator: "\n\n---\n\n")
                    data = Data(combined.utf8)
                }
                try data.write(to: url, options: .atomic)
                self.currentFileURL = url
            } catch {
                self.presentAlert(title: "Failed to save script", message: error.localizedDescription)
            }
        }
    }

    private func presentAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    // MARK: - Persistence

    static func migrateLegacyStoreIfNeeded() {
        let fm = FileManager.default
        let dst = storeURL
        let src = legacyStoreURL
        guard !fm.fileExists(atPath: dst.path), fm.fileExists(atPath: src.path) else { return }
        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: src, to: dst)
    }

    private func load() {
        isLoading = true
        defer { isLoading = false }
        Self.migrateLegacyStoreIfNeeded()
        guard let data = try? Data(contentsOf: Self.storeURL),
              let stored = try? JSONDecoder().decode(TeleprompterStoredDocument.self, from: data),
              !stored.pages.isEmpty else {
            return
        }
        pages = stored.pages
        currentPageIndex = min(max(0, stored.currentPageIndex), stored.pages.count - 1)
    }

    private func scheduleSave() {
        guard !isLoading else { return }
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveNow()
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        let doc = TeleprompterStoredDocument(pages: pages, currentPageIndex: currentPageIndex)
        guard let data = try? JSONEncoder().encode(doc) else { return }
        let url = Self.storeURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Windows

    func openEditorWindow() {
        if let window = editorWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            editorWindowOpen = true
            return
        }

        let hosting = NSHostingController(rootView: TeleprompterEditorView(service: self))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Teleprompter"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 660, height: 520))
        window.minSize = NSSize(width: 480, height: 360)
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = TeleprompterWindowDelegate.shared
        TeleprompterWindowDelegate.shared.onEditorClose = { [weak self] in
            self?.saveNow()
            self?.editorWindowOpen = false
        }
        editorWindow = window
        editorWindowOpen = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openSettingsWindow() {
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: TeleprompterSettingsWindowView())
        let window = NSWindow(contentViewController: hosting)
        window.title = "Teleprompter Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 460, height: 580))
        window.isReleasedWhenClosed = false
        window.center()
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private final class TeleprompterWindowDelegate: NSObject, NSWindowDelegate {
    static let shared = TeleprompterWindowDelegate()
    var onEditorClose: (() -> Void)?

    func windowWillClose(_ notification: Notification) {
        onEditorClose?()
    }
}
