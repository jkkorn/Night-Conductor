import SwiftUI

/// Look C, "Dials": warm and bold. One dial per account, the countdown to
/// its reset in the middle, and one card with the best move right now.
struct DialsLook: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool

    static let cream = Color(red: 0.965, green: 0.941, blue: 0.902)
    static let sand = Color(red: 0.937, green: 0.898, blue: 0.831)
    static let charcoal = Color(red: 0.165, green: 0.149, blue: 0.133)
    // Text colors: at least 4.5:1 on cream and on sand, so caption text reads.
    static let terracotta = Color(red: 0.66, green: 0.27, blue: 0.13)
    static let teal = Color(red: 0.122, green: 0.373, blue: 0.357)
    static let muted = Color(red: 0.44, green: 0.40, blue: 0.35)
    static let lightTeal = Color(red: 0.62, green: 0.85, blue: 0.82)

    var body: some View {
        let rows = state.plannerRows
        VStack(alignment: .leading, spacing: Design.l) {
            Text("NIGHT CONDUCTOR")
                .font(.system(.footnote, design: .rounded)).fontWeight(.heavy).tracking(0.6)
            if state.claudeReadingIsStale { signInCard }
            HStack(alignment: .top, spacing: Design.s) {
                ForEach(rows) { Dial(row: $0).frame(maxWidth: .infinity) }
            }
            summaryCard(DialsCard.of(rows: rows, bestMove: state.bestMove))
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

    private var signInCard: some View {
        VStack(alignment: .leading, spacing: Design.xs) {
            Label("CLAUDE SIGN-IN EXPIRED", systemImage: SignInNotice.symbol)
                .font(.system(.caption, design: .rounded)).fontWeight(.heavy).tracking(1)
                .foregroundStyle(Self.terracotta)
            Text(SignInNotice.advice)
                .font(.system(.callout, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Design.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.sand, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Self.terracotta.opacity(0.5), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func summaryCard(_ card: DialsCard) -> some View {
        VStack(alignment: .leading, spacing: Design.s) {
            Text(card.title)
                .font(.system(.caption, design: .rounded)).fontWeight(.heavy).tracking(1)
                .foregroundStyle(Self.lightTeal)
            Text(card.sentence)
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

/// What the big teal card says. The best free-reset move when there is one;
/// otherwise a truthful read of the weeks, so "ALL GOOD" never shows while
/// an account is at its limit or needs attention.
struct DialsCard: Equatable {
    let title: String
    let sentence: String

    static func of(rows: [PlannerRow], bestMove: PlannerRow?, now: Date = Date()) -> DialsCard {
        guard !rows.isEmpty else { return DialsCard(title: "READING", sentence: "Reading your usage…") }
        if let move = bestMove {
            return DialsCard(title: "BEST MOVE NOW",
                             sentence: "\(move.usage.provider.displayName): " + FreeResetLine.text(move, now: now))
        }
        let ranked = rows.map { (row: $0, status: PaceStatus.of($0.usage, $0.assessment, now: now)) }
        let worst = ranked
            .filter { UsageSummary.urgency($0.status) >= 2 || $0.status == .atLimit }
            .max { UsageSummary.urgency($0.status) < UsageSummary.urgency($1.status) }
        if let worst {
            let sentence = worst.status.sentence(usage: worst.row.usage, assessment: worst.row.assessment, now: now)
            return DialsCard(title: "HEADS UP", sentence: "\(worst.row.usage.provider.displayName): \(sentence)")
        }
        return DialsCard(title: "ALL GOOD", sentence: "Every week has room. No free reset needs using.")
    }
}

/// VoiceOver for one dial: name, how much is used, and when it resets.
enum DialsAccessibility {
    static func label(_ row: PlannerRow, now: Date = Date()) -> String {
        let used = row.usage.isResetSinceReading ? "no reading" : UsageWording.used(row.usage.weekly.utilization)
        let reset = row.usage.weekly.resetsAt.map { "resets \(ResetWatch.countdown(to: $0, now: now))" }
            ?? "reset time unknown"
        return "\(row.usage.provider.displayName): \(used), \(reset)"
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
        .accessibilityLabel(DialsAccessibility.label(row))
    }
}
