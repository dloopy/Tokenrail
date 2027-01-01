import Foundation

/// Quarter-hour × model × project token aggregate. The persisted index holds
/// only these, so no transcript content is ever written to disk by this app.
public struct UsageBucket: Codable, Hashable, Sendable {
    /// Every time zone's midnight falls on a quarter of an hour, so days
    /// always split between two buckets, never inside one.
    static let length = 900.0

    public var kind: LogKind
    /// Quarter hours since 1970-01-01T00:00Z.
    public var quarter: Int32
    /// Model id, marked by `PriceBook.pricedID` if its requests cost more.
    public var model: String
    public var tokens: TokenCounts
    /// Name of the project folder, when the log says where it ran.
    public var project: String? = nil

    static func quarter(at seconds: Double) -> Int32 { Int32(clamping: Int64(floor(min(max(seconds, 0), 4e9) / length))) }
    var start: Date { Date(timeIntervalSince1970: Double(quarter) * Self.length) }
}

/// Incremental, crash-safe index over local CLI transcripts.
///
/// * Files are append-only JSONL, so each file keeps a byte cursor and later
///   refreshes read only the new tail.
/// * Files are memory-mapped and scanned with `memchr`/`memmem`; JSON is parsed
///   only for lines that contain a usage marker.
/// * On first sight of a large file, a binary search on timestamps skips
///   everything older than the window (some transcripts are several GB).
/// * The index is pruned to `windowDays` and saved atomically with 0600
///   permissions.
public actor LogUsageStore {
    public struct Progress: Sendable {
        public var fraction: Double
        public var isInitialIndex: Bool
    }

    struct Key: Hashable, Codable {
        var kind: LogKind
        var quarter: Int32
        var model: String
        var project: String?
    }

    struct Cursor: Codable, Equatable {
        /// Bytes consumed. For compressed files, in decompressed bytes.
        var offset: UInt64
        var fileID: UInt64
        var codex: CodexFileState?
        /// Compressed files: on-disk size when last decoded. They can't be
        /// read from an offset, so any growth means decoding them again.
        var sourceSize: UInt64?
    }

    struct State: Codable, Equatable {
        /// 2 added projects. 3 changed to quarter hours, priced model ids,
        /// Codex event identities and the last activity.
        static let version = 3
        var version = State.version
        var cursors: [String: Cursor] = [:]
        var buckets: [Key: TokenCounts] = [:]
        /// FNV-1a hash of dedupe key → quarter, so old entries can be pruned.
        var seen: [UInt64: Int32] = [:]
        /// When each tool last used tokens, seconds since 1970.
        var lastActivity: [String: Double] = [:]

        enum CodingKeys: String, CodingKey { case version, cursors, buckets, seenKeys, seenQuarters, lastActivity }

        init() {}

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version)
            cursors = try c.decode([String: Cursor].self, forKey: .cursors)
            let list = try c.decode([UsageBucket].self, forKey: .buckets)
            buckets = Dictionary(list.map { (Key(kind: $0.kind, quarter: $0.quarter, model: $0.model, project: $0.project), $0.tokens) }, uniquingKeysWith: +)
            let keys = try c.decode([UInt64].self, forKey: .seenKeys)
            let quarters = try c.decode([Int32].self, forKey: .seenQuarters)
            seen = Dictionary(zip(keys, quarters), uniquingKeysWith: max)
            lastActivity = try c.decode([String: Double].self, forKey: .lastActivity)
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(version, forKey: .version)
            try c.encode(cursors, forKey: .cursors)
            try c.encode(buckets.map { UsageBucket(kind: $0.key.kind, quarter: $0.key.quarter, model: $0.key.model, tokens: $0.value, project: $0.key.project) }, forKey: .buckets)
            try c.encode(Array(seen.keys), forKey: .seenKeys)
            try c.encode(Array(seen.values), forKey: .seenQuarters)
            try c.encode(lastActivity, forKey: .lastActivity)
        }
    }

    private let roots: [LogKind: URL]
    private let indexURL: URL?
    private let windowDays: Int
    private var state = State()
    private var loaded = false
    private var running: Task<Void, Never>?
    private let listeners = Listeners()

    /// Everyone waiting for the scan hears how far it is, also those who
    /// joined halfway.
    private final class Listeners: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [@Sendable (Progress) -> Void] = []
        func add(_ listener: @escaping @Sendable (Progress) -> Void) { lock.withLock { all.append(listener) } }
        func removeAll() { lock.withLock { all.removeAll() } }
        func tell(_ progress: Progress) { for listener in lock.withLock({ all }) { listener(progress) } }
    }

    /// There are numbers to show: a saved index was loaded or a scan is done.
    public private(set) var hasIndex = false
    /// The logs have been read since launch, so nothing recent is missing.
    public private(set) var hasScanned = false

    /// - Parameters:
    ///   - roots: Directory to scan per log kind. Missing directories are fine.
    ///   - indexURL: Where to persist the aggregate index; `nil` keeps it in memory.
    ///   - windowDays: How much history to keep (the longest period is 30 days).
    public init(roots: [LogKind: URL], indexURL: URL?, windowDays: Int = 32) {
        // Some people keep `~/.claude` in a dotfiles folder. Links inside the
        // roots are still skipped.
        self.roots = roots.mapValues { $0.resolvingSymlinksInPath() }
        self.indexURL = indexURL
        self.windowDays = windowDays
    }

    public static func defaultRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [LogKind: URL] {
        [
            .claudeCode: home.appending(path: ".claude/projects", directoryHint: .isDirectory),
            .codex: home.appending(path: ".codex/sessions", directoryHint: .isDirectory),
        ]
    }

    public func rootExists(_ kind: LogKind) -> Bool {
        guard let url = roots[kind] else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// When `kind` last used tokens on this Mac. Until the logs have been read
    /// it may have been a moment ago, so that's the answer.
    public func lastActivity(kind: LogKind, now: Date) -> Date? {
        guard hasScanned else { return now }
        return state.lastActivity[kind.rawValue].map(Date.init(timeIntervalSince1970:))
    }

    /// Scans for new data. Concurrent callers share one in-flight scan.
    public func refresh(now: Date = Date(), progress: (@Sendable (Progress) -> Void)? = nil) async {
        load()
        if let progress { listeners.add(progress) }
        if let running {
            await running.value
            return
        }
        let snapshot = state
        let roots = roots
        let since = now.timeIntervalSince1970 - Double(windowDays) * 86_400
        let listeners = listeners
        let task = Task.detached(priority: .utility) { () -> State in
            var working = snapshot
            Scanner.scan(roots: roots, since: since, state: &working, progress: { listeners.tell($0) })
            Scanner.prune(&working, since: since)
            return working
        }
        running = Task { [weak self] in
            let result = await task.value
            await self?.finish(with: result)
        }
        await running?.value
    }

    private func finish(with result: State) {
        let changed = state != result
        state = result
        running = nil
        listeners.removeAll()
        hasIndex = true
        hasScanned = true
        if changed { saveToDisk() }
    }

    /// Latest plan limits across indexed files of `kind`.
    public func planLimits(kind: LogKind) -> PlanLimits? {
        let prefix = "\(kind.rawValue):"
        let found = state.cursors.filter { $0.key.hasPrefix(prefix) }.compactMap { $0.value.codex?.limits }
            .sorted { $0.observedAt ?? 0 < $1.observedAt ?? 0 }
        return found.dropFirst().reduce(found.first) { $0?.merging($1) }
    }

    /// Aggregated buckets of `kind` that overlap `interval`.
    public func buckets(kind: LogKind, in interval: DateInterval) -> [UsageBucket] {
        let first = UsageBucket.quarter(at: interval.start.timeIntervalSince1970)
        let last = UsageBucket.quarter(at: interval.end.timeIntervalSince1970)
        return state.buckets.compactMap { key, tokens in
            guard key.kind == kind, key.quarter >= first, key.quarter <= last else { return nil }
            return UsageBucket(kind: key.kind, quarter: key.quarter, model: key.model, tokens: tokens, project: key.project)
        }
    }

    // MARK: Persistence

    /// Loads the saved index, once. Enough to show the numbers from last time
    /// while the first scan runs.
    public func load() {
        guard !loaded else { return }
        loaded = true
        guard let indexURL, let data = try? Data(contentsOf: indexURL) else { return }
        guard let decoded = try? PropertyListDecoder().decode(State.self, from: data),
              decoded.version == State.version
        else { return } // Unreadable or old index: rebuild from scratch.
        state = decoded
        hasIndex = true
    }

    private func saveToDisk() {
        guard let indexURL else { return }
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(state)
            try SecureFile.write(data, to: indexURL)
        } catch {
            // The index is a cache; failing to save only costs a rescan.
        }
    }
}

