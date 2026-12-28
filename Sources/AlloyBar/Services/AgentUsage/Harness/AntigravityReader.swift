// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 cGradying (AlloyBar personal fork)

import Foundation
import VorssaintRustCore

/// Reads Google Antigravity session logs from the documented local transcript:
/// `~/.gemini/antigravity/brain/<conversation-id>/.system_generated/logs/transcript.jsonl`.
///
/// Fast path runs in Rust (`vrs_ag_scan_line`) directly over raw bytes with zero
/// heap allocations for skipped `GENERIC` / `SYSTEM_MESSAGE` / `CHECKPOINT` lines
/// and zero dictionary construction for `PLANNER_RESPONSE` usage records. Only
/// structural metadata and token counters leave each line; prompts, replies,
/// thinking blocks, tool arguments, and outputs are never decoded or stored.
struct AntigravityReader: AgentHarnessReader {
    var provider: AgentProvider { .antigravity }

    func parse(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        line.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return [] }
            return parseBytes(base, count: raw.count, backingLine: line, state: &state, now: now)
        }
    }

    func parseRaw(_ base: UnsafePointer<UInt8>, count: Int, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        parseBytes(base, count: count, backingLine: nil, state: &state, now: now)
    }

    private func parseBytes(_ base: UnsafePointer<UInt8>, count: Int, backingLine: Data?,
                            state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        var scanned = VrsAgLine()
        let kind = vrs_ag_scan_line(base, count, &scanned)
        if kind == 0 { return [] }
        if kind == 3 {
            guard state.turnOpen else { return [] }
            let date = scanned.has_created_at != 0 ? Date(timeIntervalSince1970: scanned.created_at) : now
            return [.turnActive(date)]
        }
        if kind == 1 {
            let date = scanned.has_created_at != 0 ? Date(timeIntervalSince1970: scanned.created_at) : now
            var entries: [AgentLogEntry] = []
            if state.turnOpen {
                entries.append(.turnEnded(date, completed: false, duration: nil))
            }
            state.turnOpen = true
            entries.append(.turnBegan(date))
            if !state.model.isEmpty {
                entries.append(.turnContext(model: state.model, project: state.project))
            }
            return entries
        }
        if kind == 2 {
            let date = scanned.has_created_at != 0 ? Date(timeIntervalSince1970: scanned.created_at) : now
            var entries: [AgentLogEntry] = []
            let rawModel: String
            if scanned.model_len > 0 {
                let slice = UnsafeBufferPointer(start: base + scanned.model_off, count: scanned.model_len)
                rawModel = AgentLogParser.native(String(decoding: slice, as: UTF8.self))
            } else {
                rawModel = ""
            }
            let model = rawModel.isEmpty ? state.model : rawModel
            if !model.isEmpty { state.model = model }

            let tokens = AgentTokens(
                input: Int(clamping: scanned.input_tokens),
                cacheWrite: 0,
                cacheRead: Int(clamping: scanned.cache_read_tokens),
                output: Int(clamping: scanned.output_tokens),
                reasoning: 0
            )
            let stepKey = scanned.has_step_index != 0
                ? String(scanned.step_index)
                : String(Int64(date.timeIntervalSince1970 * 1000))
            let session = state.session.isEmpty ? "unknown" : state.session
            if tokens.total > 0 {
                let billable = AgentBillable(tokens: tokens)
                let priced = AgentPricing.cost(billable, model: model, at: date)
                let record = AgentUsageRecord(
                    provider: .antigravity,
                    date: date,
                    model: model,
                    project: state.project,
                    session: session,
                    tokens: tokens,
                    cost: priced.cost,
                    savings: priced.savings
                )
                entries.append(.usage(key: "antigravity:\(session):\(stepKey)", record: record, billable: billable))
            }

            if scanned.status_failed != 0 {
                let wasOpen = state.turnOpen
                state.turnOpen = false
                if wasOpen { entries.append(.turnEnded(date, completed: false, duration: nil)) }
            } else if scanned.has_tool_calls != 0 {
                if !state.turnOpen {
                    state.turnOpen = true
                    entries.append(.turnBegan(date))
                } else {
                    entries.append(.turnActive(date))
                }
                if !model.isEmpty {
                    entries.append(.turnContext(model: model, project: state.project))
                }
            } else if state.turnOpen {
                state.turnOpen = false
                entries.append(.turnEnded(date, completed: true, duration: nil))
            }
            return entries
        }

        // Rare fallback (`kind == -1`): escaped metadata strings or non-standard JSON.
        let line = backingLine ?? Data(bytes: base, count: count)
        guard let envelope = AgentLogObject(line),
              let type = envelope.string("type", maxBytes: 48) else { return [] }
        let date = envelope.string("created_at", maxBytes: 64).flatMap(AgentTimestamp.parse) ?? now

        switch type {
        case "USER_INPUT":
            var entries: [AgentLogEntry] = []
            if state.turnOpen {
                entries.append(.turnEnded(date, completed: false, duration: nil))
            }
            state.turnOpen = true
            entries.append(.turnBegan(date))
            if !state.model.isEmpty {
                entries.append(.turnContext(model: state.model, project: state.project))
            }
            return entries

        case "PLANNER_RESPONSE":
            var entries: [AgentLogEntry] = []
            let rawModel = AgentLogParser.native(envelope.string("model", maxBytes: 128) ?? "")
            let model = rawModel.isEmpty ? state.model : rawModel
            if !model.isEmpty { state.model = model }

            let input = min(envelope.unsignedInteger("input_tokens") ?? 0, 1_000_000_000_000)
            let cacheRead = min(envelope.unsignedInteger("cache_read_tokens") ?? 0, 1_000_000_000_000)
            let output = min(envelope.unsignedInteger("output_tokens") ?? 0, 1_000_000_000_000)
            let tokens = AgentTokens(input: input, cacheWrite: 0, cacheRead: cacheRead, output: output, reasoning: 0)

            let stepKey = envelope.unsignedInteger("step_index").map(String.init)
                ?? String(Int64(date.timeIntervalSince1970 * 1000))
            let session = state.session.isEmpty ? "unknown" : state.session
            if tokens.total > 0 {
                let billable = AgentBillable(tokens: tokens)
                let priced = AgentPricing.cost(billable, model: model, at: date)
                let record = AgentUsageRecord(
                    provider: .antigravity,
                    date: date,
                    model: model,
                    project: state.project,
                    session: session,
                    tokens: tokens,
                    cost: priced.cost,
                    savings: priced.savings
                )
                entries.append(.usage(key: "antigravity:\(session):\(stepKey)", record: record, billable: billable))
            }

            let status = envelope.string("status", maxBytes: 32) ?? ""
            if status == "ERROR" || status == "CANCELED" {
                let wasOpen = state.turnOpen
                state.turnOpen = false
                if wasOpen { entries.append(.turnEnded(date, completed: false, duration: nil)) }
            } else if envelope.hasItems("tool_calls") {
                if !state.turnOpen {
                    state.turnOpen = true
                    entries.append(.turnBegan(date))
                } else {
                    entries.append(.turnActive(date))
                }
                if !model.isEmpty {
                    entries.append(.turnContext(model: model, project: state.project))
                }
            } else if state.turnOpen {
                state.turnOpen = false
                entries.append(.turnEnded(date, completed: true, duration: nil))
            }
            return entries

        case "GENERIC", "SYSTEM_MESSAGE", "CHECKPOINT", "ERROR_MESSAGE":
            return state.turnOpen ? [.turnActive(date)] : []

        default:
            return []
        }
    }

    /// Extracts the conversation UUID from
    /// `.../.gemini/antigravity/brain/<uuid>/.system_generated/logs/transcript.jsonl`.
    static func adopt(path: String, into state: inout AgentLogState) {
        guard state.session.isEmpty else { return }
        let logsDir = URL(fileURLWithPath: path, isDirectory: false).deletingLastPathComponent()
        guard logsDir.lastPathComponent == "logs" else { return }
        let systemGen = logsDir.deletingLastPathComponent()
        guard systemGen.lastPathComponent == ".system_generated" else { return }
        let conversation = systemGen.deletingLastPathComponent().lastPathComponent
        if !conversation.isEmpty, !conversation.hasPrefix(".") {
            state.session = AgentLogParser.native(conversation)
        }
    }
}
