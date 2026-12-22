import Foundation

/// One free reset an account has been granted and not yet used.
struct FreeReset: Equatable, Sendable, Identifiable {
    let id: String
    let title: String          // "Full reset", "Fable reset"
    let expiresAt: Date?
}

extension ProviderUsage {
    /// Spending decisions need a measured percentage from the current window.
    /// A missing renewal is allowed when the source still reports current usage.
    func canUseForPlanning(now: Date) -> Bool {
        !isResetSinceReading && !isOld(now: now) && (0...100).contains(weekly.utilization)
            && (weekly.resetsAt.map { $0.timeIntervalSince1970.isFinite && $0 > now } ?? true)
    }

    func canAdvise(now: Date) -> Bool {
        canUseForPlanning(now: now) && (0...WorkPlanner.decisionAge).contains(now.timeIntervalSince(readAt))
    }

    /// A cached forecast stops being actionable when either its prediction
    /// or the allowance window has passed.
    func currentRunOut(_ prediction: Date?, now: Date) -> Date? {
        guard canUseForPlanning(now: now), let prediction, let renewal = weekly.resetsAt,
              prediction > now, prediction < renewal else { return nil }
        return prediction
    }
}

/// A free reset only helps if there's time to use the restored allowance.
/// A planning deadline can precede the actual expiry of a grant.
enum ResetAdvice: Equatable {
    case none
    /// A grant was reported, but the current week's usage is unavailable.
    case readingUnavailable
    /// Nothing at risk this week.
    case keep(count: Int, nextExpiry: Date?)
    /// Lapses (or becomes worthless) before you'd use it: spend `roomLeft`
    /// percent first, then redeem before `deadline`.
    case spendThenRedeem(reset: FreeReset, deadline: Date, roomLeft: Double)
    /// At risk, and you'll hit the limit before the deadline anyway: use it then.
    case redeemWhenOut(reset: FreeReset, runsOutAt: Date, deadline: Date)
    /// At risk and you're already near the limit: redeem it now.
    case redeemNow(reset: FreeReset, deadline: Date)
    /// You'll run out before the week renews: use one then, don't wait.
    case coverShortfall(runsOutAt: Date, count: Int)
    /// At the limit with real time left before the week renews (nil: the
    /// renewal time isn't known).
    case atLimit(wait: TimeInterval?, count: Int)

    /// Worth a look (and a colored line), as opposed to "nothing to do".
    var isActionable: Bool {
        switch self {
        case .none, .readingUnavailable, .keep: return false
        default: return true
        }
    }
}

/// One moment in the week ahead, for the agenda and the timeline.
struct PlannerEvent: Equatable, Identifiable {
    enum Kind: Equatable { case weekResets, runsOut, redeemBy, resetExpires }
    let date: Date
    let provider: ProviderID
    let kind: Kind
    let text: String
    /// Which reset an expiry or deadline is about, so two resets expiring at
    /// the same second stay distinct.
    var resetID: String? = nil
    var id: String { "\(provider.rawValue)-\(kind)-\(SafeNumber.int(date.timeIntervalSince1970, .towardZero))-\(resetID ?? "")" }
}

enum ResetPlanner {
    /// Save a grant that still has a useful block of work after renewal.
    /// Without a schedule, a full day covers every time of day once.
    private static let usefulWork: TimeInterval = 3600
    private static let unscheduledCarry: TimeInterval = 24 * 3600
    /// "Near the limit": redeeming now captures almost the whole week.
    static let nearLimit = 90.0
    /// At the limit, a wait shorter than this isn't worth a reset.
    static let worthIt: TimeInterval = 12 * 3600

    /// Without a known renewal (an old cached reading), only a reset this
    /// close to expiring counts as at risk.
    static let unknownRenewalWindow: TimeInterval = 7 * 86_400

