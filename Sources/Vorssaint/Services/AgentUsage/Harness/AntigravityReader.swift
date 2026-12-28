// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 cGradying (AlloyBar personal fork)

import Foundation

/// Reads Google Antigravity session logs from the documented local transcript:
/// `~/.gemini/antigravity/brain/<conversation-id>/.system_generated/logs/transcript.jsonl`.
///
/// Only structural metadata and token counters leave each line (`step_index`,
/// `type`, `status`, `created_at`, `model`, `input_tokens`, `cache_read_tokens`,
/// `output_tokens`, and whether `tool_calls` is non-empty). Prompts, replies,
/// thinking blocks, tool arguments, and outputs are never decoded or stored.
struct AntigravityReader: AgentHarnessReader {
    var provider: AgentProvider { .antigravity }

    func parse(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        // Fast pre-filter: huge tool-output GENERIC lines never need full parsing.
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
