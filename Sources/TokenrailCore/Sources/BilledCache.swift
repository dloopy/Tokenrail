import Foundation

/// Remembers what the admin APIs answered, so that refreshing every minute
/// doesn't mean asking every minute.
public struct BilledCache: Sendable {
    public struct Key: Hashable, Sendable {
        var trackerID: String
        var connector: LiveConnector
        var period: UsagePeriod
        /// "Today" is a new question after midnight.
        var day: Date

        public init(tracker: Tracker, period: UsagePeriod, now: Date, calendar: Calendar) {
            trackerID = tracker.id
            connector = tracker.connector
            self.period = period
            day = calendar.startOfDay(for: now)
        }
    }

    private struct Entry {
        var shown: TrackerOutcome
        var lastGood: UsageSample?
        var askAgain: Date
    }

    private var entries: [Key: Entry] = [:]
    /// macOS wasn't allowed to hand over these keys. Asking again, for any
    /// period, would only bring its prompt back.
    private var refused: Set<LiveConnector> = []

    public init() {}

    /// Billed figures only change every few hours.
    static let lifetime: TimeInterval = 10 * 60
    /// Being offline usually ends sooner.
    static let networkRetry: TimeInterval = 60

    /// What to show without asking, or `nil` when it's time to ask.
    public func outcome(for key: Key, now: Date) -> TrackerOutcome? {
        if refused.contains(key.connector) { return .failure(.keychainRefused) }
        return entries[key].flatMap { now < $0.askAgain ? $0.shown : nil }
    }

    /// Records an answer and returns what to show: after a passing problem,
    /// that's the last good figures.
    @discardableResult
    public mutating func record(_ outcome: TrackerOutcome, for key: Key, now: Date) -> TrackerOutcome {
        entries = entries.filter { $0.key.day == key.day }
        var entry = Entry(shown: outcome, lastGood: entries[key]?.lastGood, askAgain: now.addingTimeInterval(Self.lifetime))
        switch outcome {
        case .sample(let sample):
            entry.lastGood = sample
        case .failure(let error):
            if case .network = error { entry.askAgain = now.addingTimeInterval(Self.networkRetry) }
            if error == .keychainRefused { refused.insert(key.connector) }
            if error.isPassing, var sample = entry.lastGood {
                sample.sourceLabel = "Couldn't update · last known"
                entry.shown = .sample(sample)
            }
        case .loading:
            return outcome
        }
        entries[key] = entry
        return entry.shown
    }

    /// Ask about everything again, but keep the last good figures in case
    /// that fails.
    public mutating func expire() {
        refused.removeAll()
        for key in entries.keys { entries[key]?.askAgain = .distantPast }
    }

    /// Another key may belong to another organisation: forget the figures too.
    public mutating func removeAll() {
        refused.removeAll()
        entries.removeAll()
    }
}

extension UsageError {
    /// Likely to go away by itself, without making older figures wrong.
    var isPassing: Bool {
        switch self {
        case .network, .rateLimited, .badResponse: true
        default: false
        }
    }
}
