import Foundation

/// Deterministic, explicitly labeled fixtures for rendering the share canvas.
/// This does not open accounts, load history, or modify preferences.
enum WeeklyRecapDemo {
    static func make(variant: String) -> WeeklyRecap {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7))!
        let end = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 12))!
        let previous = calendar.date(byAdding: .day, value: -7, to: start)!
        let previousEnd = calendar.date(byAdding: .day, value: -7, to: end)!

        func row(_ provider: ProviderID, _ current: Double, _ prior: Double, _ days: Int,
                 comparable: Bool = true) -> WeeklyProviderRecap {
            let comparison = comparable && prior >= 10 && abs(current - prior) >= 10
                ? WeeklyRecapComparison(provider: provider, currentPoints: current, previousPoints: prior) : nil
            return WeeklyProviderRecap(provider: provider, observedPercentagePoints: current,
                                        previousPercentagePoints: prior, observedDays: days,
                                        coverage: 0.42, previousCoverage: comparable ? 0.40 : 0,
                                        comparison: comparison, hasComparableHistory: comparable)
        }

        let rows: [WeeklyProviderRecap]
        let days: Int
        let comparison: WeeklyRecapComparison?
        let learning: Bool
        switch variant {
        case "empty":
            (rows, days, comparison, learning) = ([], 0, nil, true)
        case "quiet":
            rows = [row(.claude, 0, 0, 0, comparable: false), row(.chatgpt, 0, 0, 0, comparable: false)]
            (days, comparison, learning) = (0, nil, true)
        case "learning":
            rows = [row(.claude, 11, 0, 1, comparable: false), row(.chatgpt, 18, 0, 2, comparable: false)]
            (days, comparison, learning) = (2, nil, true)
        default:
            rows = [row(.claude, 42, 60, 4), row(.chatgpt, 260, 10, 5), row(.grok, 14, 16, 3)]
            (days, comparison, learning) = (5, rows[1].comparison, false)
        }
        return WeeklyRecap(currentPeriod: DateInterval(start: start, end: end),
                           previousPeriod: DateInterval(start: previous, end: previousEnd),
                           providers: rows, activeDays: days, comparison: comparison, isLearning: learning)
    }
}

extension WeeklyRecapDemo {
    static func profile(empty: Bool = false) -> BuilderProfile {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let end = calendar.date(from: DateComponents(year: 2026, month: 11, day: 15))!
        var log = UsageSampleLog()
        guard !empty else { return .make(log: log, now: end, calendar: calendar) }
        for (index, provider) in ProviderID.allCases.enumerated() {
            var used = 0.0
            for day in 0..<14 {
                let start = calendar.date(byAdding: .day, value: day - 14, to: end)!
                if day.isMultiple(of: 7) { used = 0 }
                let renewal = calendar.date(byAdding: .day, value: 7 - day % 7, to: start)!
                let skip = day == 3 || (index == 1 && day % 5 == 0) || (index == 2 && day % 4 == 2)
                for hour in 0..<24 {
                    let at = start.addingTimeInterval(Double(hour) * 3600 + 30 * 60)
                    let distance = min(abs(hour - 11), abs(hour - 19))
                    let active = !skip && (hour * 5 + day * 7 + index * 3) % 15 < 10 - 2 * distance
                    for (offset, delta) in [(-900.0, 0.0), (0.0, active ? 1.0 : 0.0)] {
                        used += delta
                        log = log.appending(UsageSample(at: at.addingTimeInterval(offset), percent: used,
                                                              resetsAt: renewal), for: provider, now: end)
                    }
                }
            }
        }
        return .make(log: log, now: end, calendar: calendar)
    }
}
