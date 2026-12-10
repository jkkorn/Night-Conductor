import Foundation

/// A recurring window in local time. Weekdays name the day a shift begins,
/// including shifts that end after midnight. Calendar numbers Sunday as 1.
struct WorkSchedule: Codable, Equatable, Sendable {
    let startHour: Int
    let endHour: Int
    let weekdays: Set<Int>

    var isValid: Bool {
        (0...23).contains(startHour) && (0...24).contains(endHour) && startHour != endHour
            && !weekdays.isEmpty && weekdays.isSubset(of: 1...7)
    }

    /// The renewal itself during a shift, otherwise the last end of work.
    /// A shift starting exactly at renewal offers no time in the old week.
    func practicalDeadline(before renewal: Date, calendar: Calendar) -> Date? {
        guard isValid, renewal.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let day = calendar.startOfDay(for: renewal)
        for offset in stride(from: 0, through: -7, by: -1) {
            guard let startDay = calendar.date(byAdding: .day, value: offset, to: day),
                  let shift = shift(startingOn: startDay, calendar: calendar),
                  shift.start < renewal else { continue }
            return min(renewal, shift.end)
        }
        return nil
    }

    /// Time available within working shifts, including partial shifts.
    func workSeconds(from start: Date, to end: Date, calendar: Calendar) -> TimeInterval {
        let span = end.timeIntervalSince(start)
        guard isValid, span > 0, span <= 400 * 86_400, start.timeIntervalSinceReferenceDate.isFinite,
              end.timeIntervalSinceReferenceDate.isFinite,
              let yesterday = calendar.date(byAdding: .day, value: -1, to: start) else { return 0 }
        var day = calendar.startOfDay(for: yesterday)
        var seconds: TimeInterval = 0
        while day < end, let bounds = calendar.dateInterval(of: .day, for: day), bounds.end > day {
            if let shift = shift(startingOn: day, calendar: calendar) {
                let overlap = min(end, shift.end).timeIntervalSince(max(start, shift.start))
                seconds += max(0, overlap)
            }
            day = bounds.end
        }
        return seconds
    }

    fileprivate func endOfCurrentOrNextShift(after now: Date, calendar: Calendar) -> Date? {
        let day = calendar.startOfDay(for: now)
        for offset in -1...7 {
            guard let startDay = calendar.date(byAdding: .day, value: offset, to: day),
                  let shift = shift(startingOn: startDay, calendar: calendar),
                  shift.end > now else { continue }
            return shift.end
        }
        return nil
    }

    private func shift(startingOn date: Date, calendar: Calendar) -> DateInterval? {
        guard weekdays.contains(calendar.component(.weekday, from: date)),
              let day = calendar.dateInterval(of: .day, for: date),
              let start = boundary(hour: startHour, on: day.start, repeated: .first, calendar: calendar),
              start < day.end else { return nil }
        let end: Date?
        if endHour == 24 {
            end = day.end
        } else {
            let endDay = endHour < startHour ? day.end : day.start
            end = boundary(hour: endHour, on: endDay, repeated: .last, calendar: calendar)
        }
        guard let end, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// During clock changes, move a skipped boundary to the next local time,
    /// and include the repeated hour when it falls inside the work window.
    private func boundary(hour: Int, on dayStart: Date, repeated: Calendar.RepeatedTimePolicy,
                          calendar: Calendar) -> Date? {
        if hour == 0 { return dayStart }
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: dayStart,
                             matchingPolicy: .nextTime, repeatedTimePolicy: repeated, direction: .forward)
    }
}

struct WorkRecommendation: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case shiftWork, useReset, planReset }

    let kind: Kind
    let headline: String
    let detail: String
    let provider: ProviderID
    let practicalDeadline: Date?
    let exactDeadline: Date
    let exactRenewal: Date?
}

enum WorkPlanner {
    private static let constrainedUsage = 80.0
    private static let meaningfulGap = 10.0
    private static let nearResetLimit = 85.0
    /// Without working hours, only an imminent known renewal can justify a shift.
    private static let unscheduledHorizon: TimeInterval = 24 * 3600
    /// The visible planner still helps someone working late. This does not
    /// change their schedule or the separate notification policy.
    private static let afterHoursHorizon: TimeInterval = 2 * 3600

    static func recommendation(usages: [ProviderUsage], assessments: [ProviderID: BurnAssessment],
                               schedule: WorkSchedule?, now: Date, calendar: Calendar) -> WorkRecommendation? {
        guard let window = PlanningWindow(schedule: schedule, now: now, calendar: calendar) else { return nil }
        let current = usages.filter { $0.canUseForPlanning(now: now) }
        let resets = current.compactMap { usage in
            resetRecommendation(for: usage, runsOutAt: assessments[usage.provider]?.runsOutAt, window: window)
        }
        if let reset = resets.min(by: {
            ($0.practicalDeadline ?? $0.exactDeadline, $0.exactDeadline, $0.provider.rawValue)
                < ($1.practicalDeadline ?? $1.exactDeadline, $1.exactDeadline, $1.provider.rawValue)
        }) {
            return reset
        }

        let opportunities = current.compactMap { usage -> Opportunity? in
            let used = usage.weekly.utilization
            // An account does not stop being useful halfway through its
            // allowance. The peer comparison below requires meaningful room.
            guard used < 100, let renewal = usage.weekly.resetsAt,
                  let deadline = window.deadline(before: renewal) else { return nil }
            if let runOut = usage.currentRunOut(assessments[usage.provider]?.runsOutAt, now: now),
               runOut <= deadline.effective { return nil }
            return Opportunity(usage: usage, deadline: deadline)
        }.sorted {
            ($0.deadline.effective, $0.usage.weekly.utilization, $0.deadline.exact, $0.usage.provider.rawValue)
                < ($1.deadline.effective, $1.usage.weekly.utilization, $1.deadline.exact, $1.usage.provider.rawValue)
        }

        let constrained = current.filter { usage in
            usage.weekly.utilization >= constrainedUsage
                || usage.currentRunOut(assessments[usage.provider]?.runsOutAt, now: now) != nil
        }.sorted {
            if $0.weekly.utilization == $1.weekly.utilization { return $0.provider.rawValue < $1.provider.rawValue }
            return $0.weekly.utilization > $1.weekly.utilization
        }
        for opportunity in opportunities {
            guard let other = constrained.first(where: {
                $0.provider != opportunity.usage.provider
                    && $0.weekly.utilization - opportunity.usage.weekly.utilization >= meaningfulGap
            }) else { continue }
            return opportunity.recommendation(sparing: other, window: window)
        }
        return nil
    }

