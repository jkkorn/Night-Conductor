import XCTest
@testable import NightConductor

final class WorkPlannerTests: XCTestCase {
    private let workweek = WorkSchedule(startHour: 9, endHour: 18, weekdays: [2, 3, 4, 5, 6])

    private func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, minute: Int = 0, month: Int = 12,
                      calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func usage(_ provider: ProviderID, _ used: Double, readAt: Date, renewal: Date?) -> ProviderUsage {
        ProviderUsage(provider: provider, source: "Test account", plan: nil,
                      weekly: UsageWindow(utilization: used, resetsAt: renewal), readAt: readAt)
    }

    func testScheduleValidationAndPersistence() throws {
        for invalid in [WorkSchedule(startHour: 9, endHour: 9, weekdays: [2]),
                        WorkSchedule(startHour: 24, endHour: 9, weekdays: [2]),
                        WorkSchedule(startHour: 9, endHour: 25, weekdays: [2]),
                        WorkSchedule(startHour: 9, endHour: 18, weekdays: []),
                        WorkSchedule(startHour: 9, endHour: 18, weekdays: [0, 2, 8])] {
            XCTAssertFalse(invalid.isValid)
            XCTAssertNil(invalid.practicalDeadline(before: Date(), calendar: calendar()))
        }
        XCTAssertTrue(workweek.isValid)
        let overnight = WorkSchedule(startHour: 22, endHour: 3, weekdays: [2, 5, 7])
        XCTAssertTrue(overnight.isValid)
        XCTAssertEqual(try JSONDecoder().decode(WorkSchedule.self, from: JSONEncoder().encode(overnight)), overnight)
    }

    func testDeadlineFollowsTheLastUsableShiftThroughTheWeekend() {
        let local = calendar()
        XCTAssertEqual(workweek.practicalDeadline(before: date(10, 15, calendar: local), calendar: local),
                       date(10, 15, calendar: local))
        XCTAssertEqual(workweek.practicalDeadline(before: date(10, 18, calendar: local), calendar: local),
                       date(10, 18, calendar: local))
        XCTAssertEqual(workweek.practicalDeadline(before: date(11, 2, calendar: local), calendar: local),
                       date(10, 18, calendar: local))
        XCTAssertEqual(workweek.practicalDeadline(before: date(14, 9, calendar: local), calendar: local),
                       date(11, 18, calendar: local))
        XCTAssertEqual(workweek.workSeconds(from: date(11, 17, calendar: local),
                                            to: date(14, 11, calendar: local), calendar: local), 3 * 3600)
        XCTAssertEqual(workweek.workSeconds(from: .distantPast, to: .distantFuture, calendar: local), 0)
    }

    func testOvernightShiftUsesTheWeekdayItStarted() {
        let local = calendar()
        let fridayNights = WorkSchedule(startHour: 22, endHour: 3, weekdays: [6])
        let whileWorking = date(12, 2, calendar: local)
        let afterWork = date(12, 4, calendar: local)
        XCTAssertEqual(fridayNights.practicalDeadline(before: whileWorking, calendar: local), whileWorking)
        XCTAssertEqual(fridayNights.practicalDeadline(before: afterWork, calendar: local),
                       date(12, 3, calendar: local))
        XCTAssertEqual(fridayNights.workSeconds(from: date(11, 20, calendar: local), to: afterWork,
                                               calendar: local), 5 * 3600)
        XCTAssertEqual(fridayNights.practicalDeadline(before: date(18, 22, calendar: local), calendar: local),
                       date(12, 3, calendar: local))
    }

    func testWorkSecondsAndDeadlinesFollowLocalClockChanges() {
        let local = calendar("America/Los_Angeles")
        let sunday = WorkSchedule(startHour: 1, endHour: 4, weekdays: [1])
        let springStart = date(8, 0, month: 3, calendar: local)
        let springEnd = date(8, 5, month: 3, calendar: local)
        XCTAssertEqual(sunday.workSeconds(from: springStart, to: springEnd, calendar: local), 2 * 3600)

        let skippedEnd = WorkSchedule(startHour: 1, endHour: 2, weekdays: [1])
        XCTAssertEqual(skippedEnd.practicalDeadline(before: springEnd, calendar: local),
                       date(8, 3, month: 3, calendar: local))

        let fallStart = date(1, 0, month: 11, calendar: local)
        let fallEnd = date(1, 5, month: 11, calendar: local)
        XCTAssertEqual(sunday.workSeconds(from: fallStart, to: fallEnd, calendar: local), 4 * 3600)
        let repeatedEnd = WorkSchedule(startHour: 0, endHour: 1, weekdays: [1])
        XCTAssertEqual(repeatedEnd.practicalDeadline(before: fallEnd, calendar: local),
                       date(1, 9, month: 11, calendar: calendar()))
    }

