import Foundation

/// Abstraction over the network so API clients are testable without sockets.
public protocol HTTPTransport: Sendable {
    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Refuses every redirect. `URLSession` would otherwise repeat custom headers,
/// such as an admin key or a CSRF token, to wherever the response points.
class RedirectRefuser: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// Hardened `URLSession`: ephemeral (no disk cache, no cookies, no credential
/// storage), HTTPS to the two provider hosts only, no redirects, short timeouts.
public struct URLSessionTransport: HTTPTransport {
    static let allowedHosts: Set<String> = ["api.anthropic.com", "api.openai.com"]

    /// Shared, because a session with a delegate lives until it's invalidated.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: RedirectRefuser(), delegateQueue: nil)
    }()

    public init() {}

    static func isAllowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host else { return false }
        return allowedHosts.contains(host)
    }

    public func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard Self.isAllowed(request.url) else { throw UsageError.badResponse }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UsageError.badResponse }
        return (data, http)
    }
}

/// Aggregate returned by both admin clients.
public struct BilledUsage: Equatable, Sendable {
    public var costUSD: Double = 0
    public var tokens: TokenCounts = .zero
    public var hasTokens = false
    public var costByModel: [String: Double] = [:]
    /// USD per UTC day, keyed by the day's start.
    public var costByDay: [Date: Double] = [:]
}

enum HTTPStatus {
    static func check(_ response: HTTPURLResponse, notFound: String) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401, 403: throw UsageError.unauthorized
        case 404: throw UsageError.notAvailable(notFound)
        case 429: throw UsageError.rateLimited
        default: throw UsageError.network("Service returned \(response.statusCode)")
        }
    }
}

/// The admin APIs only bill by UTC day.
enum UTCDays {
    /// The UTC days that stand in for local days: one each, the one whose
    /// midday falls on it. Taking every UTC day that overlaps would count an
    /// extra day almost everywhere.
    static func matching(localDaysFrom start: Date, through now: Date, calendar: Calendar) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let first = firstDay(withMiddayFrom: start)
        return DateInterval(start: first, end: max(firstDay(withMiddayFrom: end), first))
    }

    private static func firstDay(withMiddayFrom date: Date) -> Date {
        let day = 86_400.0
        return Date(timeIntervalSince1970: ((date.timeIntervalSince1970 - day / 2) / day).rounded(.up) * day)
    }
}

/// What both admin APIs share: cursor pages of JSON.
enum AdminAPI {
    static let maxPages = 20

    /// Feeds every page to `apply`. Throws rather than pass off a partial
    /// answer as a total.
    static func pages(
        _ transport: any HTTPTransport, notFound: String,
        request: (_ page: String?) -> URLRequest, apply: ([[String: Any]]) -> Void
    ) async throws {
        var page: String?
        for _ in 0..<maxPages {
            let (data, response) = try await transport.get(request(page))
            try HTTPStatus.check(response, notFound: notFound)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = object["data"] as? [[String: Any]]
            else { throw UsageError.badResponse }
            apply(rows)
            guard object["has_more"] as? Bool == true else { return }
            guard let next = object["next_page"] as? String, !next.isEmpty else { throw UsageError.badResponse }
            page = next
        }
        throw UsageError.notAvailable("Too much usage to add up")
    }
}

// MARK: - Anthropic

/// Anthropic Usage & Cost Analytics API (beta).
/// `GET /v1/organizations/analytics/{cost,usage}` with an Admin key.
public struct AnthropicAnalyticsClient: Sendable {
    static let base = URL(string: "https://api.anthropic.com/v1/organizations/analytics/")!
    let transport: any HTTPTransport
    let apiKey: String

    public init(apiKey: String, transport: any HTTPTransport = URLSessionTransport()) {
        self.apiKey = apiKey
        self.transport = transport
    }

    /// - Parameter days: whole UTC days.
    public func fetch(_ days: DateInterval) async throws -> BilledUsage {
        let missing = "Analytics API isn't enabled for this organization"
        var result = BilledUsage()
        try await AdminAPI.pages(transport, notFound: missing) { request(endpoint: "cost", range: days, page: $0) } apply: { Self.applyCosts($0, to: &result) }
        // Token counts are a nice-to-have; cost is what the ring shows.
        var tokens = TokenCounts.zero
        let counted: Void? = try? await AdminAPI.pages(transport, notFound: missing) { request(endpoint: "usage", range: days, page: $0) } apply: { Self.applyUsage($0, to: &tokens) }
        if counted != nil { (result.tokens, result.hasTokens) = (tokens, true) }
        return result
    }

