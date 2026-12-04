import SwiftUI

/// The next seven days as a strip: a "now" line, and each account's weekly
/// renewal as a small moon on its day, in that account's color.
struct WeekTimeline: View {
    let rows: [PlannerRow]
    var now = Date()
    private let span: TimeInterval = 7 * 86_400

    private var start: Date { Calendar.current.startOfDay(for: now) }

    private func x(_ date: Date, width: CGFloat) -> CGFloat {
        CGFloat(min(max(date.timeIntervalSince(start) / span, 0), 1)) * width
    }

    /// Renewals inside the week, left to right. A label that would collide
    /// with the previous one drops to a second line.
    private func markers(width: CGFloat) -> [(provider: ProviderID, x: CGFloat, lane: Int)] {
        let points = rows.compactMap { r -> (ProviderID, CGFloat)? in
            guard let d = r.usage.weekly.resetsAt, d > now, d.timeIntervalSince(start) < span else { return nil }
            return (r.usage.provider, x(d, width: width))
        }.sorted { $0.1 < $1.1 }
        var out: [(ProviderID, CGFloat, Int)] = []
        for (p, px) in points {
            let lane = (out.last.map { px - $0.1 < 46 && $0.2 == 0 } ?? false) ? 1 : 0
            out.append((p, px, lane))
        }
        return out.map { (provider: $0.0, x: $0.1, lane: $0.2) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.xs) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { offset in
                    let day = Calendar.current.date(byAdding: .day, value: offset, to: start) ?? start
                    Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                        .font(.caption2).bold().tracking(0.5)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .topLeading) {
                    Capsule().fill(.white.opacity(0.12)).frame(height: 2).offset(y: 9)
                    Rectangle().fill(.white).frame(width: 2, height: 20)
                        .shadow(color: .white.opacity(0.7), radius: 3)
                        .offset(x: x(now, width: w))
                    ForEach(Array(markers(width: w).enumerated()), id: \.offset) { _, m in
                        VStack(spacing: 2) {
                            Image(systemName: "moon.fill").font(.caption)
                                .foregroundStyle(ProviderBrand.accent(m.provider))
                            Text(m.provider.displayName).font(.caption2)
                                .padding(.top, m.lane == 1 ? 12 : 0)
                        }
                        .fixedSize()
                        .offset(x: m.x - 14, y: 2)
                    }
                }
            }
            .frame(height: 48)
        }
        .padding(.horizontal, Design.m).padding(.vertical, Design.s)
        .background(.white.opacity(0.04), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rows.compactMap { r in
            r.usage.weekly.resetsAt.map { "\(r.usage.provider.displayName) resets \($0.formatted(.dateTime.weekday(.wide).hour().minute()))" }
        }.joined(separator: ". "))
    }
}

/// "Free resets": what to do about each account's free resets, said once.
struct FreeResetsCard: View {
    let rows: [PlannerRow]
    var now = Date()

    /// Accounts worth a line: any with resets, and Claude (whose resets
    /// exist but can't be read, which is worth saying once).
    private var shown: [PlannerRow] {
        rows.filter { !$0.usage.freeResets.isEmpty || $0.usage.provider == .claude }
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
            .glassCard(tint: shown.contains { $0.advice.isActionable } ? .orange : nil)
        }
    }
}

struct FreeResetRow: View {
    let row: PlannerRow
    var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: Design.xs) {
            HStack(spacing: Design.s) {
                ProviderIcon(provider: row.usage.provider, size: 16)
                Text(row.usage.provider.displayName).font(.callout).bold()
                if row.usage.freeResetsAvailable > 0 {
                    Label("\(row.usage.freeResetsAvailable)", systemImage: "gift.fill")
                        .font(.caption).foregroundStyle(.green)
                        .accessibilityLabel("\(row.usage.freeResetsAvailable) free resets")
                }
            }
            Text(FreeResetLine.text(row, now: now))
                .font(.caption)
                .foregroundStyle(row.advice.isActionable ? Color.orange : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            if row.usage.provider == .claude, row.usage.freeResets.isEmpty {
                Link(destination: UsageSummary.claudeUsagePage) {
                    Label("Check in Claude", systemImage: "arrow.up.forward.app").font(.caption)
                }
                .help("Opens your usage page on claude.ai. Night Conductor never redeems a reset for you.")
            }
        }
        .accessibilityElement(children: .combine)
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
        case .close, .onPace, .unknown: return nil
        }
    }
}

extension ResetWatch {
    /// "14h", "2d", "40m": the countdown without "in".
    static func short(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "?" }
        let full = countdown(to: date, now: now)
        guard full != "now" else { return "now" }
        return String(full.dropFirst(3).split(separator: " ").first ?? "")
    }
}