    func testShiftSuitableWorkBeforeTheLastWorkingDeadline() throws {
        let local = calendar()
        let now = date(10, 16, calendar: local)
        let renewal = date(11, 2, calendar: local)
        let chatgpt = usage(.chatgpt, 24, readAt: now, renewal: renewal)
        let claude = usage(.claude, 81, readAt: now, renewal: date(15, 12, calendar: local))
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [claude, chatgpt], assessments: [:],
                                                            schedule: workweek, now: now, calendar: local))
        XCTAssertEqual(result.kind, .shiftWork)
        XCTAssertEqual(result.provider, .chatgpt)
        XCTAssertEqual(result.headline, "Try ChatGPT for your next task")
        XCTAssertTrue(result.detail.contains("ChatGPT is 24% used and Claude is 81% used"), result.detail)
        XCTAssertTrue(result.detail.contains("Work ends Thu"), result.detail)
        XCTAssertTrue(result.detail.contains("renews in 10h (Fri"), result.detail)
        XCTAssertEqual(result.practicalDeadline, date(10, 18, calendar: local))
        XCTAssertEqual(result.exactDeadline, renewal)
        XCTAssertEqual(result.exactRenewal, renewal)
        XCTAssertNil(WorkPlanner.recommendation(usages: [claude, chatgpt], assessments: [:], schedule: workweek,
                                               now: date(10, 19, calendar: local), calendar: local))
    }

    func testShortTaskAndFullResetHaveDifferentWorkingDeadlines() throws {
        let local = calendar("America/Argentina/Buenos_Aires")
        let schedule = WorkSchedule(startHour: 8, endHour: 20, weekdays: Set(2...6))
        let now = date(24, 1, minute: 10, calendar: local)
        let renewal = date(25, 2, calendar: local)
        let expires = date(26, 3, minute: 50, calendar: local)
        let claude = usage(.claude, 51, readAt: now, renewal: renewal)
        var chat = usage(.chatgpt, 94, readAt: now, renewal: date(28, 14, minute: 15, calendar: local))
        chat.freeResets = [.init(id: "one", title: "Full reset", expiresAt: expires)]
        let hot = BurnAssessment(evenPacePercent: 80, runsOutAt: nil, recentRate: 6, usualRate: 2, isBurningHot: true)
        let style = Date.FormatStyle(locale: local.locale!, calendar: local, timeZone: local.timeZone)
            .weekday(.abbreviated).hour().minute()
        for isHot in [false, true] {
            let result = try XCTUnwrap(WorkPlanner.recommendation(
                usages: [claude, chat], assessments: isHot ? [.claude: hot] : [:],
                schedule: schedule, now: now, calendar: local))
            XCTAssertEqual(result.kind, isHot ? .shortBlock : .shiftWork)
            XCTAssertEqual(result.provider, .claude)
            XCTAssertEqual(result.protectedProvider, .chatgpt)
            XCTAssertEqual(result.exactRenewal, renewal)
            XCTAssertEqual(result.practicalDeadline, date(24, 20, calendar: local))
            XCTAssertTrue(result.detail.contains(date(24, 20, calendar: local).formatted(style)), result.detail)
            XCTAssertTrue(result.detail.contains(date(25, 20, calendar: local).formatted(style)), result.detail)
            XCTAssertTrue(result.detail.contains(expires.formatted(style)), result.detail)
            XCTAssertTrue(result.detail.contains("ChatGPT’s full reset"), result.detail)
            XCTAssertTrue(result.detail.contains("94% used"), result.detail)
            XCTAssertTrue(result.detail.contains("may move the next renewal"), result.detail)
            XCTAssertEqual(result.detail.contains("Recheck in 30 min"), isHot)
        }
    }

    func testHotCandidateNeedsRoomForABusyHourOrShowConfirmedResetInstead() throws {
        let local = calendar()
        let now = date(24, 17, calendar: local)
        let renewal = date(25, 2, calendar: local)
        let claude = usage(.claude, 51, readAt: now, renewal: renewal)
        var chat = usage(.chatgpt, 94, readAt: now, renewal: date(28, 14, calendar: local))
        chat.freeResets = [.init(id: "one", title: "Full reset", expiresAt: date(26, 3, calendar: local))]
        func plan(_ account: ProviderUsage, rate: Double = 6, usual: Double? = 2,
                  out: Date? = nil, log: UsageSampleLog? = nil) -> WorkRecommendation? {
            let hot = BurnAssessment(evenPacePercent: 80, runsOutAt: out,
                                     recentRate: rate, usualRate: usual, isBurningHot: true)
            return WorkPlanner.recommendation(usages: [chat, account], assessments: [.claude: hot],
                                              schedule: workweek, now: now, calendar: local, sampleLog: log)
        }
        XCTAssertEqual(plan(claude)?.kind, .shortBlock)
        XCTAssertEqual(plan(claude, rate: 22)?.kind, .useReset)
        XCTAssertEqual(plan(claude, usual: nil)?.kind, .useReset)
        XCTAssertEqual(plan(claude, out: date(24, 19, calendar: local))?.kind, .useReset)
        XCTAssertEqual(plan(usage(.claude, 56, readAt: now, renewal: renewal))?.kind, .useReset)
        XCTAssertEqual(plan(usage(.claude, 51, readAt: now, renewal: date(27, 2, calendar: local)))?.kind, .useReset)
        XCTAssertEqual(plan(usage(.claude, 51, readAt: now.addingTimeInterval(-3601), renewal: renewal))?.kind, .useReset)

        // The last hour looks safe, but two past blocks reached 25 points.
        var log = UsageSampleLog()
        var used = 0.0
        for index in 0...32 {
            if index > 0, index.isMultiple(of: 4) { used += index <= 8 ? 25 : 2 }
            let at = now.addingTimeInterval(TimeInterval(index - 32) * 900)
            log = log.appending(.init(at: at, percent: used, resetsAt: renewal), for: .claude, now: now)
        }
        XCTAssertEqual(plan(claude, log: log)?.kind, .useReset)
        let hot = BurnAssessment(evenPacePercent: 80, runsOutAt: nil, recentRate: 6, usualRate: 2, isBurningHot: true)
        let settings = AlertSettings(burnHot: false, runOut: false, switchWork: true)
        let alert = UsageAlerts.switchOpportunity(usages: [chat, claude], assessments: [.claude: hot],
                                                  schedule: workweek, settings: settings, now: now, calendar: local)
        XCTAssertNil(alert, "A short option in the open popover must not trigger a switch alert")
        let calm = usage(.grok, 30, readAt: now, renewal: date(28, 1, calendar: local))
        let backup = WorkPlanner.recommendation(usages: [chat, claude, calm], assessments: [.claude: hot],
                                                schedule: workweek, now: now, calendar: local)
        XCTAssertEqual(backup?.provider, .grok)
    }

    func testReviewWinsOnLastShiftAndSwitchAdviceNeverInventsAGrant() throws {
        let local = calendar()
        let now = date(24, 16, calendar: local)
        let claude = usage(.claude, 35, readAt: now, renewal: date(25, 2, calendar: local))
        let expires = date(26, 3, calendar: local)
        let unconfirmedOrDistant: [(String, Date?)] = [
            ("Fable reset", expires), ("Other", expires), ("Full reset", date(28, 19, calendar: local)),
            ("Full reset", now), ("Full reset", nil)
        ]
        for (title, expiry) in unconfirmedOrDistant {
            var chat = usage(.chatgpt, 94, readAt: now, renewal: date(29, 15, calendar: local))
            chat.freeResets = [.init(id: "one", title: title, expiresAt: expiry)]
            let result = try XCTUnwrap(WorkPlanner.recommendation(
                usages: [chat, claude], assessments: [:], schedule: workweek, now: now, calendar: local))
            XCTAssertEqual(result.kind, .shiftWork)
            XCTAssertFalse(result.detail.contains("reset"), result.detail)
        }
        for hour in [15, 22] {
            let friday = date(25, hour, calendar: local)
            var chat = usage(.chatgpt, 94, readAt: friday, renewal: date(28, 15, calendar: local))
            chat.freeResets = [.init(id: "one", title: "Full reset", expiresAt: expires)]
            let other = usage(.claude, 15, readAt: friday, renewal: date(30, 2, calendar: local))
            let result = try XCTUnwrap(WorkPlanner.recommendation(
                usages: [chat, other], assessments: [:], schedule: workweek, now: friday, calendar: local))
            XCTAssertEqual(result.kind, .useReset)
            XCTAssertEqual(result.provider, .chatgpt)
            XCTAssertEqual(result.practicalDeadline, hour < 18 ? date(25, 18, calendar: local) : nil)
            XCTAssertEqual(result.exactDeadline, expires)
            XCTAssertTrue(result.detail.contains("Claude has room"), result.detail)
            XCTAssertTrue(result.detail.contains("may move the next renewal"), result.detail)
            XCTAssertFalse(result.headline.contains("Fri") && hour == 22, result.headline)
        }
    }

    func testWorkingLateCanUseAnImminentRenewalAfterScheduledWorkEnds() throws {
        let local = calendar()
        let now = date(11, 1, calendar: local)
        let renewal = date(11, 2, calendar: local)
        let chatgpt = usage(.chatgpt, 30, readAt: now, renewal: renewal)
        let claude = usage(.claude, 90, readAt: now, renewal: date(15, 12, calendar: local))
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [claude, chatgpt], assessments: [:],
                                                            schedule: workweek, now: now, calendar: local))
        XCTAssertEqual(result.kind, .shiftWork)
        XCTAssertEqual(result.provider, .chatgpt)
        XCTAssertNil(result.practicalDeadline)
        XCTAssertEqual(result.exactDeadline, renewal)
        XCTAssertEqual(result.exactRenewal, renewal)
        XCTAssertTrue(result.detail.contains("renews in 1h"), result.detail)
        XCTAssertFalse(result.detail.contains("scheduled work"), result.detail)
    }

    func testBackupSurvivesAfterHoursButRejectsExpiredOrStaleReadings() {
        let local = calendar()
        let now = date(11, 0, calendar: local)
        let claude = usage(.claude, 90, readAt: now, renewal: date(15, 12, calendar: local))
        for (seconds, expected) in [(0.0, false), (1.0, true), (7200.0, true), (7201.0, true)] {
            let chatgpt = usage(.chatgpt, 30, readAt: now, renewal: now.addingTimeInterval(seconds))
            let result = WorkPlanner.recommendation(usages: [claude, chatgpt], assessments: [:],
                                                    schedule: workweek, now: now, calendar: local)
            XCTAssertEqual(result?.kind == .shiftWork, expected, "renewal in \(seconds) seconds")
        }
        let stale = usage(.chatgpt, 30, readAt: now.addingTimeInterval(-25 * 3600),
                          renewal: now.addingTimeInterval(3600))
        let plan = WorkPlanner.recommendation(usages: [claude, stale], assessments: [:],
                                               schedule: workweek, now: now, calendar: local)
        XCTAssertEqual(plan?.kind, .pace)
        XCTAssertEqual(plan?.provider, .claude)
    }

    func testWorkingLateCanUseAConfirmedResetBeforeItsActualExpiry() throws {
        let local = calendar()
        let now = date(11, 1, calendar: local)
        let expiry = date(11, 2, calendar: local)
        let renewal = date(15, 12, calendar: local)
        var claude = usage(.claude, 92, readAt: now, renewal: renewal)
        claude.freeResets = [FreeReset(id: "reported", title: "Weekly reset", expiresAt: expiry)]
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [claude], assessments: [:],
                                                            schedule: workweek, now: now, calendar: local))
        XCTAssertEqual(result.kind, .useReset)
        XCTAssertNil(result.practicalDeadline)
        XCTAssertEqual(result.exactDeadline, expiry)
        XCTAssertEqual(result.exactRenewal, renewal)
        XCTAssertEqual(result.headline, "Claude’s free reset expires soon")
        XCTAssertFalse(result.detail.contains("end of work"), result.detail)
        claude.freeResets = []
        XCTAssertEqual(WorkPlanner.recommendation(usages: [claude], assessments: [:],
                                                schedule: workweek, now: now, calendar: local)?.kind, .pace)
    }

    func testWaitUntilTheLastCurrentOrUpcomingShift() {
        let local = calendar()
        let now = date(9, 17, calendar: local)
        let readings = [usage(.chatgpt, 30, readAt: now, renewal: date(11, 2, calendar: local)),
                        usage(.claude, 83, readAt: now, renewal: nil)]
        XCTAssertNil(WorkPlanner.recommendation(usages: readings, assessments: [:], schedule: workweek,
                                               now: now, calendar: local))
        let later = date(9, 20, calendar: local)
        XCTAssertNil(WorkPlanner.recommendation(usages: readings, assessments: [:], schedule: workweek,
                                               now: later, calendar: local), "Three-hour-old data cannot trigger a switch")
        let refreshed = readings.map { usage($0.provider, $0.weekly.utilization, readAt: later, renewal: $0.weekly.resetsAt) }
        XCTAssertEqual(WorkPlanner.recommendation(usages: refreshed, assessments: [:], schedule: workweek,
                                                 now: later, calendar: local)?.kind, .shiftWork)
    }

    func testUnknownWorkHoursUseExactNearTermRenewalOnly() throws {
        let local = calendar()
        let now = date(10, 1, calendar: local)
        let renewal = date(10, 2, calendar: local)
        let claude = usage(.claude, 81, readAt: now, renewal: nil)
        let chatgpt = usage(.chatgpt, 30, readAt: now, renewal: renewal)
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [chatgpt, claude], assessments: [:],
                                                            schedule: nil, now: now, calendar: local))
        XCTAssertNil(result.practicalDeadline)
        XCTAssertEqual(result.exactRenewal, renewal)
        XCTAssertTrue(result.detail.contains("renews in 1h"), result.detail)
        XCTAssertFalse(result.detail.contains("scheduled work"), result.detail)
        for date in [nil, date(12, 2, calendar: local)] {
            let other = usage(.chatgpt, 30, readAt: now, renewal: date)
            XCTAssertNil(WorkPlanner.recommendation(usages: [claude, other], assessments: [:], schedule: nil,
                                                   now: now, calendar: local))
        }
    }

    func testShiftStillHelpsAfterCandidatePassesHalfUsed() throws {
        let local = calendar()
        let now = date(10, 9, calendar: local)
        let claude = usage(.claude, 82, readAt: now, renewal: date(11, 2, calendar: local))
        let chatgpt = usage(.chatgpt, 59, readAt: now, renewal: date(10, 10, calendar: local))
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [claude, chatgpt], assessments: [:],
                                                            schedule: workweek, now: now, calendar: local))
        XCTAssertEqual(result.provider, .chatgpt)
        XCTAssertEqual(result.kind, .shiftWork)
        let similarRoom = usage(.chatgpt, 75, readAt: now, renewal: date(10, 10, calendar: local))
        XCTAssertNil(WorkPlanner.recommendation(usages: [claude, similarRoom], assessments: [:],
                                               schedule: workweek, now: now, calendar: local))
    }

    func testWorkRecommendationsRequireTwoCurrentUsableReadings() {
        let local = calendar()
        let now = date(10, 16, calendar: local)
        let renewal = date(10, 17, calendar: local)
        let claude = usage(.claude, 81, readAt: now, renewal: nil)
        let chatgpt = usage(.chatgpt, 24, readAt: now, renewal: renewal)
        let old = usage(.chatgpt, 24, readAt: now.addingTimeInterval(-25 * 3600), renewal: renewal)
        let future = usage(.chatgpt, 24, readAt: now.addingTimeInterval(120), renewal: renewal)
        let renewed = usage(.chatgpt, 24, readAt: now, renewal: now).normalized(now: now)
        let badNumber = usage(.chatgpt, .nan, readAt: now, renewal: renewal)
        var cannotRefresh = chatgpt
        cannotRefresh.cannotRefresh = true
        var oldClaude = claude
        oldClaude.cannotRefresh = true
        for readings in [[], [claude], [chatgpt], [chatgpt, oldClaude], [claude, old], [claude, future],
                         [claude, renewed], [claude, badNumber], [claude, cannotRefresh]] {
            XCTAssertNil(WorkPlanner.recommendation(usages: readings, assessments: [:], schedule: workweek,
                                                   now: now, calendar: local))
        }
    }

    func testForecastCanMakeAnAccountWorthSparing() throws {
        let local = calendar()
        let now = date(10, 16, calendar: local)
        let chatgpt = usage(.chatgpt, 24, readAt: now, renewal: date(10, 17, calendar: local))
        let claude = usage(.claude, 72, readAt: now, renewal: date(15, 12, calendar: local))
        let readings = [claude, chatgpt]
        XCTAssertNil(WorkPlanner.recommendation(usages: readings, assessments: [:], schedule: nil,
                                               now: now, calendar: local))
        let assessment = BurnAssessment(evenPacePercent: nil, runsOutAt: date(12, 12, calendar: local),
                                        recentRate: nil, usualRate: nil, isBurningHot: false)
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: readings, assessments: [.claude: assessment],
                                                            schedule: nil, now: now, calendar: local))
        XCTAssertEqual(result.provider, .chatgpt)
    }

    func testSoonestPracticalDeadlineWinsAndTiesFavorMoreUnusedAllowance() throws {
        let local = calendar()
        let now = date(10, 16, calendar: local)
        let claude = usage(.claude, 81, readAt: now, renewal: nil)
        let chatgpt = usage(.chatgpt, 24, readAt: now, renewal: date(11, 2, calendar: local))
        let grokEarlier = usage(.grok, 30, readAt: now, renewal: date(10, 17, calendar: local))
        let grokSameDeadline = usage(.grok, 30, readAt: now, renewal: date(11, 1, calendar: local))
        for (grok, expected) in [(grokEarlier, ProviderID.grok), (grokSameDeadline, .chatgpt)] {
            let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [grok, claude, chatgpt], assessments: [:],
                                                                schedule: workweek, now: now, calendar: local))
            XCTAssertEqual(result.provider, expected)
        }
    }

    func testUseConfirmedExpiringResetByCloseOfWorkBeforeShiftingWork() throws {
        let local = calendar()
        let now = date(10, 17, calendar: local)
        let expiry = date(11, 2, calendar: local)
        let renewal = date(15, 2, calendar: local)
        var claude = usage(.claude, 87, readAt: now, renewal: renewal)
        claude.freeResets = [FreeReset(id: "reported", title: "Weekly reset", expiresAt: expiry)]
        let chatgpt = usage(.chatgpt, 24, readAt: now, renewal: date(10, 18, calendar: local))
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [chatgpt, claude], assessments: [:],
                                                            schedule: workweek, now: now, calendar: local))
        XCTAssertEqual(result.kind, .useReset)
        XCTAssertEqual(result.provider, .claude)
        XCTAssertEqual(result.headline, "Review Claude’s reset before work ends")
        XCTAssertTrue(result.detail.contains("The reset expires in 9h (Fri"), result.detail)
        XCTAssertTrue(result.detail.contains("Work ends in 1h (Thu"), result.detail)
        XCTAssertTrue(result.detail.contains("restore about 87% of your allowance"), result.detail)
        XCTAssertEqual(result.exactDeadline, expiry)
        XCTAssertEqual(result.exactRenewal, renewal)
        XCTAssertEqual(result.practicalDeadline, date(10, 18, calendar: local))
        XCTAssertNil(WorkPlanner.recommendation(usages: [claude], assessments: [:], schedule: workweek,
                                               now: date(10, 19, calendar: local), calendar: local))
    }

    func testResetCanUseActualExpiryAsDeadlineWhenRenewalIsUnknown() throws {
        let local = calendar()
        let now = date(10, 17, calendar: local)
        let expiry = date(10, 20, calendar: local)
        var claude = usage(.claude, 92, readAt: now, renewal: nil)
        claude.freeResets = [FreeReset(id: "reported", title: "Weekly reset", expiresAt: expiry)]
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [claude], assessments: [:],
                                                            schedule: nil, now: now, calendar: local))
        XCTAssertEqual(result.kind, .useReset)
        XCTAssertEqual(result.exactDeadline, expiry)
        XCTAssertNil(result.exactRenewal)
        XCTAssertNil(result.practicalDeadline)
    }

    func testResetTimingDistinguishesNaturalRenewalAndActualExpiry() throws {
        let local = calendar()
        let now = date(10, 17, calendar: local)
        let renewal = date(11, 2, calendar: local)
        var claude = usage(.claude, 92, readAt: now, renewal: renewal)
        claude.freeResets = [FreeReset(id: "reported", title: "Weekly reset", expiresAt: date(12, 20, calendar: local))]
        XCTAssertNil(WorkPlanner.recommendation(usages: [claude], assessments: [:], schedule: workweek,
                                               now: now, calendar: local), "Friday is available after renewal")
        let fridayOff = WorkSchedule(startHour: 9, endHour: 18, weekdays: Set(2...5))
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [claude], assessments: [:],
                                                            schedule: fridayOff, now: now, calendar: local))
        XCTAssertEqual(result.exactDeadline, renewal)
        XCTAssertEqual(result.practicalDeadline, date(10, 18, calendar: local))
        XCTAssertTrue(result.detail.contains("The reset expires in 2d 3h (Sat"), result.detail)
        XCTAssertTrue(result.detail.contains("week renews Fri"), result.detail)
    }

    func testNoResetActionForUnconfirmedOrLowValueGrant() {
        let local = calendar()
        let now = date(10, 17, calendar: local)
        let expiry = date(11, 2, calendar: local)
        let live = FreeReset(id: "reported", title: "Weekly reset", expiresAt: expiry)
        let expired = FreeReset(id: "gone", title: "Weekly reset", expiresAt: date(10, 16, calendar: local))
        let unknownExpiry = FreeReset(id: "unknown", title: "Weekly reset", expiresAt: nil)
        let modelOnly = FreeReset(id: "model", title: "Fable reset", expiresAt: expiry)
        for (used, grants) in [(92.0, []), (92, [expired]), (92, [unknownExpiry]), (92, [modelOnly]), (24, [live])] {
            var claude = usage(.claude, used, readAt: now, renewal: date(15, 2, calendar: local))
            claude.freeResets = grants
            let plan = WorkPlanner.recommendation(usages: [claude], assessments: [:], schedule: workweek,
                                                  now: now, calendar: local)
            XCTAssertEqual(plan?.kind, used >= 90 ? .pace : nil)
            XCTAssertFalse(plan?.detail.contains("reset") ?? false)
        }
    }

    func testForecastDoesNotBypassMinimumRecoverableAllowanceForResetAdvice() throws {
        let local = calendar()
        let now = date(10, 10, calendar: local)
        let runOut = date(10, 11, calendar: local)
        let expiry = date(10, 17, calendar: local)
        let assessment = BurnAssessment(evenPacePercent: nil, runsOutAt: runOut, recentRate: nil,
                                        usualRate: nil, isBurningHot: false)
        for used in [30.0, 84.99, 85.0] {
            var claude = usage(.claude, used, readAt: now, renewal: date(15, 2, calendar: local))
            claude.freeResets = [FreeReset(id: "reported", title: "Weekly reset", expiresAt: expiry)]
            let result = WorkPlanner.recommendation(usages: [claude], assessments: [.claude: assessment],
                                                    schedule: workweek, now: now, calendar: local)
            if used < 85 {
                XCTAssertEqual(result?.kind, .pace, "A forecast must not waive the existing reset-value threshold")
            } else {
                let advice = try XCTUnwrap(result)
                XCTAssertEqual(advice.kind, .planReset)
                XCTAssertEqual(advice.exactDeadline, expiry)
            }
        }
    }

    func testPlanResetOnlyWhenForecastCanReachTheLimitBeforeWorkEnds() throws {
        let local = calendar()
        let now = date(10, 10, calendar: local)
        let expiry = date(11, 2, calendar: local)
        let earlyRunOut = date(10, 11, minute: 21, calendar: local)
        let lateRunOut = date(10, 23, calendar: local)
        for used in [87.0, 93.0] {
            var claude = usage(.claude, used, readAt: now, renewal: date(15, 2, calendar: local))
            claude.freeResets = [FreeReset(id: "reported", title: "Weekly reset", expiresAt: expiry)]
            for (out, expected) in [(earlyRunOut, WorkRecommendation.Kind.planReset), (lateRunOut, .useReset)] {
                let assessment = BurnAssessment(evenPacePercent: nil, runsOutAt: out, recentRate: nil,
                                                usualRate: nil, isBurningHot: false)
                let result = try XCTUnwrap(WorkPlanner.recommendation(
                    usages: [claude], assessments: [.claude: assessment], schedule: workweek, now: now, calendar: local))
                XCTAssertEqual(result.kind, expected)
                XCTAssertEqual(result.practicalDeadline, date(10, 18, calendar: local))
                XCTAssertEqual(result.exactDeadline, expiry)
                XCTAssertTrue(result.detail.contains("Work ends in 8h (Thu"), result.detail)
                XCTAssertTrue(result.detail.contains("The reset expires in 16h (Fri"), result.detail)
                XCTAssertEqual(result.detail.contains("If you hit the limit sooner, use the reset then"),
                               expected == .planReset, result.detail)
            }
        }
    }
}
