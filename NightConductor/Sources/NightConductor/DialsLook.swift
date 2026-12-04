import SwiftUI

/// Look C, "Dials": warm and bold. One dial per account, the countdown to
/// its reset in the middle, and one card with the best move right now.
struct DialsLook: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool

    static let cream = Color(red: 0.965, green: 0.941, blue: 0.902)
    static let sand = Color(red: 0.937, green: 0.898, blue: 0.831)
    static let charcoal = Color(red: 0.165, green: 0.149, blue: 0.133)
    static let terracotta = Color(red: 0.769, green: 0.325, blue: 0.180)
    static let teal = Color(red: 0.122, green: 0.373, blue: 0.357)
    static let muted = Color(red: 0.54, green: 0.50, blue: 0.44)

    var body: some View {
        let rows = state.plannerRows
        VStack(alignment: .leading, spacing: Design.l) {
            Text("NIGHT CONDUCTOR")
                .font(.system(.footnote, design: .rounded)).fontWeight(.heavy).tracking(0.6)
            HStack(alignment: .top, spacing: Design.s) {
                ForEach(rows) { Dial(row: $0).frame(maxWidth: .infinity) }
            }
            bestMoveCard
            if let claude = rows.first(where: { $0.usage.provider == .claude && $0.usage.freeResets.isEmpty }) {
                VStack(alignment: .leading, spacing: Design.xs) {
                    Text("Claude: ").bold().foregroundColor(Self.terracotta)
                        + Text(FreeResetLine.text(claude))
                    Link("Check in Claude ↗", destination: UsageSummary.claudeUsagePage)
                }
                .font(.callout)
                .padding(Design.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.sand, in: .rect(cornerRadius: 14))
            }
            PopoverFooter(showSettings: $showSettings)
        }
        .foregroundStyle(Self.charcoal)
        .tint(Self.teal)
        .padding(Design.l)
        .frame(width: 340)
        .background(Self.cream)
    }

    @ViewBuilder
    private var bestMoveCard: some View {
        let move = state.bestMove
        let reading = state.providers.isEmpty
        VStack(alignment: .leading, spacing: Design.s) {
            Text(reading ? "READING" : (move == nil ? "ALL GOOD" : "BEST MOVE NOW"))
                .font(.system(.caption, design: .rounded)).fontWeight(.heavy).tracking(1)
                .foregroundStyle(Color(red: 0.62, green: 0.85, blue: 0.82))
            Text(reading ? "Reading your usage…"
                 : move.map { "\($0.usage.provider.displayName): " + FreeResetLine.text($0) }
                 ?? "Every week has room. No free reset needs using.")
                .font(.system(.body, design: .rounded)).fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Self.cream)
        .padding(Design.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.teal, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}

private struct Dial: View {
    let row: PlannerRow

    private var color: Color {
        if row.status.warningTint != nil { return DialsLook.terracotta }
        return row.usage.weekly.utilization < 40 ? DialsLook.teal : DialsLook.charcoal
    }

    var body: some View {
        VStack(spacing: Design.xs) {
            ZStack {
                Circle().stroke(DialsLook.sand, lineWidth: 8)
                Circle()
                    .trim(from: 0, to: min(row.usage.weekly.utilization, 100) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(ResetWatch.short(to: row.usage.weekly.resetsAt))
                        .font(.system(.title2, design: .rounded)).fontWeight(.heavy)
                        .minimumScaleFactor(0.6).lineLimit(1)
                    Text("TO RESET")
                        .font(.system(.caption2, design: .rounded)).fontWeight(.semibold)
                        .foregroundStyle(DialsLook.muted)
                }
            }
            .frame(width: 84, height: 84)
            Text(row.usage.provider.displayName)
                .font(.system(.callout, design: .rounded)).fontWeight(.bold)
            Text(row.usage.isResetSinceReading ? "no reading" : UsageWording.used(row.usage.weekly.utilization))
                .font(.caption)
                .foregroundStyle(row.status.warningTint != nil ? DialsLook.terracotta : DialsLook.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.usage.provider.displayName): \(UsageWording.used(row.usage.weekly.utilization)), resets \(ResetWatch.countdown(to: row.usage.weekly.resetsAt ?? Date(), now: Date()))")
    }
}
