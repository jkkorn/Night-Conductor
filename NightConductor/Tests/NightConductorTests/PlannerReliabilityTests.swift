import XCTest
@testable import NightConductor

final class PlannerReliabilityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600
    private let settings = AlertSettings(burnHot: true, runOut: true)

    private func usage(_ used: Double = 95, readHoursAgo: Double = 0,
                       renewalHoursFromNow: Double = 72) -> ProviderUsage {
        ProviderUsage(provider: .chatgpt, source: "Test account", plan: nil,
                      weekly: UsageWindow(utilization: used,
                                          resetsAt: now.addingTimeInterval(renewalHoursFromNow * hour)),
                      readAt: now.addingTimeInterval(-readHoursAgo * hour))
    }

    private func sample(minutesAgo: Double, used: Double, reset: Date? = nil) -> UsageSample {
        UsageSample(at: now.addingTimeInterval(-minutesAgo * 60), percent: used, resetsAt: reset)
    }

    func testUnusableReadingsNeverProduceActionsOrBudgetAlerts() {
        var signedOut = usage()
        signedOut.cannotRefresh = true
        let rolledOver = usage(renewalHoursFromNow: -1)
        let readings = [signedOut, usage(readHoursAgo: 25), usage(readHoursAgo: -1),
                        usage(.nan), rolledOver, rolledOver.normalized(now: now)]
        let artificial = BurnAssessment(evenPacePercent: 50, runsOutAt: now.addingTimeInterval(hour),
                                        recentRate: 20, usualRate: nil, isBurningHot: true)
        let samples = [sample(minutesAgo: 60, used: 40), sample(minutesAgo: 0, used: 60)]
        let grant = FreeReset(id: "soon", title: "Full reset", expiresAt: now.addingTimeInterval(20 * hour))
        for var reading in readings {
            reading.freeResets = [grant]
            let advice = ResetPlanner.advice(for: reading, runsOutAt: artificial.runsOutAt, now: now)
            XCTAssertFalse(advice.isActionable)
            XCTAssertNil(ResetPlanner.lapseAlertKey(advice, provider: .chatgpt, sent: [], now: now))
            let agenda = ResetPlanner.agenda(rows: [(reading, artificial.runsOutAt)], now: now)
            XCTAssertTrue(agenda.contains { $0.kind == .resetExpires && $0.date == grant.expiresAt })
            XCTAssertFalse(agenda.contains { $0.kind == .redeemBy || $0.kind == .runsOut })
            XCTAssertEqual(BurnForecast.assess(usage: reading, samples: samples, now: now), .unknown)
            XCTAssertTrue(UsageAlerts.candidates(usage: reading, assessment: artificial,
                                                 settings: settings, now: now).isEmpty)
        }
    }

    func testRunOutDateDoesNotSlideForwardOnEveryRereadOfTheSameCache() throws {
        let reading = usage(80, readHoursAgo: 8, renewalHoursFromNow: 112)
        let original = try XCTUnwrap(BurnForecast.projectedRunOut(usage: reading, now: reading.readAt))
        XCTAssertEqual(BurnForecast.projectedRunOut(usage: reading, now: now), original)
        XCTAssertEqual(ResetPlanner.dailyPace(reading, now: now),
                       ResetPlanner.dailyPace(reading, now: reading.readAt))
        XCTAssertNil(BurnForecast.projectedRunOut(usage: reading, now: original.addingTimeInterval(1)))
    }

    func testSleepGapAndOldSamplesCannotCreateLastHourBurn() {
        let sleep = [sample(minutesAgo: 115, used: 10), sample(minutesAgo: 4, used: 60)]
        let idle = [sample(minutesAgo: 90, used: 10), sample(minutesAgo: 30, used: 60)]
        XCTAssertNil(BurnForecast.recentRate(samples: sleep, now: now))
        XCTAssertNil(BurnForecast.recentRate(samples: idle, now: now))
        let awake = sleep + [sample(minutesAgo: 2, used: 65), sample(minutesAgo: 0, used: 66)]
        XCTAssertNil(BurnForecast.recentRate(samples: awake, now: now))
    }

    func testOldWeekBurnDoesNotTriggerNewWeekAlert() {
        let reading = usage(30, renewalHoursFromNow: 168 - 0.25)
        let oldReset = now.addingTimeInterval(-15 * 60)
        let samples = [
            sample(minutesAgo: 60, used: 0, reset: oldReset),
            sample(minutesAgo: 30, used: 20, reset: oldReset),
            sample(minutesAgo: 12, used: 30, reset: reading.weekly.resetsAt),
            sample(minutesAgo: 0, used: 30, reset: reading.weekly.resetsAt)
        ]
        let assessment = BurnForecast.assess(usage: reading, samples: samples, now: now)
        XCTAssertNil(assessment.recentRate)
        XCTAssertFalse(assessment.isBurningHot)
        XCTAssertTrue(UsageAlerts.candidates(usage: reading, assessment: assessment,
                                             settings: settings, now: now).isEmpty)
    }

    func testRunOutAtOrAfterRenewalNeverBecomesAdviceOrAnAlert() throws {
        var reading = usage(80)
        reading.freeResets = [FreeReset(id: "grant", title: "Full reset", expiresAt: nil)]
        let renewal = try XCTUnwrap(reading.weekly.resetsAt)
        for prediction in [renewal, renewal.addingTimeInterval(hour), now.addingTimeInterval(-hour)] {
            let assessment = BurnAssessment(evenPacePercent: nil, runsOutAt: prediction,
                                            recentRate: nil, usualRate: nil, isBurningHot: false)
            XCTAssertFalse(ResetPlanner.advice(for: reading, runsOutAt: prediction, now: now).isActionable)
            XCTAssertFalse(ResetPlanner.agenda(rows: [(reading, prediction)], now: now).contains { $0.kind == .runsOut })
            XCTAssertTrue(UsageAlerts.candidates(usage: reading, assessment: assessment,
                                                 settings: settings, now: now).isEmpty)
        }
    }

    func testTimestampJitterAcrossHourBoundaryDoesNotRepeatRunOutAlert() {
        let before = usage(80, renewalHoursFromNow: 72 - 1 / hour)
        let after = usage(80, renewalHoursFromNow: 72 + 1 / hour)
        let assessment = BurnAssessment(evenPacePercent: nil, runsOutAt: now.addingTimeInterval(hour),
                                        recentRate: nil, usualRate: nil, isBurningHot: false)
        let first = UsageAlerts.candidates(usage: before, assessment: assessment, settings: settings, now: now)
        XCTAssertEqual(first.count, 1)
        let sent = UsageAlerts.marking(first, sent: [:], now: now)
        let second = UsageAlerts.candidates(usage: after, assessment: assessment, settings: settings, now: now)
        XCTAssertTrue(UsageAlerts.unsent(second, sent: sent, now: now).isEmpty)
        let nextWeek = usage(80, renewalHoursFromNow: 72 + 168)
        let renewed = UsageAlerts.candidates(usage: nextWeek, assessment: assessment, settings: settings, now: now)
        XCTAssertEqual(UsageAlerts.unsent(renewed, sent: sent, now: now).count, 1)
    }

    func testEqualRedeemDeadlinesChooseTheFirstCreditToExpireEvenIfOrderChanges() {
        var reading = usage()
        let first = FreeReset(id: "first", title: "Full reset", expiresAt: now.addingTimeInterval(96 * hour))
        let later = FreeReset(id: "later", title: "Full reset", expiresAt: now.addingTimeInterval(120 * hour))
        for order in [[later, first], [first, later]] {
            reading.freeResets = order
            XCTAssertEqual(ResetPlanner.advice(for: reading, runsOutAt: nil, now: now),
                           .redeemNow(reset: first, deadline: now.addingTimeInterval(72 * hour)))
        }
    }

    func testExpiredDeadlinesAndSupersededResetTimesStayQuiet() {
        let past = now.addingTimeInterval(-60)
        let grant = FreeReset(id: "expired", title: "Full reset", expiresAt: past)
        XCTAssertFalse(ResetPlanner.needsAttentionSoon(.redeemNow(reset: grant, deadline: past), now: now))
        XCTAssertFalse(ResetWatch.shouldStore(current: past.addingTimeInterval(-7 * 86_400), previous: past, now: now))
    }

    func testUnbundledBudgetAlertDeliverySkipsNotificationCenter() throws {
        try XCTSkipIf(Bundle.main.bundleURL.pathExtension == "app", "Requires an unbundled test host")
        UsageAlerts.post(UsageAlert(provider: .chatgpt, kind: .burningHot,
                                    title: "Synthetic test", body: "", dedupeKey: "test"))
    }

    func testFutureHistoryDoesNotBlockNewReadingsAfterAClockCorrection() throws {
        let before = sample(minutesAgo: 10, used: 10)
        let future = sample(minutesAgo: -600, used: 95)
        let current = sample(minutesAgo: 0, used: 15)
        let log = UsageSampleLog()
            .appending(before, for: .chatgpt, now: before.at)
            .appending(future, for: .chatgpt, now: future.at)
        XCTAssertEqual(log.samples(for: .chatgpt), [before, future])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("samples-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try log.save(to: url)
        XCTAssertEqual(UsageSampleLog.load(from: url, now: now).samples(for: .chatgpt), [before])
        let corrected = log.appending(current, for: .chatgpt, now: now)
        XCTAssertEqual(corrected.samples(for: .chatgpt), [before, current])
        XCTAssertEqual(corrected.appending(future, for: .chatgpt, now: now), corrected)
        // A fallback can genuinely be older than the current source.
        XCTAssertEqual(corrected.appending(before, for: .chatgpt, now: now), corrected)
    }

    @MainActor
    func testClearingHistoryDropsDerivedAssessmentsAndPageDataImmediately() throws {
        let suite = "nc-planner-clear-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("samples-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let state = AppState(forScreenshots: true)
        state.sampleLog = UsageSampleLog().appending(sample(minutesAgo: 10, used: 80), for: .chatgpt, now: now)
        try state.sampleLog.save(to: url)
        let cached = ProviderUsage(provider: .claude, source: "Claude app", plan: nil,
                                   weekly: UsageWindow(utilization: 95, resetsAt: now.addingTimeInterval(hour)),
                                   readAt: now)
        state.providers = [cached, usage()]
        state.assessments = [.claude: .unknown, .chatgpt: BurnAssessment(
            evenPacePercent: 50, runsOutAt: nil, recentRate: 18, usualRate: 3, isBurningHot: true)]
        state.activity = ["Synthetic alert"]
        ClaudeUsagePage.store(.init(freeResets: [], availableCount: 0, weeklyUsed: 95),
                              readAt: now, defaults: defaults)
        state.clearLocalHistory(defaults: defaults, samplesURL: url, now: now)
        XCTAssertEqual(state.historyClearedAt, now)
        XCTAssertEqual(defaults.object(forKey: LocalHistory.cutoffKey) as? Date, now)
        XCTAssertNil(ClaudeUsagePage.stored(now: now, defaults: defaults))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(state.sampleLog, UsageSampleLog())
        XCTAssertTrue(state.assessments.isEmpty)
        XCTAssertTrue(state.activity.isEmpty)
        XCTAssertEqual(state.providers.map(\.provider), [.chatgpt])
    }
}
