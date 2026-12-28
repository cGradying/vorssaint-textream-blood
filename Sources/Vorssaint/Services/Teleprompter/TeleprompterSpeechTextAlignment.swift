import Foundation
import VorssaintBloodCore

enum SpeechTextAlignment {
    static func annotationFlags(for words: [String]) -> [Bool] {
        var closingAtOrAfter = Array(repeating: false, count: words.count)
        var hasClosing = false
        for index in words.indices.reversed() {
            if words[index].contains("]") {
                hasClosing = true
            }
            closingAtOrAfter[index] = hasClosing
        }

        var flags: [Bool] = []
        var isInsideAnnotation = false
        for (index, word) in words.enumerated() {
            let beginsAnnotation = word.hasPrefix("[") && closingAtOrAfter[index]
            let isAnnotation = isInsideAnnotation || beginsAnnotation
            flags.append(isAnnotation)
            if beginsAnnotation {
                isInsideAnnotation = true
            }
            if isInsideAnnotation && word.contains("]") {
                isInsideAnnotation = false
            }
        }
        return flags
    }

    static func annotationRanges(in text: String) -> [Range<Int>] {
        if !text.isEmpty, text.unicodeScalars.count == text.count {
            let cap = max(16, text.utf8.count / 2 + 1)
            var starts = [UInt64](repeating: 0, count: cap)
            var ends = [UInt64](repeating: 0, count: cap)
            var copy = text
            let found = copy.withUTF8 { bp in
                starts.withUnsafeMutableBufferPointer { sp in
                    ends.withUnsafeMutableBufferPointer { ep in
                        vcore_speech_annotation_ranges(bp.baseAddress, bp.count, sp.baseAddress, sp.count, ep.baseAddress, ep.count)
                    }
                }
            }
            if vcore_last_trap_code() == 0, found <= UInt64(cap) {
                var result: [Range<Int>] = []
                result.reserveCapacity(Int(found))
                for idx in 0..<Int(found) {
                    result.append(Int(starts[idx])..<Int(ends[idx]))
                }
                return result
            }
        }
        var ranges: [Range<Int>] = []
        var openingIndex: Int?

        for (index, character) in text.enumerated() {
            if character == "[" && openingIndex == nil {
                openingIndex = index
            } else if character == "]", let start = openingIndex {
                ranges.append(start..<(index + 1))
                openingIndex = nil
            }
        }

        return ranges
    }

    static func advancePastAnnotations(
        in text: String,
        ranges: [Range<Int>],
        from offset: Int
    ) -> Int {
        if offset >= 0, text.unicodeScalars.count == text.count {
            var copy = text
            let starts = ranges.map { UInt64($0.lowerBound) }
            let ends = ranges.map { UInt64($0.upperBound) }
            let res = copy.withUTF8 { buf in
                starts.withUnsafeBufferPointer { sp in
                    ends.withUnsafeBufferPointer { ep in
                        vcore_speech_advance_past_annotations(buf.baseAddress, buf.count, sp.baseAddress, sp.count, ep.baseAddress, ep.count, UInt64(offset))
                    }
                }
            }
            if vcore_last_trap_code() == 0 {
                return Int(res)
            }
        }
        let characters = Array(text)
        var current = max(0, min(offset, characters.count))
        var skippedAnnotation = false

        while current < characters.count {
            if let range = ranges.first(where: { $0.contains(current) }) {
                current = range.upperBound
                skippedAnnotation = true
                continue
            }

            var next = current
            while next < characters.count && characters[next].isWhitespace {
                next += 1
            }

            if let range = ranges.first(where: { $0.lowerBound == next }) {
                current = range.upperBound
                skippedAnnotation = true
                continue
            }

            return skippedAnnotation ? next : current
        }

        return current
    }

    /// Combine the character-level and word-level match results into a single
    /// forward offset. When they roughly agree, average them. When they
    /// disagree, prefer the further match: the word-level scan advances
    /// in-order and monotonically, so trusting it lets fast reading catch up
    /// instead of being dragged back by the brittle character scan that
    /// desyncs over long spans. `shouldCommit` still gates single-strategy
    /// (one result is zero) jumps behind confirmation.
    static func bestOffset(
        characterResult: Int,
        wordResult: Int,
        agreementTolerance: Int = 20
    ) -> Int {
        if characterResult >= 0, wordResult >= 0, agreementTolerance >= 0 {
            let res = vcore_speech_best_offset(UInt64(characterResult), UInt64(wordResult), UInt64(agreementTolerance))
            if vcore_last_trap_code() == 0 { return Int(res) }
        }
        if abs(characterResult - wordResult) <= agreementTolerance {
            return (characterResult + wordResult) / 2
        }
        return max(characterResult, wordResult)
    }

    static func shouldCommit(
        characterResult: Int,
        wordResult: Int,
        current: Int,
        rawCandidate: Int,
        candidate: Int,
        confirmed: Bool
    ) -> Bool {
        if characterResult >= 0, wordResult >= 0, current >= 0, rawCandidate >= 0, candidate >= 0 {
            let res = vcore_speech_should_commit(UInt64(characterResult), UInt64(wordResult), UInt64(current), UInt64(rawCandidate), UInt64(candidate), confirmed ? 1 : 0)
            if vcore_last_trap_code() == 0 { return res != 0 }
        }
        // When both the character and word strategies independently found
        // forward progress, trust the (conservative) match even if they land
        // at different offsets. A false positive would require both strategies
        // to hallucinate the same advance, which is unlikely — so this keeps
        // multi-word phrases (e.g. "following your voice") responsive without
        // waiting for a streaming partial to repeat the same position.
        let bothProgressed = min(characterResult, wordResult) > 0
        // A single strategy matching forward is riskier, so it still needs
        // either a small step or confirmation from repeated results.
        let skippedAnnotation = candidate > rawCandidate
        let smallStep = candidate - current <= 15
        return bothProgressed || skippedAnnotation || confirmed || smallStep
    }
}
