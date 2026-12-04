import SwiftUI

/// The four looks. Same data and advice in each, so switching never changes
/// what the app tells you, only how.
enum Look: String, CaseIterable, Identifiable {
    case nightSky, ledger, dials, agenda
    static let key = "look"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .nightSky: return "Night Sky"
        case .ledger: return "Ledger"
        case .dials: return "Dials"
        case .agenda: return "Agenda"
        }
    }

    var symbol: String {
        switch self {
        case .nightSky: return "moon.stars"
        case .ledger: return "tablecells"
        case .dials: return "gauge.with.dots.needle.33percent"
        case .agenda: return "list.bullet.below.rectangle"
        }
    }
}

/// One account, everything the views need, computed once.
struct PlannerRow: Identifiable {
    let usage: ProviderUsage
    let assessment: BurnAssessment
    let advice: ResetAdvice
    var id: ProviderID { usage.provider }
    var runsOutAt: Date? { assessment.runsOutAt }
    var status: PaceStatus { .of(usage, assessment) }
}

@MainActor
extension AppState {
    var plannerRows: [PlannerRow] {
        let now = Date()
        return providers.map { u in
            let a = assessments[u.provider] ?? .unknown
            return PlannerRow(usage: u, assessment: a,
                              advice: ResetPlanner.advice(for: u, runsOutAt: a.runsOutAt, now: now))
        }
    }

    var plannerEvents: [PlannerEvent] {
        ResetPlanner.agenda(rows: plannerRows.map { ($0.usage, $0.runsOutAt) }, now: Date())
    }

    /// The single most useful thing to do right now, if anything.
    var bestMove: PlannerRow? {
        plannerRows.filter(\.advice.isActionable).max { Self.rank($0.advice) < Self.rank($1.advice) }
    }

    /// The expired sign-in only matters while Claude's numbers really come
    /// from that stale reading; a fresher read of Claude's own Usage page
    /// replaces them.
    var claudeReadingIsStale: Bool {
        signInExpired && providers.first { $0.provider == .claude }?.source != "Claude app"
    }

    /// The soonest weekly renewal, for headers.
    var nextRenewal: (provider: ProviderID, date: Date)? {
        providers.compactMap { p in p.weekly.resetsAt.map { (p.provider, $0) } }
            .filter { $0.1 > Date() }
            .min { $0.1 < $1.1 }
    }

    private static func rank(_ a: ResetAdvice) -> Int {
        switch a {
        case .redeemNow: return 5
        case .redeemWhenOut: return 4
        case .atLimit: return 4
        case .spendThenRedeem: return 3
        case .coverShortfall: return 2
        case .keep, .none: return 0
        }
    }
}

/// What the free-reset line says for an account: the planner's advice, or
/// for Claude (whose list Anthropic only shows its own apps) the honest note.
enum FreeResetLine {
    static func text(_ row: PlannerRow, now: Date = Date()) -> String {
        if row.usage.provider == .claude, row.usage.freeResets.isEmpty {
            return ClaudeUsagePage.isEnabled
                ? "Open Claude's Settings, then Usage, once. Night Conductor reads your free resets from that page."
                : ResetWatch.freeResetNote(provider: .claude, available: 0)
        }
        if row.usage.provider == .grok, row.usage.freeResets.isEmpty {
            return ResetWatch.freeResetNote(provider: .grok, available: 0)
        }
        return ResetPlanner.sentence(row.advice, provider: row.usage.provider, now: now)
    }
}

/// Settings + updated time + Quit, shared by every look. Inherits the look's
/// color scheme, so it reads right on dark and light backgrounds.
struct PopoverFooter: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool

    var body: some View {
        VStack(spacing: Design.m) {
            HStack {
                // No animation here: animated height changes make the
                // MenuBarExtra window dismiss itself on some macOS versions.
                ToolbarTextButton(systemName: "gearshape", label: "Settings", isOn: showSettings) {
                    showSettings.toggle()
                }
                .accessibilityIdentifier("settingsButton")
                Spacer()
                if let tick = state.lastTick {
                    Text("Updated \(tick.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .controlSize(.small)
            }
        }
    }
}

/// Choose a look, in Settings. Plain buttons (AppKit pickers cause layout
/// cycles in this popover), each with an icon and its name.
struct LookPicker: View {
    @AppStorage(Look.key) private var lookRaw = Look.nightSky.rawValue

    var body: some View {
        HStack(spacing: Design.s) {
            ForEach(Look.allCases) { look in
                let on = lookRaw == look.rawValue
                Button { lookRaw = look.rawValue } label: {
                    VStack(spacing: 3) {
                        Image(systemName: look.symbol).font(.body)
                        Text(look.label).font(.caption)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(on ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06),
                                in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(on ? Color.accentColor : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(look.label) look")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// Settings as its own page in the popover (with a Done button), instead of
/// stacking under the look and pushing the popover off the screen.
struct SettingsPage: View {
    @Binding var showSettings: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Design.l) {
            HStack {
                Text("Settings").font(.headline)
                Spacer()
                Button("Done") { showSettings = false }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
            }
            SettingsPane()
        }
        .padding(Design.l)
        .frame(width: 340)
        .background(PopoverBackdrop().ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }
}

/// Keeps the popover on screen: it sizes to its content, up to the screen's
/// usable height, and scrolls beyond that. The height is settled in the
/// first layout pass (`CappedHeight`), never measured afterwards: a later
/// resize makes macOS move the menu bar window off its anchor.
struct FitToScreen: ViewModifier {
    var enabled = true

    static var limit: CGFloat {
        // Test hook for offscreen renders: pretend the screen is this tall.
        if let forced = ProcessInfo.processInfo.environment["NC_FIT_LIMIT"].flatMap(Double.init) {
            return CGFloat(forced)
        }
        let visible = NSScreen.main?.visibleFrame.height ?? 800
        return max(360, visible - 24)
    }

    func body(content: Content) -> some View {
        if enabled {
            CappedHeight(limit: Self.limit) {
                ScrollView(.vertical) { content }
                    .scrollIndicators(.automatic)
                    .scrollBounceBehavior(.basedOnSize)
            }
        } else {
            content
        }
    }
}

/// Reports its child's natural height, capped at `limit`, in the same pass
/// that lays it out.
struct CappedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let natural = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: natural.width, height: min(natural.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}