    func request(endpoint: String, range: DateInterval, page: String?) -> URLRequest {
        var components = URLComponents(url: Self.base.appending(path: endpoint), resolvingAgainstBaseURL: false)!
        let iso = ISO8601DateFormatter()
        var items = [
            URLQueryItem(name: "starting_at", value: iso.string(from: range.start)),
            URLQueryItem(name: "ending_at", value: iso.string(from: range.end)),
            URLQueryItem(name: "time_bucket_width", value: "1d"),
            URLQueryItem(name: "group_by[]", value: "model"),
            URLQueryItem(name: "limit", value: "1000"),
        ]
        if let page { items.append(URLQueryItem(name: "page", value: page)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("analytics-usage-cost-2026-08-24", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        return request
    }

    /// `data[].cost.amount` is a decimal string in **cents**.
    static func applyCosts(_ rows: [[String: Any]], to result: inout BilledUsage) {
        for row in rows {
            guard let cost = row["cost"] as? [String: Any],
                  let amount = (cost["amount"] as? String).flatMap(Double.init) ?? (cost["amount"] as? NSNumber)?.doubleValue,
                  amount.isFinite
            else { continue }
            let usd = amount / 100
            result.costUSD += usd
            let model = (row["group"] as? [String: Any])?["model"] as? String ?? "claude"
            result.costByModel[model, default: 0] += usd
            if let start = (row["starting_at"] as? String).flatMap(ISOTimestamp.parse) {
                result.costByDay[start, default: 0] += usd
            }
        }
    }

    static func applyUsage(_ rows: [[String: Any]], to tokens: inout TokenCounts) {
        for row in rows {
            guard let usage = row["usage"] as? [String: Any] else { continue }
            let creation = usage["cache_creation"] as? [String: Any]
            tokens += TokenCounts(
                input: LogLineParser.int(usage["uncached_input_tokens"]),
                output: LogLineParser.int(usage["output_tokens"]),
                cacheWrite5m: LogLineParser.int(creation?["ephemeral_5m_input_tokens"]),
                cacheWrite1h: LogLineParser.int(creation?["ephemeral_1h_input_tokens"]),
                cacheRead: LogLineParser.int(usage["cache_read_input_tokens"])
            )
        }
    }
}

// MARK: - OpenAI

/// OpenAI organization Costs + Usage APIs with an Admin key.
/// `GET /v1/organization/costs` and `GET /v1/organization/usage/completions`.
public struct OpenAIUsageClient: Sendable {
    static let base = URL(string: "https://api.openai.com/v1/organization/")!
    let transport: any HTTPTransport
    let apiKey: String

    public init(apiKey: String, transport: any HTTPTransport = URLSessionTransport()) {
        self.apiKey = apiKey
        self.transport = transport
    }

    /// - Parameter days: whole UTC days.
    public func fetch(_ days: DateInterval) async throws -> BilledUsage {
        let missing = "Usage API isn't available for this organization"
        let byItem = [URLQueryItem(name: "group_by", value: "line_item")]
        var result = BilledUsage()
        try await AdminAPI.pages(transport, notFound: missing) { request(path: "costs", range: days, extra: byItem, page: $0) } apply: { Self.applyCosts($0, to: &result) }
        var tokens = TokenCounts.zero
        let counted: Void? = try? await AdminAPI.pages(transport, notFound: missing) { request(path: "usage/completions", range: days, extra: [], page: $0) } apply: { Self.applyUsage($0, to: &tokens) }
        if counted != nil { (result.tokens, result.hasTokens) = (tokens, true) }
        return result
    }

    func request(path: String, range: DateInterval, extra: [URLQueryItem], page: String?) -> URLRequest {
        var components = URLComponents(url: Self.base.appending(path: path), resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "start_time", value: String(Int(range.start.timeIntervalSince1970))),
            URLQueryItem(name: "end_time", value: String(Int(range.end.timeIntervalSince1970))),
            URLQueryItem(name: "bucket_width", value: "1d"),
            URLQueryItem(name: "limit", value: "31"),
        ] + extra
        if let page { items.append(URLQueryItem(name: "page", value: page)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        return request
    }

    /// `data[].results[].amount.value` is in dollars.
    static func applyCosts(_ buckets: [[String: Any]], to result: inout BilledUsage) {
        for bucket in buckets {
            let start = (bucket["start_time"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            for item in bucket["results"] as? [[String: Any]] ?? [] {
                guard let amount = item["amount"] as? [String: Any],
                      let value = (amount["value"] as? NSNumber)?.doubleValue, value.isFinite
                else { continue }
                result.costUSD += value
                if let start { result.costByDay[start, default: 0] += value }
                // "gpt-6.2-sol, input" → "gpt-6.2-sol"
                if let lineItem = item["line_item"] as? String,
                   let model = lineItem.split(separator: ",").first.map({ String($0).trimmingCharacters(in: .whitespaces) }),
                   !model.isEmpty {
                    result.costByModel[model, default: 0] += value
                }
            }
        }
    }

    static func applyUsage(_ buckets: [[String: Any]], to tokens: inout TokenCounts) {
        for bucket in buckets {
            for item in bucket["results"] as? [[String: Any]] ?? [] {
                let input = LogLineParser.int(item["input_tokens"])
                let cached = min(LogLineParser.int(item["input_cached_tokens"]), input)
                tokens += TokenCounts(input: input - cached, output: LogLineParser.int(item["output_tokens"]), cacheRead: cached)
            }
        }
    }
}
