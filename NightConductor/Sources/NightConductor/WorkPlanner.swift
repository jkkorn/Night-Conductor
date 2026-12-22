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

    func currentOrNextShift(after now: Date, calendar: Calendar) -> DateInterval? {
        guard isValid, now.timeIntervalSince1970.isFinite else { return nil }
        let day = calendar.startOfDay(for: now)
        for offset in -1...7 {
            guard let startDay = calendar.date(byAdding: .day, value: offset, to: day),
                  let shift = shift(startingOn: startDay, calendar: calendar),
                  shift.end > now else { continue }
            return shift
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
    enum Kind: Equatable, Sendable { case shiftWork, useReset, planReset, pace, wait }

    let kind: Kind
    let headline: String
    let detail: String
    let provider: ProviderID
    let practicalDeadline: Date?
    let exactDeadline: Date
    let exactRenewal: Date?
    var protectedProvider: ProviderID? = nil
}

enum WorkPlanner {
    private static let constrainedUsage = 80.0
    private static let meaningfulGap = 10.0
    private static let nearResetLimit = 85.0
    /// Cached percentages can still be useful on the dashboard long after
    /// they stop being good evidence for starting a new job.
    static let decisionAge: TimeInterval = 3600
    private static let unscheduledHorizon: TimeInterval = 24 * 3600
    /// The visible planner still helps someone working late. This does not
    /// change their schedule or the separate notification policy.
    private static let afterHoursHorizon: TimeInterval = 2 * 3600

    static func recommendation(usages: [ProviderUsage], assessments: [ProviderID: BurnAssessment],
                               schedule: WorkSchedule?, now: Date, calendar: Calendar) -> WorkRecommendation? {
        guard let window = PlanningWindow(schedule: schedule, now: now, calendar: calendar) else { return nil }
        let current = usages.filter { $0.canAdvise(now: now) }
        let resets = current.compactMap { usage in
            resetRecommendation(for: usage, runsOutAt: assessments[usage.provider]?.runsOutAt, window: window)
        }
        if let reset = resets.min(by: {
            ($0.practicalDeadline ?? $0.exactDeadline, $0.exactDeadline, $0.provider.rawValue)
                < ($1.practicalDeadline ?? $1.exactDeadline, $1.exactDeadline, $1.provider.rawValue)
        }) {
            return reset
        }

        func projectedLimit(_ usage: ProviderUsage) -> Date? {
            usage.currentRunOut(assessments[usage.provider]?.runsOutAt, now: now)
        }
        let constrained = current.filter {
            $0.weekly.utilization >= constrainedUsage || projectedLimit($0) != nil
        }.sorted {
            let first = $0.weekly.utilization >= 100 ? now : projectedLimit($0) ?? .distantFuture
            let second = $1.weekly.utilization >= 100 ? now : projectedLimit($1) ?? .distantFuture
            if first != second { return first < second }
            if $0.weekly.utilization == $1.weekly.utilization { return $0.provider.rawValue < $1.provider.rawValue }
            return $0.weekly.utilization > $1.weekly.utilization
        }
        for source in constrained {
            let out = projectedLimit(source)
            let needsBackup = source.weekly.utilization >= ResetPlanner.nearLimit || out != nil
            let alternatives = current.compactMap { candidate -> Opportunity? in
                let assessment = assessments[candidate.provider] ?? .unknown
                guard candidate.provider != source.provider,
                      let renewal = SafeFile.plausibleReset(candidate.weekly.resetsAt, now: now),
                      candidate.weekly.utilization < constrainedUsage,
                      assessment.runsOutAt == nil, !assessment.isBurningHot,
                      PaceStatus.of(candidate, assessment, now: now) != .ahead else { return nil }
                let soon = window.deadline(before: renewal)
                guard soon != nil || needsBackup else { return nil }
                // A high reading alone isn't a reason to switch away from
                // the account that will refill first in this work session.
                if source.weekly.utilization < 100, out == nil,
                   let returns = source.weekly.resetsAt, returns <= renewal,
                   window.deadline(before: returns) != nil { return nil }
                // A predicted shortfall is stronger evidence than a comparison
                // between two different plans' percentages.
                let gap = source.weekly.utilization - candidate.weekly.utilization
                guard gap >= meaningfulGap || (out != nil && PaceStatus.of(candidate, assessment, now: now) == .onPace)
                else { return nil }
                let deadline = soon ?? Deadline(exact: renewal, practical: nil)
                return Opportunity(usage: candidate, deadline: deadline, soon: soon != nil)
            }
            if let best = alternatives.min(by: Opportunity.precedes) {
                return best.recommendation(sparing: source, out: out, window: window)
            }
        }
        let blocked = current.filter { $0.weekly.utilization >= 100 }
        if !blocked.isEmpty,
           let recovery = recovery(blocked, incomplete: current.count < usages.count, window: window),
           recovery.kind == .useReset || blocked.count == current.count {
            return recovery
        }
        // When there is no safe destination, give a sustainable target for
        // the most constrained account instead of just saying "ease off".
        for source in constrained where source.weekly.utilization >= ResetPlanner.nearLimit || projectedLimit(source) != nil {
            if let plan = pace(for: source, window: window) { return plan }
        }
        return nil
    }

    private static func recovery(_ accounts: [ProviderUsage], incomplete: Bool, window: PlanningWindow) -> WorkRecommendation? {
        let known = accounts.compactMap { usage -> (ProviderUsage, Date)? in
            guard let date = SafeFile.plausibleReset(usage.weekly.resetsAt, now: window.now) else { return nil }
            return (usage, date)
        }.sorted { ($0.1, $0.0.provider.rawValue) < ($1.1, $1.0.provider.rawValue) }
        guard let (first, renewal) = known.first else { return nil }
        let when = ResetWatch.deadline(renewal, now: window.now, calendar: window.calendar)
        for account in accounts.sorted(by: { $0.provider.rawValue < $1.provider.rawValue }) {
            let advice = ResetPlanner.advice(for: account, runsOutAt: nil, now: window.now,
                                             schedule: window.schedule, calendar: window.calendar)
            guard renewal.timeIntervalSince(window.now) >= 3600 else { continue }
            switch advice {
            case .atLimit, .redeemNow: break
            default: continue
            }
            return WorkRecommendation(kind: .useReset, headline: "Need to keep working?",
                detail: "A weekly reset can reopen \(account.provider.displayName). Otherwise \(first.provider.displayName) renews \(when).",
                provider: account.provider, practicalDeadline: nil, exactDeadline: renewal, exactRenewal: account.weekly.resetsAt)
        }
        let title = !incomplete && accounts.count > 1 && known.count == accounts.count
            ? "\(first.provider.displayName) renews first" : "\(first.provider.displayName) is at its limit"
        return WorkRecommendation(kind: .wait, headline: title,
            detail: "Your next known renewal is \(when)." + (incomplete ? " Check older readings for other options." : ""), provider: first.provider,
            practicalDeadline: nil, exactDeadline: renewal, exactRenewal: renewal)
    }

    private static func pace(for usage: ProviderUsage, window: PlanningWindow) -> WorkRecommendation? {
        let used = usage.weekly.utilization
        guard used < 100, let schedule = window.schedule,
              let renewal = SafeFile.plausibleReset(usage.weekly.resetsAt, now: window.now, horizon: 8 * 86_400),
              let shift = schedule.currentOrNextShift(after: window.now, calendar: window.calendar) else { return nil }
        // In the last few minutes of a shift, plan through the next one.
        let end = shift.end.timeIntervalSince(window.now) < 15 * 60
            ? schedule.currentOrNextShift(after: shift.end, calendar: window.calendar)?.end ?? shift.end : shift.end
        guard end < renewal else { return nil }
        let work = schedule.workSeconds(from: window.now, to: end, calendar: window.calendar)
        let total = schedule.workSeconds(from: window.now, to: renewal, calendar: window.calendar)
        guard work > 0, total - work >= 3600 else { return nil }
        let target = min(99, SafeNumber.int(used + (100 - used) * work / total, .down))
        let name = usage.provider.displayName
        let guide = target > SafeNumber.int(used)
            ? "For an even pace, aim for at most \(target)% used by \(window.when(end))."
            : "Keep your next block short. There’s little room before \(window.when(end))."
        return WorkRecommendation(kind: .pace, headline: "Pace your \(name) use",
            detail: "\(SafeNumber.int(used))% used. \(guide) \(name) renews \(window.when(renewal)).",
            provider: usage.provider, practicalDeadline: schedule.practicalDeadline(before: renewal, calendar: window.calendar),
            exactDeadline: renewal, exactRenewal: renewal)
    }

    private static func resetRecommendation(for usage: ProviderUsage, runsOutAt: Date?,
                                            window: PlanningWindow) -> WorkRecommendation? {
        guard usage.weekly.utilization >= nearResetLimit else { return nil }
        let advice = ResetPlanner.advice(for: usage, runsOutAt: runsOutAt, now: window.now,
                                         schedule: window.schedule, calendar: window.calendar)
        let reset: FreeReset
        let exact: Date
        switch advice {
        case .redeemNow(let grant, let deadline), .spendThenRedeem(let grant, let deadline, _),
             .redeemWhenOut(let grant, _, let deadline):
            (reset, exact) = (grant, deadline)
        default:
            return nil
        }
        guard let expiry = reset.expiresAt, expiry > window.now else { return nil }
        let deadline: Deadline
        if let ordinary = window.deadline(before: exact) {
            deadline = ordinary
        } else if exact == expiry, expiry.timeIntervalSince(window.now) <= unscheduledHorizon,
                  let shift = window.schedule?.currentOrNextShift(after: window.now, calendar: window.calendar),
                  expiry <= shift.start {
            // Someone opening the app after work can still act before bed.
            // Do not schedule an additional alert outside their working hours.
            deadline = Deadline(exact: expiry, practical: nil)
        } else {
            return nil
        }
        let projectedRunOut = usage.currentRunOut(runsOutAt, now: window.now)
        let mayHitLimitSooner = projectedRunOut.map { $0 < deadline.effective } ?? false

        let name = usage.provider.displayName
        let used = SafeNumber.int(usage.weekly.utilization)
        let headline: String
        var detail = "A weekly reset would restore about \(used)% of your allowance. "
        if deadline.effective < exact {
            headline = "Review \(name)’s reset before work ends"
            detail += "Work ends \(ResetWatch.deadline(deadline.effective, now: window.now, calendar: window.calendar)). "
        } else if exact < expiry {
            headline = "Review \(name)’s reset before renewal"
        } else {
            headline = "\(name)’s free reset expires soon"
        }
        if exact < expiry { detail += "Your week renews \(window.when(exact)). " }
        detail += "The reset expires \(ResetWatch.deadline(expiry, now: window.now, calendar: window.calendar))."
        if mayHitLimitSooner { detail += " If you hit the limit sooner, use the reset then." }
        return WorkRecommendation(kind: mayHitLimitSooner ? .planReset : .useReset,
                                  headline: headline, detail: detail, provider: usage.provider,
                                  practicalDeadline: deadline.practical, exactDeadline: exact,
                                  exactRenewal: SafeFile.plausibleReset(usage.weekly.resetsAt, now: window.now))
    }

    private struct Opportunity {
        let usage: ProviderUsage
        let deadline: Deadline
        let soon: Bool

        static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            // Prefer room about to renew, but don't send work to a nearly
            // full account just because its renewal is a few minutes earlier.
            if lhs.soon != rhs.soon { return lhs.soon }
            let a = lhs.usage.weekly.utilization, b = rhs.usage.weekly.utilization
            if lhs.soon {
                if (a < 60) != (b < 60) { return a < b }
                if lhs.deadline.effective != rhs.deadline.effective { return lhs.deadline.effective < rhs.deadline.effective }
            }
            return (a, lhs.deadline.exact, lhs.usage.provider.rawValue) < (b, rhs.deadline.exact, rhs.usage.provider.rawValue)
        }

        func recommendation(sparing other: ProviderUsage, out: Date?, window: PlanningWindow) -> WorkRecommendation {
            let name = usage.provider.displayName
            let used = SafeNumber.int(usage.weekly.utilization)
            let otherUsed = SafeNumber.int(other.weekly.utilization)
            let peer = other.provider.displayName
            var detail: String
            if other.weekly.utilization >= 100 {
                detail = "\(peer) is at its limit. \(name) is \(used)% used. "
            } else if let out {
                detail = "At this pace \(peer) could run out \(window.when(out)). \(name) is \(used)% used. "
            } else {
                detail = "\(name) is \(used)% used and \(peer) is \(otherUsed)% used. "
            }
            if deadline.effective < deadline.exact {
                detail += "Work ends \(window.when(deadline.effective)). "
            }
            if !soon, let returns = other.weekly.resetsAt, other.weekly.utilization >= 100 {
                detail += "\(peer) renews \(ResetWatch.deadline(returns, now: window.now, calendar: window.calendar))."
            } else {
                detail += "\(name) renews \(ResetWatch.deadline(deadline.exact, now: window.now, calendar: window.calendar))."
            }
            let title = other.weekly.utilization >= 100 ? "Continue in \(name)" : "Try \(name) for your next task"
            return WorkRecommendation(kind: .shiftWork, headline: title,
                                      detail: detail, provider: usage.provider, practicalDeadline: deadline.practical,
                                      exactDeadline: deadline.exact, exactRenewal: deadline.exact, protectedProvider: other.provider)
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
                guard let shift = schedule.currentOrNextShift(after: now, calendar: calendar) else { return nil }
                horizon = shift.end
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
