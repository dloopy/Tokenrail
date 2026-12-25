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

    public var topModel: String? { costByModel.max { $0.value < $1.value }?.key }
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

/// UTC-midnight range that covers `interval`, as the admin APIs bucket by UTC day.
func utcDayRange(covering interval: DateInterval) -> (start: Date, end: Date) {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    let start = utc.startOfDay(for: interval.start)
    let endDay = utc.startOfDay(for: interval.end)
    let end = utc.date(byAdding: .day, value: 1, to: endDay) ?? interval.end
    return (start, end)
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

    public func fetch(_ interval: DateInterval) async throws -> BilledUsage {
        let range = utcDayRange(covering: interval)
        var result = BilledUsage()
        try await paginate(endpoint: "cost", range: range) { page in
            try Self.applyCostPage(page, to: &result)
        }
        // Token counts are a nice-to-have; cost is what the ring shows.
        try? await paginate(endpoint: "usage", range: range) { page in
            try Self.applyUsagePage(page, to: &result)
        }
        return result
    }

    private func paginate(endpoint: String, range: (start: Date, end: Date), apply: (Data) throws -> Void) async throws {
        var page: String?
        for _ in 0..<20 { // Hard stop: never loop forever on a misbehaving cursor.
            let (data, response) = try await transport.get(request(endpoint: endpoint, range: range, page: page))
            try HTTPStatus.check(response, notFound: "Analytics API isn't enabled for this organization")
            try apply(data)
            guard let next = Self.nextPage(data) else { return }
            page = next
        }
    }

    func request(endpoint: String, range: (start: Date, end: Date), page: String?) -> URLRequest {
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

    static func nextPage(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["has_more"] as? Bool == true,
              let next = object["next_page"] as? String, !next.isEmpty
        else { return nil }
        return next
    }

    /// `data[].cost.amount` is a decimal string in **cents**.
    static func applyCostPage(_ data: Data, to result: inout BilledUsage) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]]
        else { throw UsageError.badResponse }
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

    static func applyUsagePage(_ data: Data, to result: inout BilledUsage) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]]
        else { throw UsageError.badResponse }
        for row in rows {
            guard let usage = row["usage"] as? [String: Any] else { continue }
            let creation = usage["cache_creation"] as? [String: Any]
            result.tokens += TokenCounts(
                input: LogLineParser.int(usage["uncached_input_tokens"]),
                output: LogLineParser.int(usage["output_tokens"]),
                cacheWrite5m: LogLineParser.int(creation?["ephemeral_5m_input_tokens"]),
                cacheWrite1h: LogLineParser.int(creation?["ephemeral_1h_input_tokens"]),
                cacheRead: LogLineParser.int(usage["cache_read_input_tokens"])
            )
            result.hasTokens = true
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

    public func fetch(_ interval: DateInterval) async throws -> BilledUsage {
        let range = utcDayRange(covering: interval)
        var result = BilledUsage()
        try await paginate(path: "costs", range: range, extra: [URLQueryItem(name: "group_by", value: "line_item")]) { page in
            try Self.applyCostPage(page, to: &result)
        }
        try? await paginate(path: "usage/completions", range: range, extra: []) { page in
            try Self.applyUsagePage(page, to: &result)
        }
        return result
    }

    private func paginate(path: String, range: (start: Date, end: Date), extra: [URLQueryItem], apply: (Data) throws -> Void) async throws {
        var page: String?
        for _ in 0..<20 {
            let (data, response) = try await transport.get(request(path: path, range: range, extra: extra, page: page))
            try HTTPStatus.check(response, notFound: "Usage API isn't available for this organization")
            try apply(data)
            guard let next = AnthropicAnalyticsClient.nextPage(data) else { return }
            page = next
        }
    }

    func request(path: String, range: (start: Date, end: Date), extra: [URLQueryItem], page: String?) -> URLRequest {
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
    static func applyCostPage(_ data: Data, to result: inout BilledUsage) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buckets = object["data"] as? [[String: Any]]
        else { throw UsageError.badResponse }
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

    static func applyUsagePage(_ data: Data, to result: inout BilledUsage) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buckets = object["data"] as? [[String: Any]]
        else { throw UsageError.badResponse }
        for bucket in buckets {
            for item in bucket["results"] as? [[String: Any]] ?? [] {
                let input = LogLineParser.int(item["input_tokens"])
                let cached = min(LogLineParser.int(item["input_cached_tokens"]), input)
                result.tokens += TokenCounts(input: input - cached, output: LogLineParser.int(item["output_tokens"]), cacheRead: cached)
                result.hasTokens = true
            }
        }
    }
}
