import XCTest
@testable import NightConductor

final class WeeklyRecapTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        value.firstWeekday = 2
        value.minimumDaysInFirstWeek = 4
        return value
    }

    private var monday: Date { date(2026, 12, 7, 0) }
    private var previousMonday: Date { date(2026, 11, 30, 0) }
    private var thursday: Date { date(2026, 12, 10, 0) }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int,
                      calendar: Calendar? = nil) -> Date {
        (calendar ?? self.calendar).date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func sample(_ hour: Double, _ percent: Double, start: Date? = nil, reset: Date? = nil) -> UsageSample {
        let start = start ?? monday
        return UsageSample(at: start.addingTimeInterval(hour * 3600), percent: percent,
                           resetsAt: reset ?? start.addingTimeInterval(7 * 86_400))
    }

    private func series(start: Date, points: Double, hours: Int = 72) -> [UsageSample] {
        (0...hours).map { sample(Double($0), Double($0) / Double(hours) * points, start: start) }
    }

    private func log(_ samples: [ProviderID: [UsageSample]]) throws -> UsageSampleLog {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity",
                                                                      negativeInfinity: "-Infinity", nan: "NaN")
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity",
                                                                       negativeInfinity: "-Infinity", nan: "NaN")
        let keyed = Dictionary(uniqueKeysWithValues: samples.map { ($0.key.rawValue, $0.value) })
        return try decoder.decode(UsageSampleLog.self, from: encoder.encode(["byProvider": keyed]))
    }

    private func recap(_ samples: [ProviderID: [UsageSample]], now: Date? = nil) throws -> WeeklyRecap {
        WeeklyRecap.make(log: try log(samples), now: now ?? thursday, calendar: calendar)
    }

    func testEmptyAndSingleSnapshotAreLearningInsteadOfAUsageTotal() throws {
        for samples in [[], [sample(24, 82)]] {
            let result = try recap([.claude: samples])
            XCTAssertTrue(result.isLearning)
            XCTAssertTrue(result.providers.isEmpty)
            XCTAssertEqual(result.activeDays, 0)
            XCTAssertNil(result.comparison)
            XCTAssertTrue(result.detail.contains("first percentage"))
        }
    }

    func testCountsOnlyObservedIncreaseWithinTheSameWindow() throws {
        let result = try recap([.claude: [sample(1, 30), sample(2, 36), sample(3, 38)]])
        XCTAssertEqual(result.providers.first?.observedPercentagePoints, 8)
        XCTAssertEqual(result.providers.first?.observedDays, 1)
        XCTAssertEqual(result.activeDays, 1)
        XCTAssertTrue(result.isLearning)
        XCTAssertTrue(result.coverageNote.contains("not tokens or requests"))
    }

    func testObservedQuietPeriodIsDifferentFromMissingHistory() throws {
        let result = try recap([.claude: series(start: previousMonday, points: 0)
                                  + series(start: monday, points: 0)])
        XCTAssertFalse(result.isLearning)
        XCTAssertEqual(result.headline, "No allowance increases observed yet")
        XCTAssertFalse(result.detail.contains("first percentage"))
        XCTAssertNil(result.comparison)
    }

    func testNeverSumsProviderAllowancesIntoAnActivityTotal() throws {
        let result = try recap([.claude: [sample(1, 10), sample(2, 30)],
                                .chatgpt: [sample(1, 40), sample(2, 50)]])
        XCTAssertEqual(result.providers.map(\.observedPercentagePoints), [20, 10])
        XCTAssertEqual(result.activeDays, 1)
        XCTAssertTrue(result.detail.contains("2 accounts"))
        XCTAssertNil(result.comparison)
    }

    func testCounterDropsAndChangedRenewalDoNotBecomeUsage() throws {
        let changed = monday.addingTimeInterval(8 * 86_400)
        let result = try recap([.claude: [sample(0, 80), sample(1, 90), sample(2, 5),
                                          sample(3, 10), sample(4, 40, reset: changed),
                                          sample(5, 45, reset: changed)]])
        XCTAssertEqual(result.providers.first?.observedPercentagePoints, 20)
    }

    func testLongGapsMissingRenewalsAndExpiredWindowsAreNotReconstructed() throws {
        let expired = monday.addingTimeInterval(2 * 3600)
        let missing = UsageSample(at: monday.addingTimeInterval(7 * 3600), percent: 90, resetsAt: nil)
        let result = try recap([.claude: [sample(0, 10, reset: expired), sample(1, 12, reset: expired),
                                          sample(3, 50, reset: expired), sample(6, 80), missing,
                                          sample(8, 95)]])
        XCTAssertEqual(result.providers.first?.observedPercentagePoints, 2)
        XCTAssertNil(result.comparison)
    }

    func testCrossingWeekBoundaryDoesNotAllocateUnknownUsageToTheNewWeek() throws {
        let result = try recap([.claude: [sample(-1, 40), sample(1, 50), sample(2, 53)]])
        XCTAssertEqual(result.providers.first?.observedPercentagePoints, 3)
    }

    func testRejectsInvalidFutureAndConflictingObservations() throws {
        let result = try recap([.claude: [sample(0, 10), sample(1, 20), sample(1, 80),
                                          sample(2, 30), sample(3, .nan), sample(4, .infinity),
                                          sample(5, -10), sample(6, 101), sample(100, 100)]])
        // Invalid or conflicting observations break continuity. We do not
        // join their neighbors into an apparently well-observed interval.
        XCTAssertTrue(result.providers.isEmpty)
        XCTAssertNil(result.comparison)
        XCTAssertTrue(result.providers.allSatisfy { $0.observedPercentagePoints.isFinite })
    }

    func testIdenticalDuplicateReadingsDoNotChangeObservedUsage() throws {
        let samples = [sample(0, 10), sample(1, 20), sample(1, 20), sample(2, 30)]
        XCTAssertEqual(try recap([.claude: samples]).providers.first?.observedPercentagePoints, 20)
    }

    func testDamagedPersistedPercentRemainsABarrierThroughLoadAndSave() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = folder.appendingPathComponent("input.json")
        let output = folder.appendingPathComponent("output.json")
        let samples = [sample(0, 10), sample(1, 1e308), sample(2, 20), sample(3, 21)]
        try JSONEncoder().encode(try log([.claude: samples])).write(to: input)

        let loaded = UsageSampleLog.load(from: input, now: thursday)
        try loaded.save(to: output)
        let reloaded = UsageSampleLog.load(from: output, now: thursday)
        XCTAssertEqual(reloaded.samples(for: .claude)[1].percent, UsageSampleLog.invalidPercent)
        for history in [loaded, reloaded] {
            let result = WeeklyRecap.make(log: history, now: thursday, calendar: calendar)
            XCTAssertEqual(result.providers.first?.observedPercentagePoints, 1)
            XCTAssertNil(result.comparison)
        }
    }

    func testInvalidAppendedSamplesPersistWithoutNaNAndCannotBridgeForecastReadings() throws {
        let now = monday.addingTimeInterval(3600)
        let renewal = monday.addingTimeInterval(7 * 86_400)
        let differentRenewal = renewal.addingTimeInterval(3600)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("barrier-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        for invalid in [Double.nan, Double.infinity, -5, 1e308] {
            let samples = [sample(0, 10), sample(1.0 / 3, invalid, reset: differentRenewal),
                           sample(2.0 / 3, 20), sample(1, 21)]
            let history = samples.reduce(UsageSampleLog()) { $0.appending($1, for: .claude, now: now) }
            try history.save(to: url)
            let reloaded = UsageSampleLog.load(from: url, now: now)
            XCTAssertEqual(reloaded.samples(for: .claude)[1].percent, UsageSampleLog.invalidPercent)
            let usage = ProviderUsage(provider: .claude, source: "Test", plan: nil,
                                      weekly: UsageWindow(utilization: 21, resetsAt: renewal), readAt: now)
            let assessment = BurnForecast.assess(usage: usage, samples: reloaded.samples(for: .claude), now: now)
            XCTAssertEqual(assessment.recentRate, 1, "Invalid sample \(invalid) must break both adjacent deltas")
            let recap = WeeklyRecap.make(log: reloaded, now: now, calendar: calendar)
            XCTAssertEqual(recap.providers.first?.observedPercentagePoints, 1)
        }
    }

    func testEarnedComparisonUsesTheSameElapsedPortionOfLastWeek() throws {
        let result = try recap([.claude: series(start: previousMonday, points: 20)
                                  + series(start: monday, points: 60)])
        let comparison = try XCTUnwrap(result.comparison)
        XCTAssertEqual(comparison.provider, .claude)
        XCTAssertEqual(comparison.ratio, 3, accuracy: 0.0001)
        XCTAssertEqual(comparison.percentChange, 200, accuracy: 0.0001)
        XCTAssertEqual(comparison.label, "3× the observed allowance use")
        XCTAssertEqual(result.currentPeriod, DateInterval(start: monday, end: thursday))
        XCTAssertEqual(result.previousPeriod, DateInterval(start: previousMonday,
                                                          end: date(2026, 12, 3, 0)))
        XCTAssertFalse(result.isLearning)
        XCTAssertTrue(result.detail.contains("same point last week"))
    }

    func testDoesNotCompareTinyBaselinesOrSmallAbsoluteChanges() throws {
        for (previous, current) in [(2.0, 52.0), (10.0, 11.0)] {
            let result = try recap([.claude: series(start: previousMonday, points: previous)
                                      + series(start: monday, points: current)])
            XCTAssertNil(result.comparison)
            XCTAssertFalse(result.headline.contains("26×"))
        }
    }

    func testLargeMultiplierRequiresObservedIncreasesRatherThanOneLargeCounter() throws {
        let counters = [0.0, 50, 100, 0, 50, 100, 0, 60]
        let current = (0...72).map { sample(Double($0), counters[min($0, counters.count - 1)]) }
        let result = try recap([.claude: series(start: previousMonday, points: 10) + current])
        let comparison = try XCTUnwrap(result.comparison)
        XCTAssertEqual(comparison.currentPoints, 260, accuracy: 0.0001)
        XCTAssertEqual(comparison.ratio, 26, accuracy: 0.0001)
        XCTAssertEqual(comparison.label, "26× the observed allowance use")
        XCTAssertEqual(result.activeDays, 1)
    }

    func testMidnightEndpointDoesNotInventAnExtraActiveDay() throws {
        let result = try recap([.claude: series(start: monday, points: 60)])
        XCTAssertEqual(result.activeDays, 3)
    }

    func testCoverageMismatchIsLearningNotARecordWeek() throws {
        let sparsePrior = (0...12).map { sample(Double($0), Double($0), start: previousMonday) }
        let result = try recap([.claude: sparsePrior + series(start: monday, points: 80)])
        XCTAssertNil(result.comparison)
        XCTAssertTrue(result.isLearning)
        XCTAssertFalse(try XCTUnwrap(result.providers.first).hasComparableHistory)
    }

    func testDifferentCoverageAboveMinimumStillCannotEarnComparison() throws {
        let prior = (0...36).map { sample(Double($0), Double($0) / 2, start: previousMonday) }
        let result = try recap([.claude: prior + series(start: monday, points: 72)])
        XCTAssertGreaterThan(try XCTUnwrap(result.providers.first).previousCoverage, WeeklyRecap.minimumCoverage)
        XCTAssertNil(result.comparison)
        XCTAssertTrue(result.isLearning)
    }

    func testQuieterObservedWeekCanBeReportedWithoutProductivityJudgment() throws {
        let result = try recap([.claude: series(start: previousMonday, points: 60)
                                  + series(start: monday, points: 20)])
        XCTAssertLessThan(try XCTUnwrap(result.comparison).percentChange, 0)
        XCTAssertTrue(result.headline.contains("less observed allowance use"))
        XCTAssertFalse(result.headline.contains("productive"))
    }

    func testWeekAlignmentUsesLocalClockAcrossDaylightSaving() throws {
        var local = calendar
        local.timeZone = TimeZone(identifier: "America/New_York")!
        let now = date(2026, 3, 8, 12, calendar: local)
        let result = WeeklyRecap.make(log: UsageSampleLog(), now: now, calendar: local)
        let previous = date(2026, 3, 1, 12, calendar: local)
        XCTAssertEqual(result.previousPeriod.end, previous)
        XCTAssertEqual(local.component(.hour, from: result.previousPeriod.end), 12)
        XCTAssertEqual(local.component(.weekday, from: result.previousPeriod.end),
                       local.component(.weekday, from: now))
        XCTAssertEqual(result.previousPeriod.duration - result.currentPeriod.duration, 3600, accuracy: 1)
    }

    func testBeginningOfWeekAndInvalidClockCannotProduceComparison() {
        for now in [monday, Date(timeIntervalSince1970: .nan), Date(timeIntervalSince1970: .infinity)] {
            let result = WeeklyRecap.make(log: UsageSampleLog(), now: now, calendar: calendar)
            XCTAssertTrue(result.isLearning)
            XCTAssertNil(result.comparison)
            XCTAssertTrue(result.providers.isEmpty)
        }
    }

    func testComparisonTypeRejectsUndefinedRatios() {
        XCTAssertNil(WeeklyRecapComparison(provider: .claude, currentPoints: 50, previousPoints: 0))
        XCTAssertNil(WeeklyRecapComparison(provider: .claude, currentPoints: .infinity, previousPoints: 10))
        XCTAssertNil(WeeklyRecapComparison(provider: .claude, currentPoints: -10, previousPoints: 10))
        XCTAssertNil(WeeklyRecapComparison(provider: .claude, currentPoints: .greatestFiniteMagnitude, previousPoints: 10))
        XCTAssertNil(WeeklyRecapComparison(provider: .claude, currentPoints: 52, previousPoints: 2))
        XCTAssertNil(WeeklyRecapComparison(provider: .claude, currentPoints: 11, previousPoints: 10))
    }

    func testRetentionKeepsPreviousWeekButRemainsBounded() {
        let now = thursday
        let retained = UsageSample(at: now.addingTimeInterval(-14 * 86_400), percent: 20,
                                   resetsAt: now.addingTimeInterval(-10 * 86_400))
        let expired = UsageSample(at: now.addingTimeInterval(-22 * 86_400), percent: 20,
                                  resetsAt: now.addingTimeInterval(-18 * 86_400))
        let log = UsageSampleLog().appending(retained, for: .claude, now: now)
            .appending(expired, for: .claude, now: now)
        XCTAssertEqual(log.samples(for: .claude), [retained])
        XCTAssertEqual(UsageSampleLog.maxAge, 21 * 86_400)
        XCTAssertEqual(UsageSampleLog.maxPerProvider, 8_000)
    }
}
