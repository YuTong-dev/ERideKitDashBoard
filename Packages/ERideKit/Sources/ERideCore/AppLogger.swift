import Foundation
import ERideDomain

/// Thread-safe ring-buffered diagnostic logger with case-insensitive secret registration and regex redaction.
public final class AppLogger: RideLoggerProtocol, @unchecked Sendable {
    public static let shared = AppLogger()

    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let timestamp: Date
        public let category: String
        public let message: String

        public init(id: UUID = UUID(), timestamp: Date = Date(), category: String, message: String) {
            self.id = id
            self.timestamp = timestamp
            self.category = category
            self.message = message
        }
    }

    public var onEntriesUpdated: (@Sendable ([Entry]) -> Void)? {
        get { lock.withLock { _onEntriesUpdated } }
        set { lock.withLock { _onEntriesUpdated = newValue } }
    }

    public var recentEntries: [Entry] {
        lock.withLock { Array(entries.suffix(120)) }
    }

    public var allEntries: [Entry] {
        lock.withLock { entries }
    }

    public var isArchivingEnabled: Bool {
        lock.withLock { _archiveStore != nil }
    }

    public var archiveDirectoryURL: URL? {
        lock.withLock { _archiveStore?.directoryURL }
    }

    public var archiveRetentionDays: Int {
        lock.withLock { _archiveStore?.retentionDays ?? LogArchiveStore.defaultRetentionDays }
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let maxCount: Int
    private var sensitiveTokens: [String] = []
    private var _onEntriesUpdated: (@Sendable ([Entry]) -> Void)?
    private var _archiveStore: LogArchiveStore?
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    private let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let largeRedactionChunkBytes = 64 * 1024

    private static let secretKeyPattern = #"(?:[A-Za-z0-9_]*(?:sn(?:_?hex)?|pwd(?:_?hex)?|auth_?param(?:_?hex)?|key1|api_?key|api_?secret|secret|password|token)|(?:[A-Za-z0-9_]*_)?(?:pass|bearer))"#
    private static let secretAssignmentPrefix = #"(?:""# + secretKeyPattern + #""\s*:|'"# + secretKeyPattern + #"'\s*:|(?<![A-Za-z0-9_])"# + secretKeyPattern + #"\s*[:=])"#

    private static let urlKeyRegex = try? NSRegularExpression(
        pattern: #"([?&](?:[A-Za-z0-9_]*_)?key=)(?!\[REDACTED(?:_KEY|_HEX)?\](?:&|\s|$))([^&\s]+)"#,
        options: .caseInsensitive
    )
    private static let bearerRegex = try? NSRegularExpression(
        pattern: #"((?:Authorization\s*:\s*)?Bearer\s+)(?!\[REDACTED(?:_KEY|_HEX)?\](?:$|[\s,;"'\)\]\}]))([^\s,;"'\)\}\]]+)"#,
        options: .caseInsensitive
    )
    private static let doubleQuotedKeyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)"(?!\[REDACTED(?:_KEY|_HEX)?\]")((?:\\.|[^"\\\r\n])+)""#,
        options: .caseInsensitive
    )
    private static let singleQuotedKeyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)'(?!\[REDACTED(?:_KEY|_HEX)?\]')((?:\\.|[^'\\\r\n])+)'"#,
        options: .caseInsensitive
    )
    private static let unterminatedDoubleQuotedKeyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)"(?!\[REDACTED(?:_KEY|_HEX)?\]$)((?:\\.|[^"\r\n])+)$"#,
        options: [.caseInsensitive, .anchorsMatchLines]
    )
    private static let unterminatedSingleQuotedKeyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)'(?!\[REDACTED(?:_KEY|_HEX)?\]$)((?:\\.|[^'\r\n])+)$"#,
        options: [.caseInsensitive, .anchorsMatchLines]
    )
    private static let keyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)(?!["']?\[REDACTED(?:_KEY|_HEX)?\]["']?(?:$|[\s,;&\)\}\]]))(?!""|'')(?!["'](?:$|[\s,;&\)\}\]]))((?:\[REDACTED(?:_KEY|_HEX)?\]|[^\s,;&\)\}\]])+)"#,
        options: .caseInsensitive
    )
    private static let hex64Regex = try? NSRegularExpression(
        pattern: #"(?<![0-9a-fA-F-])[0-9a-fA-F]{64}(?![0-9a-fA-F-])"#,
        options: []
    )
    private static let hex32Regex = try? NSRegularExpression(
        pattern: #"(?<![0-9a-fA-F-])[0-9a-fA-F]{32}(?![0-9a-fA-F-])"#,
        options: []
    )

    public init(maxCount: Int = 600) {
        self.maxCount = max(1, maxCount)
    }

    public convenience init(
        maxCount: Int = 600,
        archiveStore: LogArchiveStore,
        preloadRecentCount: Int = 300,
        referenceDate: Date = Date()
    ) {
        self.init(maxCount: maxCount)
        _ = attachArchiveStore(archiveStore, preloadRecentCount: preloadRecentCount, referenceDate: referenceDate)
    }

    /// Attaches a rolling daily disk archive (default: 7 days under `<Documents>/eridekit_logs`),
    /// prunes expired archives, and preloads recent entries from previous runs into the ring buffer.
    @discardableResult
    public func enableDiskArchiving(
        directory: URL? = nil,
        retentionDays: Int = LogArchiveStore.defaultRetentionDays,
        maxBytesPerDay: UInt64 = LogArchiveStore.defaultMaxBytesPerDay,
        preloadRecentCount: Int = 300,
        timeZone: TimeZone = .autoupdatingCurrent,
        referenceDate: Date = Date()
    ) -> Int {
        let store = LogArchiveStore(
            directory: directory,
            retentionDays: retentionDays,
            maxBytesPerDay: maxBytesPerDay,
            timeZone: timeZone
        )
        return attachArchiveStore(store, preloadRecentCount: preloadRecentCount, referenceDate: referenceDate)
    }

    @discardableResult
    private func attachArchiveStore(
        _ store: LogArchiveStore,
        preloadRecentCount: Int,
        referenceDate: Date
    ) -> Int {
        let previousStore = lock.withLock { _archiveStore }
        previousStore?.flush()

        let preloadCap = max(0, min(preloadRecentCount, maxCount))
        let rawPreloaded: [Entry]
        if preloadCap > 0 {
            rawPreloaded = store.loadRecentEntries(limit: preloadCap, referenceDate: referenceDate)
        } else {
            _ = store.pruneExpired(referenceDate: referenceDate)
            rawPreloaded = []
        }
        let tokens = snapshotSortedSecrets()
        let preloaded = rawPreloaded.map { entry in
            Entry(
                id: entry.id,
                timestamp: entry.timestamp,
                category: entry.category,
                message: Self.redact(entry.message, tokens: tokens)
            )
        }

        // Enqueue early entries inside `lock` (`AppLogger.lock -> LogArchiveStore.bufferLock`,
        // strictly non-blocking and deadlock-free) so early entries are always persisted ahead of
        // any concurrent `log(...)` calls that observe the newly attached store.
        let (snapshot, callback): ([Entry], (@Sendable ([Entry]) -> Void)?) = lock.withLock {
            let early = _archiveStore == nil ? entries : []
            _archiveStore = store
            var combined = preloaded
            combined.append(contentsOf: early)
            if combined.count > maxCount {
                combined.removeFirst(combined.count - maxCount)
            }
            entries = combined
            if !early.isEmpty {
                store.enqueueBatch(early)
            }
            return (Array(entries.suffix(120)), _onEntriesUpdated)
        }

        callback?(snapshot)
        return preloaded.count
    }

    public func registerSecret(_ secret: String) {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return }
        lock.withLock {
            let exists = sensitiveTokens.contains {
                $0.caseInsensitiveCompare(trimmed) == .orderedSame
            }
            if !exists {
                sensitiveTokens.append(trimmed)
            }
        }
    }

    public func log(_ message: String, category: String = "APP") {
        log(message, category: category, at: Date())
    }

    public func log(_ message: String, category: String = "APP", at timestamp: Date) {
        let redacted = redact(message)
        let entry = Entry(id: UUID(), timestamp: timestamp, category: category, message: redacted)
        // Enqueue inside `lock` (`AppLogger.lock -> LogArchiveStore.bufferLock`, non-blocking)
        // so on-disk order strictly matches ring-buffer order and `clearAllArchives()` never
        // races with a pre-clear `log()` resurrecting entries after disk wipe.
        let (snapshot, callback): ([Entry], (@Sendable ([Entry]) -> Void)?) = lock.withLock {
            entries.append(entry)
            if entries.count > maxCount {
                entries.removeFirst(entries.count - maxCount)
            }
            _archiveStore?.enqueue(entry)
            return (Array(entries.suffix(120)), _onEntriesUpdated)
        }
        callback?(snapshot)
    }

    public func exportText() -> String {
        lock.withLock {
            entries.map { entry in
                "[\(timeFormatter.string(from: entry.timestamp))] [\(entry.category)] \(entry.message)"
            }.joined(separator: "\n")
        }
    }

    public func clear() {
        let callback: (@Sendable ([Entry]) -> Void)? = lock.withLock {
            entries.removeAll()
            return _onEntriesUpdated
        }
        callback?([])
    }

    public func flushArchive() {
        let archive = lock.withLock { _archiveStore }
        archive?.flush()
    }

    public func archivedDays(referenceDate: Date = Date()) -> [LogArchiveDay] {
        let archive = lock.withLock { _archiveStore }
        return archive?.listArchives(referenceDate: referenceDate) ?? []
    }

    public func archiveFileURL(dateKey: String) -> URL? {
        let archive = lock.withLock { _archiveStore }
        return archive?.archiveFileURL(dateKey: dateKey)
    }

    public func archiveDateKey(for date: Date = Date()) -> String {
        let archive = lock.withLock { _archiveStore }
        if let archive {
            return archive.dateKey(for: date)
        }
        return lock.withLock {
            dayKeyFormatter.string(from: date)
        }
    }

    public func readArchiveText(dateKey: String) -> String {
        let (archive, tokens) = lock.withLock {
            (_archiveStore, sensitiveTokens.sorted { $0.count > $1.count })
        }
        guard let raw = archive?.readArchiveText(dateKey: dateKey), !raw.isEmpty else {
            return ""
        }
        return Self.redactLargeText(raw, tokens: tokens)
    }

    public func exportAllArchivesText(referenceDate: Date = Date()) -> String {
        let (archive, tokens) = lock.withLock {
            (_archiveStore, sensitiveTokens.sorted { $0.count > $1.count })
        }
        guard let archive else {
            return exportText()
        }
        return archive.exportAllText(referenceDate: referenceDate) { section in
            Self.redactLargeText(section, tokens: tokens)
        }
    }

    public func deleteArchive(dateKey: String) {
        let archive = lock.withLock { _archiveStore }
        archive?.deleteArchive(dateKey: dateKey)
    }

    public func clearAllArchives() {
        let (callback, archive): ((@Sendable ([Entry]) -> Void)?, LogArchiveStore?) = lock.withLock {
            entries.removeAll()
            return (_onEntriesUpdated, _archiveStore)
        }
        archive?.clearAll()
        callback?([])
    }

    public func redact(_ text: String) -> String {
        let tokens = snapshotSortedSecrets()
        return Self.redact(text, tokens: tokens)
    }

    private func snapshotSortedSecrets() -> [String] {
        lock.withLock {
            sensitiveTokens.sorted { $0.count > $1.count }
        }
    }

    private static func redactLargeText(_ text: String, tokens: [String]) -> String {
        guard !text.isEmpty else { return "" }
        if text.utf8.count <= largeRedactionChunkBytes || tokens.contains(where: { $0.contains("\n") }) {
            return autoreleasepool {
                redact(text, tokens: tokens)
            }
        }

        let lines = text.components(separatedBy: "\n")
        var redactedChunks: [String] = []
        var chunkLines: [String] = []
        var chunkBytes = 0

        for line in lines {
            let lineBytes = line.utf8.count + 1
            if !chunkLines.isEmpty && chunkBytes + lineBytes > largeRedactionChunkBytes {
                let chunk = chunkLines.joined(separator: "\n")
                redactedChunks.append(autoreleasepool { redact(chunk, tokens: tokens) })
                chunkLines.removeAll(keepingCapacity: true)
                chunkBytes = 0
            }
            chunkLines.append(line)
            chunkBytes += lineBytes
        }
        if !chunkLines.isEmpty {
            let chunk = chunkLines.joined(separator: "\n")
            redactedChunks.append(autoreleasepool { redact(chunk, tokens: tokens) })
        }
        return redactedChunks.joined(separator: "\n")
    }

    private static func redact(_ text: String, tokens: [String]) -> String {
        var out = text
        for token in tokens {
            out = out.replacingOccurrences(
                of: token,
                with: "[REDACTED_KEY]",
                options: .caseInsensitive
            )
        }
        if let urlKeyRegex = Self.urlKeyRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = urlKeyRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1[REDACTED]"
            )
        }
        if let doubleQuotedRegex = Self.doubleQuotedKeyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = doubleQuotedRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: #"$1"[REDACTED]""#
            )
        }
        if let singleQuotedRegex = Self.singleQuotedKeyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = singleQuotedRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1'[REDACTED]'"
            )
        }
        if let unterminatedDoubleRegex = Self.unterminatedDoubleQuotedKeyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = unterminatedDoubleRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: #"$1"[REDACTED]""#
            )
        }
        if let unterminatedSingleRegex = Self.unterminatedSingleQuotedKeyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = unterminatedSingleRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1'[REDACTED]'"
            )
        }
        if let keyValueRegex = Self.keyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = keyValueRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1[REDACTED]"
            )
        }
        if let bearerRegex = Self.bearerRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = bearerRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1[REDACTED]"
            )
        }
        if let hex64Regex = Self.hex64Regex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = hex64Regex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "[REDACTED_HEX]"
            )
        }
        if let hex32Regex = Self.hex32Regex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = hex32Regex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "[REDACTED_HEX]"
            )
        }
        return out
    }
}
