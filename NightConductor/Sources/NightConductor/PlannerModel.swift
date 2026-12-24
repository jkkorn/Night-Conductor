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
    /// The free reset will most likely lapse at your pace: say so, calmly.
    var likelyUnused: Bool { ResetPlanner.likelyUnused(advice, usage: usage, now: Date()) }
    /// Worth acting on now (not a tip you can't follow).
    var wantsAction: Bool { advice.isActionable && !likelyUnused }
    /// Act within two days.
    var urgent: Bool { wantsAction && ResetPlanner.needsAttentionSoon(advice, now: Date()) }
}

@MainActor
extension AppState {
    var plannerRows: [PlannerRow] {
        let now = Date()
        return providers.map { u in
            let a = assessments[u.provider] ?? .unknown
            return PlannerRow(usage: u, assessment: a,
                              advice: ResetPlanner.advice(for: u, runsOutAt: a.runsOutAt, now: now, schedule: workSchedule))
        }
    }

    var plannerEvents: [PlannerEvent] {
        ResetPlanner.agenda(rows: plannerRows.map { ($0.usage, $0.runsOutAt) }, now: Date(), schedule: workSchedule)
    }

    /// The single most useful thing to do right now, if anything.
    var bestMove: PlannerRow? {
        plannerRows.filter(\.wantsAction).max { Self.rank($0.advice) < Self.rank($1.advice) }
    }

    /// The expired sign-in only matters while Claude's numbers really come
    /// from that stale reading; a fresher read of Claude's own Usage page
    /// replaces them.
    var claudeReadingIsStale: Bool {
        signInExpired && providers.first { $0.provider == .claude }?.source != "Claude app"
    }

    /// Read everything once and found nothing to show.
    var nothingToRead: Bool { hasReadOnce && providers.isEmpty }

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
        case .keep, .none, .readingUnavailable: return 0
        }
    }
}

/// What the free-reset line says for an account: the planner's advice, or
/// for Claude (whose list Anthropic only shows its own apps) the honest note.
enum FreeResetLine {
    static func shown(_ row: PlannerRow) -> Bool {
        row.id == .claude || row.id == .chatgpt || !row.usage.freeResets.isEmpty
    }

    static func holiday(_ bonus: ClaudeUsagePage.HolidayBonus, now: Date = Date(),
                        calendar: Calendar = .current) -> String? {
        guard (2...9).contains(bonus.multiplier), bonus.endsOn >= calendar.startOfDay(for: now),
              bonus.endsOn.timeIntervalSince(now) <= 31 * 86_400 else { return nil }
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar,
                                     timeZone: calendar.timeZone).month(.abbreviated).day()
        return "\(bonus.multiplier)× holiday usage ends \(bonus.endsOn.formatted(style))."
    }

    static func text(_ row: PlannerRow, now: Date = Date(), isScreenshot: Bool = false) -> String {
        if row.usage.freeResets.isEmpty, let readAt = row.usage.resetInventoryReadAt,
           (0...ClaudeUsagePage.maxInventoryAge).contains(now.timeIntervalSince(readAt)) {
            return "No free resets reported (\(readAt.formatted(date: .abbreviated, time: .shortened)))."
        }
        if row.id == .chatgpt, row.usage.freeResets.isEmpty {
            return "Reset count unknown. Check Usage & billing in ChatGPT."
        }
        if row.usage.provider == .claude, row.usage.freeResets.isEmpty {
            guard !isScreenshot, ClaudeUsagePage.isEnabled else {
                return ResetWatch.freeResetNote(provider: .claude, available: 0)
            }
            // Say the one thing that's actually missing.
            if !ClaudeUsagePage.isTrusted {
                return "Reset count unknown. Allow access, then open Settings → Usage in the Claude app."
            }
            return "Bring Claude's Settings → Usage to the front to read your free resets."
        }
        if row.usage.provider == .grok, row.usage.freeResets.isEmpty {
            return ResetWatch.freeResetNote(provider: .grok, available: 0)
        }
        if case .keep(_, let next) = row.advice {
            guard let next else { return "Expiry not reported. Check the provider before using a reset." }
            let countdown = next.timeIntervalSince(now) < 48 * 3600 ? " (\(ResetWatch.countdown(to: next, now: now)))" : ""
            let available = row.usage.freeResets.filter { $0.expiresAt.map { $0 > now } ?? true }
            let grouped = available.count > 1 && available.allSatisfy { $0.expiresAt == next }
            let prefix = grouped ? "All expire" : available.count == 1 ? "Expires" : "Next expires"
            return "\(prefix) \(next.formatted(.dateTime.month(.abbreviated).day().year().hour().minute()))\(countdown)."
        }
        return ResetPlanner.sentence(row.advice, provider: row.usage.provider, now: now, usage: row.usage)
    }
}

