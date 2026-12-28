// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Fatih Kadir Akın (Textream), integrated into Vorssaint

import AppKit
import SwiftUI

extension NSFont {
    var teleprompterRounded: NSFont {
        guard let descriptor = fontDescriptor.withDesign(.rounded) else { return self }
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}

struct TeleprompterHighlightingEditor: NSViewRepresentable {
    @Binding var text: String
    var font: NSFont = .systemFont(ofSize: 15, weight: .regular)
    var textColor: NSColor = .labelColor
    var cueColor: NSColor = .secondaryLabelColor
    var insertionPointColor: NSColor? = nil
    var textContainerInset: NSSize = .zero
    var showsVerticalScroller: Bool = true

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = showsVerticalScroller
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = NSTextView()
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textContainerInset = textContainerInset
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = font
        textView.textColor = textColor
        if let insertionPointColor {
            textView.insertionPointColor = insertionPointColor
        }
        textView.delegate = context.coordinator
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        scrollView.documentView = textView
        context.coordinator.textView = textView

        textView.string = text
        context.coordinator.applyHighlighting(textView)
        updateWritingDirection(textView, text: text)

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }

        var needsHighlight = false
        if textView.string != text {
            let selectedRanges = textView.selectedRanges
            textView.string = text
            let maxLen = (text as NSString).length
            textView.selectedRanges = selectedRanges.map { value in
                let r = value.rangeValue
                let loc = min(r.location, maxLen)
                let len = min(r.length, maxLen - loc)
                return NSValue(range: NSRange(location: loc, length: len))
            }
            needsHighlight = true
        }
        if textView.font != font {
            textView.font = font
            needsHighlight = true
        }
        if let insertionPointColor {
            textView.insertionPointColor = insertionPointColor
        }
        updateWritingDirection(textView, text: text)
        if needsHighlight {
            context.coordinator.applyHighlighting(textView)
        }
    }

    private func updateWritingDirection(_ textView: NSTextView, text: String) {
        switch textBaseDirection(in: text) {
        case .rightToLeft:
            textView.baseWritingDirection = .rightToLeft
        case .leftToRight:
            textView.baseWritingDirection = .leftToRight
        case .natural:
            textView.baseWritingDirection = .natural
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TeleprompterHighlightingEditor
        weak var textView: NSTextView?

        private static let annotationPattern = try! NSRegularExpression(
            pattern: "\\[[^\\]]+\\]",
            options: []
        )

        init(_ parent: TeleprompterHighlightingEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            parent.updateWritingDirection(textView, text: textView.string)
            applyHighlighting(textView)
        }

        func applyHighlighting(_ textView: NSTextView) {
            guard let textStorage = textView.textStorage else { return }
            let fullRange = NSRange(location: 0, length: textStorage.length)
            let text = textStorage.string
            let selectedRanges = textView.selectedRanges

            textStorage.beginEditing()

            let defaultAttributes: [NSAttributedString.Key: Any] = [
                .font: parent.font,
                .foregroundColor: parent.textColor
            ]
            textStorage.setAttributes(defaultAttributes, range: fullRange)

            let matches = Self.annotationPattern.matches(in: text, options: [], range: fullRange)
            for match in matches {
                let annotationAttributes: [NSAttributedString.Key: Any] = [
                    .font: NSFontManager.shared.convert(parent.font, toHaveTrait: .italicFontMask),
                    .foregroundColor: parent.cueColor,
                    .backgroundColor: parent.cueColor.withAlphaComponent(0.10)
                ]
                textStorage.addAttributes(annotationAttributes, range: match.range)
            }

            textStorage.endEditing()
            textView.selectedRanges = selectedRanges
        }
    }
}
