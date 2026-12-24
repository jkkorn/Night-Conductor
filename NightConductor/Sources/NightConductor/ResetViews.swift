import SwiftUI

/// The next seven days, one column per day (today first, highlighted).
/// Each weekly renewal sits in its own day's column as that account's icon
/// and the time, so there's nothing to interpret: "ChatGPT, Sunday, 11:43".
struct WeekTimeline: View {
    let rows: [PlannerRow]
    var now = Date()
    private var calendar: Calendar { .current }

    private var days: [Date] {
        let start = calendar.startOfDay(for: now)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// What happens on a day: weekly renewals, and the last moment to use
    /// a free reset (a gift), soonest first.
    private func events(on day: Date) -> [(id: String, provider: ProviderID, date: Date, isDeadline: Bool)] {
        var out: [(id: String, provider: ProviderID, date: Date, isDeadline: Bool)] = []
        // (tuple fields are mutable through the array index below)
        for r in rows {
            if let d = r.usage.weekly.resetsAt, d > now, calendar.isDate(d, inSameDayAs: day) {
                out.append(("renew-\(r.usage.provider.rawValue)", r.usage.provider, d, false))
            }
            if let d = ResetPlanner.deadline(of: r.advice), d > now, calendar.isDate(d, inSameDayAs: day) {
                // Same moment as this account's renewal: one icon, badged,
                // not the same app twice at the same time.
                if let i = out.firstIndex(where: { $0.provider == r.usage.provider && abs($0.date.timeIntervalSince(d)) < 120 }) {
                    out[i].isDeadline = true
                } else {
                    out.append(("gift-\(r.usage.provider.rawValue)", r.usage.provider, d, true))
                }
            }
        }
        return out.sorted { $0.date < $1.date }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                let isToday = index == 0
                VStack(spacing: 4) {
                    Text(isToday ? "TODAY" : day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                        .font(.caption2).bold()
                        .foregroundStyle(isToday ? .primary : .secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    ForEach(events(on: day), id: \.id) { event in
                        VStack(spacing: 1) {
                            ZStack(alignment: .bottomTrailing) {
                                ProviderIcon(provider: event.provider, size: 16)
                                if event.isDeadline {
                                    Image(systemName: "gift.fill").font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.orange)
                                        .padding(1.5).background(.black, in: .circle)
                                        .offset(x: 5, y: 4)
                                }
                            }
                            Text(event.date.formatted(.dateTime.hour().minute()))
                                .font(.caption2).monospacedDigit()
                                .foregroundStyle(event.isDeadline ? Color.orange : .primary)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .top)
                .padding(.vertical, 6)
                .background(isToday ? Color.white.opacity(0.08) : .clear, in: .rect(cornerRadius: 6))
            }
        }
        .padding(4)
        .background(.white.opacity(0.04), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel({
            let visible = days.flatMap { events(on: $0) }
            guard !visible.isEmpty else { return "No upcoming renewals or free reset deadlines this week" }
            return visible.map { event in
                let when = event.date.formatted(.dateTime.weekday(.wide).hour().minute())
                return event.isDeadline
                    ? "Last moment to use \(event.provider.displayName)'s free reset: \(when)"
                    : "\(event.provider.displayName) renews \(when)"
            }.joined(separator: ". ")
        }())
    }
}

/// "Free resets": what to do about each account's free resets, said once.
struct FreeResetsCard: View {
    let rows: [PlannerRow]
    var now = Date()

    private var shown: [PlannerRow] {
        rows.filter(FreeResetLine.shown)
    }

    var body: some View {
        if !shown.isEmpty { card }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Design.m) {
            Text("Free resets").font(.headline)
            VStack(alignment: .leading, spacing: Design.m) {
                ForEach(shown) { row in FreeResetRow(row: row, now: now) }
            }
            .glassCard(tint: shown.contains(where: \.urgent) ? .orange : nil)
        }
    }
}

struct FreeResetRow: View {
    @EnvironmentObject private var state: AppState
    let row: PlannerRow
    var now = Date()

    var body: some View {
        let inventory = ResetInventorySummary(resets: row.usage.freeResets, now: now)
        VStack(alignment: .leading, spacing: Design.xs) {
            HStack(spacing: Design.s) {
                ProviderIcon(provider: row.usage.provider, size: 16)
                Text(row.usage.provider.displayName).font(.callout).bold()
                if inventory.count > 0 {
                    Label(inventory.label, systemImage: "gift.fill")
                        .font(.caption).foregroundStyle(.green)
                        .accessibilityLabel(inventory.accessibilityLabel)
                }
            }
            if let note = inventory.scopeNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(FreeResetLine.text(row, now: now, isScreenshot: state.isScreenshot))
                .font(.caption)
                // A tip reads as a tip; only "act within two days" is warm.
                .foregroundStyle(row.urgent ? Color.orange : row.wantsAction ? Color.primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            if row.usage.provider == .claude { ClaudeResetActions(bonus: row.usage.holidayBonus) }
        }
        .accessibilityElement(children: .contain)
    }
}

struct ClaudeResetActions: View {
    @EnvironmentObject private var state: AppState
    let bonus: ClaudeUsagePage.HolidayBonus?

    var body: some View {
        if let bonus, state.isScreenshot || ClaudeUsagePage.isEnabled,
           let offer = FreeResetLine.holiday(bonus) {
            Label(offer, systemImage: "sparkles")
                .font(.caption.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: Design.m) {
            if !state.isScreenshot, ClaudeUsagePage.isEnabled, !ClaudeUsagePage.isTrusted {
                Button("Allow Accessibility…") {
                    ClaudeUsagePage.requestAccess()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
                .help("Allow Night Conductor to check the visible Usage page in the Claude app.")
            }
            Link("Check in Claude ↗", destination: UsageSummary.claudeUsagePage)
                .help("Opens Claude’s usage page in your browser. You choose whether to use a reset.")
        }
        .font(.caption)
    }
}

extension PaceStatus {
    /// A few words for tight layouts (the ledger, the agenda).
    var shortNote: String? {
        switch self {
        case .atLimit: return "At the limit"
        case .runsOut(let d): return "Runs out \(d.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
        case .burningHot: return "Burning fast right now"
        case .ahead: return "Ahead of pace"
        case .stale: return "Old reading"
        case .resetSinceReading: return "Reset since last reading"
        case .unknown: return "Pace unknown"
        case .close, .onPace: return nil
        }
    }
}

extension ResetWatch {
    /// "14h", "2d 3h", "40m": the countdown without "in".
    static func short(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "?" }
        let full = countdown(to: date, now: now)
        guard full != "now" else { return "now" }
        return String(full.dropFirst(3))
    }
}
