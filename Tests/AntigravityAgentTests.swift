// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 cGradying (AlloyBar personal fork)

import Foundation

enum AntigravityAgentTests {
    static func run(_ suite: TestSuite) {
        checkPathAdoptionAndDiscovery(suite)
        checkTranscriptParsing(suite)
        checkDisplayNamesAndArchive(suite)
    }

    private static func checkPathAdoptionAndDiscovery(_ suite: TestSuite) {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("alloybar-agy-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temp) }

        let convID = "a55eebc2-8b64-47b3-b1ac-467c765c4315"
        let brain = temp.appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
        let logDir = brain.appendingPathComponent("\(convID)/.system_generated/logs", isDirectory: true)
        let scratchDir = brain.appendingPathComponent("\(convID)/scratch", isDirectory: true)
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: scratchDir, withIntermediateDirectories: true)

        let validLog = logDir.appendingPathComponent("transcript.jsonl")
        let scratchLog = scratchDir.appendingPathComponent("noise.jsonl")
        let hiddenLog = brain.appendingPathComponent(".hidden/.system_generated/logs/transcript.jsonl")
        try? fm.createDirectory(at: hiddenLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("{}".utf8).write(to: validLog)
        try? Data("{}".utf8).write(to: scratchLog)
        try? Data("{}".utf8).write(to: hiddenLog)

        let root = AgentLogRoot(provider: .antigravity, url: AgentLogRoot.canonical(brain))
        suite.expect(root.exists, "Antigravity brain root exists")
        suite.expect(root.accepts(AgentLogRoot.canonical(validLog).path), "accepts documented transcript.jsonl")
        suite.expect(!root.accepts(AgentLogRoot.canonical(scratchLog).path), "rejects scratch jsonl")
        suite.expect(!root.accepts(AgentLogRoot.canonical(hiddenLog).path), "rejects hidden conversation folder")

        let discovered = AgentLogReader.discover([root], since: Date().addingTimeInterval(-3600))
        suite.expect(discovered.count == 1 && discovered[0].provider == .antigravity
                        && discovered[0].path == AgentLogRoot.canonical(validLog).path,
                     "discover returns only the documented Antigravity transcript")

        var state = AgentLogState()
        AntigravityReader.adopt(path: validLog.path, into: &state)
        suite.expect(state.session == convID, "adopts conversation UUID as session ID")
        suite.expect(state.project.isEmpty, "leaves project empty instead of polluting projects with UUIDs")
    }

    private static func checkTranscriptParsing(_ suite: TestSuite) {
        let reader = AntigravityReader()
        var state = AgentLogState()
        state.session = "conv-1"
        let now = Date(timeIntervalSince1970: 1_798_000_000)

        let userLine = Data(#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-28T10:00:00Z","content":"hi"}"#.utf8)
        let e1 = reader.parse(userLine, state: &state, now: now)
        suite.expect(state.turnOpen && e1.contains(where: { if case .turnBegan = $0 { true } else { false } }),
                     "USER_INPUT opens an Antigravity turn")

        let planTool = Data(#"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-28T10:00:02Z","model":"gemini-helium-xhigh","input_tokens":1000,"cache_read_tokens":500,"output_tokens":200,"tool_calls":[{"name":"read_file"}]}"#.utf8)
        let e2 = reader.parse(planTool, state: &state, now: now)
        suite.expect(state.turnOpen, "PLANNER_RESPONSE with tool_calls keeps the turn open")
        var sawUsage1 = false
        for entry in e2 {
            if case .usage(let key, let record, _) = entry {
                sawUsage1 = key == "antigravity:conv-1:1"
                    && record.provider == .antigravity
                    && record.model == "gemini-helium-xhigh"
                    && record.tokens == AgentTokens(input: 1000, cacheWrite: 0, cacheRead: 500, output: 200, reasoning: 0)
                    && record.cost == nil
            }
        }
        suite.expect(sawUsage1, "PLANNER_RESPONSE extracts exact input, cache_read, output tokens and model")

        let genericLine = Data(#"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-28T10:00:03Z","content":"huge output"}"#.utf8)
        let e3 = reader.parse(genericLine, state: &state, now: now)
        suite.expect(state.turnOpen && e3.count == 1, "GENERIC marks an open turn active without decoding content")

        let planNoModel = Data(#"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-28T10:00:05Z","model":"","input_tokens":300,"cache_read_tokens":1200,"output_tokens":450}"#.utf8)
        let e4 = reader.parse(planNoModel, state: &state, now: now)
        suite.expect(!state.turnOpen && e4.contains(where: { if case .turnEnded(_, true, _) = $0 { true } else { false } }),
                     "final PLANNER_RESPONSE without tool_calls closes the turn as completed")
        var inheritedModel = false
        for entry in e4 {
            if case .usage(let key, let record, _) = entry {
                inheritedModel = key == "antigravity:conv-1:3" && record.model == "gemini-helium-xhigh"
            }
        }
        suite.expect(inheritedModel, "empty model inherits the conversation's prior model")

        _ = reader.parse(userLine, state: &state, now: now)
        let errLine = Data(#"{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"ERROR","created_at":"2026-12-28T10:00:08Z"}"#.utf8)
        let e5 = reader.parse(errLine, state: &state, now: now)
        suite.expect(!state.turnOpen && e5.contains(where: { if case .turnEnded(_, false, _) = $0 { true } else { false } }),
                     "ERROR status closes open turn as incomplete")
    }

    private static func checkDisplayNamesAndArchive(_ suite: TestSuite) {
        suite.expect(AgentPricing.displayName("gemini-helium-xhigh") == "Gemini Helium XHigh",
                     "formats gemini xhigh display name")
        suite.expect(AgentPricing.displayName("gemini-4-hydrogen-tiered-high") == "Gemini 4 Hydrogen Tiered High",
                     "formats gemini versioned display name")
        suite.expect(!AgentProvider.antigravity.reportsLimits, "Antigravity does not claim plan quota limits")
        suite.expect(AgentProvider.antigravity.displayName == "Antigravity", "display name matches product name")

        let store = AgentUsageStore()
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        let tokens = AgentTokens(input: 500, cacheWrite: 0, cacheRead: 2000, output: 150, reasoning: 0)
        let rec = AgentUsageRecord(provider: .antigravity, date: date, model: "gemini-4-neon-xhigh",
                                   project: "", session: "s1", tokens: tokens, cost: nil, savings: 0)
        store.apply([.usage(key: "antigravity:s1:1", record: rec, billable: AgentBillable(tokens: tokens))],
                    file: "/tmp/transcript.jsonl", provider: .antigravity, tracksTurns: true,
                    parent: nil, modified: date, now: date)
        let contents = AgentUsageArchive.Contents(providers: [.antigravity], store: store.saved, cursors: [])
        let data = AgentUsageArchive.encode(contents, build: "test")
        let decoded = AgentUsageArchive.decode(data, build: "test")
        suite.expect(decoded?.providers == [.antigravity] && decoded?.store.records.count == 1
                        && decoded?.store.records[0].record.tokens == tokens,
                     "archive round-trips Antigravity provider and token counts")
    }
}
