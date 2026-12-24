import XCTest
@testable import NightConductor

final class ObservationPaceTests: XCTestCase {
    func testCompactCountdownDoesNotDropNearlyAWholeDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ResetWatch.short(to: now.addingTimeInterval(4 * 86_400 - 60), now: now), "3d 23h")
    }

    func testOldHourlyBurstDoesNotClaimHeavyUseRightNow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = ProviderUsage(provider: .claude, source: "test", plan: nil,
                                  weekly: UsageWindow(utilization: 30, resetsAt: now.addingTimeInterval(86_400)),
                                  readAt: now.addingTimeInterval(-6 * 3600))
        let assessment = BurnAssessment(evenPacePercent: nil, runsOutAt: nil,
                                        recentRate: 10, usualRate: 1, isBurningHot: true)
        XCTAssertEqual(PaceStatus.of(usage, assessment, now: now), .unknown)
    }

    func testElapsedForecastIsUnknownUntilANewReadingArrives() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = ProviderUsage(provider: .claude, source: "test", plan: nil,
                                  weekly: UsageWindow(utilization: 90, resetsAt: now.addingTimeInterval(86_400)),
                                  readAt: now.addingTimeInterval(-7200))
        let assessment = BurnAssessment(evenPacePercent: 70, runsOutAt: now.addingTimeInterval(-60),
                                        recentRate: nil, usualRate: nil, isBurningHot: false)
        XCTAssertEqual(PaceStatus.of(usage, assessment, now: now), .unknown)
    }

    func testWaitingDoesNotTurnAnEarlyWeekReadingIntoAPaceWarning() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let read = start.addingTimeInterval(1800)
        let later = start.addingTimeInterval(14 * 3600)
        let usage = ProviderUsage(provider: .grok, source: "test", plan: nil,
                                  weekly: UsageWindow(utilization: 11, resetsAt: start.addingTimeInterval(ProviderUsage.week)),
                                  readAt: read)
        let initial = BurnForecast.assess(usage: usage, samples: [], now: read)
        let aged = BurnForecast.assess(usage: usage, samples: [], now: later)
        XCTAssertEqual(PaceStatus.of(usage, initial, now: read), .unknown)
        XCTAssertEqual(PaceStatus.of(usage, aged, now: later), .unknown)
        XCTAssertEqual(initial.evenPacePercent, aged.evenPacePercent)
    }
}

@MainActor
final class ExpiredPresentationTests: XCTestCase {
    func testLocalExpiryInvalidatesBeforeAnyNetworkRead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = ProviderUsage(provider: .claude, source: "test", plan: nil,
                                  weekly: UsageWindow(utilization: 100, resetsAt: now.addingTimeInterval(-1)),
                                  readAt: now.addingTimeInterval(-3600))
        let state = AppState(forScreenshots: true)
        state.providers = [usage]
        state.assessments[.claude] = BurnAssessment(evenPacePercent: 99, runsOutAt: now,
                                                   recentRate: 10, usualRate: 1, isBurningHot: true)
        state.invalidateExpiredReadings(now: now)
        XCTAssertTrue(state.providers[0].isResetSinceReading)
        XCTAssertEqual(state.assessments[.claude], .unknown)
        XCTAssertNil(MenuBarReading.of(usage, signInExpired: false, now: now).percent)
        XCTAssertEqual(PaceStatus.of(usage, .unknown, now: now), .resetSinceReading)
    }
}
