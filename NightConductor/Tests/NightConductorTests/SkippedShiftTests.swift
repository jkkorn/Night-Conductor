import XCTest
@testable import NightConductor

final class SkippedShiftTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        value.locale = Locale(identifier: "en_US")
        return value
    }

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func testOneOffSkipMovesBothReviewAndReminderWithoutChangingTheExpiry() throws {
        let now = date(24, 16)
        let expiry = date(26, 3).addingTimeInterval(37 * 60)
        let grant = FreeReset(id: "one", title: "Full reset", expiresAt: expiry)
        let chat = ProviderUsage(provider: .chatgpt, source: "Test", plan: nil,
                                 weekly: .init(utilization: 92, resetsAt: date(28, 14)),
                                 readAt: now, freeResets: [grant])
        var schedule = WorkSchedule(startHour: 8, endHour: 20, weekdays: Set(2...6))
        func reminder() -> String? {
            ResetPlanner.lapseReminder(for: chat, runsOutAt: nil, schedule: schedule, sent: [],
                                       now: now, calendar: calendar)?.body
        }
        XCTAssertEqual(schedule.shiftChoices(now: now, calendar: calendar), [date(24), date(25)])
        XCTAssertEqual(schedule.practicalDeadline(before: expiry, calendar: calendar), date(25, 20))
        XCTAssertNil(reminder())
        schedule.skippedShiftDay = date(25)
        XCTAssertEqual(schedule.workSeconds(from: now, to: expiry, calendar: calendar), 4 * 3600)
        XCTAssertEqual(schedule.practicalDeadline(before: expiry, calendar: calendar), date(24, 20))
        let result = try XCTUnwrap(WorkPlanner.recommendation(usages: [chat], assessments: [:], schedule: schedule,
                                                            now: now, calendar: calendar))
        XCTAssertEqual(result.practicalDeadline, date(24, 20))
        XCTAssertEqual(result.exactDeadline, expiry)
        XCTAssertTrue(result.headline.contains("Thu"), result.headline)
        XCTAssertTrue(result.detail.contains("Sat"), result.detail)
        let message = try XCTUnwrap(reminder())
        XCTAssertTrue(message.contains("Thu"), message)
        XCTAssertTrue(message.contains("Sat"), message)
        XCTAssertEqual(schedule.currentOrNextShift(after: date(25, 10), calendar: calendar)?.start, date(28, 8))
    }

    func testSkipPersistsThroughMidnightAndUndoLeavesUsualHoursAlone() throws {
        let suite = "SkippedShiftTests.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set("estimated", forKey: WorkScheduleSettings.sourceKey)
        d.set(8, forKey: WorkScheduleSettings.startHourKey)
        d.set(20, forKey: WorkScheduleSettings.endHourKey)
        d.set(1 << 6, forKey: WorkScheduleSettings.weekdaysKey)
        let now = date(24, 23)
        func load(_ when: Date) -> WorkSchedule? {
            WorkScheduleSettings.load(defaults: d, now: when, calendar: calendar)
        }
        XCTAssertEqual(load(now)?.shiftChoices(now: now, calendar: calendar), [date(25)])
        WorkScheduleSettings.skip(date(24), defaults: d, now: now, calendar: calendar)
        WorkScheduleSettings.skip(date(26), defaults: d, now: now, calendar: calendar)
        XCTAssertNil(load(now)?.skippedShiftDay)
        WorkScheduleSettings.skip(date(25), defaults: d, now: now, calendar: calendar)
        let friday = date(25, 14)
        let saved = try XCTUnwrap(load(friday))
        XCTAssertEqual(saved.skippedShiftDay, date(25))
        XCTAssertEqual(saved.practicalDeadline(before: date(26, 3), calendar: calendar), date(18, 20))
        XCTAssertEqual(saved.currentOrNextShift(after: now, calendar: calendar)?.start,
                       calendar.date(byAdding: .day, value: 7, to: date(25, 8)))
        WorkScheduleSettings.skip(nil, defaults: d, now: friday, calendar: calendar)
        XCTAssertEqual(load(friday), WorkSchedule(startHour: 8, endHour: 20, weekdays: [6]))
        XCTAssertEqual(d.string(forKey: WorkScheduleSettings.sourceKey), "estimated")
        XCTAssertNil(d.object(forKey: WorkScheduleSettings.skippedShiftKey))
    }

    func testOvernightExceptionUsesTheStartDateAndExpiresAtShiftEnd() throws {
        let suite = "OvernightSkip.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set(22, forKey: WorkScheduleSettings.startHourKey)
        d.set(3, forKey: WorkScheduleSettings.endHourKey)
        WorkScheduleSettings.skip(date(25), defaults: d, now: date(24, 12), calendar: calendar)
        let overnight = date(26, 2)
        let schedule = try XCTUnwrap(WorkScheduleSettings.load(defaults: d, now: overnight, calendar: calendar))
        XCTAssertEqual(schedule.pendingSkip(now: overnight, calendar: calendar), date(25))
        XCTAssertEqual(schedule.practicalDeadline(before: overnight, calendar: calendar), date(25, 3))
        XCTAssertEqual(schedule.workSeconds(from: date(25, 0), to: overnight, calendar: calendar), 3 * 3600)
        XCTAssertNil(WorkScheduleSettings.load(defaults: d, now: date(26, 3), calendar: calendar)?.skippedShiftDay)
        XCTAssertNil(d.object(forKey: WorkScheduleSettings.skippedShiftKey))
    }

    func testSpringForwardUsesLocalDatesAndNoSkippedHoursAreCounted() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        func march(_ day: Int, _ hour: Int) -> Date {
            local.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour))!
        }
        var schedule = WorkSchedule(startHour: 1, endHour: 4, weekdays: Set(1...7))
        XCTAssertEqual(schedule.shiftChoices(now: march(8, 1), calendar: local), [march(8, 0), march(9, 0)])
        XCTAssertEqual(schedule.workSeconds(from: march(8, 0), to: march(9, 5), calendar: local), 5 * 3600)
        schedule.skippedShiftDay = march(8, 0)
        XCTAssertEqual(schedule.workSeconds(from: march(8, 0), to: march(9, 5), calendar: local), 3 * 3600)
        XCTAssertEqual(schedule.currentOrNextShift(after: march(8, 1), calendar: local)?.start, march(9, 1))
    }
}