// MARK: - Scanning (runs off the actor, on a utility thread)

extension LogUsageStore {
    enum Scanner {
        static let seekThreshold: UInt64 = 8 << 20
        /// Decoded logs live in memory, up to 1 GiB each: a few at a time.
        private static let decoding = DispatchSemaphore(value: 2)

        struct Job {
            var kind: LogKind
            var url: URL
            var size: UInt64
            var fileID: UInt64
            /// First folder under the log root. Claude Code names it after
            /// the directory the session started in.
            var sessionFolder: String?
            var isCompressed: Bool { url.pathExtension == "zst" }
        }

        /// Bytes still to read for `job` given its cursor.
        static func pending(_ job: Job, _ cursor: Cursor) -> UInt64 {
            if job.isCompressed { return job.size == cursor.sourceSize ? 0 : job.size }
            return job.size > cursor.offset ? job.size - cursor.offset : 0
        }

        /// Files are scanned in parallel (each file is independent and the
        /// work is page-fault bound), then merged in a fixed order so that
        /// de-duplication is deterministic.
        static func scan(roots: [LogKind: URL], since: Double, state: inout State, progress: (@Sendable (Progress) -> Void)?) {
            let isInitial = state.cursors.isEmpty
            let jobs = roots.flatMap { kind, root in listFiles(kind: kind, root: root, since: since) }
                .sorted { $0.size > $1.size } // big files first balances the workers

            var initial: [Cursor] = []
            var total: UInt64 = 0
            for job in jobs {
                var cursor = state.cursors[cursorKey(job)] ?? Cursor(offset: 0, fileID: job.fileID, codex: nil)
                let shrunk = job.isCompressed ? (cursor.sourceSize ?? 0) > job.size : cursor.offset > job.size
                if cursor.fileID != job.fileID || shrunk {
                    // Replaced or truncated: start over for this path.
                    cursor = Cursor(offset: 0, fileID: job.fileID, codex: nil)
                }
                initial.append(cursor)
                total += pending(job, cursor)
            }
            progress?(Progress(fraction: 0, isInitialIndex: isInitial))

            let starts = initial // immutable copies for the workers
            let pending = total
            let results = ScanResults(count: jobs.count)
            DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
                let job = jobs[index]
                var cursor = starts[index]
                let work = Scanner.pending(job, cursor)
                guard work > 0 else {
                    results.store(index, cursor: cursor, events: [])
                    return
                }
                let events = autoreleasepool { scanFile(job, since: since, cursor: &cursor) }
                let fraction = results.store(index, cursor: cursor, events: events, bytes: work, of: pending)
                if let fraction { progress?(Progress(fraction: min(fraction, 1), isInitialIndex: isInitial)) }
            }

