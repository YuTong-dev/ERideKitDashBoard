import Darwin
import Foundation

/// Metadata describing a single daily on-disk diagnostic log archive (`eride-YYYY-MM-DD.log`).
public struct LogArchiveDay: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { dateKey }
    /// Local calendar day key formatted as `yyyy-MM-dd`.
    public let dateKey: String
    /// Full file URL on disk for this daily archive.
    public let fileURL: URL
    /// Current file size in bytes.
    public let byteSize: UInt64
    /// Last modification timestamp of the archive file.
    public let modifiedAt: Date

    public init(dateKey: String, fileURL: URL, byteSize: UInt64, modifiedAt: Date) {
        self.dateKey = dateKey
        self.fileURL = fileURL
        self.byteSize = byteSize
        self.modifiedAt = modifiedAt
    }
}

/// Crash-safe, rolling daily disk archive for already-redacted diagnostic logs.
///
/// Key safety properties:
/// - Pure POSIX Darwin I/O (`open`/`write`/`read`/`lseek`/`close`) with zero `FileHandle` ObjC exception hazards.
/// - Background coalesced append via a serial queue with strict `ioLock -> bufferLock` lock order (zero `queue.sync`).
/// - Automatic 7-day rolling retention pruning across day, month, year, and leap-year boundaries.
/// - Per-day byte cap with atomic UTF-8 / line-boundary safe trimming.
/// - Strict `yyyy-MM-dd` validation preventing path traversal and leaving unrelated directory files untouched.
public final class LogArchiveStore: @unchecked Sendable {
    public static let defaultRetentionDays: Int = 7
    public static let maxRetentionDays: Int = 3650
    public static let defaultMaxBytesPerDay: UInt64 = 2 * 1024 * 1024
    public static let defaultDirectoryName: String = "eridekit_logs"

    private static let filePrefix = "eride-"
    private static let fileSuffix = ".log"
    private static let maxPendingEntries = 4096
    private static let truncationNoticePrefix = "--- [日志过长，已自动截断较早记录] ---"
    private static let truncationNoticeLine = "--- [日志过长，已自动截断较早记录] ---\n"

    public let directoryURL: URL
    public let retentionDays: Int
    public let maxBytesPerDay: UInt64
    public let timeZone: TimeZone

    private let ioQueue = DispatchQueue(label: "com.eridekit.core.logArchiveIO", qos: .utility)
    private let ioLock = NSLock()
    private let bufferLock = NSLock()

    // Protected strictly by bufferLock
    private var pendingEntries: [AppLogger.Entry] = []
    private var flushScheduled: Bool = false

    // Protected strictly by ioLock
    private var lastPrunedDateKey: String?
    private var didPrepareDirectory: Bool = false
    private let calendar: Calendar
    private let dateKeyFormatter: DateFormatter
    private let entryTimestampFormatter: DateFormatter

