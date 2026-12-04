import Foundation

/// One free reset an account has been granted and not yet used.
struct FreeReset: Equatable, Sendable, Identifiable {
    let id: String
    let title: String          // "Full reset", "Fable reset"
    let expiresAt: Date?
}

/// What to do about an account's free resets, from first principles: a free
/// reset is worth exactly how much of the week you've used when you redeem it.
/// So a reset that would lapse unused should be redeemed as late as possible,
/// after spending what's left, and one that outlives the week is kept.
enum ResetAdvice: Equatable {
    case none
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
    /// At the limit with real time left before the week renews.
    case atLimit(wait: TimeInterval, count: Int)

    /// Worth a look (and a colored line), as opposed to "nothing to do".
    var isActionable: Bool {
        switch self {
        case .none, .keep: return false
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
    var id: String { "\(provider.rawValue)-\(kind)-\(Int(date.timeIntervalSince1970))" }
}

enum ResetPlanner {
    /// A reset that expires this soon after the natural reset would lapse
    /// before the new week is half used, so it belongs to THIS week.
    static let carryWindow: TimeInterval = 3.5 * 86_400
    /// "Near the limit": redeeming now captures almost the whole week.
    static let nearLimit = 90.0
    /// At the limit, a wait shorter than this isn't worth a reset.
    static let worthIt: TimeInterval = 12 * 3600

    static func advice(for usage: ProviderUsage, runsOutAt: Date?, now: Date) -> ResetAdvice {
        let resets = usage.freeResets
        guard !resets.isEmpty else { return .none }
        let used = usage.weekly.utilization
        let renews = usage.weekly.resetsAt

        let atRisk: [(FreeReset, Date)] = resets.compactMap { r in
            guard let expires = r.expiresAt, expires > now else { return nil }
            guard let renews else { return (r, expires) } // no renewal known: the expiry is the deadline
            if expires <= renews { return (r, expires) }
            if expires.timeIntervalSince(renews) <= carryWindow { return (r, renews) }
            return nil
        }
        if let (reset, deadline) = atRisk.min(by: { $0.1 < $1.1 }) {
            if used >= nearLimit { return .redeemNow(reset: reset, deadline: deadline) }
            if let out = runsOutAt, out > now, out < deadline {
                return .redeemWhenOut(reset: reset, runsOutAt: out, deadline: deadline)
            }
            return .spendThenRedeem(reset: reset, deadline: deadline, roomLeft: max(0, 100 - used))
        }
        if used >= 100, let renews, renews.timeIntervalSince(now) > worthIt {
            return .atLimit(wait: renews.timeIntervalSince(now), count: resets.count)
        }
        if let runsOutAt, used < 100 {
            return .coverShortfall(runsOutAt: runsOutAt, count: resets.count)
        }
        let next = resets.compactMap(\.expiresAt).filter { $0 > now }.min()
        return .keep(count: resets.count, nextExpiry: next)
    }

    /// How long before a redeem-by deadline the reminder goes out.
    static let lapseLead: TimeInterval = 24 * 3600

    /// The dedupe key of a "use it before it lapses" reminder that is due
    /// now, or nil. Due once per reset, inside the last day.
    static func lapseAlertKey(_ advice: ResetAdvice, provider: ProviderID, sent: Set<String>, now: Date) -> String? {
        let reset: FreeReset, deadline: Date
        switch advice {
        case .spendThenRedeem(let r, let d, _), .redeemNow(let r, let d), .redeemWhenOut(let r, _, let d):
            (reset, deadline) = (r, d)
        default: return nil
        }
        let left = deadline.timeIntervalSince(now)
        guard left > 0, left <= lapseLead else { return nil }
        let key = "\(provider.rawValue)-\(reset.id)"
        return sent.contains(key) ? nil : key
    }

    /// One plain sentence per advice. No em dashes, ever.
    static func sentence(_ advice: ResetAdvice, provider: ProviderID, now: Date) -> String {
        func when(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
        func plural(_ n: Int) -> String { n == 1 ? "1 free reset" : "\(n) free resets" }
        switch advice {
        case .none:
            return "No free resets right now."
        case .keep(let count, let next):
            let tail = next.map { ", the next expires \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? ""
            return "\(plural(count))\(tail). Nothing to do this week."
        case .spendThenRedeem(_, let deadline, let room):
            let days = max(deadline.timeIntervalSince(now) / 86_400, 0.5)
            let perDay = Int((room / days).rounded())
            return "A free reset lapses before you'd use it. Spend the \(Int(room.rounded()))% you have left "
                + "(about \(perDay)% a day), then use the reset before \(when(deadline))."
        case .redeemWhenOut(_, let out, let deadline):
            return "You'll run out \(when(out)). Use a free reset then: one lapses \(when(deadline)) "
                + "and would go to waste."
        case .redeemNow(_, let deadline):
            return "You're near the limit and a free reset lapses \(when(deadline)). Use it now."
        case .coverShortfall(let out, let count):
            return "You'll run out \(when(out)). Use 1 of your \(plural(count)) then instead of waiting."
        case .atLimit(let wait, let count):
            let to = ResetWatch.countdown(to: now.addingTimeInterval(wait), now: now).replacingOccurrences(of: "in ", with: "")
            return "At the limit with \(to) to wait. \(plural(count).capitalizedFirst) would get you going now."
        }
    }

    /// The week ahead, soonest first: renewals, run-outs, redeem-by deadlines
    /// and expiries of resets you're keeping.
    static func agenda(rows: [(usage: ProviderUsage, runsOutAt: Date?)], now: Date) -> [PlannerEvent] {
        var events: [PlannerEvent] = []
        for (usage, runsOutAt) in rows {
            let p = usage.provider
            let name = p.displayName
            if let renews = usage.weekly.resetsAt, renews > now {
                events.append(PlannerEvent(date: renews, provider: p, kind: .weekResets, text: "\(name) week resets"))
            }
            if let out = runsOutAt, out > now {
                events.append(PlannerEvent(date: out, provider: p, kind: .runsOut, text: "\(name) runs out"))
            }
            let advice = advice(for: usage, runsOutAt: runsOutAt, now: now)
            var deadlineID: String?
            switch advice {
            case .spendThenRedeem(let r, let deadline, _), .redeemNow(let r, let deadline),
             .redeemWhenOut(let r, _, let deadline):
                deadlineID = r.id
                events.append(PlannerEvent(date: deadline, provider: p, kind: .redeemBy,
                                           text: "Use \(name)'s free reset by now"))
            default: break
            }
            for r in usage.freeResets where r.id != deadlineID {
                guard let e = r.expiresAt, e > now else { continue }
                events.append(PlannerEvent(date: e, provider: p, kind: .resetExpires,
                                           text: "\(name) free reset expires"))
            }
        }
        return events.sorted { $0.date < $1.date }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
