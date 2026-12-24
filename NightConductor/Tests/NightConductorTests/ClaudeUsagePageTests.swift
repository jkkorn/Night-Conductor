import XCTest
@testable import NightConductor

final class ClaudeInventoryMergeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var renewal: Date { now.addingTimeInterval(3 * 86_400) }
    private var grant: FreeReset {
        FreeReset(id: "weekly", title: "Weekly reset", expiresAt: now.addingTimeInterval(2 * 86_400))
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "ClaudeInventoryMergeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func account(_ used: Double, renewal: Date, at: Date) -> ProviderUsage {
        ProviderUsage(provider: .claude, source: "Claude Code", plan: nil,
                      weekly: UsageWindow(utilization: used, resetsAt: renewal), readAt: at)
    }

    func testMeterDropInvalidatesGrantsUntilANewPageConfirmsThem() throws {
        let defaults = try isolatedDefaults()
        let page = ClaudeUsagePage.Reading(freeResets: [grant], availableCount: 1, weeklyUsed: 91, renews: renewal)
        ClaudeUsagePage.store(page, readAt: now.addingTimeInterval(-300), defaults: defaults)
        let reduced = account(2, renewal: renewal, at: now)
        XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: reduced, previous: nil, now: now, defaults: defaults), reduced)
        let stored = try XCTUnwrap(ClaudeUsagePage.stored(now: now, defaults: defaults))
        XCTAssertFalse(stored.inventoryIsFresh)
        XCTAssertNil(stored.weeklyUsed, "An unavailable account must not resurrect a pre-reset meter")
        let later = now.addingTimeInterval(3600)
        let risen = account(95, renewal: renewal, at: later)
        XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: risen, previous: nil, now: later, defaults: defaults), risen)
        ClaudeUsagePage.store(page, readAt: later.addingTimeInterval(1), defaults: defaults)
        let refreshed = try XCTUnwrap(ClaudeUsagePage.mergedUsage(account: risen, previous: nil,
            now: later.addingTimeInterval(1), defaults: defaults))
        XCTAssertEqual(refreshed.freeResets, [grant])
        XCTAssertEqual(refreshed.weekly.utilization, 91)
        XCTAssertEqual(refreshed.source, "Claude app")
    }

    func testDropFromLaterSampleInvalidatesEvenWhenAboveOriginalPageValue() throws {
        let defaults = try isolatedDefaults()
        ClaudeUsagePage.store(.init(freeResets: [grant], availableCount: 1, weeklyUsed: 10, renews: renewal),
                              readAt: now.addingTimeInterval(-3600), defaults: defaults)
        let previous = UsageSample(at: now.addingTimeInterval(-300), percent: 98, resetsAt: renewal)
        let current = account(15, renewal: renewal, at: now)
        XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: current, previous: previous, now: now, defaults: defaults), current)
        XCTAssertEqual(ClaudeUsagePage.stored(now: now, defaults: defaults)?.inventoryIsFresh, false)
    }

    func testRenewalInvalidatesBothPositiveAndZeroInventoryWithoutNeedingANetworkReading() throws {
        let defaults = try isolatedDefaults()
        for grants in [[grant], []] {
            ClaudeUsagePage.store(.init(freeResets: grants, availableCount: grants.count, weeklyUsed: 90, renews: now),
                                  readAt: now.addingTimeInterval(-120), defaults: defaults)
            let cached = try XCTUnwrap(ClaudeUsagePage.stored(now: now, defaults: defaults))
            XCTAssertFalse(cached.inventoryIsFresh)
            XCTAssertTrue(cached.resets.isEmpty)
            let renewed = account(0, renewal: now.addingTimeInterval(ProviderUsage.week), at: now)
            XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: renewed, previous: nil, now: now, defaults: defaults), renewed)
        }
    }

    func testChangedAccountWindowInvalidatesInventoryWithNoDrop() throws {
        let defaults = try isolatedDefaults()
        let current = account(92, renewal: renewal, at: now)
        ClaudeUsagePage.store(.init(freeResets: [grant], availableCount: 1, weeklyUsed: 70,
                                    renews: renewal.addingTimeInterval(-86_400)),
                              readAt: now.addingTimeInterval(-600), defaults: defaults)
        XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: current, previous: nil, now: now, defaults: defaults), current)
        ClaudeUsagePage.store(.init(freeResets: [grant], availableCount: 1),
                              readAt: now.addingTimeInterval(-600), defaults: defaults)
        var restarted = current
        restarted.explicitStart = now.addingTimeInterval(-300)
        XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: restarted, previous: nil, now: now, defaults: defaults), restarted)
    }

    func testMeterRefreshRespectsPageRoundingAndCannotExtendInventoryAge() throws {
        let defaults = try isolatedDefaults()
        let readAt = now.addingTimeInterval(-ClaudeUsagePage.maxInventoryAge + 1)
        ClaudeUsagePage.store(.init(freeResets: [grant], availableCount: 1, weeklyUsed: 82,
                                    renews: renewal.addingTimeInterval(-59)), readAt: readAt, defaults: defaults)
        let current = account(81.8, renewal: renewal, at: now)
        let merged = try XCTUnwrap(ClaudeUsagePage.mergedUsage(account: current, previous: nil, now: now, defaults: defaults))
        XCTAssertEqual(merged.readAt, now)
        XCTAssertEqual(merged.freeResets, [grant])
        XCTAssertEqual(ClaudeUsagePage.stored(now: now, defaults: defaults)?.readAt, readAt)
        let expired = now.addingTimeInterval(2)
        XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: current, previous: nil, now: expired, defaults: defaults), current)
    }

    func testInventoryOnlyPageCannotSupplyAPercentageAndIsForgottenOnClear() throws {
        let defaults = try isolatedDefaults()
        ClaudeUsagePage.store(.init(freeResets: [grant], availableCount: 1), readAt: now, defaults: defaults)
        let reading = try XCTUnwrap(ClaudeUsagePage.mergedUsage(account: nil, previous: nil, now: now, defaults: defaults))
        XCTAssertEqual(reading.freeResets, [grant])
        XCTAssertTrue(reading.isResetSinceReading)
        XCTAssertFalse(reading.canUseForPlanning(now: now))
        let later = now.addingTimeInterval(60)
        let metered = account(50, renewal: renewal, at: later)
        XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: metered, previous: nil, now: later, defaults: defaults)?.freeResets, [grant])
        LocalHistory.clearAll(defaults: defaults, samplesURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        XCTAssertNil(ClaudeUsagePage.mergedUsage(account: nil, previous: nil, now: later, defaults: defaults))
        XCTAssertEqual(ClaudeUsagePage.mergedUsage(account: metered, previous: nil, now: later, defaults: defaults), metered)
    }
}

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

    func testHolidayOfferIsSeparateFromWeeklyMeterAndGroupedModelGrants() throws {
        let read = cal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 1))!
        let visible = ["Your usage", "Ultra", "36% of your weekly limit used.", "This week", "2x",
                       "Resets Friday 2:00 AM", "Now: day 6 of 7", "36%", "Usage we’re covering for you",
                       "Holiday usage", "Ends Jan\u{a0}3", "2x as far", "Limit resets", "3 available",
                       "Fable reset · 3", "Fable reset · 3", "All expire Mar 17, 2027, 6:30 AM GMT-3",
                       "Refills your Fable allowance and gives back what Fable used on your weekly limit.",
                       "Reset for free"]
        let retained = visible.compactMap(ClaudeUsagePage.usageShaped)
        let page = try XCTUnwrap(ClaudeUsagePage.parse(retained, now: read, calendar: cal))
        XCTAssertEqual(page.weeklyUsed, 36)
        XCTAssertEqual(page.renews, cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 2)))
        XCTAssertEqual(page.holidayBonus?.multiplier, 2)
        XCTAssertEqual(page.holidayBonus?.endsOn, cal.date(from: DateComponents(year: 2027, month: 1, day: 3)))
        XCTAssertEqual(page.availableCount, 3)
        XCTAssertEqual(page.freeResets.count, 3)
        XCTAssertTrue(page.freeResets.allSatisfy { $0.title == "Fable reset" && !$0.isWholeWeek })
        XCTAssertEqual(Set(page.freeResets.compactMap(\.expiresAt)),
                       [cal.date(from: DateComponents(year: 2027, month: 3, day: 17, hour: 6, minute: 30))!])
        XCTAssertFalse(retained.contains { $0.hasPrefix("Refills your Fable") })
        XCTAssertFalse(retained.contains("Reset for free"))

        let suite = "ClaudeUsagePageWeekTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ClaudeUsagePage.store(page, readAt: read, defaults: defaults)
        let cached = try XCTUnwrap(ClaudeUsagePage.stored(now: read, defaults: defaults, calendar: cal))
        XCTAssertEqual(cached.holidayBonus, page.holidayBonus)
        XCTAssertEqual(cached.weeklyUsed, 36)
        XCTAssertEqual(cached.resets.count, 3)
        XCTAssertNil(ClaudeUsagePage.stored(now: read.addingTimeInterval(86_401),
                                           defaults: defaults, calendar: cal)?.holidayBonus)
        let lastDay = cal.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 21))!
        ClaudeUsagePage.store(page, readAt: lastDay, defaults: defaults)
        XCTAssertNil(ClaudeUsagePage.stored(now: lastDay.addingTimeInterval(4 * 3600),
                                           defaults: defaults, calendar: cal)?.holidayBonus)
        ClaudeUsagePage.forget(defaults: defaults)
        XCTAssertNil(ClaudeUsagePage.stored(now: lastDay, defaults: defaults, calendar: cal))
    }

    func testHolidayBadgeIsInsufficientAndExtraTextIsNeverKept() throws {
        let lines = ["Your usage", "44% of your weekly limit used.", "This week 2x", "Resets Friday 2:00 AM"]
        for extra in [["Holiday usage", "Ends Jan 3"], ["Ends Jan 3", "2x as far"],
                      ["Holiday usage", "2x as far", "Ends Dec 3"], ["Holiday usage", "Ends Dec 32", "2x as far"],
                      ["Holiday usage", "Ends Jan 3", "Ends Jan 4", "2x as far"],
                      ["Holiday usage", "Ends Jan 3", "2x as far", "3x as far"],
                      ["Holiday usage", "Ends Jan 3", "Fable", "2x as far", "79%"]] {
            let kept = (lines + extra).compactMap(ClaudeUsagePage.usageShaped)
            let page = try XCTUnwrap(ClaudeUsagePage.parse(kept, now: now, calendar: cal))
            XCTAssertEqual(page.weeklyUsed, 44)
            XCTAssertNil(page.holidayBonus)
            XCTAssertFalse(page.inventoryKnown)
        }
        for text in ["A message about Holiday usage", "Ends Jan 3 private", "2x as far as before",
                     "48% of your weekly limit used. extra content", "This week 2x private"] {
            XCTAssertNil(ClaudeUsagePage.usageShaped(text))
        }
        XCTAssertNil(ClaudeUsagePage.parse(["Your usage", "This week", "Holiday usage", "38%"],
                                           now: now, calendar: cal))
        XCTAssertNil(ClaudeUsagePage.parse(["Your usage", "44% of your weekly limit used.", "This week", "65%"],
                                           now: now, calendar: cal))
        XCTAssertNil(ClaudeUsagePage.parse(["Your usage", "44% of your weekly limit used.", "This week",
                                           "Resets Dec 3, 2:00 AM"], now: now, calendar: cal))
    }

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
