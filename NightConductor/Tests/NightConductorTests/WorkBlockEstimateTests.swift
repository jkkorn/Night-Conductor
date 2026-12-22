import XCTest
@testable import NightConductor

final class WorkBlockEstimateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ percent: Double = 40, age: TimeInterval = 0,
                         renewsIn: TimeInterval? = 86_400) -> ProviderUsage {
        ProviderUsage(provider: .chatgpt, source: "Test", plan: nil,
                      weekly: UsageWindow(utilization: percent, resetsAt: renewsIn.map { now.addingTimeInterval($0) }),
                      readAt: now.addingTimeInterval(-age))
    }

    private func evaluate(_ usage: ProviderUsage, minutes: Int = 60, usual: Double? = 4,
                          recent: Double? = nil, runOutIn: TimeInterval? = nil) -> WorkBlockEstimate {
        let assessment = BurnAssessment(evenPacePercent: nil, runsOutAt: runOutIn.map { now.addingTimeInterval($0) },
                                        recentRate: recent, usualRate: usual, isBurningHot: false)
        return .evaluate(usage: usage, assessment: assessment, minutes: minutes, now: now)
    }

    func testBlockLengthAndFasterRecentActivityAffectTheEstimate() {
        XCTAssertEqual(evaluate(reading(), minutes: 30), .estimate(projectedUsed: 42, tight: false))
        XCTAssertEqual(evaluate(reading(), recent: 0), .estimate(projectedUsed: 44, tight: false))
        XCTAssertEqual(evaluate(reading(), minutes: 120, recent: 7), .estimate(projectedUsed: 54, tight: false))
        XCTAssertEqual(evaluate(reading(), minutes: 240, recent: 7), .estimate(projectedUsed: 68, tight: false))
    }

    func testABurstAloneAndDamagedRatesCannotEstablishABudget() {
        let invalidBaselines: [Double?] = [nil, 0, -1, .nan, .infinity, 1e300]
        for usual in invalidBaselines {
            XCTAssertEqual(evaluate(reading(), usual: usual, recent: 12), .learning)
        }
        for recent: Double in [-1, .nan, .infinity, 1e300] {
            XCTAssertEqual(evaluate(reading(), recent: recent), .learning)
        }
    }

    func testNoProjectionAcrossRenewalOrThroughAnElapsedForecast() {
        for seconds: TimeInterval in [900, 3600] {
            XCTAssertEqual(evaluate(reading(93, renewsIn: seconds), usual: nil),
                           .renewsDuringBlock(now.addingTimeInterval(seconds)))
        }
        XCTAssertEqual(evaluate(reading(), runOutIn: -1), .refresh)
        XCTAssertEqual(evaluate(reading(), runOutIn: 0), .refresh)
        XCTAssertEqual(evaluate(reading(), runOutIn: 86_401), .refresh)
        XCTAssertEqual(evaluate(reading(), runOutIn: 1800), .estimate(projectedUsed: 100, tight: true))
        XCTAssertEqual(evaluate(reading(), runOutIn: 3601), .estimate(projectedUsed: 44, tight: false))
    }

    func testRenewalDoesNotHideAnEarlierLimitOrChargeLaterWorkToThisWeek() {
        let renewal = now.addingTimeInterval(70 * 60)
        let high = reading(98, renewsIn: 70 * 60)
        XCTAssertEqual(evaluate(high, minutes: 120, usual: 6), .limitBeforeRenewal(renewal))
        XCTAssertEqual(evaluate(high, minutes: 120, usual: 1, recent: 6), .limitBeforeRenewal(renewal))
        // At six points per hour only seven points accrue before renewal.
        for used in [92.0, 93.0] {
            XCTAssertEqual(evaluate(reading(used, renewsIn: 70 * 60), minutes: 120, usual: 6),
                           .renewsDuringBlock(renewal))
        }
        XCTAssertEqual(evaluate(high, minutes: 120, usual: nil, recent: 6), .renewsDuringBlock(renewal))
    }

    func testWeeklyRunOutWarnsEvenWithoutABusyHourBaseline() {
        let usage = reading(98, renewsIn: 70 * 60)
        XCTAssertEqual(evaluate(usage, minutes: 120, usual: nil, runOutIn: 15 * 60),
                       .limitBeforeRenewal(now.addingTimeInterval(70 * 60)))
        XCTAssertEqual(evaluate(usage, minutes: 30, usual: nil, runOutIn: 30 * 60),
                       .estimate(projectedUsed: 100, tight: true))
        XCTAssertEqual(evaluate(usage, minutes: 30, usual: nil, runOutIn: 30 * 60 + 1), .learning)
    }

    func testFreshMeasuredLimitTakesPriorityOverBothLearningAndUpcomingRenewal() {
        XCTAssertEqual(evaluate(reading(100, renewsIn: 60), usual: nil), .atLimit)
        XCTAssertEqual(evaluate(reading(100, renewsIn: nil)), .atLimit)
        XCTAssertEqual(evaluate(reading(100, age: 3601)), .refresh)
        XCTAssertEqual(evaluate(reading(100, renewsIn: -1)), .refresh)
    }

    func testInvalidUnknownOrStaleInputsRequireFreshData() {
        var frozen = reading()
        frozen.cannotRefresh = true
        var reset = reading()
        reset.isResetSinceReading = true
        for usage in [reading(age: -1), reading(age: 3601), frozen, reset, reading(101),
                      reading(-1), reading(.nan), reading(renewsIn: nil), reading(renewsIn: 0),
                      reading(renewsIn: .infinity), reading(renewsIn: 30 * 86_400)] {
            XCTAssertEqual(evaluate(usage), .refresh)
        }
        for minutes in [Int.min, -1, 0, 45, 241, Int.max] {
            XCTAssertEqual(evaluate(reading(), minutes: minutes), .refresh)
        }
        XCTAssertEqual(evaluate(reading(age: 3600)), .estimate(projectedUsed: 44, tight: false))
    }

    func testOnlyAnActualProjectedLimitIsShownAsOneHundred() {
        XCTAssertEqual(evaluate(reading(86)), .estimate(projectedUsed: 90, tight: true))
        XCTAssertEqual(evaluate(reading(95.8)), .estimate(projectedUsed: 99, tight: true))
        XCTAssertEqual(evaluate(reading(96)), .estimate(projectedUsed: 100, tight: true))
        XCTAssertEqual(evaluate(reading(50), minutes: 240, recent: 120), .estimate(projectedUsed: 100, tight: true))
    }
}
