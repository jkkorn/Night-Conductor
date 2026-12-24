import XCTest
@testable import NightConductor

final class WorkScheduleSettingsTests: XCTestCase {
    func testScheduleDefaultsToWeekdaysAndHonorsOptOutAndInvalidSettings() {
        let name = "WorkScheduleSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(WorkScheduleSettings.load(defaults: defaults),
                       WorkSchedule(startHour: 9, endHour: 17, weekdays: Set(2...6)))
        defaults.set(false, forKey: WorkScheduleSettings.enabledKey)
        XCTAssertNil(WorkScheduleSettings.load(defaults: defaults))
        defaults.set(true, forKey: WorkScheduleSettings.enabledKey)
        XCTAssertEqual(WorkScheduleSettings.load(defaults: defaults),
                       WorkSchedule(startHour: 9, endHour: 17, weekdays: Set(2...6)))
        defaults.set(0, forKey: WorkScheduleSettings.weekdaysKey)
        XCTAssertNil(WorkScheduleSettings.load(defaults: defaults))
        defaults.set(1 << 2, forKey: WorkScheduleSettings.weekdaysKey)
        defaults.set(9, forKey: WorkScheduleSettings.endHourKey)
        XCTAssertNil(WorkScheduleSettings.load(defaults: defaults))
        defaults.set(18, forKey: WorkScheduleSettings.endHourKey)
        XCTAssertEqual(WorkScheduleSettings.load(defaults: defaults)?.weekdays, [2])
    }
    func testDeadlineHintUsesOnlyFreshReadingsAndIncludesRenewal() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
        let renewal = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 2))!
        let schedule = WorkSchedule(startHour: 9, endHour: 17, weekdays: Set(2...6))
        let usage = ProviderUsage(provider: .chatgpt, source: "Codex", plan: nil,
                                  weekly: UsageWindow(utilization: 30, resetsAt: renewal), readAt: now)
        let hint = WorkDeadlineHint.text(usages: [usage], schedule: schedule, now: now, calendar: calendar)
        XCTAssertTrue(hint?.contains("Thursday") == true)
        XCTAssertTrue(hint?.contains("5h of scheduled work left") == true)
        XCTAssertTrue(hint?.contains("ChatGPT renews in 14h") == true)
        XCTAssertTrue(hint?.contains("Fri") == true)
        XCTAssertNil(WorkDeadlineHint.text(usages: [usage], schedule: nil, now: now, calendar: calendar))
        let old = ProviderUsage(provider: .chatgpt, source: "Codex", plan: nil,
                                weekly: UsageWindow(utilization: 30, resetsAt: renewal),
                                readAt: now.addingTimeInterval(-2 * 86_400))
        XCTAssertNil(WorkDeadlineHint.text(usages: [old], schedule: schedule, now: now, calendar: calendar))
    }
}
