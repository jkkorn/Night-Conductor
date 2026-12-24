import XCTest
@testable import NightConductor

final class WeeklyRecapStoryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_796_601_600)

    private func recap(current: Double? = nil, previous: Double? = nil,
                       activeDays: Int = 3, learning: Bool = false) -> WeeklyRecap {
        let comparison: WeeklyRecapComparison?
        if let current, let previous {
            comparison = WeeklyRecapComparison(provider: .claude, currentPoints: current, previousPoints: previous)
        } else { comparison = nil }
        let rows = current.map { points in
            [WeeklyProviderRecap(provider: .claude, observedPercentagePoints: points,
                                  previousPercentagePoints: previous ?? 0, observedDays: activeDays,
                                  coverage: 0.5, previousCoverage: 0.5, comparison: comparison,
                                  hasComparableHistory: !learning)]
        } ?? []
        return WeeklyRecap(currentPeriod: DateInterval(start: start, duration: 3 * 86_400),
                           previousPeriod: DateInterval(start: start.addingTimeInterval(-7 * 86_400), duration: 3 * 86_400),
                           providers: rows, activeDays: activeDays, comparison: comparison, isLearning: learning)
    }

    func testLargeComparisonNamesTheProviderAndObservationBasis() {
        let copy = WeeklyRecapStoryCopy(recap: recap(current: 260, previous: 10))
        XCTAssertEqual(copy.metric, "26×")
        XCTAssertTrue(copy.statement.contains("observed Claude allowance use"))
        XCTAssertTrue(copy.context.contains("same stretch last week"))
        XCTAssertTrue(copy.accessibilitySummary.contains("260 observed allowance percentage points"))
        XCTAssertTrue(copy.accessibilitySummary.contains("Partial observations"))
    }

    func testSmallIncreaseDoesNotRoundToAnUnchangedOneTimesHero() {
        let copy = WeeklyRecapStoryCopy(recap: recap(current: 1010, previous: 1000))
        XCTAssertEqual(copy.metric, "+1%")
        XCTAssertFalse(copy.metric.contains("×"))
    }

    func testDecreaseIsAnObservationNotAProductivityJudgment() {
        let copy = WeeklyRecapStoryCopy(recap: recap(current: 30, previous: 100))
        XCTAssertEqual(copy.metric, "−70%")
        XCTAssertTrue(copy.statement.contains("allowance use"))
        XCTAssertFalse(copy.accessibilitySummary.localizedCaseInsensitiveContains("productivity"))
    }

    func testLearningUsesRecordedDaysWithoutInventingAComparison() {
        let copy = WeeklyRecapStoryCopy(recap: recap(activeDays: 2, learning: true))
        XCTAssertEqual(copy.metric, "2")
        XCTAssertEqual(copy.statement, "days with recorded AI use")
        XCTAssertTrue(copy.context.contains("more history"))
        XCTAssertFalse(copy.metric.contains("×"))
    }

    func testEmptyHistoryDoesNotPretendToBeZeroUse() {
        let copy = WeeklyRecapStoryCopy(recap: recap(activeDays: 0, learning: true))
        XCTAssertEqual(copy.metric, "Hello.")
        XCTAssertFalse(copy.statement.contains("0"))
    }

    func testNonfinitePresentationNumbersNeverReachTheExport() {
        XCTAssertEqual(WeeklyRecapStoryCopy.points(.nan), "—")
        XCTAssertEqual(WeeklyRecapStoryCopy.points(.infinity), "—")
        XCTAssertEqual(WeeklyRecapStoryCopy.ratio(.infinity), "—")
    }
}
