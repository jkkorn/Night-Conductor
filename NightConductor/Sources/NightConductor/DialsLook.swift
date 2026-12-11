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
            WorkPlanningPanel(style: .dials)
            if state.claudeReadingIsStale { signInCard }
            HStack(alignment: .top, spacing: Design.s) {
                ForEach(rows) { Dial(row: $0).frame(maxWidth: .infinity) }
            }
            AllowanceScopeNote(providers: state.providers).foregroundStyle(Self.muted)
            if state.nothingToRead {
                NothingToReadView().padding(Design.m)
                    .background(Self.sand, in: .rect(cornerRadius: 14))
            } else if state.workRecommendation == nil {
                summaryCard(DialsCard.of(rows: rows, bestMove: state.bestMove))
            }
            let resetRows = rows.filter { !$0.usage.freeResets.isEmpty || $0.usage.provider == .claude }
            if !resetRows.isEmpty {
                VStack(alignment: .leading, spacing: Design.m) {
                    ForEach(resetRows) { row in
                        let inventory = ResetInventorySummary(resets: row.usage.freeResets)
                        VStack(alignment: .leading, spacing: Design.xs) {
                            let label = inventory.count > 0
                                ? "\(row.usage.provider.displayName): \(inventory.label)."
                                : "\(row.usage.provider.displayName) free resets:"
                            Text(label).bold().foregroundStyle(Self.terracotta)
                                .accessibilityLabel(inventory.count > 0
                                    ? "\(row.usage.provider.displayName): \(inventory.accessibilityLabel)"
                                    : "\(row.usage.provider.displayName) free resets")
                            if let note = inventory.scopeNote {
                                Text(note).foregroundStyle(Self.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if state.workRecommendation != nil || state.bestMove?.id != row.id {
                                Text(FreeResetLine.text(row))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if row.usage.provider == .claude, row.usage.freeResets.isEmpty || inventory.scopeNote != nil {
                                Link("Check in Claude ↗", destination: UsageSummary.claudeUsagePage)
                            }
                        }
                    }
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
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Self.terracotta.opacity(0.5), lineWidth: 1) }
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
        // (nothing-to-read is shown by the look itself, with the how-to list)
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
        // Old readings and unknown pace cannot support an "all good" verdict.
        if ranked.contains(where: { $0.status.isInformational }) {
            return DialsCard(title: "HEADS UP", sentence: UsageSummary.headline(rows.map { ($0.usage, $0.assessment) }, now: now))
        }
        return DialsCard(title: "ALL GOOD", sentence: "Every week has room.")
    }
}

/// VoiceOver for one dial: name, how much is used, and when it resets.
enum DialsAccessibility {
    static func label(_ row: PlannerRow, now: Date = Date()) -> String {
        let used = row.usage.isResetSinceReading ? "no reading" : UsageWording.used(row.usage.weekly.utilization)
        let reset = row.usage.weekly.resetsAt.map { "resets \(ResetWatch.countdown(to: $0, now: now))" }
            ?? "renewal time unknown"
        let note = PaceStatus.of(row.usage, row.assessment, now: now).shortNote.map { ". \($0)" } ?? ""
        return "\(row.usage.provider.displayName): \(used), \(reset)\(note)"
    }
}

/// One account: the ring and the big number say the same thing (how much
/// of the week is used), and the line under it says when it comes back.
/// Charcoal normally, terracotta only when it needs attention.
private struct Dial: View {
    let row: PlannerRow

    private var warning: Bool { row.status.warningTint != nil }
    private var isOld: Bool { row.usage.isOld() }

    var body: some View {
        VStack(spacing: Design.xs) {
            ZStack {
                Circle().stroke(DialsLook.sand, lineWidth: 8)
                Circle()
                    .trim(from: 0, to: row.usage.isResetSinceReading ? 0 : min(row.usage.weekly.utilization, 100) / 100)
                    .stroke(warning ? DialsLook.terracotta : DialsLook.charcoal,
                            style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(isOld ? 0.4 : 1)
                VStack(spacing: 0) {
                    Text(row.usage.isResetSinceReading ? "?" : "\(SafeNumber.int(row.usage.weekly.utilization))%")
                        .font(.system(.title2, design: .rounded)).fontWeight(.heavy)
                        .minimumScaleFactor(0.6).lineLimit(1)
                    Text("USED")
                        .font(.system(.caption2, design: .rounded)).fontWeight(.semibold)
                        .foregroundStyle(DialsLook.muted)
                }
            }
            .frame(width: 84, height: 84)
            Text(row.usage.provider.displayName)
                .font(.system(.callout, design: .rounded)).fontWeight(.bold)
            Text(caption)
                .font(.caption)
                .foregroundStyle(warning ? DialsLook.terracotta : DialsLook.muted)
                .lineLimit(2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DialsAccessibility.label(row))
    }

    private var caption: String {
        if row.usage.isResetSinceReading { return "no reading yet" }
        if warning, let note = row.status.shortNote { return "⚠︎ " + note.lowercased() }
        if isOld { return "old reading" }
        guard let resets = row.usage.weekly.resetsAt else { return "reset time unknown" }
        return "renews " + ResetWatch.countdown(to: resets, now: Date())
    }
}