            var projectNames: [[String?]: String?] = [:]
            for (index, job) in jobs.enumerated() {
                let (cursor, events) = results.take(index)
                state.cursors[cursorKey(job)] = cursor
                for event in events {
                    let origin = [event.cwd, job.sessionFolder]
                    let project = projectNames[origin] ?? ProjectNaming.name(cwd: event.cwd, sessionFolder: job.sessionFolder)
                    projectNames[origin] = .some(project)
                    record(event, kind: job.kind, project: project, state: &state)
                }
            }
            // Forget cursors for files that vanished or fell out of the window.
            let live = Set(jobs.map(cursorKey))
            state.cursors = state.cursors.filter { live.contains($0.key) }
            progress?(Progress(fraction: 1, isInitialIndex: isInitial))
        }

        /// Lock-protected result slots shared by the scanning workers.
        final class ScanResults: @unchecked Sendable {
            private let lock = NSLock()
            private var cursors: [Cursor?]
            private var events: [[LogUsageEvent]]
            private var done: UInt64 = 0
            private var lastReport = 0.0

            init(count: Int) {
                cursors = Array(repeating: nil, count: count)
                events = Array(repeating: [], count: count)
            }

            /// Returns a progress fraction when it moved enough to report.
            @discardableResult
            func store(_ index: Int, cursor: Cursor, events found: [LogUsageEvent], bytes: UInt64 = 0, of total: UInt64 = 0) -> Double? {
                lock.withLock {
                    cursors[index] = cursor
                    events[index] = found
                    done += bytes
                    guard total > 0 else { return nil }
                    let fraction = Double(done) / Double(total)
                    guard fraction - lastReport > 0.01 else { return nil }
                    lastReport = fraction
                    return fraction
                }
            }

            func take(_ index: Int) -> (Cursor, [LogUsageEvent]) {
                lock.withLock { (cursors[index]!, events[index]) }
            }
        }

        static func cursorKey(_ job: Job) -> String { "\(job.kind.rawValue):\(job.url.path)" }

        static func listFiles(kind: LogKind, root: URL, since: Double) -> [Job] {
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys,
                options: [.skipsPackageDescendants]
            ) else { return [] }

