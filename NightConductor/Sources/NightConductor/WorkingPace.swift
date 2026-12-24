import Foundation

/// Reinterprets a weekly reading against the work hours the user configured.
/// It changes only the weekly pace signals; observed recent activity remains
/// the responsibility of BurnForecast.
enum WorkingPace {
    static let maxWindow: TimeInterval = 14 * 86_400
    static let minObservedSpan: TimeInterval = 12 * 3600
    static let minObservedWork: TimeInterval = 3 * 3600
    static let materialWorkShortfall: TimeInterval = 4 * 3600

    static func assess(usage: ProviderUsage, base: BurnAssessment, schedule: WorkSchedule?,
                       now: Date, calendar: Calendar) -> BurnAssessment {
        guard let schedule else { return base }

        // A configured schedule must never quietly fall back to a clock-hour
        // projection: that would imply the work calendar had been accounted for.
        func result(evenPace: Double? = nil, runOut: Date? = nil) -> BurnAssessment {
            BurnAssessment(evenPacePercent: evenPace, runsOutAt: runOut,
                           recentRate: base.recentRate, usualRate: base.usualRate,
                           isBurningHot: base.isBurningHot)
        }

        guard schedule.isValid, usage.canUseForPlanning(now: now),
              let start = usage.windowStart, let renewal = usage.weekly.resetsAt,
              start.timeIntervalSinceReferenceDate.isFinite,
              renewal.timeIntervalSinceReferenceDate.isFinite,
              start < usage.readAt, usage.readAt <= now, now < renewal,
              renewal.timeIntervalSince(start) <= maxWindow,
              usage.readAt.timeIntervalSince(start) >= minObservedSpan else { return result() }

        let totalWork = schedule.workSeconds(from: start, to: renewal, calendar: calendar)
        let elapsedWork = schedule.workSeconds(from: start, to: usage.readAt, calendar: calendar)
        guard totalWork > 0, elapsedWork >= minObservedWork,
              elapsedWork <= totalWork else { return result() }

        let even = min(100, max(0, elapsedWork / totalWork * 100))
        let used = usage.weekly.utilization
        let remainingWork = schedule.workSeconds(from: usage.readAt, to: renewal, calendar: calendar)
        guard used > 0, used < 100, remainingWork > 0 else { return result(evenPace: even) }

        let workToRunOut = (100 - used) / used * elapsedWork
        guard workToRunOut.isFinite, workToRunOut > 0,
              remainingWork - workToRunOut >= materialWorkShortfall else {
            return result(evenPace: even)
        }

        // Work seconds are monotone even across nights, weekends, and local
        // clock changes. Bisection finds the first instant the allowance runs
        // out without inventing usage during off hours.
        var lower = usage.readAt
        var upper = renewal
        for _ in 0..<40 {
            let middle = lower.addingTimeInterval(upper.timeIntervalSince(lower) / 2)
            if schedule.workSeconds(from: usage.readAt, to: middle, calendar: calendar) < workToRunOut {
                lower = middle
            } else {
                upper = middle
            }
        }
        return result(evenPace: even, runOut: usage.currentRunOut(upper, now: now))
    }
}
