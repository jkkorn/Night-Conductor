import XCTest
@testable import NightConductor

final class ClaudeUsagePageTests: XCTestCase {
    private var saoPaulo: TimeZone { TimeZone(identifier: "America/Sao_Paulo")! }
    // 2026-12-04 10:00 in São Paulo.
    private var now: Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = saoPaulo
        return c.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 10))!
    }

    // Exactly what the Accessibility read returned from the Claude app on
    // 2026-12-04 (usage-shaped lines only; repeats included as they came).
    private let lines = [
        "Your usage", "Your usage", "This week", "Resets Friday 2:00 AM", "This week", "10% used",
        "Limit resets", "Limit resets", "4 available",
        "Fable reset · 3", "Fable reset · 3", "Fable reset · 3", "Fable reset · 3",
        "All expire Mar 9, 2027, 4:59 AM GMT-3", "Reset for free Fable reset · 3",
        "Weekly reset", "Weekly reset", "Weekly reset",
        "Expires Dec 10, 7:00 PM GMT-3", "Reset for free Weekly reset",
    ]

    func testParsesEveryFreeResetWithItsExpiry() throws {
        let page = try XCTUnwrap(ClaudeUsagePage.parse(lines, now: now))
        XCTAssertEqual(page.freeResets.count, 4)
        XCTAssertEqual(page.freeResets.filter { $0.title == "Fable reset" }.count, 3)
        let weekly = try XCTUnwrap(page.freeResets.first { $0.title == "Weekly reset" })
        var c = Calendar(identifier: .gregorian); c.timeZone = saoPaulo
        XCTAssertEqual(weekly.expiresAt, c.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 19)))
        let fable = try XCTUnwrap(page.freeResets.first { $0.title == "Fable reset" })
        XCTAssertEqual(fable.expiresAt, c.date(from: DateComponents(year: 2027, month: 3, day: 9, hour: 4, minute: 59)))
        XCTAssertEqual(page.availableCount, 4)
    }

    // The real Claude app writes dates with non-breaking spaces (U+00A0),
    // as read on 2026-12-04: "Expires Dec\u{a0}10, 7:00\u{a0}PM\u{a0}GMT-3".
    func testRealNonBreakingSpacesParse() throws {
        let real = lines.map(ClaudeUsagePage.usageShaped).compactMap { $0 } // sanity: plain lines still kept
        XCTAssertFalse(real.isEmpty)
        let nbsp = lines.map {
            $0.replacingOccurrences(of: "Mar 9, 2027, 4:59 AM GMT-3", with: "Mar\u{a0}9,\u{a0}2027, 4:59\u{a0}AM\u{a0}GMT-3")
              .replacingOccurrences(of: "Dec 10, 7:00 PM GMT-3", with: "Dec\u{a0}10, 7:00\u{a0}PM\u{a0}GMT-3")
        }
        let kept = nbsp.compactMap(ClaudeUsagePage.usageShaped)
        let page = try XCTUnwrap(ClaudeUsagePage.parse(kept, now: now))
        XCTAssertEqual(page.freeResets.count, 4)
    }

    func testWholeWeekVersusModelResets() throws {
        let page = try XCTUnwrap(ClaudeUsagePage.parse(lines, now: now))
        XCTAssertTrue(page.freeResets.first { $0.title == "Weekly reset" }!.isWholeWeek)
        XCTAssertFalse(page.freeResets.first { $0.title == "Fable reset" }!.isWholeWeek)
    }

    func testNotTheUsagePageGivesNothing() {
        XCTAssertNil(ClaudeUsagePage.parse(["Weekly reset", "Expires Dec 10, 7:00 PM GMT-3"], now: now))
        XCTAssertNil(ClaudeUsagePage.parse([], now: now))
    }

    // The page says how many are available; if our count disagrees we don't
    // trust the parse (the layout may have changed).
    func testCountMismatchIsRejected() {
        var broken = lines
        broken.removeAll { $0.hasPrefix("Expires Dec 10") }
        XCTAssertNil(ClaudeUsagePage.parse(broken, now: now))
    }

    func testYearlessDateRollsToNextYearWhenPast() throws {
        var c = Calendar(identifier: .gregorian); c.timeZone = saoPaulo
        let lateDec = c.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 10))!
        let d = try XCTUnwrap(ClaudeUsagePage.parseDate("Jan 2, 7:00 PM GMT-3", now: lateDec))
        XCTAssertEqual(c.component(.year, from: d), 2027)
    }

    // The planner: Claude's Weekly reset expires Thu 19:00, seven hours before
    // the week renews Fri 02:00, so it's use-it-or-lose-it this week.
    func testPlannerSaysSpendThenRedeemBeforeThursday() throws {
        let page = try XCTUnwrap(ClaudeUsagePage.parse(lines, now: now))
        var c = Calendar(identifier: .gregorian); c.timeZone = saoPaulo
        let renews = c.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 2))!
        var u = ProviderUsage(provider: .claude, source: "Claude Code", plan: "Ultra",
                              weekly: UsageWindow(utilization: 10, resetsAt: renews), readAt: now)
        u.freeResets = page.freeResets
        guard case .spendThenRedeem(let r, let deadline, let room) = ResetPlanner.advice(for: u, runsOutAt: nil, now: now)
        else { return XCTFail("expected spendThenRedeem") }
        XCTAssertEqual(r.title, "Weekly reset")
        XCTAssertEqual(deadline, c.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 19)))
        XCTAssertEqual(room, 90)
    }

    // Model-only resets (Fable) never drive whole-week advice.
    func testModelResetsDoNotDriveWeeklyAdvice() {
        let fable = FreeReset(id: "f", title: "Fable reset", expiresAt: now.addingTimeInterval(3600))
        var u = ProviderUsage(provider: .claude, source: "Claude Code", plan: nil,
                              weekly: UsageWindow(utilization: 50, resetsAt: now.addingTimeInterval(3 * 86_400)), readAt: now)
        u.freeResets = [fable]
        XCTAssertEqual(ResetPlanner.advice(for: u, runsOutAt: nil, now: now), .keep(count: 1, nextExpiry: fable.expiresAt))
    }

    func testUnknownResetScopeCannotPromiseAWholeWeekRefill() {
        for title in ["Bonus credit", "Reset", "New model reset", "Weekly gift", "Full discount"] {
            let grant = FreeReset(id: "unknown", title: title, expiresAt: now.addingTimeInterval(3600))
            XCTAssertFalse(grant.isWholeWeek, title)
            var usage = ProviderUsage(provider: .claude, source: "Claude", plan: nil,
                                      weekly: UsageWindow(utilization: 94, resetsAt: now.addingTimeInterval(10 * 3600)),
                                      readAt: now)
            usage.freeResets = [grant]
            XCTAssertEqual(ResetPlanner.advice(for: usage, runsOutAt: nil, now: now),
                           .keep(count: 1, nextExpiry: grant.expiresAt))
        }
    }
}

final class ClaudeUsagePageWeekTests: XCTestCase {
    private var tz: TimeZone { TimeZone(identifier: "America/Sao_Paulo")! }
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c }
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 10))! } // Friday

    func testReadsThisWeeksPercentAndRenewal() throws {
        let lines = ["Your usage", "This week", "Resets Friday 2:00 AM", "This week", "10% used",
                     "Limit resets", "1 available", "Weekly reset", "Expires Dec 10, 7:00 PM GMT-3"]
        let page = try XCTUnwrap(ClaudeUsagePage.parse(lines, now: now, calendar: cal))
        XCTAssertEqual(page.weeklyUsed, 10)
        // It's Friday 10:00, so "Friday 2:00 AM" is NEXT Friday.
        XCTAssertEqual(page.renews, cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 2)))
    }

    func testPercentWithoutResetsStillParses() throws {
        let lines = ["Your usage", "This week", "Resets Friday 2:00 AM", "42% used"]
        let page = try XCTUnwrap(ClaudeUsagePage.parse(lines, now: now, calendar: cal))
        XCTAssertEqual(page.weeklyUsed, 42)
        XCTAssertTrue(page.freeResets.isEmpty)
    }
}