    private static func resetRecommendation(for usage: ProviderUsage, runsOutAt: Date?,
                                            window: PlanningWindow) -> WorkRecommendation? {
        guard usage.weekly.utilization >= nearResetLimit else { return nil }
        let advice = ResetPlanner.advice(for: usage, runsOutAt: runsOutAt, now: window.now)
        let reset: FreeReset
        let exact: Date
        switch advice {
        case .redeemNow(let grant, let deadline), .spendThenRedeem(let grant, let deadline, _),
             .redeemWhenOut(let grant, _, let deadline):
            (reset, exact) = (grant, deadline)
        default:
            return nil
        }
        guard let expiry = reset.expiresAt, expiry > window.now,
              let deadline = window.deadline(before: exact) else { return nil }
        let projectedRunOut = usage.currentRunOut(runsOutAt, now: window.now)
        let mayHitLimitSooner = projectedRunOut.map { $0 < deadline.effective } ?? false

        let name = usage.provider.displayName
        let used = SafeNumber.int(usage.weekly.utilization)
        let headline: String
        var detail = "\(name) is \(used)% used. Its free reset expires \(ResetWatch.deadline(expiry, now: window.now, calendar: window.calendar)). "
        if exact < expiry { detail += "\(name) renews \(ResetWatch.deadline(exact, now: window.now, calendar: window.calendar)). " }
        if deadline.effective < exact {
            headline = "Use \(name)’s free reset before you finish work"
            detail += "Use it before work ends \(ResetWatch.deadline(deadline.effective, now: window.now, calendar: window.calendar)). "
        } else if exact < expiry {
            headline = "Use \(name)’s free reset before renewal"
        } else {
            headline = "Use \(name)’s free reset before it expires"
        }
        if mayHitLimitSooner { detail += "If you hit the limit sooner, use the reset then. " }
        detail += "At the current usage, the reset would restore about \(used)% of the weekly allowance."
        return WorkRecommendation(kind: mayHitLimitSooner ? .planReset : .useReset,
                                  headline: headline, detail: detail, provider: usage.provider,
                                  practicalDeadline: deadline.practical, exactDeadline: exact,
                                  exactRenewal: SafeFile.plausibleReset(usage.weekly.resetsAt, now: window.now))
    }

    private struct Opportunity {
        let usage: ProviderUsage
        let deadline: Deadline

        func recommendation(sparing other: ProviderUsage, window: PlanningWindow) -> WorkRecommendation {
            let name = usage.provider.displayName
            let used = SafeNumber.int(usage.weekly.utilization)
            let otherUsed = SafeNumber.int(other.weekly.utilization)
            let countdown = ResetWatch.countdown(to: deadline.exact, now: window.now)
            var detail = "\(name) is \(used)% used and \(other.provider.displayName) is \(otherUsed)% used. "
            if deadline.effective < deadline.exact {
                detail += "Your scheduled work ends \(window.when(deadline.effective)). "
            }
            detail += "\(name) renews \(countdown) (\(window.when(deadline.exact)))."
            return WorkRecommendation(kind: .shiftWork, headline: "Shift suitable work to \(name)",
                                      detail: detail, provider: usage.provider, practicalDeadline: deadline.practical,
                                      exactDeadline: deadline.exact, exactRenewal: deadline.exact)
        }
    }

    private struct Deadline {
        let exact: Date
        let practical: Date?
        var effective: Date { practical ?? exact }
    }

    private struct PlanningWindow {
        let now: Date
        let calendar: Calendar
        let schedule: WorkSchedule?
        let horizon: Date

        init?(schedule: WorkSchedule?, now: Date, calendar: Calendar) {
            guard now.timeIntervalSinceReferenceDate.isFinite else { return nil }
            self.now = now
            self.calendar = calendar
            self.schedule = schedule.flatMap { $0.isValid ? $0 : nil }
            if let schedule = self.schedule {
                guard let shiftEnd = schedule.endOfCurrentOrNextShift(after: now, calendar: calendar) else { return nil }
                horizon = shiftEnd
            } else {
                horizon = now.addingTimeInterval(unscheduledHorizon)
            }
        }

        func deadline(before exact: Date) -> Deadline? {
            guard exact > now, SafeFile.plausibleReset(exact, now: now) != nil else { return nil }
            let practical = schedule?.practicalDeadline(before: exact, calendar: calendar)
            if schedule != nil && practical == nil { return nil }
            if let practical, practical <= now, exact.timeIntervalSince(now) <= afterHoursHorizon {
                return Deadline(exact: exact, practical: nil)
            }
            let deadline = Deadline(exact: exact, practical: practical)
            return deadline.effective > now && deadline.effective <= horizon ? deadline : nil
        }

        func when(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar,
                                            timeZone: calendar.timeZone).weekday(.abbreviated).hour().minute())
        }
    }
}