    public static func defaultArchiveDirectory() -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(defaultDirectoryName, isDirectory: true)
    }

    public init(
        directory: URL? = nil,
        retentionDays: Int = LogArchiveStore.defaultRetentionDays,
        maxBytesPerDay: UInt64 = LogArchiveStore.defaultMaxBytesPerDay,
        timeZone: TimeZone = .autoupdatingCurrent
    ) {
        self.directoryURL = directory ?? Self.defaultArchiveDirectory()
        self.retentionDays = min(max(1, retentionDays), Self.maxRetentionDays)
        self.maxBytesPerDay = max(256, maxBytesPerDay)
        self.timeZone = timeZone

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        self.calendar = cal

        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.calendar = cal
        dayFmt.timeZone = timeZone
        dayFmt.dateFormat = "yyyy-MM-dd"
        self.dateKeyFormatter = dayFmt

        let tsFmt = DateFormatter()
        tsFmt.locale = Locale(identifier: "en_US_POSIX")
        tsFmt.calendar = cal
        tsFmt.timeZone = timeZone
        tsFmt.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        self.entryTimestampFormatter = tsFmt
    }

    deinit {
        drainPending()
    }

    /// Enqueues an already-redacted log entry for asynchronous coalesced disk persistence.
    public func enqueue(_ entry: AppLogger.Entry) {
        let shouldSchedule: Bool = bufferLock.withLock {
            pendingEntries.append(entry)
            if pendingEntries.count > Self.maxPendingEntries {
                pendingEntries.removeFirst(pendingEntries.count - Self.maxPendingEntries)
            }
            if flushScheduled {
                return false
            }
            flushScheduled = true
            return true
        }
        if shouldSchedule {
            ioQueue.async { [weak self] in
                self?.drainPending()
            }
        }
    }

    /// Enqueues a batch of already-redacted log entries for asynchronous coalesced disk persistence.
    public func enqueueBatch(_ entries: [AppLogger.Entry]) {
        guard !entries.isEmpty else { return }
        let shouldSchedule: Bool = bufferLock.withLock {
            pendingEntries.append(contentsOf: entries)
            if pendingEntries.count > Self.maxPendingEntries {
                pendingEntries.removeFirst(pendingEntries.count - Self.maxPendingEntries)
            }
            if flushScheduled {
                return false
            }
            flushScheduled = true
            return true
        }
        if shouldSchedule {
            ioQueue.async { [weak self] in
                self?.drainPending()
            }
        }
    }

    /// Synchronously drains all pending entries to disk under `ioLock` (without using `queue.sync`).
    public func flush() {
        drainPending()
    }

    /// Removes daily archive files strictly older than the configured rolling retention window.
    /// Returns the number of expired files deleted.
    @discardableResult
    public func pruneExpired(referenceDate: Date = Date()) -> Int {
        ioLock.withLock {
            drainPendingLocked()
            return pruneExpiredLocked(referenceDate: referenceDate)
        }
    }

    /// Lists retained daily log archives sorted newest-first (`dateKey` descending).
    public func listArchives(referenceDate: Date = Date(), prune: Bool = true) -> [LogArchiveDay] {
        ioLock.withLock {
            drainPendingLocked()
            if prune {
                _ = pruneExpiredLocked(referenceDate: referenceDate)
            }
            return listArchivesLocked()
        }
    }

    /// Returns the on-disk `.log` URL for a validated `yyyy-MM-dd` day key if the archive exists.
    public func archiveFileURL(dateKey: String) -> URL? {
        ioLock.withLock {
            drainPendingLocked()
            guard parseDateKeyLocked(dateKey) != nil else { return nil }
            let url = fileURLForValidatedKey(dateKey)
            guard isRegularFile(at: url) else { return nil }
            return url
        }
    }

    /// Reads the full UTF-8 text of a validated daily archive (bounded by `maxBytesPerDay`).
    public func readArchiveText(dateKey: String) -> String {
        ioLock.withLock {
            drainPendingLocked()
            guard parseDateKeyLocked(dateKey) != nil else { return "" }
            let url = fileURLForValidatedKey(dateKey)
            guard isRegularFile(at: url),
                  let result = readTailBytesPOSIX(from: url, maxBytes: Int(min(maxBytesPerDay, UInt64(Int.max)))) else {
                return ""
            }
            let bytes = result.truncatedFromStart ? alignTailToUTF8LineBoundary(result.data) : result.data
            return String(decoding: bytes, as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
        }
    }

    /// Concatenates all retained daily archives in chronological order (oldest -> newest).
    public func exportAllText(referenceDate: Date = Date()) -> String {
        exportAllText(referenceDate: referenceDate) { $0 }
    }

    internal func exportAllText(
        referenceDate: Date = Date(),
        transformSection: (String) -> String
    ) -> String {
        ioLock.withLock {
            drainPendingLocked()
            _ = pruneExpiredLocked(referenceDate: referenceDate)
            let days = listArchivesLocked().reversed()
            var sections: [String] = []
            for day in days {
                let section: String? = autoreleasepool {
                    guard let result = readTailBytesPOSIX(
                        from: day.fileURL,
                        maxBytes: Int(min(maxBytesPerDay, UInt64(Int.max)))
                    ) else {
                        return nil
                    }
                    let bytes = result.truncatedFromStart ? alignTailToUTF8LineBoundary(result.data) : result.data
                    let content = String(decoding: bytes, as: UTF8.self)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
                    guard !content.isEmpty else { return nil }
                    let transformed = transformSection(content)
                    guard !transformed.isEmpty else { return nil }
                    return "===== 归档日期: \(day.dateKey) =====\n\(transformed)"
                }
                if let section {
                    sections.append(section)
                }
            }
            return sections.joined(separator: "\n\n")
        }
    }

    /// Loads up to `limit` most recent structured entries across retained daily archives
    /// in chronological order (oldest -> newest), spanning midnight day boundaries cleanly.
    public func loadRecentEntries(limit: Int, referenceDate: Date = Date()) -> [AppLogger.Entry] {
        guard limit > 0 else { return [] }
        return ioLock.withLock {
            drainPendingLocked()
            _ = pruneExpiredLocked(referenceDate: referenceDate)
            let daysNewestFirst = listArchivesLocked()
            guard !daysNewestFirst.isEmpty else { return [] }

            let maxRead = Int(min(maxBytesPerDay, UInt64(Int.max)))
            var chunksNewestFirst: [[AppLogger.Entry]] = []
            var remaining = limit

            for day in daysNewestFirst where remaining > 0 {
                let (estimatedMul, mulOverflow) = remaining.multipliedReportingOverflow(by: 512)
                var readBudget = mulOverflow ? maxRead : min(maxRead, max(64 * 1024, estimatedMul))
                let fallbackDate = parseDateKeyLocked(day.dateKey) ?? day.modifiedAt

                var parsed: [AppLogger.Entry] = []
                while true {
                    guard let result = readTailBytesPOSIX(from: day.fileURL, maxBytes: readBudget),
                          !result.data.isEmpty else {
                        parsed = []
                        break
                    }
                    let cleanBytes = result.truncatedFromStart ? alignTailToUTF8LineBoundary(result.data) : result.data
                    let text = String(decoding: cleanBytes, as: UTF8.self)
                    parsed = parseEntriesLocked(
                        from: text,
                        fallbackDate: fallbackDate,
                        dropLeadingOrphans: result.truncatedFromStart
                    )
                    if parsed.count >= remaining || !result.truncatedFromStart || readBudget >= maxRead {
                        break
                    }
                    let (doubled, doubleOverflow) = readBudget.multipliedReportingOverflow(by: 2)
                    readBudget = doubleOverflow ? maxRead : min(maxRead, doubled)
                }

                guard !parsed.isEmpty else { continue }
                let slice = Array(parsed.suffix(remaining))
                chunksNewestFirst.append(slice)
                remaining -= slice.count
            }

            return chunksNewestFirst.reversed().flatMap { $0 }
        }
    }

    /// Deletes a single validated daily archive file from disk.
    public func deleteArchive(dateKey: String) {
        ioLock.withLock {
            drainPendingLocked()
            guard parseDateKeyLocked(dateKey) != nil else { return }
            let url = fileURLForValidatedKey(dateKey)
            guard isRegularFile(at: url) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Discards any unflushed buffered entries and deletes all daily archive files in `directoryURL`.
    /// Unrelated files and subdirectories inside `directoryURL` are left untouched.
    public func clearAll() {
        ioLock.withLock {
            bufferLock.withLock {
                pendingEntries.removeAll()
            }
            let days = listArchivesLocked()
            for day in days {
                try? FileManager.default.removeItem(at: day.fileURL)
            }
            lastPrunedDateKey = nil
        }
    }

    /// Formats a local calendar day key (`yyyy-MM-dd`) for the given date in this store's time zone.
    public func dateKey(for date: Date) -> String {
        ioLock.withLock {
            dateKeyFormatter.string(from: date)
        }
    }

    // MARK: - Internal Drain & Persistence (ioLock held)

    private func drainPending() {
        ioLock.withLock {
            drainPendingLocked()
        }
    }

    private func drainPendingLocked() {
        while true {
            let batch: [AppLogger.Entry] = bufferLock.withLock {
                guard !pendingEntries.isEmpty else {
                    flushScheduled = false
                    return []
                }
                let drained = pendingEntries
                pendingEntries.removeAll(keepingCapacity: true)
                return drained
            }
            if batch.isEmpty {
                break
            }
            writeBatchLocked(batch)
        }
    }

    private func writeBatchLocked(_ batch: [AppLogger.Entry]) {
        guard ensureDirectoryLocked() else { return }

        // Group contiguous entries by calendar day key while preserving exact order.
        var groupedKeyOrder: [String] = []
        var groupedBuffers: [String: String] = [:]
        var latestDateForKey: [String: Date] = [:]

        for entry in batch {
            let key = dateKeyFormatter.string(from: entry.timestamp)
            if groupedBuffers[key] == nil {
                groupedKeyOrder.append(key)
                groupedBuffers[key] = ""
            }
            groupedBuffers[key]?.append(formatLineLocked(entry))
            groupedBuffers[key]?.append("\n")
            if let existing = latestDateForKey[key] {
                if entry.timestamp > existing {
                    latestDateForKey[key] = entry.timestamp
                }
            } else {
                latestDateForKey[key] = entry.timestamp
            }
        }

        for key in groupedKeyOrder {
            guard let chunk = groupedBuffers[key], !chunk.isEmpty else { continue }
            let url = fileURLForValidatedKey(key)
            if isSymbolicLink(at: url) {
                continue
            }
            let data = Data(chunk.utf8)

            // If a single write burst exceeds maxBytesPerDay, trim the burst itself first.
            if UInt64(data.count) > maxBytesPerDay {
                let trimmed = trimDataToCap(data, maxBytes: maxBytesPerDay)
                writeAtomicLocked(trimmed, to: url)
            } else {
                _ = appendDataPOSIX(data, to: url)
                if let size = fileSizeBytesPOSIX(at: url), size > maxBytesPerDay {
                    trimFileLocked(at: url, maxBytes: maxBytesPerDay)
                }
            }

            if lastPrunedDateKey != key {
                _ = pruneExpiredLocked(referenceDate: latestDateForKey[key] ?? Date())
                lastPrunedDateKey = key
            }
        }
    }

    private func ensureDirectoryLocked() -> Bool {
        let fm = FileManager.default
        if didPrepareDirectory && fm.fileExists(atPath: directoryURL.path) {
            return true
        }
        do {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            var mutableURL = directoryURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(values)
            applyIOSFileProtection(to: directoryURL)
            didPrepareDirectory = true
            return true
        } catch {
            return false
        }
    }

    private func pruneExpiredLocked(referenceDate: Date) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path) else { return 0 }

        let todayStart = calendar.startOfDay(for: referenceDate)
        guard let cutoffDate = calendar.date(byAdding: .day, value: -(retentionDays - 1), to: todayStart) else {
            return 0
        }
        let cutoffKey = dateKeyFormatter.string(from: cutoffDate)

        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var removed = 0
        for url in urls {
            guard isRegularFile(at: url),
                  let key = extractDateKey(fromFilename: url.lastPathComponent),
                  parseDateKeyLocked(key) != nil else {
                continue
            }
            if key < cutoffKey {
                if (try? fm.removeItem(at: url)) != nil {
                    removed += 1
                }
            }
        }
        lastPrunedDateKey = dateKeyFormatter.string(from: referenceDate)
        return removed
    }

    private func listArchivesLocked() -> [LogArchiveDay] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path),
              let urls = try? fm.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var items: [LogArchiveDay] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let key = extractDateKey(fromFilename: url.lastPathComponent),
                  parseDateKeyLocked(key) != nil else {
                continue
            }
            let size = UInt64(max(0, values.fileSize ?? 0))
            let modified = values.contentModificationDate ?? Date.distantPast
            items.append(LogArchiveDay(dateKey: key, fileURL: url, byteSize: size, modifiedAt: modified))
        }
        items.sort { $0.dateKey > $1.dateKey }
        return items
    }

    // MARK: - Formatting & Parsing (ioLock held)

    private func formatLineLocked(_ entry: AppLogger.Entry) -> String {
        let ts = entryTimestampFormatter.string(from: entry.timestamp)
        let cleanCategory = sanitizeCategory(entry.category)
        let normalizedMessage = entry.message
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return "[\(ts)] [\(cleanCategory)] \(normalizedMessage)"
    }

    private func sanitizeCategory(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "APP" }
        var out = ""
        out.reserveCapacity(trimmed.count)
        for ch in trimmed {
            if ch == "[" || ch == "]" || ch == "\n" || ch == "\r" {
                out.append("_")
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private func parseEntriesLocked(
        from text: String,
        fallbackDate: Date,
        dropLeadingOrphans: Bool = false
    ) -> [AppLogger.Entry] {
        guard !text.isEmpty else { return [] }
        var rawLines = text.components(separatedBy: "\n")
        if rawLines.last == "" {
            rawLines.removeLast()
        }

        var entries: [AppLogger.Entry] = []
        entries.reserveCapacity(rawLines.count)
        var skipOrphans = dropLeadingOrphans

        for rawLine in rawLines {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.hasPrefix(Self.truncationNoticePrefix) {
                skipOrphans = true
                continue
            }
            if let parsed = parseHeaderLineLocked(line) {
                entries.append(parsed)
                skipOrphans = false
            } else if !entries.isEmpty {
                let last = entries.removeLast()
                let merged = AppLogger.Entry(
                    id: last.id,
                    timestamp: last.timestamp,
                    category: last.category,
                    message: last.message + "\n" + line
                )
                entries.append(merged)
            } else if !skipOrphans && !line.isEmpty {
                entries.append(AppLogger.Entry(timestamp: fallbackDate, category: "LOG", message: line))
            }
        }
        return entries
    }

    private func parseHeaderLineLocked(_ line: String) -> AppLogger.Entry? {
        // Expected header: "[yyyy-MM-dd HH:mm:ss.SSS] [CATEGORY] message"
        guard line.hasPrefix("["),
              let tsStart = line.index(line.startIndex, offsetBy: 1, limitedBy: line.endIndex),
              let tsEnd = line.index(tsStart, offsetBy: 23, limitedBy: line.endIndex),
              let afterBracket = line.index(tsEnd, offsetBy: 3, limitedBy: line.endIndex),
              line[tsEnd..<afterBracket] == "] [",
              let catClose = line[afterBracket...].firstIndex(of: "]") else {
            return nil
        }

        let tsString = String(line[tsStart..<tsEnd])
        guard let date = entryTimestampFormatter.date(from: tsString) else {
            return nil
        }

        let category = String(line[afterBracket..<catClose])
        let afterCat = line.index(after: catClose)
        let message: String
        if afterCat < line.endIndex, line[afterCat] == " " {
            message = String(line[line.index(after: afterCat)...])
        } else {
            message = String(line[afterCat...])
        }
        return AppLogger.Entry(timestamp: date, category: category.isEmpty ? "APP" : category, message: message)
    }

    // MARK: - Filename & Date Key Validation

    private func fileURLForValidatedKey(_ dateKey: String) -> URL {
        directoryURL.appendingPathComponent("\(Self.filePrefix)\(dateKey)\(Self.fileSuffix)")
    }

    private func extractDateKey(fromFilename name: String) -> String? {
        guard name.hasPrefix(Self.filePrefix), name.hasSuffix(Self.fileSuffix) else {
            return nil
        }
        let start = name.index(name.startIndex, offsetBy: Self.filePrefix.count)
        let end = name.index(name.endIndex, offsetBy: -Self.fileSuffix.count)
        guard start < end else { return nil }
        return String(name[start..<end])
    }

    private func parseDateKeyLocked(_ key: String) -> Date? {
        guard key.count == 10, key.utf8.count == 10 else { return nil }
        let bytes = Array(key.utf8)
        // Must be strict ASCII "YYYY-MM-DD"
        guard bytes[4] == 45, bytes[7] == 45 else { return nil }
        let digitIndices = [0, 1, 2, 3, 5, 6, 8, 9]
        for idx in digitIndices {
            guard bytes[idx] >= 48 && bytes[idx] <= 57 else { return nil }
        }
        let year = Int(bytes[0] - 48) * 1000
            + Int(bytes[1] - 48) * 100
            + Int(bytes[2] - 48) * 10
            + Int(bytes[3] - 48)
        let month = Int(bytes[5] - 48) * 10 + Int(bytes[6] - 48)
        let day = Int(bytes[8] - 48) * 10 + Int(bytes[9] - 48)
        guard year >= 1970, (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }

        let comps = DateComponents(calendar: calendar, timeZone: timeZone, year: year, month: month, day: day, hour: 12)
        guard let date = calendar.date(from: comps) else { return nil }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else {
            return nil
        }
        return calendar.startOfDay(for: date)
    }

    private func isRegularFile(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private func isSymbolicLink(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    // MARK: - Safe Trimming & POSIX File I/O (Zero FileHandle)

    private func trimFileLocked(at fileURL: URL, maxBytes: UInt64) {
        let bannerData = Data(Self.truncationNoticeLine.utf8)
        let maxInt = Int(min(maxBytes, UInt64(Int.max)))
        let hysteresisTarget = max(1, (maxInt / 4) * 3)

        let trimmed: Data
        if maxInt > bannerData.count + 64 {
            let tailBudget = min(hysteresisTarget, maxInt - bannerData.count)
            guard let tailResult = readTailBytesPOSIX(from: fileURL, maxBytes: tailBudget) else { return }
            let aligned = alignTailToUTF8LineBoundary(tailResult.data)
            var combined = Data()
            combined.reserveCapacity(bannerData.count + aligned.count)
            combined.append(bannerData)
            combined.append(aligned)
            trimmed = combined
        } else {
            guard let tailResult = readTailBytesPOSIX(from: fileURL, maxBytes: maxInt) else { return }
            trimmed = alignTailToUTF8Start(tailResult.data)
        }

        writeAtomicLocked(trimmed, to: fileURL)
    }

    private func trimDataToCap(_ data: Data, maxBytes: UInt64) -> Data {
        let bannerData = Data(Self.truncationNoticeLine.utf8)
        let maxInt = Int(min(maxBytes, UInt64(Int.max)))
        let hysteresisTarget = max(1, (maxInt / 4) * 3)
        if maxInt > bannerData.count + 64 {
            let tailBudget = min(hysteresisTarget, maxInt - bannerData.count)
            let tail = Data(data.suffix(tailBudget))
            let aligned = alignTailToUTF8LineBoundary(tail)
            var combined = Data()
            combined.reserveCapacity(bannerData.count + aligned.count)
            combined.append(bannerData)
            combined.append(aligned)
            return combined
        }
        return alignTailToUTF8Start(Data(data.suffix(maxInt)))
    }

    private func alignTailToUTF8LineBoundary(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return Data() }
        for idx in 0..<(bytes.count - 1) where bytes[idx] == 0x0A {
            return Data(bytes[(idx + 1)...])
        }
        return alignTailToUTF8Start(data)
    }

    private func alignTailToUTF8Start(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var start = 0
        while start < bytes.count && (bytes[start] & 0xC0) == 0x80 {
            start += 1
        }
        if start >= bytes.count {
            return Data()
        }
        return Data(bytes[start...])
    }

    private func writeAtomicLocked(_ data: Data, to fileURL: URL) {
        #if os(iOS)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: fileURL, options: .atomic)
        #endif
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func applyIOSFileProtection(to url: URL) {
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #else
        _ = url
        #endif
    }

    @discardableResult
    private func appendDataPOSIX(_ data: Data, to url: URL) -> Bool {
        guard !data.isEmpty else { return true }
        let existed = FileManager.default.fileExists(atPath: url.path)
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { pathPtr in
            guard let pathPtr else { return -1 }
            return Darwin.open(pathPtr, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        }
        guard fd >= 0 else { return false }
        defer {
            _ = Darwin.close(fd)
        }

        let wroteAll: Bool = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var offset = 0
            let total = rawBuf.count
            while offset < total {
                let n = Darwin.write(fd, base.advanced(by: offset), total - offset)
                if n > 0 {
                    offset += n
                } else if n == -1 && Darwin.errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }

        if !existed {
            applyIOSFileProtection(to: url)
        }
        return wroteAll
    }

    private func fileSizeBytesPOSIX(at url: URL) -> UInt64? {
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { pathPtr in
            guard let pathPtr else { return -1 }
            return Darwin.open(pathPtr, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard fd >= 0 else { return nil }
        defer {
            _ = Darwin.close(fd)
        }
        let endPos = Darwin.lseek(fd, 0, SEEK_END)
        guard endPos >= 0 else { return nil }
        return UInt64(endPos)
    }

    private func readTailBytesPOSIX(from url: URL, maxBytes: Int) -> (data: Data, truncatedFromStart: Bool)? {
        guard maxBytes > 0 else { return (Data(), false) }
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { pathPtr in
            guard let pathPtr else { return -1 }
            return Darwin.open(pathPtr, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard fd >= 0 else { return nil }
        defer {
            _ = Darwin.close(fd)
        }

        let endPos = Darwin.lseek(fd, 0, SEEK_END)
        guard endPos >= 0 else { return nil }
        if endPos == 0 {
            return (Data(), false)
        }

        let startPos: off_t
        let bytesToRead: Int
        let truncatedFromStart: Bool
        if endPos > off_t(maxBytes) {
            startPos = endPos - off_t(maxBytes)
            bytesToRead = maxBytes
            truncatedFromStart = true
        } else {
            startPos = 0
            bytesToRead = Int(endPos)
            truncatedFromStart = false
        }

        guard Darwin.lseek(fd, startPos, SEEK_SET) >= 0 else { return nil }

        var buffer = [UInt8](repeating: 0, count: bytesToRead)
        var totalRead = 0
        while totalRead < bytesToRead {
            let remaining = bytesToRead - totalRead
            let n: Int = buffer.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: totalRead), remaining)
            }
            if n > 0 {
                totalRead += n
            } else if n == 0 {
                break
            } else if Darwin.errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return (Data(buffer.prefix(totalRead)), truncatedFromStart)
    }
}
