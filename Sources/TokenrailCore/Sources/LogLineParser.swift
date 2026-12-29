import Foundation

/// One usage event extracted from a CLI transcript line. Contains numbers and
/// identifiers only: message text never leaves the parser.
public struct LogUsageEvent: Equatable, Sendable {
    public var timestamp: Double
    /// Model id, marked by `PriceBook.pricedID` if the request cost more.
    public var model: String
    public var tokens: TokenCounts
    /// Stable identity for de-duplication (Claude Code writes one line per
    /// streamed content block, all carrying the same usage).
    public var dedupeKey: String?
    /// Working directory, used only to derive the project's name.
    public var cwd: String? = nil
}

public enum LogKind: String, Codable, CaseIterable, Sendable {
    case claudeCode
    case codex

    /// Cheap byte-level pre-filter. A line without these bytes can't be a
    /// usage record, so it is skipped without JSON parsing.
    var markers: [[UInt8]] {
        switch self {
        case .claudeCode: [Array("\"output_tokens\"".utf8)]
        case .codex: [Array("\"token_count\"".utf8), Array("\"turn_context\"".utf8)]
        }
    }

    public var defaultRoot: String {
        switch self {
        case .claudeCode: "~/.claude/projects"
        case .codex: "~/.codex/sessions"
        }
    }
}

/// Parser state that must survive across lines of the same Codex file.
public struct CodexFileState: Codable, Equatable, Sendable {
    public var model: String?
    public var lastTotal: Int64?
    /// Newest plan-limit snapshot seen in this file.
    public var limits: PlanLimits?
    /// Directory the session started in.
    public var cwd: String?
    public init(model: String? = nil, lastTotal: Int64? = nil, limits: PlanLimits? = nil, cwd: String? = nil) {
        self.cwd = cwd
        self.model = model
        self.lastTotal = lastTotal
        self.limits = limits
    }
}

public enum LogLineParser {
    // MARK: Claude Code

    /// Parses one `~/.claude/projects/**/*.jsonl` line.
    ///
    /// Shape (abridged):
    /// `{"type":"assistant","timestamp":"…Z","requestId":"req_…",
    ///   "message":{"model":"claude-…","id":"msg_…","usage":{…}}}`
    public static func parseClaudeCode(_ line: Data) -> LogUsageEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String,
              !model.hasPrefix("<"), // "<synthetic>" placeholders carry no billed usage
              let stamp = object["timestamp"] as? String,
              let timestamp = ISOTimestamp.parse(Array(stamp.utf8))
        else { return nil }

        let creation = usage["cache_creation"] as? [String: Any]
        let write1h = int(creation?["ephemeral_1h_input_tokens"])
        var write5m = int(creation?["ephemeral_5m_input_tokens"])
        if creation == nil { write5m = int(usage["cache_creation_input_tokens"]) }

        let tokens = TokenCounts(
            input: int(usage["input_tokens"]),
            output: int(usage["output_tokens"]),
            cacheWrite5m: write5m,
            cacheWrite1h: write1h,
            cacheRead: int(usage["cache_read_input_tokens"])
        )
        guard !tokens.isZero else { return nil }

