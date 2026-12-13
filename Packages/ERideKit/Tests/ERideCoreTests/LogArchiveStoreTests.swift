import Foundation
import XCTest
@testable import ERideCore

final class LogArchiveStoreTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("eride-log-archive-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func utcTimeZone() throws -> TimeZone {
        try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    }

    private func utcDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int = 12,
        _ minute: Int = 0,
        _ second: Int = 0
    ) throws -> Date {
        let tz = try utcTimeZone()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let comps = DateComponents(
            calendar: cal,
            timeZone: tz,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return try XCTUnwrap(cal.date(from: comps))
    }

    func testDefaultAppLoggerRemainsInMemoryIsolated() {
        let logger = AppLogger(maxCount: 50)
        XCTAssertFalse(logger.isArchivingEnabled)
        XCTAssertNil(logger.archiveDirectoryURL)
        XCTAssertTrue(logger.archivedDays().isEmpty)

        logger.log("isolated memory entry", category: "TEST")
        XCTAssertEqual(logger.allEntries.count, 1)
        XCTAssertTrue(logger.exportText().contains("isolated memory entry"))
        XCTAssertEqual(logger.exportAllArchivesText(), logger.exportText())
        XCTAssertEqual(logger.readArchiveText(dateKey: "2026-12-13"), "")
        XCTAssertNil(logger.archiveFileURL(dateKey: "2026-12-13"))

        logger.clear()
        XCTAssertTrue(logger.allEntries.isEmpty)
        XCTAssertEqual(logger.exportText(), "")
    }

    func testRestartPreloadsPreviousRunLogsAcrossMidnightBoundary() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tz = try utcTimeZone()

        let day1Late = try utcDate(2026, 12, 12, 23, 59, 50)
        let day1Last = try utcDate(2026, 12, 12, 23, 59, 59)
        let day2Early = try utcDate(2026, 12, 13, 0, 0, 5)
        let relaunchTime = try utcDate(2026, 12, 13, 0, 1, 0)

        // Session 1 logs across midnight then "crashes / exits"
        let session1 = AppLogger(maxCount: 100)
        let initialPreload = session1.enableDiskArchiving(
            directory: dir,
            retentionDays: 7,
            preloadRecentCount: 50,
            timeZone: tz,
            referenceDate: day1Late
        )
        XCTAssertEqual(initialPreload, 0)
        XCTAssertTrue(session1.isArchivingEnabled)

        session1.log("prev-run-line-1", category: "BLE", at: day1Late)
        session1.log("prev-run-line-2", category: "CTRL", at: day1Last)
        session1.log("prev-run-line-3-after-midnight", category: "WAKE", at: day2Early)
        session1.flushArchive()

        // Session 2 launches fresh and must immediately recover previous run entries in chronological order
        let session2 = AppLogger(maxCount: 100)
        let preloaded = session2.enableDiskArchiving(
            directory: dir,
            retentionDays: 7,
            preloadRecentCount: 50,
            timeZone: tz,
            referenceDate: relaunchTime
        )
        XCTAssertEqual(preloaded, 3)
        XCTAssertEqual(session2.allEntries.map(\.message), [
            "prev-run-line-1",
            "prev-run-line-2",
            "prev-run-line-3-after-midnight"
        ])
        XCTAssertEqual(session2.allEntries.map(\.category), ["BLE", "CTRL", "WAKE"])

        session2.log("new-run-started", category: "SESSION", at: relaunchTime)
        session2.flushArchive()

        XCTAssertEqual(session2.allEntries.count, 4)
        XCTAssertEqual(session2.allEntries.last?.message, "new-run-started")

        let days = session2.archivedDays(referenceDate: relaunchTime)
        XCTAssertEqual(days.map(\.dateKey), ["2026-12-13", "2026-12-12"])

        let allExported = session2.exportAllArchivesText(referenceDate: relaunchTime)
        XCTAssertTrue(allExported.contains("===== 归档日期: 2026-12-12 ====="))
        XCTAssertTrue(allExported.contains("===== 归档日期: 2026-12-13 ====="))
        XCTAssertTrue(allExported.contains("prev-run-line-1"))
        XCTAssertTrue(allExported.contains("new-run-started"))
    }

    func testSevenDayRollingRetentionPrunesExpiredPreservesBoundaryAndUnrelatedFiles() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tz = try utcTimeZone()

        // Seed 10 daily archives: 2026-12-04 .. 2026-12-13 (today = 2026-12-13)
        // Plus one future day (2026-12-14) to guard against clock drift deletion,
        // plus unrelated files and an invalid-date filename and a directory.
        for day in 4...14 {
            let key = String(format: "2026-12-%02d", day)
            let url = dir.appendingPathComponent("eride-\(key).log")
            let line = "[\(key) 10:00:00.000] [APP] entry for \(key)\n"
            try Data(line.utf8).write(to: url)
        }

        let unrelatedTxt = dir.appendingPathComponent("notes.txt")
        let invalidDateLog = dir.appendingPathComponent("eride-2026-02-31.log")
        let fakeSubdir = dir.appendingPathComponent("eride-2020-01-01.log", isDirectory: true)
        try Data("keep me".utf8).write(to: unrelatedTxt)
        try Data("invalid date".utf8).write(to: invalidDateLog)
        try FileManager.default.createDirectory(at: fakeSubdir, withIntermediateDirectories: true)

        let referenceToday = try utcDate(2026, 12, 13, 18, 30, 0)
        let store = LogArchiveStore(directory: dir, retentionDays: 7, timeZone: tz)
        let pruned = store.pruneExpired(referenceDate: referenceToday)

        // 2026-12-04, 2026-12-05, 2026-12-06 are older than 7-day window [2026-12-07 ... 2026-12-13]
        XCTAssertEqual(pruned, 3)

        let remaining = store.listArchives(referenceDate: referenceToday, prune: false)
        XCTAssertEqual(remaining.map(\.dateKey), [
            "2026-12-14",
            "2026-12-13",
            "2026-12-12",
            "2026-12-11",
            "2026-12-10",
            "2026-12-09",
            "2026-12-08",
            "2026-12-07"
        ])

        // Unrelated files, invalid-date files, and directories must remain untouched
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedTxt.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalidDateLog.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeSubdir.path))
    }

    func testLeapYearAndYearBoundarySevenDayRetention() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tz = try utcTimeZone()

        // Across leap day: reference = 2024-03-02 -> 7-day inclusive window = [2024-02-25 ... 2024-03-02]
        let leapKeys = [
            "2024-02-24", // expired
            "2024-02-25", // kept (day 7 of 7)
            "2024-02-29", // leap day kept
            "2024-03-02"  // today kept
        ]
        for key in leapKeys {
            try Data("[\(key) 08:00:00.000] [APP] \(key)\n".utf8)
                .write(to: dir.appendingPathComponent("eride-\(key).log"))
        }

        let store = LogArchiveStore(directory: dir, retentionDays: 7, timeZone: tz)
        let refLeap = try utcDate(2024, 3, 2, 12, 0, 0)
        XCTAssertEqual(store.pruneExpired(referenceDate: refLeap), 1)
        XCTAssertEqual(store.listArchives(referenceDate: refLeap, prune: false).map(\.dateKey), [
            "2024-03-02",
            "2024-02-29",
            "2024-02-25"
        ])

        // Across New Year: reference = 2026-01-02 -> 7-day inclusive window = [2025-12-27 ... 2026-01-02]
        store.clearAll()
        let yearKeys = [
            "2025-12-26", // expired
            "2025-12-27", // kept
            "2025-12-31", // kept
            "2026-01-02"  // kept
        ]
        for key in yearKeys {
            try Data("[\(key) 08:00:00.000] [APP] \(key)\n".utf8)
                .write(to: dir.appendingPathComponent("eride-\(key).log"))
        }
        let refNewYear = try utcDate(2026, 1, 2, 9, 0, 0)
        XCTAssertEqual(store.pruneExpired(referenceDate: refNewYear), 1)
        XCTAssertEqual(store.listArchives(referenceDate: refNewYear, prune: false).map(\.dateKey), [
            "2026-01-02",
            "2025-12-31",
            "2025-12-27"
        ])
    }

    func testStrictSecretRedactionBeforeDiskWriteAndRetrospectiveReadRedaction() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tz = try utcTimeZone()
        let ts = try utcDate(2026, 12, 13, 14, 20, 0)

        let logger = AppLogger(maxCount: 100)
        logger.registerSecret("MyTopSecretRegisteredKey999")
        logger.enableDiskArchiving(directory: dir, retentionDays: 7, timeZone: tz, referenceDate: ts)

        let rawHex32 = "00112233445566778899aabbccddeeff"
        let rawLine = "GET https://example.com?api_key=AmapSecret123&city=sh pwd=\"MyPwdSecret88\" SN=SN99887766 Authorization: Bearer jwt.secret.tok extra=mytopsecretregisteredkey999 hex=\(rawHex32) retro=LaterSecretToken777"
        logger.log(rawLine, category: "NET", at: ts)
        logger.flushArchive()

        // Read RAW bytes directly off disk to prove zero plaintext secrets were persisted
        let fileURL = try XCTUnwrap(logger.archiveFileURL(dateKey: "2026-12-13"))
        let rawDiskText = try String(contentsOf: fileURL, encoding: .utf8)

        XCTAssertFalse(rawDiskText.localizedCaseInsensitiveContains("MyTopSecretRegisteredKey999"))
        XCTAssertFalse(rawDiskText.contains("AmapSecret123"))
        XCTAssertFalse(rawDiskText.contains("MyPwdSecret88"))
        XCTAssertFalse(rawDiskText.contains("SN99887766"))
        XCTAssertFalse(rawDiskText.contains("jwt.secret.tok"))
        XCTAssertFalse(rawDiskText.contains(rawHex32))
        XCTAssertTrue(rawDiskText.contains("[REDACTED_KEY]"))
        XCTAssertTrue(rawDiskText.contains("[REDACTED]"))
        XCTAssertTrue(rawDiskText.contains("[REDACTED_HEX]"))

        // Retrospective redaction: even if a token is registered later, read/export masks it too
        logger.registerSecret("LaterSecretToken777")
        let readBack = logger.readArchiveText(dateKey: "2026-12-13")
        XCTAssertFalse(readBack.contains("LaterSecretToken777"))
        XCTAssertTrue(readBack.contains("retro=[REDACTED_KEY]"))
    }

    func testPerDayByteCapTrimsAtomicallyAtUTF8LineBoundary() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tz = try utcTimeZone()
        let baseDate = try utcDate(2026, 12, 13, 15, 0, 0)

        let capBytes: UInt64 = 1024
        let logger = AppLogger(maxCount: 200)
        logger.enableDiskArchiving(
            directory: dir,
            retentionDays: 7,
            maxBytesPerDay: capBytes,
            timeZone: tz,
            referenceDate: baseDate
        )

        for idx in 1...40 {
            let msg = "第\(idx)条诊断日志：电机控制器连接成功 🔋 状态正常 seq=\(idx)"
            logger.log(msg, category: "BLE", at: baseDate.addingTimeInterval(Double(idx)))
        }
        logger.flushArchive()

        let fileURL = try XCTUnwrap(logger.archiveFileURL(dateKey: "2026-12-13"))
        let rawData = try Data(contentsOf: fileURL)
        XCTAssertLessThanOrEqual(UInt64(rawData.count), capBytes)

        // Must decode as strictly valid UTF-8 with zero replacement characters
        let decoded = try XCTUnwrap(String(data: rawData, encoding: .utf8))
        XCTAssertFalse(decoded.contains("\u{FFFD}"))
        XCTAssertTrue(decoded.contains("seq=40"), "Newest entries must survive trimming")
        XCTAssertFalse(decoded.contains("第1条诊断日志"), "Oldest entries should have been trimmed")
    }

    func testPathTraversalAndInvalidDateKeysRejected() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tz = try utcTimeZone()

        let outsideSecret = dir.deletingLastPathComponent().appendingPathComponent("eride-outside-\(UUID().uuidString).log")
        try Data("outside sensitive file".utf8).write(to: outsideSecret)
        defer { try? FileManager.default.removeItem(at: outsideSecret) }

        let store = LogArchiveStore(directory: dir, retentionDays: 7, timeZone: tz)
        let badKeys = [
            "",
            "../outside",
            "../../etc/passwd",
            "2026/12/13",
            "2026-02-31",
            "2026-13-01",
            "2026-1-1",
            "abcd-ef-gh"
        ]
        for bad in badKeys {
            XCTAssertNil(store.archiveFileURL(dateKey: bad))
            XCTAssertEqual(store.readArchiveText(dateKey: bad), "")
            store.deleteArchive(dateKey: bad)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideSecret.path))
    }

    func testMultilineMessagesDeleteDayAndClearVsClearAllArchives() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tz = try utcTimeZone()
        let day1 = try utcDate(2026, 12, 12, 10, 0, 0)
        let day2 = try utcDate(2026, 12, 13, 10, 0, 0)

        let logger = AppLogger(maxCount: 100)
        logger.enableDiskArchiving(directory: dir, retentionDays: 7, timeZone: tz, referenceDate: day2)
        logger.log("line1\nline2\nline3", category: "DIAG", at: day1)
        logger.log("today-entry", category: "APP", at: day2)
        logger.flushArchive()

        // Reload into fresh logger to verify multi-line message round-trip
        let reloaded = AppLogger(maxCount: 100)
        _ = reloaded.enableDiskArchiving(directory: dir, retentionDays: 7, timeZone: tz, referenceDate: day2)
        XCTAssertEqual(reloaded.allEntries.count, 2)
        XCTAssertEqual(reloaded.allEntries[0].message, "line1\nline2\nline3")
        XCTAssertEqual(reloaded.allEntries[1].message, "today-entry")

        // clear() clears ONLY in-memory buffer, preserving disk archives
        reloaded.clear()
        XCTAssertTrue(reloaded.allEntries.isEmpty)
        XCTAssertEqual(reloaded.archivedDays(referenceDate: day2).count, 2)

        // deleteArchive removes only the specified day
        reloaded.deleteArchive(dateKey: "2026-12-12")
        XCTAssertEqual(reloaded.archivedDays(referenceDate: day2).map(\.dateKey), ["2026-12-13"])

        // clearAllArchives wipes memory and all disk archives
        reloaded.log("temp-before-wipe", category: "APP", at: day2)
        reloaded.clearAllArchives()
        XCTAssertTrue(reloaded.allEntries.isEmpty)
        XCTAssertTrue(reloaded.archivedDays(referenceDate: day2).isEmpty)
    }

    func testConcurrentLoggingFlushingAndReading() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tz = try utcTimeZone()
        let now = try utcDate(2026, 12, 13, 16, 0, 0)

        let logger = AppLogger(maxCount: 600)
        logger.enableDiskArchiving(directory: dir, retentionDays: 7, timeZone: tz, referenceDate: now)

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for i in 0..<80 {
                        logger.log("worker=\(worker) idx=\(i) pwd=secret_\(worker)_\(i)", category: "CONC", at: now)
                        if i % 20 == 0 {
                            logger.flushArchive()
                            _ = logger.archivedDays(referenceDate: now)
                        }
                    }
                }
            }
        }
        logger.flushArchive()

        let archivedText = logger.readArchiveText(dateKey: "2026-12-13")
        XCTAssertFalse(archivedText.isEmpty)
        XCTAssertFalse(archivedText.contains("secret_"))
        XCTAssertTrue(archivedText.contains("pwd=[REDACTED]"))

        let lines = archivedText.components(separatedBy: "\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 640)
    }
}
