import Foundation

public enum Provider: String, Codable, CaseIterable, Sendable {
    case openAI, anthropic, google, custom

    public var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .google: "Google"
        case .custom: "Custom"
        }
    }

    /// Live connectors that make sense for this provider, best first.
    public var connectors: [LiveConnector] {
        switch self {
        case .anthropic: [.claudeCodeLogs, .anthropicAPI, .none]
        case .openAI: [.codexLogs, .openAIAPI, .none]
        case .google: [.antigravity, .none]
        case .custom: [.none]
        }
    }
}

public enum Accent: String, Codable, CaseIterable, Sendable {
    case violet, coral, mint, amber, sky
}

/// Where live numbers for a tracker come from.
public enum LiveConnector: String, Codable, CaseIterable, Sendable {
    /// No live source: the tracker shows its manual entries.
    case none
    /// Local Claude Code transcripts in `~/.claude/projects`. Never leaves the Mac.
    case claudeCodeLogs
    /// Local Codex CLI sessions in `~/.codex/sessions`. Never leaves the Mac.
    case codexLogs
    /// Anthropic Usage & Cost Analytics API (needs an Admin key).
    case anthropicAPI
    /// OpenAI organization costs API (needs an Admin key).
    case openAIAPI
    /// Plan quotas from the Antigravity app or `agy` CLI running on this Mac,
    /// read from its loopback-only language server.
    case antigravity

    public var title: String {
        switch self {
        case .none: "Manual"
        case .claudeCodeLogs: "Claude Code"
        case .codexLogs: "Codex CLI"
        case .anthropicAPI: "Admin API"
        case .openAIAPI: "Admin API"
        case .antigravity: "Antigravity"
        }
    }

    /// Name shown as the card title in Live mode, where one ring covers
    /// every model the source reports.
    public var sourceName: String? {
        switch self {
        case .none: nil
        case .claudeCodeLogs: "Claude Code"
        case .codexLogs: "Codex"
        case .anthropicAPI: "Anthropic API"
        case .openAIAPI: "OpenAI API"
        case .antigravity: "Antigravity"
        }
    }

    public var secret: SecretKey? {
        switch self {
        case .anthropicAPI: .anthropicAdmin
        case .openAIAPI: .openAIAdmin
        case .none, .claudeCodeLogs, .codexLogs, .antigravity: nil
        }
    }

    /// Backed by the on-disk log index (`LogUsageStore`).
    public var readsLogs: Bool { self == .claudeCodeLogs || self == .codexLogs }
}

public enum RingDisplay: String, Codable, CaseIterable, Sendable {
    case percent, moneyAndPercent, tokens
}

/// How a limit that won't last is announced.
public enum AlertStyle: String, Codable, CaseIterable, Sendable {
    /// A small drop from the menu bar, or a notification when that's hidden.
    case drop
    case notification, off
}

public enum DataMode: String, Codable, CaseIterable, Sendable {
    case demo, manual, live
}

public enum CurrencyCode: String, Codable, CaseIterable, Sendable {
    case eur = "EUR", usd = "USD", gbp = "GBP"

    public var symbol: String {
        switch self {
        case .eur: "€"
        case .usd: "$"
        case .gbp: "£"
        }
    }

    /// Rough exchange rate to start from; the real one is up to the user.
    public var typicalPerUSD: Double {
        switch self {
        case .eur: 0.92
        case .usd: 1
        case .gbp: 0.79
        }
    }
}

public struct CurrencySettings: Codable, Equatable, Sendable {
    public var code: CurrencyCode
    /// How many units of `code` one US dollar buys. Provider prices are in USD.
    public var perUSD: Double

    public init(code: CurrencyCode = .eur, perUSD: Double = 0.92) {
        self.code = code
        self.perUSD = perUSD
    }

    public func fromUSD(_ usd: Double) -> Double { usd * effectiveRate }
    public func toUSD(_ amount: Double) -> Double { amount / effectiveRate }

    public var effectiveRate: Double {
        code == .usd ? 1 : (perUSD.isFinite && perUSD > 0 ? perUSD : 1)
    }
}

/// One ring on the rail.
public struct Tracker: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var provider: Provider
    public var accent: Accent
    /// Budget per day in the display currency. Longer periods scale it.
    public var dailyBudget: Double
    /// Fallback rates when a model has no published price in `PriceBook`.
    public var rates: TokenRates
    /// Manual mode: typical tokens per day.
    public var manualDailyTokens: TokenCounts
    public var connector: LiveConnector
    public var isVisible: Bool
    /// Live mode with local logs: measure against your typical active day
    /// (last 30 days) instead of `dailyBudget`. Falls back to `dailyBudget`
    /// until there is history.
    public var autoBudget: Bool

    public init(
        id: String, name: String, provider: Provider, accent: Accent,
        dailyBudget: Double, rates: TokenRates, manualDailyTokens: TokenCounts,
        connector: LiveConnector, isVisible: Bool = true, autoBudget: Bool = true
    ) {
        self.autoBudget = autoBudget
        self.id = id
        self.name = name
        self.provider = provider
        self.accent = accent
        self.dailyBudget = dailyBudget
        self.rates = rates
        self.manualDailyTokens = manualDailyTokens
        self.connector = connector
        self.isVisible = isVisible
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Model"
        provider = (try? c.decode(Provider.self, forKey: .provider)) ?? .custom
        accent = (try? c.decode(Accent.self, forKey: .accent)) ?? .sky
        dailyBudget = try c.decodeIfPresent(Double.self, forKey: .dailyBudget) ?? 5
        rates = try c.decodeIfPresent(TokenRates.self, forKey: .rates) ?? .standard(input: 1, output: 5)
        manualDailyTokens = try c.decodeIfPresent(TokenCounts.self, forKey: .manualDailyTokens) ?? .zero
        connector = (try? c.decode(LiveConnector.self, forKey: .connector)) ?? .none
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        autoBudget = try c.decodeIfPresent(Bool.self, forKey: .autoBudget) ?? true
    }
}

