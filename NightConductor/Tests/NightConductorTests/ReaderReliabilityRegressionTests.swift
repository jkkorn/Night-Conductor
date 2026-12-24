import XCTest
@testable import NightConductor

/// Findings from the autonomous reader/privacy audit. All fixtures are
/// synthetic; none of these tests read credentials or contact a provider.
final class ReaderReliabilityRegressionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)

    func testRPCCollectorAcceptsWhitespaceAndSplitReplies() {
        let collector = OutputCollector()
        XCTAssertFalse(collector.append(Data("{\"id\" : ".utf8), limit: 1024))
        XCTAssertFalse(collector.append(Data("2, \"result\":{}}".utf8), limit: 1024))
        XCTAssertTrue(collector.append(Data("\n".utf8), limit: 1024))
        XCTAssertTrue(collector.hasAnswer)
        XCTAssertFalse(collector.overflowed)
    }

    func testRPCCollectorDoesNotMistakeOtherMessagesForReply() {
        let collector = OutputCollector()
        for text in [#"{"id":20,"result":{}}"#,
                     #"{"method":"notice","params":{"id":2}}"#,
                     #"{"id":2,"method":"notice"}"#] {
            XCTAssertFalse(collector.append(Data((text + "\n").utf8), limit: 1024))
        }
        XCTAssertFalse(collector.hasAnswer)
        XCTAssertTrue(collector.append(Data("{\"id\":2,\"error\":{}}\n".utf8), limit: 1024))
        XCTAssertTrue(collector.hasAnswer)
    }

    func testRPCCollectorNeverKeepsOverflowingChunk() {
        let collector = OutputCollector()
        XCTAssertFalse(collector.append(Data("abc".utf8), limit: 4))
        XCTAssertTrue(collector.append(Data(repeating: 65, count: 100_000), limit: 4))
        XCTAssertTrue(collector.overflowed)
        XCTAssertFalse(collector.hasAnswer)
        XCTAssertEqual(collector.data, Data("abc".utf8))
    }

    func testAccountRunHandlesNormalJSONWhitespace() throws {
        let binary = try executable("#!/bin/sh\nprintf '%s\\n' '{\"id\" : 2, \"result\": {}}'\nexec /bin/sleep 30\n")
        let started = Date()
        let output = try XCTUnwrap(CodexAccountReader.run(binary: binary.path))
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("\"id\" : 2"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testAccountRunStopsChildThatIgnoresTerminate() throws {
        let binary = try executable("#!/bin/sh\ntrap '' TERM\nprintf '%s\\n' '{\"id\":2,\"result\":{}}'\nwhile :; do :; done\n")
        let started = Date()
        XCTAssertNotNil(CodexAccountReader.run(binary: binary.path))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testAccountCacheReservesOnlyOneInFlightRead() throws {
        let cache = ReadingCache()
        let first = try XCTUnwrap(cache.beginAttempt(now: now, within: 600))
        XCTAssertNil(cache.beginAttempt(now: now.addingTimeInterval(700), within: 600))
        cache.completeAttempt(UUID(), usage: nil)
        XCTAssertNil(cache.beginAttempt(now: now.addingTimeInterval(700), within: 600))
        cache.completeAttempt(first, usage: sampleUsage(at: now))
        XCTAssertNotNil(cache.reusable(now: now.addingTimeInterval(30), within: 3600))
        XCTAssertNil(cache.reusable(now: now.addingTimeInterval(-1), within: 3600))
        XCTAssertNil(cache.reusable(now: now.addingTimeInterval(3600), within: 3600))
        XCTAssertNotNil(cache.beginAttempt(now: now.addingTimeInterval(700), within: 600))
    }

    func testAccountCacheRejectsLateCompletedAttempt() throws {
        let cache = ReadingCache()
        let first = try XCTUnwrap(cache.beginAttempt(now: now, within: 600))
        cache.completeAttempt(first, usage: sampleUsage(at: now))
        let second = try XCTUnwrap(cache.beginAttempt(now: now.addingTimeInterval(700), within: 600))
        cache.completeAttempt(second, usage: sampleUsage(at: now.addingTimeInterval(700)))
        cache.completeAttempt(first, usage: sampleUsage(at: now))
        XCTAssertEqual(cache.reusable(now: now.addingTimeInterval(700), within: 3600)?.readAt, now.addingTimeInterval(700))
    }

    func testJSONBooleansAreNotUsageNumbersOrRPCIDs() {
        XCTAssertNil(SafeFile.finiteNumber(NSNumber(value: true)))
        XCTAssertNil(CodexAccountReader.exactInt(NSNumber(value: false)))
        XCTAssertEqual(SafeFile.finiteNumber(NSNumber(value: 1)), 1)
        XCTAssertNil(CodexAccountReader.parse(Data(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":true}}}}"#.utf8), now: now))
    }

    func testCachedReadingRequiresRealPlausibleTimestamp() {
        XCTAssertNil(SafeFile.validatedReadAt(nil, now: now))
        XCTAssertNil(SafeFile.validatedReadAt(Date(timeIntervalSince1970: .infinity), now: now))
        XCTAssertNil(SafeFile.validatedReadAt(now.addingTimeInterval(86_400), now: now))
        XCTAssertEqual(SafeFile.validatedReadAt(now.addingTimeInterval(20), now: now), now)
        XCTAssertEqual(SafeFile.validatedReadAt(now.addingTimeInterval(-86_400), now: now), now.addingTimeInterval(-86_400))
    }

    func testCodexLogWithMissingOrCorruptTimestampIsUnknown() {
        for timestamp in ["", #""timestamp":"garbage","#,
                          #""timestamp":"2099-01-01T00:00:00Z","#] {
            let line = "{" + timestamp + #""payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":42,"window_minutes":10080}}}}"#
            XCTAssertNil(CodexUsageReader.parseLine(line, now: now))
        }
    }

    func testNewEmptyCodexSessionDoesNotHidePreviousReading() throws {
        let dir = try tempDir()
        let valid = dir.appendingPathComponent("older.jsonl")
        let empty = dir.appendingPathComponent("new.jsonl")
        try Data(codexLine(percent: 42, at: now.addingTimeInterval(-100)).utf8).write(to: valid)
        try Data("{\"type\":\"session_meta\"}\n".utf8).write(to: empty)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-100)], ofItemAtPath: valid.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: empty.path)
        XCTAssertEqual(CodexUsageReader.read(sessionsDir: dir, now: now)?.weekly.utilization, 42)
    }

    func testCodexLogSelectionUsesEventTimeRatherThanFileMtime() throws {
        let dir = try tempDir()
        let freshEvent = dir.appendingPathComponent("fresh-event.jsonl")
        let touchedOldEvent = dir.appendingPathComponent("touched-old.jsonl")
        try Data(codexLine(percent: 42, at: now.addingTimeInterval(-10)).utf8).write(to: freshEvent)
        try Data(codexLine(percent: 20, at: now.addingTimeInterval(-1000)).utf8).write(to: touchedOldEvent)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: freshEvent.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: touchedOldEvent.path)
        XCTAssertEqual(CodexUsageReader.read(sessionsDir: dir, now: now)?.weekly.utilization, 42)
    }

    func testGrokRejectsMissingInvalidAndFutureReadTimes() {
        for readAt in ["", #", "readAtMs":true"#, #", "readAtMs":1e300"#,
                       #", "readAtMs":4102444800000"#] {
            let json = #"{"value":{"kind":"present","reading":{"usage":{"percentUsed":42}"# + readAt + "}}}"
            XCTAssertNil(GrokBotUsageReader.parse(Data(json.utf8), now: now))
        }
    }

    func testMalformedClaudePayloadDoesNotInventZeroAllowance() {
        for json in ["{}", #"{"seven_day":null}"#, #"{"seven_day":{}}"#,
                     #"{"seven_day":{"utilization":true}}"#] {
            XCTAssertThrowsError(try UsageClient.parseSnapshot(Data(json.utf8), now: now, plan: nil))
        }
        let valid = Data(#"{"seven_day":{"utilization":0},"five_hour":null}"#.utf8)
        XCTAssertEqual(try UsageClient.parseSnapshot(valid, now: now, plan: nil).sevenDay.utilization, 0)
        XCTAssertThrowsError(try UsageClient.parseSnapshot(Data(repeating: 32, count: UsageClient.maxResponseBytes + 1), now: now, plan: nil))
    }

    func testReadAllRejectsOverflowingLimitWithoutTrapping() throws {
        let file = try tempDir().appendingPathComponent("empty")
        try Data().write(to: file)
        XCTAssertNil(SafeFile.readAll(file, maxBytes: Int.max))
        XCTAssertNil(SafeFile.readAll(file, maxBytes: -1))
    }

    private func sampleUsage(at date: Date) -> ProviderUsage {
        ProviderUsage(provider: .chatgpt, source: "fixture", plan: nil,
                      weekly: UsageWindow(utilization: 42, resetsAt: nil), readAt: date)
    }

    private func codexLine(percent: Int, at date: Date) -> String {
        let timestamp = ISO8601DateFormatter().string(from: date)
        return #"{"timestamp":"\#(timestamp)","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":\#(percent),"window_minutes":10080}}}}"# + "\n"
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nc-reader-audit-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func executable(_ script: String) throws -> URL {
        let file = try tempDir().appendingPathComponent("fixture")
        try Data(script.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }
}

final class ClaudePagePrivacyRegressionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)

    func testLevelIndicatorReadsUsageFromValueDescriptionAfterItsWeekTitle() throws {
        // Shape observed on the real Claude Usage page: the raw value is a
        // number; Accessibility's human-readable details carry "% used".
        let attributes: [String: Any] = ["AXValue": 82, "AXTitle": "This week",
                                       "AXValueDescription": "82% used"]
        let retained = ClaudeUsagePage.usageLines { attributes[$0] }
        XCTAssertEqual(retained, ["This week", "82% used"])
        let page = try XCTUnwrap(ClaudeUsagePage.parse(["Your usage"] + retained, now: now))
        XCTAssertEqual(page.weeklyUsed, 82)
        XCTAssertFalse(page.inventoryKnown)
    }

    func testLevelIndicatorDoesNotTurnBareValueOrUnrelatedDetailsIntoUsage() {
        let attributes: [String: Any] = ["AXValue": 82, "AXTitle": "This week",
                                       "AXDescription": "unrelated text",
                                       "AXValueDescription": "unrelated details"]
        let retained = ClaudeUsagePage.usageLines { attributes[$0] }
        XCTAssertEqual(retained, ["This week"])
        XCTAssertNil(ClaudeUsagePage.parse(["Your usage"] + retained, now: now))
    }

    func testExplicitZeroInventoryClearsAnOldGrant() throws {
        let reading = try XCTUnwrap(ClaudeUsagePage.parse(["Your usage", "Limit resets", "0 available"], now: now))
        XCTAssertEqual(reading.availableCount, 0)
        XCTAssertTrue(reading.freeResets.isEmpty)
        XCTAssertTrue(reading.inventoryKnown)
    }

    func testPercentageOnlyPageDoesNotEstablishEmptyInventory() throws {
        let reading = try XCTUnwrap(ClaudeUsagePage.parse(["Your usage", "This week", "42% used"], now: now))
        XCTAssertFalse(reading.inventoryKnown)
        let defaults = try isolatedDefaults()
        ClaudeUsagePage.store(reading, readAt: now, defaults: defaults)
        XCTAssertEqual(ClaudeUsagePage.stored(now: now, defaults: defaults)?.inventoryIsFresh, false)
    }

    func testIncompleteOrContradictoryGrantRowsAreRejected() {
        let expiry = "Expires Jan 2, 2027, 7:00 PM GMT-3"
        XCTAssertNil(ClaudeUsagePage.parse(["Your usage", "Limit resets", "1 available", "Weekly reset", expiry, "Fable reset"], now: now))
        XCTAssertNil(ClaudeUsagePage.parse(["Your usage", "Limit resets", "1 available", "Weekly reset · 2", "Weekly reset", expiry], now: now))
    }

    func testUsageFilterRejectsExpiryPrefixWithUnrelatedText() {
        XCTAssertNil(ClaudeUsagePage.usageShaped("Expires Jan 2, this is private conversation text"))
        XCTAssertNil(ClaudeUsagePage.usageShaped("Reset for free Weekly reset"))
        XCTAssertNil(ClaudeUsagePage.usageShaped(String(repeating: "x", count: 100_000)))
        XCTAssertNotNil(ClaudeUsagePage.usageShaped("Expires Jan 2, 2027, 7:00 PM GMT-3"))
    }

    func testStoredInventoryExpiresButWeeklyAgeIsPreserved() throws {
        let defaults = try isolatedDefaults()
        let grant = FreeReset(id: "fixture", title: "Weekly reset", expiresAt: now.addingTimeInterval(3 * 86_400))
        let reading = ClaudeUsagePage.Reading(freeResets: [grant], availableCount: 1, weeklyUsed: 42, renews: now.addingTimeInterval(5 * 86_400))
        let readAt = now.addingTimeInterval(-ClaudeUsagePage.maxInventoryAge - 1)
        ClaudeUsagePage.store(reading, readAt: readAt, defaults: defaults)
        let cached = try XCTUnwrap(ClaudeUsagePage.stored(now: now, defaults: defaults))
        XCTAssertFalse(cached.inventoryIsFresh)
        XCTAssertTrue(cached.resets.isEmpty)
        XCTAssertEqual(cached.weeklyUsed, 42)
        XCTAssertEqual(cached.readAt, readAt)
    }

    func testFreshKnownEmptyInventoryIsDistinctFromExpiredInventory() throws {
        let defaults = try isolatedDefaults()
        ClaudeUsagePage.store(.init(freeResets: [], availableCount: 0), readAt: now, defaults: defaults)
        XCTAssertEqual(ClaudeUsagePage.stored(now: now, defaults: defaults)?.inventoryIsFresh, true)
        XCTAssertEqual(ClaudeUsagePage.stored(now: now.addingTimeInterval(86_401), defaults: defaults)?.inventoryIsFresh, false)
    }

    func testFutureStoredPageCannotBePromotedToFreshUsage() throws {
        let defaults = try isolatedDefaults()
        ClaudeUsagePage.store(.init(freeResets: [], availableCount: 0, weeklyUsed: 42), readAt: now.addingTimeInterval(86_400), defaults: defaults)
        XCTAssertNil(ClaudeUsagePage.stored(now: now, defaults: defaults))
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "nc.audit.page.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}
