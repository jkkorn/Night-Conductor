import ServiceManagement
import SwiftUI

enum AboutLinks {
    static let linkedIn = URL(string: "https://www.linkedin.com/in/jkkorn")!
    static let buyMeACoffee = URL(string: "https://buymeacoffee.com/jkkorn")!
}

/// Design tokens — one 4pt spacing scale and one card surface, so spacing
/// and chrome are systematic instead of per-view magic numbers.
enum Design {
    static let xs: CGFloat = 2   // within a tight text stack
    static let s: CGFloat = 4    // label → control
    static let m: CGFloat = 8    // within a section
    static let l: CGFloat = 12   // card padding / section gap
    static let xl: CGFloat = 16  // window padding
    static let cardRadius: CGFloat = 8
}

extension Color {
    /// One semantic ramp for "how full is this budget": green = headroom,
    /// amber = approaching the ceiling, red = at/over. Indigo is reserved
    /// for the brand (the moon), never for status.
    static func usageStatus(_ pct: Double) -> Color {
        switch pct {
        case ..<60: return .green
        case ..<85: return .orange
        default: return .red
        }
    }
}

struct MenuView: View {
    @EnvironmentObject var state: AppState
    @State private var showSettings: Bool
    @AppStorage(Look.key) private var lookRaw = Look.nightSky.rawValue

    init(showSettings: Bool = false) {
        _showSettings = State(initialValue: showSettings)
    }

    private var look: Look { Look(rawValue: lookRaw) ?? .nightSky }

    var body: some View {
        Group {
            switch look {
            case .nightSky: nightSky
            case .ledger: LedgerLook(showSettings: $showSettings)
            case .dials:
                DialsLook(showSettings: $showSettings)
                    .environment(\.colorScheme, .light).preferredColorScheme(.light)
            case .agenda:
                AgendaLook(showSettings: $showSettings)
                    .environment(\.colorScheme, .dark).preferredColorScheme(.dark)
            }
        }
        // Opening the popover is an explicit "show me now". If the cached
        // reading is stale, force a refresh (which also punches through a 429
        // backoff); if it's already fresh, stay throttled to avoid hammering.
        // Never in screenshot mode: docs must use curated demo data, not live.
        .onAppear {
            guard !state.isScreenshot else { return }
            Task { await state.refreshUsage(force: !state.usageIsFresh()) }
        }
    }

    /// Look A: the night sky, the timeline of the week, usage, free resets.
    private var nightSky: some View {
        let rows = state.plannerRows
        return VStack(alignment: .leading, spacing: Design.l) {
            header
            if state.signInExpired { signInNotice }
            WeekTimeline(rows: rows).revealOnAppear(index: 1)
            usageSection
            FreeResetsCard(rows: rows).revealOnAppear(index: 4)
            Divider()
            PopoverFooter(showSettings: $showSettings).revealOnAppear(index: 6)
        }
        .padding(Design.l)
        .frame(width: 340)
        .background(PopoverBackdrop().ignoresSafeArea())
        // The popover paints its own night backdrop, so its text, materials
        // and AppKit controls must be dark too, whatever the system setting.
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    // Living night-sky header: a drifting aurora + twinkling starfield, with
    // the brand wordmark (bottom-left), the arm control (bottom-right), and a
    // glowing moon (top-right). Each is its own corner so nothing overlaps.
    private var header: some View {
        ZStack(alignment: .topTrailing) {
            NightSkyView(armed: true)
            // Scrim: darkens the top (moon/toggle) and bottom (wordmark) so
            // white content stays legible even on the bright daytime sky,
            // while the middle keeps the sky's color.
            LinearGradient(
                colors: [.black.opacity(0.22), .black.opacity(0.0), .black.opacity(0.40)],
                startPoint: .top, endPoint: .bottom
            )
            // One row, vertically centred: wordmark, moon, arm switch. (The
            // moon used to sit in its own top corner, which collided with the
            // switch once the header got shorter.)
            HStack(alignment: .center, spacing: Design.l) {
                VStack(alignment: .leading, spacing: Design.xs) {
                    Text("Night Conductor")
                        .font(.system(.title3, design: .serif).weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
                        .contentTransition(.opacity)
                }
                Spacer()
                GlowingMoon(armed: true, size: 24)
            }
            .padding(.horizontal, Design.l)
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 76) // usage is the hero now; the sky is the brand, not the content
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5) // crisp edge
        )
    }