    static func advice(for usage: ProviderUsage, runsOutAt: Date?, now: Date,
                       schedule: WorkSchedule? = nil, calendar: Calendar = .current) -> ResetAdvice {
        // A reset that already expired is not one you have.
        let resets = usage.freeResets.filter { $0.expiresAt.map { $0.timeIntervalSince1970.isFinite && $0 > now } ?? true }
        guard !resets.isEmpty else { return .none }
        guard usage.canUseForPlanning(now: now) else { return .readingUnavailable }
        let runsOutAt = usage.currentRunOut(runsOutAt, now: now)
        let used = usage.weekly.utilization
        let renews = usage.weekly.resetsAt.flatMap { $0 > now ? $0 : nil }
        let schedule = schedule.flatMap { $0.isValid ? $0 : nil }

        func usefulTime(from start: Date, to end: Date, withoutSchedule fallback: TimeInterval) -> Bool {
            guard let schedule else { return end.timeIntervalSince(start) >= fallback }
            // A recurring schedule repeats weekly. Avoid walking months of dates for long-lived grants.
            if end.timeIntervalSince(start) > 14 * 86_400 { return true }
            return schedule.workSeconds(from: start, to: end, calendar: calendar) >= usefulWork
        }

        // Only a reset that gives back the whole week is worth timing against
        // the week; a model-only reset (Fable) is listed, not planned around.
        let whole = resets.filter(\.isWholeWeek)
        if !whole.isEmpty, !usage.canAdvise(now: now) {
            return .readingUnavailable
        }
        // Later grants can only have more work time after renewal. Check
        // the first expiry once, even for a large inventory with tied dates.
        func planningDeadline(_ reset: FreeReset) -> Date? {
            guard let expires = reset.expiresAt else { return nil }
            guard let renews else {
                return expires.timeIntervalSince(now) <= unknownRenewalWindow ? expires : nil
            }
            if expires <= renews { return expires }
            guard !usefulTime(from: renews, to: expires, withoutSchedule: unscheduledCarry),
                  usefulTime(from: now, to: renews, withoutSchedule: usefulWork) else { return nil }
            return renews
        }
        if let reset = whole.min(by: {
            ($0.expiresAt ?? .distantFuture, $0.id) < ($1.expiresAt ?? .distantFuture, $1.id)
        }), let deadline = planningDeadline(reset) {
            if used >= nearLimit { return .redeemNow(reset: reset, deadline: deadline) }
            if let out = runsOutAt, out < deadline {
                return .redeemWhenOut(reset: reset, runsOutAt: out, deadline: deadline)
            }
            return .spendThenRedeem(reset: reset, deadline: deadline, roomLeft: max(0, 100 - used))
        }
        if used >= 100, !whole.isEmpty {
            if let renews {
                if usefulTime(from: now, to: renews, withoutSchedule: worthIt) {
                    return .atLimit(wait: renews.timeIntervalSince(now), count: whole.count)
                }
            } else {
                return .atLimit(wait: nil, count: whole.count)
            }
        }
        if let runsOutAt, let renews, used < 100, !whole.isEmpty,
           usefulTime(from: runsOutAt, to: renews, withoutSchedule: worthIt) {
            return .coverShortfall(runsOutAt: runsOutAt, count: whole.count)
        }
        let next = resets.compactMap(\.expiresAt).min()
        return .keep(count: resets.count, nextExpiry: next)
    }

    /// How long before a redeem-by deadline the reminder goes out.
    static let lapseLead: TimeInterval = 24 * 3600

    /// With working hours, notify during the final shift before the planning
    /// deadline. A weekend expiry can therefore prompt on Friday morning.
    static func lapseAlertKey(_ advice: ResetAdvice, provider: ProviderID, sent: Set<String>, now: Date,
                              schedule: WorkSchedule? = nil, calendar: Calendar = .current) -> String? {
        let reset: FreeReset, deadline: Date
        switch advice {
        case .spendThenRedeem(let r, let d, _), .redeemNow(let r, let d), .redeemWhenOut(let r, _, let d):
            (reset, deadline) = (r, d)
        default: return nil
        }
        guard deadline > now else { return nil }
        let key = "\(provider.rawValue)-\(reset.id)"
        guard !sent.contains(key) else { return nil }
        if let schedule, schedule.isValid {
            guard let shift = schedule.currentOrNextShift(after: now, calendar: calendar), shift.start <= now,
                  let end = schedule.practicalDeadline(before: deadline, calendar: calendar),
                  end > now, end <= shift.end else { return nil }
        } else if deadline.timeIntervalSince(now) > lapseLead { return nil }
        return key
    }

