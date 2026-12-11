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

    func testDatedRenewalAndMeasuredZeroAfterTheWeekRenews() throws {
        let read = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9))!
        let visible = ["Your usage", "No usage yet. 100% of your weekly limit is available.",
                       "This week", "Resets Dec 18, 2:00 AM", "0%", "Fable", "78% used",
                       "Resets Dec 17, 2:00 AM", "Limit resets", "0 available"]
        let kept = visible.compactMap(ClaudeUsagePage.usageShaped)
        let page = try XCTUnwrap(ClaudeUsagePage.parse(kept, now: read, calendar: cal))
        XCTAssertEqual(page.weeklyUsed, 0)
        XCTAssertEqual(page.renews, cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 2)))
        XCTAssertTrue(page.inventoryKnown)
        XCTAssertEqual(page.availableCount, 0)
        XCTAssertFalse(kept.contains(visible[1]), "The prose banner is not retained")
    }

    func testDatedRenewalScreenshotKeepsThreeGroupedFableResets() throws {
        let read = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9))!
        let expanded = "New model reset · Expires Mar 9, 2027, 4:59 AM GMT-3"
        let visible = ["Your usage", "No usage yet. 100% of your weekly limit is available.",
                       "This week", "Resets Dec 18, 2:00 AM", "0%", "Fable", "0%",
                       "Resets Dec 18, 2:00 AM", "Limit resets", "3 available",
                       "Fable reset · 3", "Fable reset · 3", "All expire Mar 9, 2027, 4:59 AM GMT-3",
                       "There’s no Fable usage to reset right now.", expanded, expanded, expanded]
        let kept = visible.compactMap(ClaudeUsagePage.usageShaped)
        let page = try XCTUnwrap(ClaudeUsagePage.parse(kept, now: read, calendar: cal))
        XCTAssertEqual(page.weeklyUsed, 0)
        XCTAssertEqual(page.renews, cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 2)))
        XCTAssertEqual(page.availableCount, 3)
        XCTAssertTrue(page.inventoryKnown)
        XCTAssertEqual(page.freeResets.count, 3)
        XCTAssertTrue(page.freeResets.allSatisfy { $0.title == "Fable reset" && !$0.isWholeWeek })
        XCTAssertEqual(Set(page.freeResets.compactMap(\.expiresAt)),
                       [cal.date(from: DateComponents(year: 2027, month: 3, day: 9, hour: 4, minute: 59))!])
        XCTAssertFalse(kept.contains(expanded), "Expanded combined rows must not double-count the grouped inventory")
    }

    func testMissingWeeklyValueDoesNotBorrowFromFable() throws {
        let read = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9))!
        for weeklyLines in [["This week", "Resets Dec 18, 2:00 AM"], ["This week", "42% used"]] {
            let visible = ["Your usage"] + weeklyLines
                + ["Fable", "78% used", "Resets Dec 17, 2:00 AM", "Limit resets", "0 available"]
            let page = try XCTUnwrap(ClaudeUsagePage.parse(visible.compactMap(ClaudeUsagePage.usageShaped),
                                                         now: read, calendar: cal))
            XCTAssertEqual(page.weeklyUsed, weeklyLines.contains("42% used") ? 42 : nil)
            XCTAssertEqual(page.renews, weeklyLines.contains("42% used") ? nil
                           : cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 2)))
        }
        XCTAssertNil(ClaudeUsagePage.parse(["Your usage", "This week", "Fable", "78% used"],
                                           now: read, calendar: cal))
    }

    func testAXHeadingPrecedesPercentageRegardlessOfAttributeOrder() throws {
        let read = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9))!
        for attributes in [["AXValue": "78%", "AXTitle": "Fable"],
                           ["AXTitle": "78%", "AXValue": "Fable"],
                           ["AXDescription": "78% used", "AXValueDescription": "Fable"]] {
            let collected = ClaudeUsagePage.usageLines { attributes[$0] }
            XCTAssertEqual(collected.first, "Fable")
            let lines = ["Your usage", "This week", "Resets Dec 18, 2:00 AM"]
                + collected + ["Limit resets", "0 available"]
            let reading = try XCTUnwrap(ClaudeUsagePage.parse(lines, now: read, calendar: cal))
            XCTAssertNil(reading.weeklyUsed, "A model value cannot become the missing weekly value")
        }
    }

    func testCalendarRenewalRollsAcrossYearAndHonorsExplicitTimezone() throws {
        let read = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 10))!
        let expected = cal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 2))!
        XCTAssertEqual(ClaudeUsagePage.renewalDate("Jan 2, 2:00 AM", now: read, calendar: cal), expected)
        XCTAssertEqual(ClaudeUsagePage.renewalDate("Jan 2, 2027, 2:00 AM GMT-3", now: read, calendar: cal), expected)
        XCTAssertEqual(ClaudeUsagePage.renewalDate("Jan 2, 2027, 5:00 AM GMT+0", now: read, calendar: cal), expected)
    }

    func testInvalidCalendarRenewalsCannotNormalizeOrRollAYearAhead() {
        let read = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9))!
        for text in ["Dec 32, 2:00 AM", "Dec 18, 0:00 AM", "Dec 18, 13:00 PM", "Dec 18, 2:60 AM",
                     "Dec 18, 2:00 AM GMT+25", "Dec 18, 2:00 AM GMT+1:60", "Dec 18, 2025, 2:00 AM",
                     "Dec 10, 2:00 AM", "Mar 9, 2027, 2:00 AM", "Dec 18, 2:00 AM extra"] {
            XCTAssertNil(ClaudeUsagePage.renewalDate(text, now: read, calendar: cal), text)
        }
        let february = cal.date(from: DateComponents(year: 2026, month: 2, day: 24, hour: 9))!
        XCTAssertNil(ClaudeUsagePage.renewalDate("Feb 30, 2:00 AM", now: february, calendar: cal))
    }

    func testExpiredOrInvalidDisplayedRenewalDoesNotRefreshAnOldPercentage() throws {
        let read = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9))!
        for label in ["Resets Dec 10, 2:00 AM", "Resets Dec 32, 2:00 AM", "Resets Dec 18, 2025, 2:00 AM"] {
            for weekly in [["94%", label], [label, "94%"]] {
                let lines = (["Your usage", "This week"] + weekly + ["Fable", "0%", "Limit resets",
                    "3 available", "Fable reset · 3", "All expire Mar 9, 2027, 4:59 AM GMT-3"])
                    .compactMap(ClaudeUsagePage.usageShaped)
                let reading = try XCTUnwrap(ClaudeUsagePage.parse(lines, now: read, calendar: cal))
                XCTAssertNil(reading.weeklyUsed, label)
                XCTAssertNil(reading.renews, label)
                XCTAssertEqual(reading.freeResets.count, 3)
            }
        }
    }

    func testNewUsageShapesStayAnchoredAndDoNotKeepOrdinaryText() {
        XCTAssertEqual(ClaudeUsagePage.usageShaped("Resets Dec\u{a0}18, 2:00\u{a0}AM"), "Resets Dec 18, 2:00 AM")
        XCTAssertEqual(ClaudeUsagePage.usageShaped("Resets Jan 2, 2027, 5:00 AM GMT+0"), "Resets Jan 2, 2027, 5:00 AM GMT+0")
        XCTAssertEqual(ClaudeUsagePage.usageShaped("0%"), "0%")
        XCTAssertEqual(ClaudeUsagePage.usageShaped("Fable"), "Fable")
        for raw in ["0", "My task is 0% complete", "Resets Dec 18, 2:00 AM and a private message",
                    "No usage yet. 100% of your weekly limit is available.", "Fable private notes"] {
            XCTAssertNil(ClaudeUsagePage.usageShaped(raw), raw)
        }
        XCTAssertTrue(ClaudeUsagePage.usageLines { $0 == "AXValue" ? 0 : nil }.isEmpty)
    }
}