    /// Claude Code's sign-in expired, so the Claude reading can't refresh.
    private var signInNotice: some View {
        Label("Claude sign-in expired. Open Claude Code to refresh it; until then Claude's numbers are from the last reading.",
              systemImage: "person.crop.circle.badge.exclamationmark")
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .glassCard(tint: .orange)
    }

    /// The next thing that comes back, the one fact worth a glance.
    private var subtitle: String {
        let next = state.providers
            .compactMap { p in p.weekly.resetsAt.map { (p, $0) } }
            .filter { $0.1 > Date() }
            .min { $0.1 < $1.1 }
        guard let (provider, date) = next else {
            return "Reading your usage…"
        }
        let move = state.bestMove.map { " · \($0.usage.provider.displayName) needs a plan" } ?? ""
        return "\(provider.provider.displayName) resets \(ResetWatch.countdown(to: date, now: Date()))\(move)"
    }

    /// Every AI subscription we can read, one card each (BudgetViews.swift).
    private var usageSection: some View { BudgetsSection() }
}

/// Day-aware timestamps for the last-resume line: "14:05", "Thu 23:10".
enum ActivityStamp {
    static func stamp(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let weekAgo = cal.date(byAdding: .day, value: -7, to: now), date >= weekAgo {
            return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

struct ToolbarTextButton: View {
    let systemName: String
    let label: String
    var isOn: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: systemName)
                .font(.callout)
                .padding(.horizontal, Design.m).padding(.vertical, Design.s)
                .background((hovering || isOn) ? Color.secondary.opacity(0.18) : .clear,
                            in: .rect(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOn ? .primary : .secondary)
        .onHover { hovering = $0 }
    }
}

/// Version, credits and the shareable weekly card: useful, but not on every
/// open of the popover. Lives at the bottom of Settings.
struct AboutSection: View {
    @EnvironmentObject var state: AppState
    @State private var historyCleared = false

    var body: some View {
        VStack(spacing: Design.s) {
            HStack {
                Button("Share my AI week", systemImage: "square.and.arrow.up") {
                    StatCardExporter.share(providers: state.providers)
                }
                .disabled(state.providers.allSatisfy(\.isResetSinceReading))
                Button(historyCleared ? "History cleared" : "Clear history",
                       systemImage: historyCleared ? "checkmark" : "trash") {
                    state.clearLocalHistory()
                    historyCleared = true
                }
                .disabled(historyCleared)
                .help("Forget resumed session titles, keep-awake logs and usage samples on this Mac")
            }
            .controlSize(.small)
            if !state.isScreenshot {  // the offscreen render has no bundle version
                Text("Night Conductor \(UpdateChecker.currentVersion)")
                    .foregroundStyle(.secondary)
            }
            Text("Made with ❤️ in Brazil")
            HStack(spacing: 5) {
                Link("Jonathan Korn", destination: AboutLinks.linkedIn).underline()
                Text("·")
                Link("Buy me a coffee", destination: AboutLinks.buyMeACoffee).underline()
            }
        }
        .frame(maxWidth: .infinity)
        .font(.caption)
        .foregroundStyle(.secondary)
        .tint(.secondary)
    }
}

enum ResetStyle { case time, date }

struct UsageMeter: View {
    let label: String
    let window: UsageWindow?
    let resetStyle: ResetStyle

    private var value: Double { window?.utilization ?? 0 }

    private var resetText: String {
        guard let resetsAt = window?.resetsAt else { return "" }
        switch resetStyle {
        case .time: return "resets \(resetsAt.formatted(date: .omitted, time: .shortened))"
        case .date: return "resets \(resetsAt.formatted(.dateTime.weekday(.wide).hour().minute()))"
        }
    }

    var body: some View {
        VStack(spacing: Design.m) {
            HStack {
                Text(label).font(.subheadline.weight(.medium))
                Spacer()
                Text(resetText).font(.caption).foregroundStyle(.secondary)
                Text(window == nil ? "·" : UsageWording.used(value))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color.usageStatus(value))
                    .contentTransition(.numericText())
            }
            // Custom bar: a flat semantic fill (the color IS the signal),
            // with a soft glow, a top sheen for a glassy read, and a spring
            // on value changes so it fills like liquid, not a jump.
            GeometryReader { geo in
                let w = max(6, geo.size.width * min(value, 100) / 100)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    Capsule()
                        .fill(Color.usageStatus(value).gradient)
                        .overlay(alignment: .top) {
                            Capsule()
                                .fill(.white.opacity(0.28))
                                .frame(height: 3)
                                .padding(.horizontal, 3)
                                .padding(.top, 1)
                        }
                        .frame(width: w)
                        .shadow(color: Color.usageStatus(value).opacity(0.55), radius: 5, y: 1)
                        .animation(.spring(response: 0.65, dampingFraction: 0.82), value: value)
                }
            }
            .frame(height: 10)
        }
    }
}