    static func lapseReminder(for usage: ProviderUsage, runsOutAt: Date?, schedule: WorkSchedule?,
                              sent: Set<String>, now: Date, calendar: Calendar) -> (key: String, body: String)? {
        let advice = advice(for: usage, runsOutAt: runsOutAt, now: now, schedule: schedule, calendar: calendar)
        guard let key = lapseAlertKey(advice, provider: usage.provider, sent: sent, now: now,
                                      schedule: schedule, calendar: calendar),
              let expiry = deadline(of: advice) else { return nil }
        let renewal = usage.weekly.resetsAt.flatMap { $0 < expiry ? $0 : nil }
        let cutoff = renewal ?? expiry
        var body = ""
        if let end = schedule?.practicalDeadline(before: cutoff, calendar: calendar), end < cutoff {
            body += "Work ends \(ResetWatch.deadline(end, now: now, calendar: calendar)). "
        }
        if let renewal { body += "Your week renews \(ResetWatch.deadline(renewal, now: now, calendar: calendar)). " }
        body += "Free reset expires \(ResetWatch.deadline(expiry, now: now, calendar: calendar)). "
        body += "\(SafeNumber.int(usage.weekly.utilization))% used. "
        body += usage.weekly.utilization >= 100 ? "Use it if you need to keep working." : "Use it only if you need more."
        return (key, body)
    }

    /// Calendars must show the provider's expiry, even if it makes sense
    /// to review the grant before the week renews.
    static func deadline(of advice: ResetAdvice) -> Date? {
        switch advice {
        case .spendThenRedeem(let r, let d, _), .redeemNow(let r, let d), .redeemWhenOut(let r, _, let d):
            return r.expiresAt ?? d
        default: return nil
        }
    }

    /// A free reset that will go unused unless you act within two days:
    /// worth a warm color, not just a tip.
    static func needsAttentionSoon(_ advice: ResetAdvice, now: Date) -> Bool {
        switch advice {
        case .spendThenRedeem(_, let d, _), .redeemNow(_, let d), .redeemWhenOut(_, _, let d):
            return d > now && d.timeIntervalSince(now) <= 2 * 86_400
        default: return false
        }
    }

    /// Your average daily use so far this week, once there's a day of it.
    static func dailyPace(_ usage: ProviderUsage, now: Date) -> Double? {
        guard usage.canUseForPlanning(now: now), let start = usage.windowStart else { return nil }
        let days = usage.readAt.timeIntervalSince(start) / 86_400
        guard days >= 1 else { return nil }
        return usage.weekly.utilization / days
    }

    /// Spending the room left before the deadline would take well above
    /// your real pace: the reset will most likely lapse. Not a call to act.
    static func likelyUnused(_ advice: ResetAdvice, usage: ProviderUsage, now: Date) -> Bool {
        guard case .spendThenRedeem(_, let deadline, let room) = advice,
              let pace = dailyPace(usage, now: now) else { return false }
        let days = max(deadline.timeIntervalSince(now) / 86_400, 0.5)
        return room / days > max(2 * pace, pace + 10)
    }

