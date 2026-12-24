import SwiftUI

/// Look D, "Agenda": a planner, not a dashboard. The week's moments in time
/// order (renewals, run-outs, free resets to use or that expire), in mono.
struct AgendaLook: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool

    static let ink = Color(red: 0.047, green: 0.051, blue: 0.047)
    static let paper = Color(red: 0.91, green: 0.90, blue: 0.87)
    static let dim = Color(red: 0.49, green: 0.48, blue: 0.45)
    static let lime = Color(red: 0.78, green: 0.95, blue: 0.35)
    static let amber = Color(red: 1.0, green: 0.69, blue: 0.36)

    private let mono = Font.system(.caption, design: .monospaced)

    var body: some View {
        let rows = state.plannerRows
        let events = Self.displayEvents(state.plannerEvents, usages: rows.map(\.usage)).prefix(9)
        VStack(alignment: .leading, spacing: Design.m) {
            Text("night conductor").font(mono).foregroundStyle(Self.lime)
            WorkPlanningPanel(style: .agenda)
            if !rows.isEmpty {
                Text("usage · percent used").font(mono).foregroundStyle(Self.dim)
            }
            HStack(spacing: Design.m) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        Text((row.status.warningTint != nil ? "! " : "")
                             + "\(row.usage.provider.displayName.lowercased()) "
                             + (row.usage.isResetSinceReading ? "?" : "\(SafeNumber.int(row.usage.weekly.utilization))%")
                             + (row.usage.isOld() && !row.usage.isResetSinceReading ? " (old)" : ""))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(row.status.warningTint != nil ? Self.amber : Self.paper.opacity(0.8))
                        Capsule().fill(Self.paper.opacity(0.15)).frame(width: 44, height: 3)
                            .overlay(alignment: .leading) {
                                Capsule().fill(row.status.warningTint != nil ? Self.amber : Self.paper)
                                    .frame(width: row.usage.isResetSinceReading ? 0 : 44 * min(row.usage.weekly.utilization, 100) / 100, height: 3)
                            }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.usage.isResetSinceReading
                        ? "\(row.usage.provider.displayName): no reading yet"
                        : "\(row.usage.provider.displayName): \(UsageWording.used(row.usage.weekly.utilization))"
                          + (row.status.shortNote.map { ". \($0)" } ?? ""))
                }
            }
            AllowanceScopeNote(providers: state.providers).foregroundStyle(Self.dim)
            if rows.contains(where: { $0.usage.isResetSinceReading }) {
                Text("? = no reading since renewal").font(mono).foregroundStyle(Self.dim)
            }
            ForEach(rows.filter(FreeResetLine.shown)) { row in
                let inventory = ResetInventorySummary(resets: row.usage.freeResets)
                VStack(alignment: .leading, spacing: 2) {
                    if inventory.count > 0 {
                        Text("\(row.usage.provider.displayName) · \(inventory.label)").font(mono)
                            .foregroundStyle(Self.paper)
                            .accessibilityLabel("\(row.usage.provider.displayName): \(inventory.accessibilityLabel)")
                        if let note = inventory.scopeNote {
                            Text(note).font(mono).foregroundStyle(Self.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text("\(row.usage.provider.displayName) · \(FreeResetLine.text(row, isScreenshot: state.isScreenshot))")
                            .font(mono).foregroundStyle(Self.paper.opacity(0.8))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if row.id == .claude {
                        ClaudeResetActions(bonus: row.usage.holidayBonus)
                    }
                }
            }
            if state.claudeReadingIsStale {
                HStack(alignment: .firstTextBaseline, spacing: Design.m) {
                    Text("!").font(mono).foregroundStyle(Self.amber)
                    Text(SignInNotice.sentence.lowercased()).font(mono).foregroundStyle(Self.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(SignInNotice.sentence)
            }
            if !state.nothingToRead { nowLine }
            if state.nothingToRead {
                NothingToReadView().foregroundStyle(Self.paper)
            } else if events.isEmpty {
                Text(rows.isEmpty ? "reading your usage…" : "no upcoming events reported")
                    .font(mono).foregroundStyle(Self.dim)
            }
            ForEach(Array(events)) { event in
                HStack(alignment: .firstTextBaseline, spacing: Design.m) {
                    Text(stamp(event.date)).font(mono).foregroundStyle(color(event).opacity(0.8))
                        .frame(width: 84, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(line(event)).font(mono).foregroundStyle(color(event))
                        if let sub = subline(event, rows: rows) {
                            Text(sub).font(mono).foregroundStyle(Self.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Rectangle().fill(Self.paper.opacity(0.12)).frame(height: 1)
            PopoverFooter(showSettings: $showSettings)
        }
        .tint(Self.lime)
        .padding(Design.l)
        .frame(width: 340)
        .background(Self.ink)
    }

    /// Keep all grant IDs distinct for reminders. Only the display groups
    /// grants sharing an account, scope and exact expiry, before truncating.
    nonisolated static func displayEvents(_ events: [PlannerEvent], usages: [ProviderUsage]) -> [PlannerEvent] {
        struct Expiry: Hashable {
            let provider: ProviderID
            let date: Date
            let text: String
            init(_ e: PlannerEvent) {
                provider = e.provider
                date = e.date
                text = e.text
            }
        }
        let groups = Dictionary(grouping: events.filter { $0.kind == .resetExpires }, by: Expiry.init)
        var seen = Set<Expiry>()
        return events.compactMap { e in
            guard e.kind == .resetExpires else { return e }
            let key = Expiry(e)
            guard let group = groups[key], group.count > 1,
                  let grant = usages.first(where: { $0.provider == e.provider })?.freeResets.first(where: { $0.id == e.resetID })
            else { return e }
            guard seen.insert(key).inserted else { return nil }
            let description = ResetInventorySummary.expiryLabel(for: grant, count: group.count)
            return PlannerEvent(date: e.date, provider: e.provider, kind: e.kind,
                                text: "\(e.provider.displayName) · \(description)", resetID: e.resetID)
        }
    }

    private var nowLine: some View {
        HStack(spacing: Design.s) {
            Text("now · \(Date().formatted(.dateTime.weekday(.abbreviated).hour().minute()).lowercased())")
                .font(.system(.caption2, design: .monospaced))
            Rectangle().frame(height: 1).opacity(0.35)
        }
        .foregroundStyle(Self.lime)
    }

    private func stamp(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "TODAY " + date.formatted(date: .omitted, time: .shortened) }
        if date.timeIntervalSinceNow < 6.5 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated).hour().minute()).uppercased()
        }
        let day = date.formatted(.dateTime.month(.abbreviated).day().year()).uppercased()
        return day + "\n" + date.formatted(date: .omitted, time: .shortened)
    }

    private func line(_ e: PlannerEvent) -> String {
        let name = e.provider.displayName.lowercased()
        switch e.kind {
        case .weekResets: return "\(name) week renews (\(ResetWatch.short(to: e.date)))"
        case .runsOut: return "\(name) runs out"
        case .redeemBy: return "last moment to use \(name)'s free reset"
        case .resetExpires: return e.text.lowercased()
        }
    }

    private func subline(_ e: PlannerEvent, rows: [PlannerRow]) -> String? {
        guard e.kind == .redeemBy || e.kind == .runsOut,
              let row = rows.first(where: { $0.usage.provider == e.provider }) else { return nil }
        switch row.advice {
        case .spendThenRedeem where e.kind == .redeemBy && row.likelyUnused:
            return "likely goes unused at your pace"
        case .spendThenRedeem(_, _, let room) where e.kind == .redeemBy:
            return "\(SafeNumber.int(100 - room))% used · use your allowance first"
        case .redeemWhenOut(_, let out, _) where e.kind == .redeemBy:
            return "you run out \(ResetWatch.deadline(out, now: Date()).lowercased()): use it then"
        case .redeemNow where e.kind == .redeemBy:
            return "use it if you need more this week"
        case .coverShortfall(_, let n) where e.kind == .runsOut:
            return Self.shortfallLine(available: n)
        default: return nil
        }
    }

    /// The run-out subline when a free reset covers the gap.
    static func shortfallLine(available n: Int) -> String {
        n == 1 ? "use your free reset then" : "use 1 of \(n) free resets then"
    }

    private func color(_ e: PlannerEvent) -> Color {
        switch e.kind {
        case .weekResets: return Self.paper
        case .runsOut: return Self.amber
        case .redeemBy:
            // Calm when the reset will most likely lapse at your pace.
            let unused = state.plannerRows.first { $0.usage.provider == e.provider }?.likelyUnused ?? false
            return unused ? Self.paper.opacity(0.8) : Self.lime
        case .resetExpires: return Self.paper.opacity(0.8)
        }
    }
}