public struct Preferences: Codable, Equatable, Sendable {
    public static let currentSchema = 2
    public static let maxTrackers = 5

    public var schemaVersion: Int
    public var trackers: [Tracker]
    public var ringDisplay: RingDisplay
    public var dataMode: DataMode
    public var period: UsagePeriod
    public var currency: CurrencySettings
    /// Demo mode multiplies example rates so small sample token counts read as
    /// visible amounts. Shown to the user as "10× example rates".
    public var demoRateMultiplier: Double
    public var autoHide: Bool
    public var hotKeyEnabled: Bool
    public var launchAtLogin: Bool
    /// Show the most urgent limit next to the menu bar icon (Live mode).
    public var menuBarDetail: Bool
    /// How to say that a plan limit is about to run out.
    public var alertStyle: AlertStyle
    /// The rail on the right screen edge, besides the menu bar panel.
    public var showsRail: Bool
    /// Updated from a version whose home was the rail: say once where it went.
    public var showsMoveNotice: Bool
    /// Vertical centre of the rail, 0 (top) … 1 (bottom).
    public var railPosition: Double
    public var pinnedTrackerID: String?

    public init(
        trackers: [Tracker] = Preferences.defaultTrackers,
        ringDisplay: RingDisplay = .percent,
        dataMode: DataMode = .demo,
        period: UsagePeriod = .today,
        currency: CurrencySettings = CurrencySettings(),
        demoRateMultiplier: Double = 10,
        autoHide: Bool = true,
        hotKeyEnabled: Bool = true,
        launchAtLogin: Bool = false,
        menuBarDetail: Bool = true,
        alertStyle: AlertStyle = .drop,
        showsRail: Bool = false,
        railPosition: Double = 0.5,
        pinnedTrackerID: String? = nil
    ) {
        self.schemaVersion = Preferences.currentSchema
        self.trackers = trackers
        self.ringDisplay = ringDisplay
        self.dataMode = dataMode
        self.period = period
        self.currency = currency
        self.demoRateMultiplier = demoRateMultiplier
        self.autoHide = autoHide
        self.hotKeyEnabled = hotKeyEnabled
        self.launchAtLogin = launchAtLogin
        self.menuBarDetail = menuBarDetail
        self.alertStyle = alertStyle
        self.showsRail = showsRail
        showsMoveNotice = false
        self.railPosition = railPosition
        self.pinnedTrackerID = pinnedTrackerID
    }

    /// Unknown or missing keys fall back to defaults, so older and newer
    /// settings files always load.
    public init(from decoder: any Decoder) throws {
        let d = Preferences()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Preferences.currentSchema
        trackers = (try? c.decode([Tracker].self, forKey: .trackers)) ?? d.trackers
        ringDisplay = (try? c.decode(RingDisplay.self, forKey: .ringDisplay)) ?? d.ringDisplay
        dataMode = (try? c.decode(DataMode.self, forKey: .dataMode)) ?? d.dataMode
        period = (try? c.decode(UsagePeriod.self, forKey: .period)) ?? d.period
        currency = (try? c.decode(CurrencySettings.self, forKey: .currency)) ?? d.currency
        demoRateMultiplier = (try? c.decode(Double.self, forKey: .demoRateMultiplier)) ?? d.demoRateMultiplier
        autoHide = (try? c.decode(Bool.self, forKey: .autoHide)) ?? d.autoHide
        hotKeyEnabled = (try? c.decode(Bool.self, forKey: .hotKeyEnabled)) ?? d.hotKeyEnabled
        launchAtLogin = (try? c.decode(Bool.self, forKey: .launchAtLogin)) ?? d.launchAtLogin
        menuBarDetail = (try? c.decode(Bool.self, forKey: .menuBarDetail)) ?? d.menuBarDetail
        // Up to 1.2 alerts were on or off, and there was always a rail.
        let old = try decoder.container(keyedBy: OldKeys.self)
        let hadAlerts = (try? old.decode(Bool.self, forKey: .limitAlerts)) ?? true
        alertStyle = (try? c.decode(AlertStyle.self, forKey: .alertStyle)) ?? (hadAlerts ? .drop : .off)
        showsRail = (try? c.decode(Bool.self, forKey: .showsRail)) ?? d.showsRail
        showsMoveNotice = (try? c.decode(Bool.self, forKey: .showsMoveNotice)) ?? !c.contains(.showsRail)
        railPosition = (try? c.decode(Double.self, forKey: .railPosition)) ?? d.railPosition
        pinnedTrackerID = try? c.decodeIfPresent(String.self, forKey: .pinnedTrackerID)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, trackers, ringDisplay, dataMode, period, currency, demoRateMultiplier, autoHide, hotKeyEnabled, launchAtLogin
        case menuBarDetail, alertStyle, showsRail, showsMoveNotice, railPosition, pinnedTrackerID
    }

