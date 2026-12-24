import XCTest
@testable import NightConductor

final class ResetWatchTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    // MARK: noticing that a week reset

    func testResetDetectedWhenTheOldResetPassedAndANewOneIsLater() {
        let old = now.addingTimeInterval(-600)
        let new = old.addingTimeInterval(7 * 86_400)
        XCTAssertTrue(ResetWatch.didReset(previous: old, current: new, now: now))
    }

    func testSameWindowIsNotAReset() {
        let r = now.addingTimeInterval(3600)
        XCTAssertFalse(ResetWatch.didReset(previous: r, current: r.addingTimeInterval(30), now: now))
    }

    func testFirstReadingIsNotAReset() {
        XCTAssertFalse(ResetWatch.didReset(previous: nil, current: now.addingTimeInterval(3600), now: now))
    }

    func testAnEarlyNewWindowIsAResetEvenBeforeTheOldTime() {
        // A free reset restarts the week early: the reset jumps a week out
        // while the old reset time is still in the future.
        let old = now.addingTimeInterval(2 * 86_400)
        let new = now.addingTimeInterval(7 * 86_400)
        XCTAssertTrue(ResetWatch.didReset(previous: old, current: new, now: now))
    }

    // Review #7: an older date from a fallback source must not rewind the
    // remembered reset (that would fake a second "week reset" later).
    func testRememberedResetOnlyMovesForward() {
        let stored = now.addingTimeInterval(6 * 86_400)
        XCTAssertFalse(ResetWatch.shouldStore(current: now.addingTimeInterval(2 * 86_400), previous: stored, now: now))
        XCTAssertTrue(ResetWatch.shouldStore(current: stored.addingTimeInterval(7 * 86_400), previous: stored, now: now))
        XCTAssertTrue(ResetWatch.shouldStore(current: now.addingTimeInterval(86_400),
                                             previous: now.addingTimeInterval(-60), now: now)) // old one passed
        XCTAssertTrue(ResetWatch.shouldStore(current: now, previous: nil, now: now))
    }

    // MARK: words

    func testCountdownWords() {
        XCTAssertEqual(ResetWatch.countdown(to: now.addingTimeInterval(40 * 60), now: now), "in 40m")
        XCTAssertEqual(ResetWatch.countdown(to: now.addingTimeInterval(14 * 3600 + 600), now: now), "in 14h 10m")
        XCTAssertEqual(ResetWatch.countdown(to: now.addingTimeInterval(2 * 86_400 + 3 * 3600), now: now), "in 2d 3h")
        XCTAssertEqual(ResetWatch.countdown(to: now.addingTimeInterval(-5), now: now), "now")
    }

    func testImminentCountdownBoundariesDoNotAddACalendarDay() {
        let cases: [(TimeInterval, String)] = [
            (0, "now"), (59, "in less than 1m"), (60, "in 1m"),
            (3599, "in 59m"), (3600, "in 1h"), (7140, "in 1h 59m"),
            (86400, "in 24h"), (172799, "in 47h 59m"), (172800, "in 2d")
        ]
        for (seconds, expected) in cases {
            XCTAssertEqual(ResetWatch.countdown(to: now.addingTimeInterval(seconds), now: now), expected)
        }
    }

    func testFreeResetHonestyPerProvider() {
        XCTAssertEqual(ResetWatch.freeResetNote(provider: .chatgpt, available: 1), "1 free reset available. Use it in Codex when you want.")
        XCTAssertEqual(ResetWatch.freeResetNote(provider: .chatgpt, available: 0), "No free resets right now.")
        XCTAssertTrue(ResetWatch.freeResetNote(provider: .claude, available: 0).contains("Reset count unknown"))
        XCTAssertTrue(ResetWatch.freeResetNote(provider: .grok, available: 0).contains("doesn't report"))
    }
}

final class AtLimitStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func claude(_ pct: Double, readAgo: TimeInterval = 60) -> ProviderUsage {
        ProviderUsage(provider: .claude, source: "Claude Code", plan: nil,
                      weekly: UsageWindow(utilization: pct, resetsAt: now.addingTimeInterval(36 * 3600)),
                      readAt: now.addingTimeInterval(-readAgo))
    }

    // At 100% the week is spent: "ease off" or "you'll run out" would be false.
    func testFullWeekIsAtTheLimitNotAhead() {
        let a = BurnAssessment(evenPacePercent: 60, runsOutAt: nil, recentRate: 9, usualRate: 3, isBurningHot: true)
        let status = PaceStatus.of(claude(100), a, now: now)
        XCTAssertEqual(status, .atLimit)
        let s = status.sentence(usage: claude(100), assessment: a, now: now)
        XCTAssertTrue(s.hasPrefix("At the weekly limit."), s)
        XCTAssertTrue(s.contains("in 36h"), s)
    }

    func testHeadlineSaysAtItsLimit() {
        let a = BurnAssessment.unknown
        XCTAssertEqual(UsageSummary.headline([(claude(100), a)], now: now), "Claude is at its weekly limit.")
    }

    func testAStaleFullReadingIsStaleNotAtLimit() {
        XCTAssertEqual(PaceStatus.of(claude(100, readAgo: 2 * 86_400), .unknown, now: now),
                       .stale(now.addingTimeInterval(-2 * 86_400)))
    }
}
