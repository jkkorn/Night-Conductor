import XCTest
@testable import NightConductor

final class DailyDecisionTests: XCTestCase {
    private var cal: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US")
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }
    private let hours = WorkSchedule(startHour: 9, endHour: 17, weekdays: Set(2...6))
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 16))! }

    private func meter(_ id: ProviderID, _ used: Double, _ until: Double?, age: Double = 0) -> ProviderUsage {
        ProviderUsage(provider: id, source: "Test", plan: nil,
                      weekly: .init(utilization: used, resetsAt: until.map { now.addingTimeInterval($0 * 3600) }),
                      readAt: now.addingTimeInterval(-age))
    }

    private func plan(_ meters: [ProviderUsage], _ assessments: [ProviderID: BurnAssessment] = [:]) -> WorkRecommendation? {
        WorkPlanner.recommendation(usages: meters, assessments: assessments, schedule: hours, now: now, calendar: cal)
    }

    func testSingleAccountOpportunityNeedsFreshAndCalmEvidence() throws {
        func hint(_ usage: ProviderUsage, assessment: BurnAssessment = .unknown) -> String? {
            WorkDeadlineHint.text(usages: [usage], schedule: nil, now: now, calendar: cal,
                                  assessments: [usage.provider: assessment])
        }
        let soon = meter(.chatgpt, 30, 1)
        let value = try XCTUnwrap(hint(soon))
        XCTAssertTrue(value.contains("ChatGPT is 30% used"), value)
        XCTAssertTrue(value.contains("in 1h"), value)
        XCTAssertNil(hint(meter(.chatgpt, 30, 1, age: 3601)))
        XCTAssertNil(hint(meter(.chatgpt, 30, 3)))
        XCTAssertNil(hint(soon, assessment: BurnAssessment(evenPacePercent: 90, runsOutAt: nil,
                                                           recentRate: 12, usualRate: 3, isBurningHot: true)))
    }

    func testContinueWhenBlockedEvenThoughAlternativeRenewsInDays() throws {
        let blocked = meter(.claude, 100, 57)
        let available = meter(.chatgpt, 15, 48)
        let old = meter(.grok, 5, 1, age: 3700)
        for order in [[blocked, available, old], [available, old, blocked]] {
            let result = try XCTUnwrap(plan(order))
            XCTAssertEqual(result.kind, .shiftWork)
            XCTAssertEqual(result.protectedProvider, .claude)
            XCTAssertEqual(result.provider, .chatgpt)
            XCTAssertTrue(result.detail.contains("Claude is at its limit"))
            XCTAssertTrue(result.detail.contains("Claude renews"))
        }
    }

    func testHeavyUseOrAProjectedShortfallCannotBecomeTheBackup() throws {
        let atRisk = meter(.claude, 92, 58)
        let alternative = meter(.chatgpt, 38, 52)
        for (out, hot) in [(Optional(now.addingTimeInterval(3600)), false),
                           (Optional(now.addingTimeInterval(-10)), false), (nil, true)] {
            let signal = BurnAssessment(evenPacePercent: 55, runsOutAt: out, recentRate: 7, usualRate: 3, isBurningHot: hot)
            let result = try XCTUnwrap(plan([atRisk, alternative], [.chatgpt: signal]))
            XCTAssertEqual(result.kind, .pace)
            XCTAssertFalse(result.detail.contains("switch"))
        }
    }

    func testAfterWorkReviewOfOvernightGrantBeforeSendingWorkElsewhere() throws {
        let evening = now.addingTimeInterval(4 * 3600)
        let twoAM = evening.addingTimeInterval(6 * 3600)
        func fresh(_ id: ProviderID, _ used: Double, _ end: Date) -> ProviderUsage {
            ProviderUsage(provider: id, source: "Test", plan: nil,
                          weekly: .init(utilization: used, resetsAt: end), readAt: evening)
        }
        var account = fresh(.claude, 93, evening.addingTimeInterval(4 * 86_400))
        account.freeResets = [.init(id: "grant", title: "Weekly reset", expiresAt: twoAM)]
        let other = fresh(.chatgpt, 24, twoAM)
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [account, other], assessments: [:],
                                                             schedule: hours, now: evening, calendar: cal))
        XCTAssertEqual(result.kind, .useReset)
        XCTAssertEqual(result.provider, .claude)
        XCTAssertEqual(result.exactDeadline, twoAM)
        XCTAssertNil(result.practicalDeadline)
        XCTAssertTrue(result.detail.contains("expires in 6h"), result.detail)
        XCTAssertNil(ResetPlanner.lapseReminder(for: account, runsOutAt: nil, schedule: hours,
                                                sent: [], now: evening, calendar: cal))
    }

    func testBlockedAccountWithWeeklyResetBeforePacingTightPeer() throws {
        var blocked = meter(.claude, 100, 48)
        let tight = meter(.chatgpt, 92, 72)
        for kind in ["Full reset", "Fable reset", "unknown"] {
            blocked.freeResets = [.init(id: "one", title: kind, expiresAt: now.addingTimeInterval(10 * 86_400))]
            let result = try XCTUnwrap(plan([blocked, tight]))
            XCTAssertEqual(result.kind, kind == "Full reset" ? .useReset : .pace)
            XCTAssertEqual(result.provider, kind == "Full reset" ? .claude : .chatgpt)
            XCTAssertEqual(plan([blocked, meter(.chatgpt, 25, 48)])?.kind, .shiftWork)
        }
    }

    func testAllTightHasConcreteTargetAcrossOnlyScheduledTime() throws {
        let atRisk = meter(.claude, 92, 58)
        let result = try XCTUnwrap(plan([atRisk, meter(.chatgpt, 88, 72)]))
        XCTAssertEqual(result.kind, .pace)
        XCTAssertEqual(result.provider, .claude)
        XCTAssertTrue(result.detail.contains("Keep your next block short"), result.detail)
        let afterWork = now.addingTimeInterval(2 * 3600)
        let newer = ProviderUsage(provider: .claude, source: "Test", plan: nil, weekly: atRisk.weekly, readAt: afterWork)
        let guide = try XCTUnwrap(WorkPlanner.recommendation(usages: [newer], assessments: [:], schedule: hours,
                                                            now: afterWork, calendar: cal))
        XCTAssertTrue(guide.detail.contains("96% used by Wed"), guide.detail)
        XCTAssertTrue(guide.detail.contains("renews Fri"), guide.detail)
    }

    func testDoNotSwitchAwayFromTheAccountThatIsAboutToRefill() {
        let imminent = meter(.claude, 91, 5.0 / 60)
        let other = meter(.chatgpt, 25, 120)
        XCTAssertNil(plan([imminent, other]))
        XCTAssertEqual(plan([meter(.claude, 100, 5.0 / 60), other])?.kind, .shiftWork)
    }

    func testMuchMoreRoomInSameShiftOutweighsSlightlyEarlierRenewal() {
        let choices = [meter(.claude, 95, 65), meter(.chatgpt, 10, 1), meter(.grok, 75, 0.25)]
        XCTAssertEqual(plan(choices)?.provider, .chatgpt)
        XCTAssertEqual(plan(choices.reversed())?.provider, .chatgpt)
    }

    func testStaleSourceDoesNotHideRecoveryAndFutureReadingsNeverDriveIt() throws {
        let stale = meter(.grok, 4, 0.5, age: 3700)
        let result = try XCTUnwrap(plan([meter(.claude, 100, 50), meter(.chatgpt, 100, 2), stale]))
        XCTAssertEqual(result.kind, .wait)
        XCTAssertEqual(result.provider, .chatgpt)
        XCTAssertTrue(result.detail.contains("older readings"))
        XCTAssertNil(plan([meter(.claude, 92, 48, age: -10), meter(.chatgpt, 20, 1)]))
        var grant = meter(.claude, 100, nil)
        grant.freeResets = [.init(id: "one", title: "Full reset", expiresAt: now.addingTimeInterval(12 * 86_400))]
        XCTAssertEqual(plan([grant, meter(.chatgpt, 100, 48), stale])?.kind, .useReset)
    }

    func testSwitchAlertsAreOptionalQuietOutsideWorkAndOncePerDestinationWeek() throws {
        let readings = [meter(.claude, 92, 58), meter(.chatgpt, 30, 10)]
        var settings = AlertSettings(burnHot: false, runOut: false)
        func suggestion(_ time: Date, usages: [ProviderUsage]) -> UsageAlert? {
            UsageAlerts.switchOpportunity(usages: usages, assessments: [:], schedule: hours,
                                          settings: settings, now: time, calendar: cal)
        }
        XCTAssertNil(suggestion(now, usages: readings))
        settings.switchWork = true
        let alert = try XCTUnwrap(suggestion(now, usages: readings))
        XCTAssertEqual(alert.provider, .chatgpt)
        XCTAssertTrue(alert.body.contains("Work ends Tue"))
        XCTAssertTrue(alert.body.contains("renews in 10h"))
        let sent = UsageAlerts.marking([alert], sent: [:], now: now)
        let jittered = try XCTUnwrap(suggestion(now, usages: [readings[0], meter(.chatgpt, 30, 9.999)]))
        XCTAssertTrue(UsageAlerts.unsent([jittered], sent: sent, now: now).isEmpty)
        let late = now.addingTimeInterval(8 * 3600)
        let afterHours = readings.map {
            ProviderUsage(provider: $0.provider, source: "Test", plan: nil, weekly: $0.weekly, readAt: late)
        }
        XCTAssertNil(suggestion(late, usages: afterHours))
        XCTAssertNil(suggestion(now, usages: [readings[0], meter(.chatgpt, 30, 48)]))
    }
}
