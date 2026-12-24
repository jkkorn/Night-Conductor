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

    private func hours(_ costs: [Double]) -> [UsageSample] {
        var percent = 0.0
        return (0...costs.count * 4).map { step in
            if step > 0, step.isMultiple(of: 4) { percent += costs[step / 4 - 1] }
            let at = now.addingTimeInterval(TimeInterval(step - costs.count * 4) * 900)
            return UsageSample(at: at, percent: percent, resetsAt: now.addingTimeInterval(86_400))
        }
    }

    func testIndependentActiveBlocksMeasureMedianAndHeavyUse() throws {
        let rows = hours([0, 1, 2, 3, 1, 4, 2, 6, 3])
        let costs = try XCTUnwrap(WorkBlockEstimate.observedCosts(samples: rows, minutes: 60, through: now))
        XCTAssertEqual(costs.median, 2.5)
        XCTAssertEqual(costs.high, 4)
        XCTAssertNil(WorkBlockEstimate.observedCosts(samples: rows, minutes: 120, through: now))
        XCTAssertNil(WorkBlockEstimate.observedCosts(samples: rows, minutes: Int.max, through: now))
        XCTAssertNil(WorkBlockEstimate.observedCosts(samples: rows, minutes: 60, through: now.addingTimeInterval(-1)))
        let newest = hours([9, 9, 9, 9] + Array(repeating: 1, count: 16))
        XCTAssertEqual(WorkBlockEstimate.observedCosts(samples: newest, minutes: 60, through: now)?.high, 1)
    }

    func testCannotLearnAcrossDropRenewalBadReadingSleepOrCap() {
        let history = hours(Array(repeating: 2, count: 8))
        func cost(_ list: [UsageSample]) -> Double? {
            WorkBlockEstimate.observedCosts(samples: list, minutes: 60, through: now)?.median
        }
        XCTAssertEqual(cost(history), 2)
        for value: Double in [0, -1, .nan, 100] {
            var damaged = history
            damaged[30] = UsageSample(at: history[30].at, percent: value, resetsAt: history[30].resetsAt)
            XCTAssertNil(cost(damaged))
        }
        var changed = history
        changed[30] = UsageSample(at: history[30].at, percent: 14, resetsAt: now.addingTimeInterval(90_000))
        XCTAssertNil(cost(changed))
        var gap = history
        gap.remove(at: 30)
        XCTAssertNil(cost(gap))
        var capped = history
        capped[32] = UsageSample(at: now, percent: 100, resetsAt: history[32].resetsAt)
        XCTAssertNil(cost(capped))
    }

    func testTypicalAndBusyMustPreserveWarningsAndFreshness() {
        let rows = hours([1, 2, 1, 2, 1, 6, 8, 2])
        func scenarios(_ u: ProviderUsage, recent: Double = 2, out: Date? = nil) -> WorkBlockEstimate {
            let a = BurnAssessment(evenPacePercent: nil, runsOutAt: out, recentRate: recent, usualRate: 3, isBurningHot: false)
            return .evaluate(usage: u, assessment: a, minutes: 60, now: now, samples: rows)
        }
        XCTAssertEqual(scenarios(reading()), .scenarios(typical: 42, busy: 46))
        XCTAssertEqual(scenarios(reading(), recent: 11), .scenarios(typical: 42, busy: 51))
        XCTAssertEqual(scenarios(reading(95)), .scenarios(typical: 97, busy: 100))
        XCTAssertEqual(scenarios(reading(99)), .estimate(projectedUsed: 100, tight: true))
        XCTAssertEqual(scenarios(reading(age: 3601)), .refresh)
        XCTAssertEqual(scenarios(reading(99, renewsIn: 1800)), .limitBeforeRenewal(now.addingTimeInterval(1800)))
        XCTAssertEqual(scenarios(reading(), out: now.addingTimeInterval(600)), .estimate(projectedUsed: 100, tight: true))
    }
}