    /// The same sentence, checked against your real pace: spending advice
    /// you'd need to triple your pace to follow is said as what it is.
    static func sentence(_ advice: ResetAdvice, provider: ProviderID, now: Date, usage: ProviderUsage?) -> String {
        if case .readingUnavailable = advice, let usage,
           let expiry = usage.freeResets.compactMap(\.expiresAt).filter({ $0 > now && $0.timeIntervalSince1970.isFinite }).min() {
            return "Last reported expiry \(expiry.formatted(.dateTime.month(.abbreviated).day().hour().minute())). Refresh \(provider.displayName) before deciding."
        }
        if case .spendThenRedeem(let r, let deadline, let room) = advice, let usage,
           let pace = dailyPace(usage, now: now) {
            if likelyUnused(advice, usage: usage, now: now) {
                func when(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
                return "Free reset \(expiryFact(r, deadline: deadline, when: when)). \(UsageWording.used(100 - room)). "
                    + "At about \(SafeNumber.int(pace))% a day, the reset will likely go unused."
            }
        }
        return sentence(advice, provider: provider, now: now)
    }

    static func sentence(_ advice: ResetAdvice, provider: ProviderID, now: Date) -> String {
        func when(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
        func plural(_ n: Int) -> String { n == 1 ? "1 free reset" : "\(n) free resets" }
        switch advice {
        case .none:
            return "No free resets right now."
        case .readingUnavailable:
            return "Refresh your \(provider.displayName) usage to see when to use a free reset."
        case .keep(let count, let next):
            let tail = next.map { ", the next expires \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? ""
            return "\(plural(count))\(tail). Nothing to do this week."
        case .spendThenRedeem(let r, let deadline, let room):
            return "Free reset \(expiryFact(r, deadline: deadline, when: when)). "
                + "\(UsageWording.used(100 - room)). Use your current allowance first. "
                + "If you need more, review the reset before \(when(deadline)) (\(ResetWatch.countdown(to: deadline, now: now)))."
        case .redeemWhenOut(let r, let out, let deadline):
            return "At this pace you’ll hit the limit \(when(out)). Use the reset then if needed. It \(expiryFact(r, deadline: deadline, when: when))."
        case .redeemNow(let r, let deadline):
            return "Free reset \(expiryFact(r, deadline: deadline, when: when)). Use it if you need more this week."
        case .coverShortfall(let out, let count):
            return count == 1
                ? "You'll run out \(when(out)). Use your free reset then instead of waiting."
                : "You'll run out \(when(out)). Use 1 of your \(count) free resets then instead of waiting."
        case .atLimit(let wait, let count):
            let resets = count == 1 ? "A free reset" : "One of your \(count) free resets"
            guard let wait else { return "At the limit. \(resets) would get you going now." }
            let to = ResetWatch.countdown(to: now.addingTimeInterval(wait), now: now).replacingOccurrences(of: "in ", with: "")
            return "At the limit with \(to) to wait. \(resets) would get you going now."
        }
    }

    /// The grant and the week can end on different days.
    private static func expiryFact(_ r: FreeReset, deadline: Date, when: (Date) -> String) -> String {
        guard let expires = r.expiresAt else { return "is about to go unused" }
        if expires > deadline {
            return "expires \(when(expires)). Your week renews first on \(when(deadline))"
        }
        return "expires \(when(expires))"
    }

    /// The week ahead, soonest first: renewals, run-outs, redeem-by deadlines
    /// and expiries of resets you're keeping.
    static func agenda(rows: [(usage: ProviderUsage, runsOutAt: Date?)], now: Date,
                       schedule: WorkSchedule? = nil, calendar: Calendar = .current) -> [PlannerEvent] {
        var events: [PlannerEvent] = []
        for (usage, runsOutAt) in rows {
            let p = usage.provider
            let name = p.displayName
            if let renews = usage.weekly.resetsAt, renews > now {
                events.append(PlannerEvent(date: renews, provider: p, kind: .weekResets, text: "\(name) week renews"))
            }
            if usage.canAdvise(now: now), let out = usage.currentRunOut(runsOutAt, now: now) {
                events.append(PlannerEvent(date: out, provider: p, kind: .runsOut, text: "\(name) runs out"))
            }
            let advice = advice(for: usage, runsOutAt: runsOutAt, now: now, schedule: schedule, calendar: calendar)
            var deadlineID: String?
            switch advice {
            case .spendThenRedeem(let r, let deadline, _), .redeemNow(let r, let deadline),
             .redeemWhenOut(let r, _, let deadline):
                guard r.expiresAt == deadline else { break }
                deadlineID = r.id
                events.append(PlannerEvent(date: deadline, provider: p, kind: .redeemBy,
                                           text: "Last moment to use \(name)'s free reset", resetID: r.id))
            default: break
            }
            for r in usage.freeResets where r.id != deadlineID {
                guard let e = r.expiresAt, e > now else { continue }
                events.append(PlannerEvent(date: e, provider: p, kind: .resetExpires,
                                           text: "\(name) \(ResetInventorySummary.expiryLabel(for: r))", resetID: r.id))
            }
        }
        return events.sorted { $0.date < $1.date }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