    private enum OldKeys: String, CodingKey { case limitAlerts }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(trackers, forKey: .trackers)
        try c.encode(ringDisplay, forKey: .ringDisplay)
        try c.encode(dataMode, forKey: .dataMode)
        try c.encode(period, forKey: .period)
        try c.encode(currency, forKey: .currency)
        try c.encode(demoRateMultiplier, forKey: .demoRateMultiplier)
        try c.encode(autoHide, forKey: .autoHide)
        try c.encode(hotKeyEnabled, forKey: .hotKeyEnabled)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(menuBarDetail, forKey: .menuBarDetail)
        try c.encode(alertStyle, forKey: .alertStyle)
        try c.encode(showsRail, forKey: .showsRail)
        try c.encode(showsMoveNotice, forKey: .showsMoveNotice)
        try c.encode(railPosition, forKey: .railPosition)
        try c.encodeIfPresent(pinnedTrackerID, forKey: .pinnedTrackerID)
        // Or going back to 1.2 would turn alerts on again.
        var old = encoder.container(keyedBy: OldKeys.self)
        try old.encode(alertStyle != .off, forKey: .limitAlerts)
    }

    public func noticeSeen() -> Preferences {
        var s = self
        s.showsMoveNotice = false
        return s
    }

    /// Returns a copy that is safe to render: finite numbers, bounded ranges,
    /// unique tracker ids, and at least one tracker.
    public func sanitized() -> Preferences {
        var s = self
        func finite(_ v: Double, _ lo: Double, _ hi: Double, _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, lo), hi) : fallback
        }
        var seen = Set<String>()
        s.trackers = trackers.compactMap { tracker in
            guard !tracker.id.isEmpty, seen.insert(tracker.id).inserted else { return nil }
            var t = tracker
            t.name = String(t.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            if t.name.isEmpty { t.name = t.provider.displayName }
            t.dailyBudget = finite(t.dailyBudget, 0, 1_000_000, 5)
            t.rates = t.rates.sanitized()
            if !t.provider.connectors.contains(t.connector) { t.connector = .none }
            // Schema 2 added Antigravity; Google trackers had no live source before.
            if schemaVersion < 2, t.provider == .google, t.connector == .none { t.connector = .antigravity }
            return t
        }
        if s.trackers.isEmpty { s.trackers = Preferences.defaultTrackers }
        s.trackers = Array(s.trackers.prefix(Preferences.maxTrackers))
        s.currency.perUSD = finite(currency.perUSD, 0.0001, 100_000, currency.code.typicalPerUSD)
        s.demoRateMultiplier = finite(demoRateMultiplier, 0.1, 1_000, 10)
        s.railPosition = finite(railPosition, 0, 1, 0.5)
        // A pinned card keeps the rail open, so it must be one that shows.
        if let pinned = pinnedTrackerID, !showsRail || !s.visibleTrackers.contains(where: { $0.id == pinned }) {
            s.pinnedTrackerID = nil
        }
        s.schemaVersion = Preferences.currentSchema
        return s
    }

    public var visibleTrackers: [Tracker] { trackers.filter(\.isVisible) }

    public static let defaultTrackers: [Tracker] = [
        Tracker(
            id: "openai", name: "GPT-6.3 Astra", provider: .openAI, accent: .violet,
            dailyBudget: 2.77,
            rates: TokenRates(input: 8, output: 40, cacheWrite5m: 10, cacheWrite1h: 20, cacheRead: 0.40),
            manualDailyTokens: TokenCounts(input: 120_000, output: 18_000, cacheRead: 300_000),
            connector: .codexLogs
        ),
        Tracker(
            id: "anthropic", name: "Claude Sonnet 5.5", provider: .anthropic, accent: .coral,
            dailyBudget: 3.33,
            rates: TokenRates(input: 2, output: 10, cacheWrite5m: 2.5, cacheWrite1h: 4, cacheRead: 0.10),
            manualDailyTokens: TokenCounts(input: 90_000, output: 30_000, cacheWrite5m: 60_000, cacheRead: 900_000),
            connector: .claudeCodeLogs
        ),
        Tracker(
            id: "google", name: "Gemini Pro", provider: .google, accent: .mint,
            dailyBudget: 4.99,
            rates: TokenRates(input: 2, output: 12, cacheWrite5m: 2, cacheWrite1h: 2, cacheRead: 0.2),
            manualDailyTokens: TokenCounts(input: 150_000, output: 40_000),
            connector: .antigravity
        ),
    ]
}