        let prompt = tokens.input + tokens.cacheWrite5m + tokens.cacheWrite1h + tokens.cacheRead
        let priced = PriceBook.pricedID(model, promptTokens: prompt, isFast: usage["speed"] as? String == "fast")
        let messageID = message["id"] as? String
        let requestID = object["requestId"] as? String
        let key = (messageID ?? requestID).map { "\($0)|\(requestID ?? "")" }
        return LogUsageEvent(timestamp: timestamp, model: priced, tokens: tokens, dedupeKey: key, cwd: object["cwd"] as? String)
    }

    // MARK: Codex

    /// Parses one `~/.codex/sessions/**/rollout-*.jsonl` line, updating the
    /// per-file state. Only `token_count` events produce usage; `turn_context`
    /// tells us which model is active.
    ///
    /// Codex re-emits identical `token_count` events (rate-limit refreshes),
    /// so usage is counted only when the running total actually changes.
    public static func parseCodex(_ line: Data, state: inout CodexFileState) -> LogUsageEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String,
              let payload = object["payload"] as? [String: Any]
        else { return nil }

        if type == "turn_context" {
            if let model = payload["model"] as? String, !model.isEmpty { state.model = model }
            if state.cwd == nil { state.cwd = payload["cwd"] as? String }
            return nil
        }
        guard type == "event_msg",
              payload["type"] as? String == "token_count",
              let stamp = object["timestamp"] as? String,
              let timestamp = ISOTimestamp.parse(Array(stamp.utf8))
        else { return nil }

        // Rate-limit refreshes repeat the same totals, so read limits first.
        if let limits = planLimits(payload["rate_limits"], at: timestamp) {
            state.limits = state.limits?.merging(limits) ?? limits
        }

        guard let info = payload["info"] as? [String: Any],
              let last = info["last_token_usage"] as? [String: Any]
        else { return nil }

        // Codex compresses finished logs into a new file and copies history
        // into resumed sessions. The moment and the running total identify an
        // event wherever it turns up.
        var key: String?
        if let total = info["total_token_usage"] as? [String: Any] {
            let running = int(total["total_tokens"])
            key = "codex|\(stamp)|\(running)"
            if let previous = state.lastTotal, previous == running { return nil }
            state.lastTotal = running
        }

        // OpenAI reports cached and cache-written tokens as subsets of input,
        // and reasoning tokens as a subset of output.
        let input = int(last["input_tokens"])
        let cached = min(int(last["cached_input_tokens"]), input)
        let written = min(int(last["cache_write_input_tokens"]), input - cached)
        let tokens = TokenCounts(
            input: input - cached - written,
            output: int(last["output_tokens"]),
            cacheWrite5m: written,
            cacheRead: cached
        )
        guard !tokens.isZero else { return nil }
        let model = PriceBook.pricedID(state.model ?? "gpt", promptTokens: input)
        return LogUsageEvent(timestamp: timestamp, model: model, tokens: tokens, dedupeKey: key, cwd: state.cwd)
    }

    /// `{"primary":{"used_percent":4.0,"window_minutes":300,"resets_at":…},
    ///   "secondary":{…},"plan_type":"plus"}`
    static func planLimits(_ value: Any?, at timestamp: Double) -> PlanLimits? {
        // Other ids are allowances for single models, not the plan's.
        guard let limits = value as? [String: Any], limits["limit_id"] as? String ?? "codex" == "codex" else { return nil }
        let windows: [PlanLimits.Window] = ["primary", "secondary"].compactMap { key in
            guard let window = limits[key] as? [String: Any],
                  let used = (window["used_percent"] as? NSNumber)?.doubleValue,
                  let minutes = (window["window_minutes"] as? NSNumber)?.intValue, minutes > 0
            else { return nil }
            let reset = (window["resets_at"] as? NSNumber)?.doubleValue
                ?? (window["resets_in_seconds"] as? NSNumber).map { timestamp + $0.doubleValue }
            return PlanLimits.Window(usedPercent: used, windowMinutes: minutes, resetsAt: reset, observedAt: timestamp)
        }
        return windows.isEmpty ? nil : PlanLimits(windows: windows)
    }

    // MARK: Helpers

    static func int(_ value: Any?) -> Int64 {
        min(max((value as? NSNumber)?.int64Value ?? 0, 0), TokenCounts.limit)
    }

    /// Timestamp of a raw line without JSON parsing, used to binary-search
    /// large append-only files for the start of the indexing window.
    static func quickTimestamp(_ line: UnsafeRawBufferPointer) -> Double? {
        let key = Array("\"timestamp\":\"".utf8)
        guard let base = line.baseAddress, line.count > key.count,
              let hit = key.withUnsafeBytes({ memmem(base, line.count, $0.baseAddress, key.count) })
        else { return nil }
        let start = base.distance(to: UnsafeRawPointer(hit)) + key.count
        let end = min(line.count, start + 40)
        guard start < end else { return nil }
        return ISOTimestamp.parse(UnsafeRawBufferPointer(rebasing: line[start..<end]))
    }
}
