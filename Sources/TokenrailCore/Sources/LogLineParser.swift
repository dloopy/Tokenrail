import Foundation

/// One usage event extracted from a CLI transcript line. Contains numbers and
/// identifiers only: message text never leaves the parser.
public struct LogUsageEvent: Equatable, Sendable {
    public var timestamp: Double
    public var model: String
    public var tokens: TokenCounts
    /// Stable identity for de-duplication (Claude Code writes one line per
    /// streamed content block, all carrying the same usage).
    public var dedupeKey: String?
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

    public var provider: Provider {
        switch self {
        case .claudeCode: .anthropic
        case .codex: .openAI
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
    public init(model: String? = nil, lastTotal: Int64? = nil) {
        self.model = model
        self.lastTotal = lastTotal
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

        let messageID = message["id"] as? String
        let requestID = object["requestId"] as? String
        let key = (messageID ?? requestID).map { "\($0)|\(requestID ?? "")" }
        return LogUsageEvent(timestamp: timestamp, model: model, tokens: tokens, dedupeKey: key)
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
            return nil
        }
        guard type == "event_msg",
              payload["type"] as? String == "token_count",
              let info = payload["info"] as? [String: Any],
              let last = info["last_token_usage"] as? [String: Any],
              let stamp = object["timestamp"] as? String,
              let timestamp = ISOTimestamp.parse(Array(stamp.utf8))
        else { return nil }

        if let total = info["total_token_usage"] as? [String: Any] {
            let running = int(total["total_tokens"])
            if let previous = state.lastTotal, previous == running { return nil }
            state.lastTotal = running
        }

        // OpenAI reports cached tokens as a subset of input tokens, and
        // reasoning tokens as a subset of output tokens.
        let input = int(last["input_tokens"])
        let cached = min(int(last["cached_input_tokens"]), input)
        let tokens = TokenCounts(
            input: input - cached,
            output: int(last["output_tokens"]),
            cacheRead: cached
        )
        guard !tokens.isZero else { return nil }
        return LogUsageEvent(timestamp: timestamp, model: state.model ?? "gpt", tokens: tokens, dedupeKey: nil)
    }

    // MARK: Helpers

    static func int(_ value: Any?) -> Int64 {
        switch value {
        case let n as NSNumber: return max(0, n.int64Value)
        case let i as Int: return Int64(max(0, i))
        default: return 0
        }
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