            var jobs: [Job] = []
            for case let url as URL in enumerator
            where url.pathExtension == "jsonl" || url.lastPathComponent.hasSuffix(".jsonl.zst") {
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let modified = values.contentModificationDate,
                      modified.timeIntervalSince1970 >= since,
                      let size = values.fileSize, size > 0
                else { continue }
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                let fileID = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                let parts = url.pathComponents
                let folder = kind == .claudeCode && enumerator.level > 1 ? parts[parts.count - enumerator.level] : nil
                jobs.append(Job(kind: kind, url: url, size: UInt64(size), fileID: fileID, sessionFolder: folder))
            }
            return jobs
        }

        static func scanFile(_ job: Job, since: Double, cursor: inout Cursor) -> [LogUsageEvent] {
            guard let mapped = try? Data(contentsOf: job.url, options: [.alwaysMapped]) else { return [] }
            let data: Data
            if job.isCompressed {
                decoding.wait()
                defer { decoding.signal() }
                // Set even if decoding fails, so a damaged file isn't tried
                // again every minute, only when it changes.
                cursor.sourceSize = job.size
                guard let decoded = try? mapped.withUnsafeBytes({ try Zstd.decompress($0) }) else { return [] }
                data = decoded
            } else {
                data = mapped
            }
            var found: [LogUsageEvent] = []
            /// Streamed messages repeat; the last line has the full output.
            var indexByKey: [String: Int] = [:]
            let markers = job.kind.markers
            var codexState = cursor.codex ?? CodexFileState()

            let newOffset: Int = data.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return Int(cursor.offset) }
                let end = raw.count
                var position = Int(min(cursor.offset, UInt64(end)))

                if position == 0, job.kind == .claudeCode, UInt64(end) > seekThreshold {
                    position = seekStart(base: base, count: end, since: since)
                }

                while position < end {
                    guard let newline = memchr(base + position, 0x0A, end - position) else { break }
                    let lineEnd = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(newline))
                    let length = lineEnd - position
                    if length > 0 {
                        let line = base + position
                        if markers.contains(where: { marker in
                            marker.withUnsafeBytes { memmem(line, length, $0.baseAddress, marker.count) != nil }
                        }) {
                            let bytes = Data(bytes: line, count: length)
                            let event: LogUsageEvent? = switch job.kind {
                            case .claudeCode: LogLineParser.parseClaudeCode(bytes)
                            case .codex: LogLineParser.parseCodex(bytes, state: &codexState)
                            }
                            if let event, event.timestamp >= since {
                                if let key = event.dedupeKey, let earlier = indexByKey[key] {
                                    if event.tokens.output > found[earlier].tokens.output { found[earlier].tokens = event.tokens }
                                } else {
                                    if let key = event.dedupeKey { indexByKey[key] = found.count }
                                    found.append(event)
                                }
                            }
                        }
                    }
                    position = lineEnd + 1
                }
                return position
            }
            cursor.offset = UInt64(newOffset)
            if job.kind == .codex { cursor.codex = codexState }
            return found
        }

        /// Finds a line start at or before the first line whose timestamp is
        /// `>= since`, assuming lines are roughly chronological. Errs early:
        /// anything older is filtered per event anyway.
        static func seekStart(base: UnsafeRawPointer, count: Int, since: Double) -> Int {
            let margin = 3_600.0
            var low = 0
            var high = count
            for _ in 0..<48 where high - low > (1 << 20) {
                let mid = low + (high - low) / 2
                guard let newline = memchr(base + mid, 0x0A, count - mid) else { high = mid; continue }
                var lineStart = base.distance(to: UnsafeRawPointer(newline)) + 1
                var stamp: Double?
                var probes = 0
                while stamp == nil, lineStart < count, probes < 16 {
                    let remaining = count - lineStart
                    let next = memchr(base + lineStart, 0x0A, remaining)
                    let lineEnd = next.map { base.distance(to: UnsafeRawPointer($0)) } ?? count
                    stamp = LogLineParser.quickTimestamp(UnsafeRawBufferPointer(start: base + lineStart, count: lineEnd - lineStart))
                    if stamp == nil { lineStart = lineEnd + 1 }
                    probes += 1
                }
                guard let stamp else { high = mid; continue }
                if stamp < since - margin {
                    low = base.distance(to: UnsafeRawPointer(newline)) + 1
                } else {
                    high = mid
                }
            }
            return low
        }

        static func record(_ event: LogUsageEvent, kind: LogKind, project: String?, state: inout State) {
            let quarter = UsageBucket.quarter(at: event.timestamp)
            state.lastActivity[kind.rawValue] = max(state.lastActivity[kind.rawValue] ?? 0, event.timestamp)
            if let key = event.dedupeKey {
                let hash = fnv1a(key)
                guard state.seen[hash] == nil else { return }
                state.seen[hash] = quarter
            }
            state.buckets[Key(kind: kind, quarter: quarter, model: event.model, project: project), default: .zero] += event.tokens
        }

        static func prune(_ state: inout State, since: Double) {
            let cutoff = UsageBucket.quarter(at: since)
            state.buckets = state.buckets.filter { $0.key.quarter >= cutoff }
            state.seen = state.seen.filter { $0.value >= cutoff }
        }

        static func fnv1a(_ string: String) -> UInt64 {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01B3
            }
            return hash
        }
    }
}