/// Settings + updated time + Quit, shared by every look. Inherits the look's
/// color scheme, so it reads right on dark and light backgrounds.
struct PopoverFooter: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool
    @State private var shareFailed = false

    var body: some View {
        VStack(spacing: Design.m) {
            HStack {
                // No animation here: animated height changes make the
                // MenuBarExtra window dismiss itself on some macOS versions.
                ToolbarTextButton(systemName: "gearshape", label: "Settings", isOn: showSettings) {
                    showSettings.toggle()
                }
                .accessibilityIdentifier("settingsButton")
                if !showSettings {
                    ToolbarTextButton(systemName: "chart.bar.fill", label: "Profile") {
                        shareFailed = !WeeklyRecapExporter.preview(log: state.sampleLog, showProfile: true)
                    }
                    .help("Your builder profile from the last 14 complete days")
                    .accessibilityIdentifier("builderProfileButton")
                }
                ToolbarTextButton(systemName: "square.and.arrow.up", label: "Share", isOn: false) {
                    shareFailed = !WeeklyRecapExporter.preview(log: state.sampleLog)
                }
                .help("Preview your AI week; nothing is shared automatically")
                .accessibilityIdentifier("weeklyRecapButton")
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .controlSize(.small)
            }
            if shareFailed {
                Text("Couldn’t create the preview. Please try again.")
                    .font(.caption).foregroundStyle(.secondary)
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
                    .overlay { RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(on ? Color.accentColor : .clear, lineWidth: 1) }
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
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: Design.l) {
            HStack {
                Text("Settings").font(.headline)
                Spacer()
                if let tick = state.lastTick {
                    Text("Checked \(tick.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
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
/// first layout pass (`ViewThatFits`), never measured afterwards: a later
/// resize makes macOS move the menu bar window off its anchor.
struct FitToScreen: ViewModifier {
    var enabled = true
    @State private var height: CGFloat = 0

    static var limit: CGFloat {
        // Test hook for offscreen renders: pretend the screen is this tall.
        if let forced = ProcessInfo.processInfo.environment["NC_FIT_LIMIT"].flatMap(Double.init) {
            return CGFloat(forced)
        }
        // The screen the popover opens on: the one under the pointer (you
        // just clicked the menu bar there), not the one with the key window.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame.height ?? 800
        return max(360, visible - 24)
    }

    func body(content: Content) -> some View {
        if enabled {
            // Plain content when it fits (so the window keeps resizing to it
            // as the look or the data changes), a scroll area only when it's
            // taller than the screen. Decided in one layout pass.
            ExactHeight(limit: Self.limit) {
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView(.vertical) { content }
                        .scrollIndicators(.automatic)
                        .frame(height: Self.limit)
                }
            }
            // The menu bar window doesn't follow its content on its own (it
            // kept an old look's height, with the new look floating in the
            // middle), so set its height whenever the content's changes.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background(WindowHeight(height: height))
        } else {
            content
        }
    }
}

/// Proposes at most `limit` of height to its child and reports exactly the
/// size the child takes, never more: the menu bar window sizes to this, so
/// it can't stretch it or keep an old size.
struct ExactHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: limit))
        return CGSize(width: size.width, height: min(size.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// Sizes the hosting window to `height`, keeping its top edge where it is
/// (right under the menu bar). macOS keeps the bottom edge when a window
/// is resized, which is what once made the popover drift down the screen.
/// Applied when the height changes and again every time the window is
/// shown, since a change made while it was hidden would otherwise be lost.
struct WindowHeight: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> SizingView { SizingView() }

    func updateNSView(_ view: SizingView, context: Context) {
        view.target = height
        view.apply()
    }

    final class SizingView: NSView {
        var target: CGFloat = 0
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                         NSWindow.didResizeNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] _ in self?.apply()
                })
            }
            apply()
        }

        func apply() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.target > 0, let window = self.window else { return }
                let current = window.contentLayoutRect.height
                guard abs(current - self.target) > 0.5 else { return }
                var frame = window.frame
                let top = frame.maxY
                frame.size.height = self.target + (frame.height - current)
                frame.origin.y = top - frame.size.height
                window.setFrame(frame, display: true, animate: false)
            }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
