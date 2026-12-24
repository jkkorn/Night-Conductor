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
            if showSettings {
                SettingsPage(showSettings: $showSettings)
            } else {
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
        }
        .modifier(FitToScreen(enabled: !state.isScreenshot
                              || ProcessInfo.processInfo.environment["NC_FIT_LIMIT"] != nil))
        // Opening the popover is an explicit "show me now". If the cached
        // reading is stale, force a refresh (which also punches through a 429
        // backoff); if it's already fresh, stay throttled to avoid hammering.
        // Never in screenshot mode: docs must use curated demo data, not live.
        .onAppear {
            guard !state.isScreenshot else { return }
            Task {
                // Re-read the local sources now (Grok Bot, Codex, Claude's
                // Usage page): you may have just opened one of those apps.
                state.lastLocalProviderRead = nil
                await state.refreshUsage(force: !state.usageIsFresh())
            }
        }
    }

    /// Look A: the night sky, the timeline of the week, usage, free resets.
    private var nightSky: some View {
        let rows = state.plannerRows
        return VStack(alignment: .leading, spacing: Design.l) {
            header
            WorkPlanningPanel(style: .nightSky)
            if state.claudeReadingIsStale { signInNotice }
            if state.nothingToRead {
                NothingToReadView().glassCard()
            } else {
                WeekTimeline(rows: rows).revealOnAppear(index: 1)
                usageSection
                FreeResetsCard(rows: rows).revealOnAppear(index: 4)
            }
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
    // the brand wordmark on the left and a glowing moon on the right.
    private var header: some View {
        ZStack(alignment: .topTrailing) {
            NightSkyView()
            // Scrim: darkens the top and bottom (wordmark) so
            // white content stays legible even on the bright daytime sky,
            // while the middle keeps the sky's color.
            LinearGradient(
                colors: [.black.opacity(0.22), .black.opacity(0.0), .black.opacity(0.40)],
                startPoint: .top, endPoint: .bottom
            )
            // One row, vertically centred: wordmark and moon.
            HStack(alignment: .center, spacing: Design.l) {
                VStack(alignment: .leading, spacing: Design.xs) {
                    Text("Night Conductor")
                        .font(.system(.title3, design: .serif).weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        // Readable on the bright daytime sky too, not just at night.
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.3), in: .capsule)
                        .padding(.leading, -6)
                        .contentTransition(.opacity)
                }
                Spacer()
                GlowingMoon(size: 24)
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
        Label(SignInNotice.sentence, systemImage: SignInNotice.symbol)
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
            return state.nothingToRead ? "Nothing to read yet" : "Reading your usage…"
        }
        return "\(provider.provider.displayName) renews \(ResetWatch.countdown(to: date, now: Date()))"
    }

    /// Every AI subscription we can read, one card each (BudgetViews.swift).
    private var usageSection: some View { BudgetsSection() }
}

/// Claude Code's sign-in lapsed, so Claude's numbers can't refresh. One
/// wording, shown by every look in its own style.
enum SignInNotice {
    static let symbol = "person.crop.circle.badge.exclamationmark"
    static let advice = "Claude's numbers are from the last reading. To refresh them, open Claude Code once, "
        + "or turn on \u{201C}Read from the Claude app\u{201D} in Settings."
    static let sentence = "Claude sign-in expired. " + advice
}

/// First launch with nothing readable: say what the app reads and how to
/// make each one show up, instead of "Reading…" forever.
enum NothingToRead {
    static let title = "Nothing to show yet"
    static let lines = [
        "Claude: sign in to Claude Code, or turn on \u{201C}Read from the Claude app\u{201D} in Settings.",
        "ChatGPT: sign in to the ChatGPT or Codex app.",
        "Grok: open Grok Bot once.",
    ]
}

struct NothingToReadView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Design.s) {
            Text(NothingToRead.title).font(.headline)
            ForEach(NothingToRead.lines, id: \.self) { line in
                Label(line, systemImage: "arrow.right.circle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
    @State private var shareResult: String?
    @State private var historyCleared = false
    @State private var confirmingClear = false

    var body: some View {
        VStack(spacing: Design.s) {
            HStack {
                Button("Preview my AI week", systemImage: "square.and.arrow.up") {
                    shareResult = WeeklyRecapExporter.preview(log: state.sampleLog)
                        ? nil : "The preview could not be created. Please try again."
                }
                .help("Preview a Story image before choosing whether to copy or save it")
                // Two steps: the first click asks, the second clears. No alert
                // (a modal alert closes a menu bar popover on some systems).
                Button(historyCleared ? "History cleared"
                       : confirmingClear ? "Click again to clear" : "Clear history",
                       systemImage: historyCleared ? "checkmark" : "trash") {
                    if confirmingClear {
                        state.clearLocalHistory()
                        historyCleared = true
                        confirmingClear = false
                    } else {
                        confirmingClear = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { confirmingClear = false }
                    }
                }
                .tint(confirmingClear ? .red : nil)
                .disabled(historyCleared)
                .help("Forget usage samples and Claude's stored free resets on this Mac")
            }
            .controlSize(.small)
            if let shareResult {
                Text(shareResult).font(.caption).foregroundStyle(.secondary)
            }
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

struct SettingsPane: View {
    @EnvironmentObject var state: AppState
    @State private var checkingUpdate = false
    @State private var checkedUpToDate = false
    @AppStorage("menuBarUsage") private var menuBarUsage = true
    @AppStorage(AlertSettings.burnHotKey) private var alertBurnHot = true
    @AppStorage(AlertSettings.runOutKey) private var alertRunOut = true
    @AppStorage(AlertSettings.weekResetKey) private var alertWeekReset = true
    @AppStorage(AlertSettings.resetLapseKey) private var alertResetLapse = true
    @AppStorage(AlertSettings.switchWorkKey) private var alertSwitchWork = false
    @AppStorage(AlertSettings.sensitivityKey) private var alertSensitivity = BurnSensitivity.balanced.rawValue
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    var body: some View {
        VStack(alignment: .leading, spacing: Design.m) {
            Text("Look").font(.caption).bold()
            LookPicker()
            Divider()
            ClaudePageSetting()
            Divider()
            Toggle("Show usage in menu bar", isOn: $menuBarUsage)
                .font(.caption)
                .toggleStyle(.checkbox)
            Divider()
            Text("Working hours").font(.caption).bold()
            WorkingHoursSettings()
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
            Toggle("Warn me if I'll run out before my week renews", isOn: $alertRunOut)
                .font(.caption)
                .toggleStyle(.checkbox)
            Toggle("Tell me when a week renews", isOn: $alertWeekReset)
                .font(.caption)
                .toggleStyle(.checkbox)
            Toggle("Remind me before my last chance to use a free reset", isOn: $alertResetLapse)
                .font(.caption)
                .toggleStyle(.checkbox)
                .onChange(of: alertResetLapse) { _, enabled in
                    if enabled && !state.isScreenshot { Notifications.requestAuthorizationIfNeeded() }
                }
            Toggle("Suggest a switch before an allowance renews", isOn: $alertSwitchWork)
                .font(.caption).toggleStyle(.checkbox)
                .onChange(of: alertSwitchWork) { _, enabled in
                    if enabled && !state.isScreenshot { Notifications.requestAuthorizationIfNeeded() }
                }
            Text("Switch suggestions arrive once in the last two useful hours. Run-out and renewal alerts arrive once a week, fast-use alerts at most every 3 hours.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Launch at login", isOn: $launchAtLogin)
                .font(.caption)
                .toggleStyle(.checkbox)
                .onChange(of: launchAtLogin) { _, enabled in
                    do {
                        loginItemError = nil
                        if enabled {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                    } catch {
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                        loginItemError = "Couldn’t change Launch at login. Check Login Items in System Settings."
                    }
                }
            if let loginItemError {
                Text(loginItemError).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
            } else if checkedUpToDate && state.updateCheckFailed {
                Text("Couldn't check for updates. Try again.")
                    .font(.caption).foregroundStyle(.secondary)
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

/// The opt-in for reading Claude's free resets off its Usage page, with the
/// privacy terms in plain words right under the switch.
struct ClaudePageSetting: View {
    @EnvironmentObject var state: AppState
    @AppStorage(ClaudeUsagePage.enabledKey) private var enabled = false
    @State private var trusted = ClaudeUsagePage.isTrusted
    @State private var status = ClaudeUsagePage.lastStatus

    private var statusText: String {
        Self.statusText(status: status, page: ClaudeUsagePage.stored(now: Date()))
    }

    static func statusText(status: ClaudeUsagePage.Status, page: ClaudeUsagePage.Stored?) -> String {
        guard status == .read, let page else { return status.sentence }
        let prefix = "Read from Claude's Usage page at \(page.readAt.formatted(date: .abbreviated, time: .shortened)): "
        guard page.inventoryIsFresh else { return prefix + "free reset inventory is unknown." }
        return prefix + "\(page.resets.count) free reset\(page.resets.count == 1 ? "" : "s")."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.s) {
            Toggle("Read from the Claude app", isOn: $enabled)
                .font(.caption).toggleStyle(.checkbox)
                .onChange(of: enabled) { _, on in
                    if on && !ClaudeUsagePage.isTrusted { ClaudeUsagePage.requestAccess() }
                    if !on { ClaudeUsagePage.forget() }
                    state.claudePageReadingChanged()
                    refreshStatus()
                }
            Text("Uses macOS Accessibility to read usage-shaped text in Claude’s focused window. Bring Claude’s Usage page to the front. Stores reset names and dates, weekly usage, renewal time, any holiday multiplier and end date, and read time on this Mac. The parsed page data isn’t sent over the network. Turning this off forgets the saved reading.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if enabled {
                Label(statusText, systemImage: status == .read ? "checkmark.circle.fill" : "info.circle")
                    .font(.caption)
                    .foregroundStyle(status == .read ? Color.green : .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if enabled && !trusted {
                Button("Allow Accessibility…") { ClaudeUsagePage.requestAccess() }
                    .controlSize(.small)
            }
        }
        .onAppear(perform: refreshStatus)
        .onReceive(state.$claudePageStatus) { _ in refreshStatus() }
        // macOS announces Accessibility trust changes; no polling needed.
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.accessibility.api"))) { _ in
            // The trust flag updates a moment after the notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: refreshStatus)
        }
    }

    private func refreshStatus() {
        trusted = ClaudeUsagePage.isTrusted
        status = trusted ? ClaudeUsagePage.lastStatus : .notAllowed
    }
}