struct SettingsPane: View {
    @EnvironmentObject var state: AppState
    @State private var checkingUpdate = false
    @State private var checkedUpToDate = false
    @AppStorage("menuBarUsage") private var menuBarUsage = true
    @AppStorage(AlertSettings.burnHotKey) private var alertBurnHot = true
    @AppStorage(AlertSettings.runOutKey) private var alertRunOut = true
    @AppStorage(AlertSettings.weekResetKey) private var alertWeekReset = true
    @AppStorage(AlertSettings.resetLapseKey) private var alertResetLapse = true
    @AppStorage(AlertSettings.sensitivityKey) private var alertSensitivity = BurnSensitivity.balanced.rawValue
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    var body: some View {
        VStack(alignment: .leading, spacing: Design.m) {
            Text("Look").font(.caption).bold()
            LookPicker()
            Divider()
            Toggle("Show Claude usage in menu bar", isOn: $menuBarUsage)
                .font(.caption)
                .toggleStyle(.checkbox)
            Divider()
            Text("Alerts").font(.caption).bold()
            Toggle("Tell me when I'm burning faster than usual", isOn: $alertBurnHot)
                .font(.caption)
                .toggleStyle(.checkbox)
            if alertBurnHot {
                SensitivityPicker(selection: Binding(
                    get: { BurnSensitivity(rawValue: alertSensitivity) ?? .balanced },
                    set: { alertSensitivity = $0.rawValue }
                ))
                .padding(.leading, 18)
                Text((BurnSensitivity(rawValue: alertSensitivity) ?? .balanced).explanation)
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.leading, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle("Warn me if I'll run out before a reset", isOn: $alertRunOut)
                .font(.caption)
                .toggleStyle(.checkbox)
            Toggle("Tell me when a week resets", isOn: $alertWeekReset)
                .font(.caption)
                .toggleStyle(.checkbox)
            Toggle("Remind me the day before a free reset would go unused", isOn: $alertResetLapse)
                .font(.caption)
                .toggleStyle(.checkbox)
            Text("Covers every account above. Each alert is sent once: run-out and reset once per week, burning fast at most every 3 hours.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Launch at login", isOn: $launchAtLogin)
                .font(.caption)
                .toggleStyle(.checkbox)
                .onChange(of: launchAtLogin) { _, enabled in
                    do {
                        if enabled {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                    } catch {
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            Divider()
            Divider().opacity(0.4)
            HStack {
                if !state.isScreenshot {  // the offscreen render has no bundle version
                    Text("Version \(UpdateChecker.currentVersion)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(checkingUpdate ? "Checking…" : "Check for updates") {
                    checkingUpdate = true
                    checkedUpToDate = false
                    Task {
                        await state.checkForUpdates(force: true)
                        checkingUpdate = false
                        checkedUpToDate = state.update == nil
                    }
                }
                .controlSize(.small)
                .disabled(checkingUpdate)
            }
            if let update = state.update, let url = URL(string: UpdateChecker.safeReleaseURL(update.url)) {
                HStack(spacing: Design.s) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
                    Text("Update available: \(update.version)").font(.caption)
                    Spacer()
                    Link("Download", destination: url).controlSize(.small)
                }
            } else if checkedUpToDate {
                Text("You're on the latest version.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider().opacity(0.4)
            AboutSection()
        }
        .glassCard()
    }

}
