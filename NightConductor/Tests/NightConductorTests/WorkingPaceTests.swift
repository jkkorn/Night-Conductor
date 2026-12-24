import XCTest
@testable import NightConductor

final class WorkingPaceTests: XCTestCase {
    private let workweek = WorkSchedule(startHour: 9, endHour: 17, weekdays: [2, 3, 4, 5, 6])
    private let base = BurnAssessment(evenPacePercent: 31, runsOutAt: Date(timeIntervalSince1970: 1),
                                      recentRate: 8, usualRate: 3, isBurningHot: true)

    private func calendar(_ zone: String = "UTC") -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: zone)!
        return value
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12,
                      calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day,
                                           hour: hour, minute: minute))!
    }

    private func usage(_ used: Double, start: Date?, read: Date, renewal: Date?) -> ProviderUsage {
        ProviderUsage(provider: .claude, source: "Test", plan: nil,
                      weekly: UsageWindow(utilization: used, resetsAt: renewal),
                      readAt: read, explicitStart: start)
    }

    private func assess(_ usage: ProviderUsage, schedule: WorkSchedule?, now: Date,
                        calendar: Calendar) -> BurnAssessment {
        WorkingPace.assess(usage: usage, base: base, schedule: schedule, now: now, calendar: calendar)
    }

    func testNoScheduleKeepsOriginalAssessment() {
        let local = calendar()
        let read = date(9, 12, calendar: local)
        let input = usage(60, start: date(7, 9, calendar: local), read: read,
                          renewal: date(14, 9, calendar: local))
        XCTAssertEqual(assess(input, schedule: nil, now: read, calendar: local), base)
    }

    func testEvenPaceUsesWorkingHoursAndRunOutFallsDuringShift() throws {
        let local = calendar()
        let read = date(9, 12, calendar: local)
        let input = usage(60, start: date(7, 9, calendar: local), read: read,
                          renewal: date(14, 9, calendar: local))
        let result = assess(input, schedule: workweek, now: read, calendar: local)
        XCTAssertEqual(result.evenPacePercent ?? -1, 47.5, accuracy: 0.001)
        let runOut = try XCTUnwrap(result.runsOutAt)
        XCTAssertEqual(runOut.timeIntervalSince(date(10, 16, 40, calendar: local)), 0, accuracy: 1)
        XCTAssertEqual(result.recentRate, base.recentRate)
        XCTAssertEqual(result.usualRate, base.usualRate)
        XCTAssertEqual(result.isBurningHot, base.isBurningHot)
    }

    func testForecastSkipsWeekend() throws {
        let local = calendar()
        let read = date(11, 12, calendar: local)
        let input = usage(60, start: date(10, 9, calendar: local), read: read,
                          renewal: date(17, 9, calendar: local))
        let result = assess(input, schedule: workweek, now: read, calendar: local)
        let runOut = try XCTUnwrap(result.runsOutAt)
        XCTAssertEqual(runOut.timeIntervalSince(date(14, 11, 20, calendar: local)), 0, accuracy: 1)
    }

    func testForecastFollowsOvernightShift() throws {
        let local = calendar()
        let nights = WorkSchedule(startHour: 22, endHour: 3, weekdays: Set(1...7))
        let read = date(9, 1, calendar: local)
        let input = usage(60, start: date(7, 22, calendar: local), read: read,
                          renewal: date(14, 22, calendar: local))
        let result = assess(input, schedule: nights, now: read, calendar: local)
        XCTAssertEqual(result.evenPacePercent ?? -1, 8.0 / 35.0 * 100, accuracy: 0.001)
        let runOut = try XCTUnwrap(result.runsOutAt)
        XCTAssertEqual(runOut.timeIntervalSince(date(10, 1, 20, calendar: local)), 0, accuracy: 1)
    }

    func testDaylightSavingUsesActualScheduledSeconds() {
        let local = calendar("America/Los_Angeles")
        let sunday = WorkSchedule(startHour: 1, endHour: 4, weekdays: [1])
        let read = date(8, 3, month: 3, calendar: local)
        let input = usage(50, start: date(1, 0, month: 3, calendar: local), read: read,
                          renewal: date(15, 0, month: 3, calendar: local))
        let result = assess(input, schedule: sunday, now: read, calendar: local)
        XCTAssertEqual(result.evenPacePercent ?? -1, 80, accuracy: 0.001)
        XCTAssertNil(result.runsOutAt)
    }

    func testSmallWorkShortfallDoesNotClaimRunOut() {
        let local = calendar()
        let read = date(9, 12, calendar: local)
        let input = usage(49, start: date(7, 9, calendar: local), read: read,
                          renewal: date(14, 9, calendar: local))
        let result = assess(input, schedule: workweek, now: read, calendar: local)
        XCTAssertNotNil(result.evenPacePercent)
        XCTAssertNil(result.runsOutAt)
    }

    func testInvalidOrInsufficientEvidenceClearsOnlyPaceFields() {
        let local = calendar()
        let read = date(9, 12, calendar: local)
        let good = usage(60, start: date(7, 9, calendar: local), read: read,
                         renewal: date(14, 9, calendar: local))
        let early = usage(60, start: date(9, 9, calendar: local), read: read,
                          renewal: date(16, 9, calendar: local))
        let stale = usage(60, start: date(7, 9, calendar: local), read: read.addingTimeInterval(-25 * 3600),
                          renewal: date(14, 9, calendar: local))
        let missing = usage(60, start: nil, read: read, renewal: nil)
        let invalid = WorkSchedule(startHour: 9, endHour: 9, weekdays: [2])
        for (input, schedule, now) in [(good, invalid, read), (early, workweek, read),
                                       (stale, workweek, read), (missing, workweek, read)] {
            let result = assess(input, schedule: schedule, now: now, calendar: local)
            XCTAssertNil(result.evenPacePercent)
            XCTAssertNil(result.runsOutAt)
            XCTAssertEqual(result.recentRate, base.recentRate)
            XCTAssertEqual(result.usualRate, base.usualRate)
            XCTAssertEqual(result.isBurningHot, base.isBurningHot)
        }
    }
}
