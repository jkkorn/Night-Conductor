import XCTest

@testable import NightConductor

/// ChatGPT usage read from the account itself (via the official Codex
/// app-server), so cloud runs such as Conductor Build count, not just Codex
/// runs that happened to write files on this Mac.
final class CodexAccountReaderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_600_000)

    private func response(_ result: String) -> Data {
        Data(#"{"id":1,"result":{}}"#.utf8) + Data("\n".utf8)
            + Data(#"{"method":"some/notification","params":{}}"#.utf8) + Data("\n".utf8)
            // app-server sends one JSON message per line
            + Data(#"{"id":2,"result":\#(result.replacingOccurrences(of: "\n", with: " "))}"#.utf8)
            + Data("\n".utf8)
    }

    func testParsesWeeklyUsageFromAccount() throws {
        let data = response(#"""
            {"rateLimits":{"primary":{"usedPercent":51,"windowDurationMins":10080,"resetsAt":1796062982},
             "secondary":null,"planType":"pro"},
             "rateLimitResetCredits":{"availableCount":3,"credits":[]}}
            """#)
        let usage = try XCTUnwrap(CodexAccountReader.parse(data, now: now))
        XCTAssertEqual(usage.provider, .chatgpt)
        XCTAssertEqual(usage.weekly.utilization, 51)
        XCTAssertEqual(usage.weekly.resetsAt, Date(timeIntervalSince1970: 1_796_062_982))
        XCTAssertEqual(usage.windowLength, 10080 * 60)
        XCTAssertEqual(usage.plan, "Pro")
        XCTAssertEqual(usage.readAt, now)
        XCTAssertEqual(usage.freeResetsAvailable, 3)
        XCTAssertFalse(usage.isResetSinceReading)
    }

    // The shape the real Codex app returned on 2026-12-03 (ids shortened).
    func testEachFreeResetKeepsItsOwnExpiry() throws {
        let data = response(#"""
            {"rateLimits":{"primary":{"usedPercent":51,"windowDurationMins":10080,"resetsAt":1796062982},"planType":"pro"},
             "rateLimitResetCredits":{"availableCount":2,"credits":[
               {"id":"RateLimitResetCredit_a","resetType":"codexRateLimits","status":"available",
                "grantedAt":1794523100,"expiresAt":1797115100,"title":"Full reset"},
               {"id":"RateLimitResetCredit_b","resetType":"codexRateLimits","status":"redeemed",
                "grantedAt":1795673572,"expiresAt":1798265572,"title":"Full reset"}]}}
            """#)
        let usage = try XCTUnwrap(CodexAccountReader.parse(data, now: now))
        XCTAssertEqual(usage.freeResets, [FreeReset(id: "RateLimitResetCredit_a", title: "Full reset",
                                                    expiresAt: Date(timeIntervalSince1970: 1_797_115_100))])
    }

    func testPicksTheLongerWindowWhenBothArePresent() throws {
        let data = response(#"""
            {"rateLimits":{"primary":{"usedPercent":80,"windowDurationMins":300,"resetsAt":1795601000},
             "secondary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":1796062982},"planType":"plus"}}
            """#)
        let usage = try XCTUnwrap(CodexAccountReader.parse(data, now: now))
        XCTAssertEqual(usage.weekly.utilization, 40)
        XCTAssertEqual(usage.freeResetsAvailable, 0)
    }

    func testWeeklyUsedAndFullResetExpiryAreSeparateFromHistory() throws {
        let prior = Array(repeating: #"{"status":"redeemed","title":"Full reset"}"#, count: 51)
        let available = #"{"id":"active","status":"available","expiresAt":1796451120,"title":"Full reset"}"#
        let credits = (prior + ["null", available]).joined(separator: ",")
        let data = response(#"""
            {"rateLimits":{"primary":{"usedPercent":4,"windowDurationMins":300,"resetsAt":1795601000},
             "secondary":{"usedPercent":96,"windowDurationMins":10080,"resetsAt":1796062982}},
             "rateLimitResetCredits":{"availableCount":1,"credits":[\#(credits)]}}
            """#)
        let usage = try XCTUnwrap(CodexAccountReader.parse(data, now: now))
        XCTAssertEqual(usage.weekly.utilization, 96)
        XCTAssertEqual(usage.weekly.resetsAt, Date(timeIntervalSince1970: 1_796_062_982))
        XCTAssertEqual(usage.freeResets, [FreeReset(id: "active", title: "Full reset",
                                                    expiresAt: ISO.parse("2026-12-05T06:12:00Z"))])
    }

    func testShortWindowCannotBecomeWeeklyUsageButKeepsConfirmedCredits() throws {
        let data = response(#"""
            {"rateLimits":{"primary":{"usedPercent":99,"windowDurationMins":300,"resetsAt":1795601000}},
             "rateLimitResetCredits":{"credits":[{"title":"Full reset","status":"available","expiresAt":1797115100}]}}
            """#)
        let usage = try XCTUnwrap(CodexAccountReader.parse(data, now: now))
        XCTAssertTrue(usage.isResetSinceReading)
        XCTAssertNil(usage.weekly.resetsAt)
        XCTAssertFalse(usage.canAdvise(now: now))
        XCTAssertEqual(usage.freeResetsAvailable, 1)
        XCTAssertEqual(ResetPlanner.advice(for: usage, runsOutAt: nil, now: now), .readingUnavailable)
    }

    func testSelectsWeeklyRatherThanLongestOrOnlyShortWindow() throws {
        let data = response(#"""
            {"rateLimits":{"primary":{"usedPercent":17,"windowDurationMins":10080},
             "secondary":{"usedPercent":92,"windowDurationMins":43200}}}
            """#)
        XCTAssertEqual(CodexAccountReader.parse(data, now: now)?.weekly.utilization, 17)
        let shortOnly = response(#"{"rateLimits":{"primary":{"usedPercent":50,"windowDurationMins":300}}}"#)
        XCTAssertNil(CodexAccountReader.parse(shortOnly, now: now))
        let log = #"{"timestamp":"2026-11-15T20:13:19Z","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":50,"window_minutes":300}}}}"#
        XCTAssertNil(CodexUsageReader.parseLine(log, now: now))
    }

    func testNamedCodexBucketWinsOverSeparateLimits() throws {
        let data = response(#"""
            {"rateLimits":{"limitId":"other","primary":{"usedPercent":92,"windowDurationMins":10080}},
             "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":17,"windowDurationMins":10080}}}}
            """#)
        XCTAssertEqual(CodexAccountReader.parse(data, now: now)?.weekly.utilization, 17)
        let other = #"{"timestamp":"2026-11-15T20:13:19Z","payload":{"type":"token_count","rate_limits":{"limit_id":"other","primary":{"used_percent":92,"window_minutes":10080}}}}"#
        XCTAssertNil(CodexUsageReader.parseLine(other, now: now))
    }

    func testCappedDetailsCannotInventScopeOrAnExpiry() throws {
        let data = response(#"""
            {"rateLimits":{"primary":{"usedPercent":94,"windowDurationMins":10080}},
             "rateLimitResetCredits":{"availableCount":3,"credits":[
               {"id":"full","status":"available","expiresAt":1797115100,"title":"Full reset"},
               {"id":"other","resetType":"codexRateLimits","status":"available","title":null}]}}
            """#)
        let usage = try XCTUnwrap(CodexAccountReader.parse(data, now: now))
        XCTAssertEqual(usage.freeResetsAvailable, 3)
        XCTAssertEqual(usage.freeResets.filter(\.isWholeWeek).map(\.id), ["full"])
        XCTAssertEqual(usage.freeResets.compactMap(\.expiresAt), [Date(timeIntervalSince1970: 1_797_115_100)])
        let zero: [String: Any] = ["availableCount": 0, "credits": [["status": "available", "title": "Full reset"]]]
        XCTAssertEqual(CodexAccountReader.freeResets(zero, now: now), [])
    }

    func testMissingInventoryIsNotAConfirmedEmptyBalance() throws {
        for (value, known) in [("null", false), ("{}", false), (#"{"credits":[]}"#, true),
                               (#"{"availableCount":0,"credits":null}"#, true)] {
            let data = response(#"""
                {"rateLimits":{"primary":{"usedPercent":11,"windowDurationMins":10080}},
                 "rateLimitResetCredits":\#(value)}
                """#)
            let usage = try XCTUnwrap(CodexAccountReader.parse(data, now: now))
            XCTAssertEqual(usage.resetInventoryReadAt, known ? now : nil)
        }
    }

    func testInventoryOnlyResponsePreservesResetsAndDoesNotClaimZeroUsage() throws {
        let usage = try XCTUnwrap(CodexAccountReader.parse(response(
            #"{"rateLimits":null,"rateLimitResetCredits":{"availableCount":1,"credits":null}}"#
        ), now: now))
        XCTAssertTrue(usage.isResetSinceReading)
        XCTAssertFalse(usage.canUseForPlanning(now: now))
        XCTAssertEqual(usage.freeResetsAvailable, 1)
        XCTAssertEqual(usage.resetInventoryReadAt, now)
    }

    func testScopeExplainsSharedUsageAndInstantText() throws {
        let detail = try XCTUnwrap(ProviderID.chatgpt.allowanceScopeDetail)
        XCTAssertTrue(detail.contains("higher reasoning"))
        XCTAssertTrue(detail.contains("Instant text"))
        XCTAssertFalse(detail.lowercased().contains("ordinary"))
    }

    func testErrorsAndGarbageGiveNothing() {
        XCTAssertNil(CodexAccountReader.parse(Data(#"{"id":2,"error":{"message":"not logged in"}}"#.utf8), now: now))
        XCTAssertNil(CodexAccountReader.parse(Data("not json\n".utf8), now: now))
        XCTAssertNil(CodexAccountReader.parse(response(#"{"rateLimits":null}"#), now: now))
    }

    func testAbsurdValuesAreBounded() throws {
        let data = response(#"""
            {"rateLimits":{"primary":{"usedPercent":1e9,"windowDurationMins":10080,"resetsAt":1e300},"planType":"pro"}}
            """#)
        let usage = try XCTUnwrap(CodexAccountReader.parse(data, now: now))
        XCTAssertEqual(usage.weekly.utilization, 100)
        XCTAssertNil(usage.weekly.resetsAt)
    }
}

/// Talks to the real Codex and account. Opt-in: NC_LIVE=1 swift test --filter CodexAccountLiveTests
final class CodexAccountLiveTests: XCTestCase {
    func testReadsTheRealAccount() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NC_LIVE"] == "1", "live check is opt-in")
        let started = Date()
        let usage = try XCTUnwrap(CodexAccountReader.read(), "no reading from the account")
        print("LIVE ChatGPT: \(Int(usage.weekly.utilization))% used, plan \(usage.plan ?? "?"), resets \(String(describing: usage.weekly.resetsAt)), free resets \(usage.freeResetsAvailable), took \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
    }
}
