import Foundation

/// The cross-provider read: one headline for the top of "Your usage" (so
/// three cards don't each repeat "On track"), which account the menu bar
/// should show, and small presentation rules. Pure, so it's all testable.
enum UsageSummary {
    typealias Row = (usage: ProviderUsage, assessment: BurnAssessment)

    /// Readings older than this are shown as out of date, not forecast from.
    static let staleAfter: TimeInterval = 24 * 3600

    /// "All three on track." / "ChatGPT will run out before it resets.
    /// Claude and Grok are on track." Problems first, then the rest.
    static func headline(_ rows: [Row], now: Date = Date()) -> String {
        var problems: [String] = []
        var onTrack: [String] = []
        var learning: [String] = []
        for row in rows {
            let name = row.usage.provider.displayName
            switch PaceStatus.of(row.usage, row.assessment, now: now) {
            case .onPace: onTrack.append(name)
            case .unknown: learning.append(name)
            case .atLimit: problems.append("\(name) is at its weekly limit.")
            case .close: problems.append("\(name) is cutting it close.")
            case .ahead: problems.append("\(name) is ahead of pace.")
            case .runsOut: problems.append("\(name) will run out before it resets.")
            case .burningHot: problems.append("\(name) is burning fast.")
            case .stale: problems.append("\(name)\u{2019}s reading is out of date.")
            case .resetSinceReading: problems.append("\(name)\u{2019}s week renewed; open \(name) to update it.")
            }
        }
        if problems.isEmpty && learning.isEmpty { return allOnTrack(count: onTrack.count) }
        if !onTrack.isEmpty {
            let verb = onTrack.count == 1 ? "is" : "are"
            problems.append("\(list(onTrack)) \(verb) on track.")
        }
        if !learning.isEmpty {
            let possessive = learning.count == 1 ? "\(learning[0])’s" : "\(list(learning))’s"
            problems.append("\(possessive) pace isn’t known yet.")
        }
        return problems.joined(separator: " ")
    }

    /// The account the menu bar should show instead of Claude: only one that
    /// actually needs attention (ahead, running out, burning fast).
    static func mostUrgent(_ rows: [Row], now: Date = Date()) -> ProviderUsage? {
        rows.map { (row: $0, rank: urgency(PaceStatus.of($0.usage, $0.assessment, now: now))) }
            .filter { $0.rank >= 3 }
            .max { ($0.rank, $0.row.usage.weekly.utilization) < ($1.rank, $1.row.usage.weekly.utilization) }?
            .row.usage
    }

    static func urgency(_ status: PaceStatus) -> Int {
        switch status {
        case .atLimit: return 6
        case .burningHot: return 5
        case .runsOut: return 4
        case .ahead: return 3
        case .close: return 2
        case .onPace: return 1
        case .stale, .resetSinceReading, .unknown: return 0
        }
    }

    /// A sub-limit (Fable) only needs its own "Resets …" line when it resets
    /// at a different time than the week it sits under.
    static func showsOwnReset(_ subReset: Date?, weekly: Date?) -> Bool {
        guard let subReset else { return false }
        guard let weekly else { return true }
        return abs(subReset.timeIntervalSince(weekly)) > 2 * 3600
    }

    /// Claude's free limit resets can't be read or redeemed safely from here
    /// (they live behind the website session), so point at them at the moment
    /// they matter: nearly out, with real time left in the week.
    static func suggestsFreeReset(_ usage: ProviderUsage, now: Date = Date()) -> Bool {
        guard usage.provider == .claude, usage.weekly.utilization >= 80,
              let resets = usage.weekly.resetsAt else { return false }
        return resets.timeIntervalSince(now) > 12 * 3600
    }

    static let claudeUsagePage = URL(string: "https://claude.ai/settings/usage")!

    private static func allOnTrack(count: Int) -> String {
        switch count {
        case 0: return "Reading your usage…"
        case 1: return "On track."
        case 2: return "Both on track."
        case 3: return "All three on track."
        default: return "All \(count) on track."
        }
    }

    private static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}

/// What the menu bar may claim about one account: never a number that is no
/// longer true. A week that reset since the last reading shows "?"; a number
/// from an expired sign-in or a day-old reading is shown dimmed.
struct MenuBarReading: Equatable {
    let percent: Double?
    let text: String
    let isDimmed: Bool
    let help: String

    static func of(_ usage: ProviderUsage, signInExpired: Bool, now: Date = Date()) -> MenuBarReading {
        let usage = usage.normalized(now: now)
        let name = usage.provider.displayName
        let expired = signInExpired && usage.provider == .claude
        if usage.isResetSinceReading {
            let why = expired ? " Claude's sign-in expired: open Claude Code to refresh it." : ""
            return MenuBarReading(percent: nil, text: "?", isDimmed: true,
                                  help: "\(name)'s week reset since the last reading, so today's usage isn't known yet.\(why)")
        }
        let pct = usage.weekly.utilization
        let old = usage.isOld(now: now)
        var help = "\(name): \(UsageWording.used(pct)) this week"
        if expired { help += ". From the last reading: Claude's sign-in expired, open Claude Code to refresh it" }
        else if old { help += ". From \(usage.readAt.formatted(.dateTime.weekday(.wide).hour().minute()))" }
        return MenuBarReading(percent: pct, text: "\(SafeNumber.int(pct))%", isDimmed: expired || old, help: help)
    }
}
