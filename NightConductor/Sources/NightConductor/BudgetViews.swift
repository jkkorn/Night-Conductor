import AppKit
import SwiftUI

/// One wording for every percentage in the app: always "used", the way
/// Claude's own usage page says it. Never "left" or a bare number.
enum UsageWording {
    static func used(_ percent: Double) -> String { "\(SafeNumber.int(percent))% used" }
    static func freeResets(_ count: Int) -> String {
        count == 1 ? "1 free reset available" : "\(count) free resets available"
    }
}

/// Where a provider's week is heading, said as one plain sentence.
/// Always paired with an icon, so it never relies on color alone.
enum PaceStatus: Equatable {
    case atLimit
    case burningHot
    case runsOut(Date)
    case ahead
    case close
    case onPace
    case stale(Date)
    case resetSinceReading
    case unknown

    static let aheadMargin = 10.0

    static func of(_ usage: ProviderUsage, _ a: BurnAssessment, now: Date = Date()) -> PaceStatus {
        if usage.isResetSinceReading || (usage.weekly.resetsAt.map { $0 <= now } ?? false) { return .resetSinceReading }
        // An old reading can't support a forecast; say it's old instead.
        if usage.isOld(now: now) { return .stale(usage.readAt) }
        // Spent: forecasts and "ease off" are moot until the reset.
        if usage.weekly.utilization >= 100 { return .atLimit }
        if a.isBurningHot, now.timeIntervalSince(usage.readAt) <= 3600 { return .burningHot }
        if let runOut = usage.currentRunOut(a.runsOutAt, now: now) { return .runsOut(runOut) }
        // A forecast that elapsed while the Mac slept needs a new reading.
        if a.runsOutAt != nil { return .unknown }
        let used = usage.weekly.utilization
        guard let even = a.evenPacePercent else {
            return used >= ResetPlanner.nearLimit ? .close : .unknown
        }
        // A few hours into a week, "ahead of pace" is noise: 5% against a
        // nearly empty clock. Judge pace only once there's half a day of it.
        if let start = usage.windowStart, usage.readAt.timeIntervalSince(start) < BurnForecast.minElapsedForProjection {
            return .unknown
        }
        if used > even + aheadMargin { return .ahead }
        // Low measured headroom must not sound reassuring, but must also
        // never downgrade an existing ahead-of-schedule warning above.
        return used >= ResetPlanner.nearLimit || used > even ? .close : .onPace
    }

    /// "use it all by Wednesday at 15:00, about 2 days before it resets".
    /// Shared by the card and the run-out notification so they always agree.
    static func runOutPhrase(_ runOut: Date, resets: Date?) -> String {
        let when = "\(runOut.formatted(.dateTime.weekday(.wide))) at \(runOut.formatted(date: .omitted, time: .shortened))"
        guard let resets else { return "use it all by \(when)" }
        let gap = resets.timeIntervalSince(runOut)
        let early = gap >= 36 * 3600
            ? "about \(SafeNumber.int(gap / 86_400)) days"
            : "about \(max(1, SafeNumber.int(gap / 3600))) hours"
        return "use it all by \(when), \(early) before it renews"
    }

    func sentence(usage: ProviderUsage, assessment a: BurnAssessment, now: Date = Date(),
                  calendar: Calendar = .current) -> String {
        let renewal = usage.weekly.resetsAt.map { "Renews \(ResetWatch.deadline($0, now: now, calendar: calendar))." }
        if (self == .ahead || self == .close), usage.weekly.utilization >= ResetPlanner.nearLimit {
            return "Near the weekly limit: \(UsageWording.used(usage.weekly.utilization))."
                + (renewal.map { " \($0)" } ?? "")
        }
        switch self {
        case .atLimit:
            guard let resets = usage.weekly.resetsAt, resets > now else {
                return "At the weekly limit. It comes back when the week renews."
            }
            return "At the weekly limit. Renews \(ResetWatch.deadline(resets, now: now, calendar: calendar))."
        case .onPace:
            return "On track, with room to spare." + (renewal.map { " \($0)" } ?? "")
        case .ahead:
            return "Using allowance ahead of schedule. Ease off until renewal." + (renewal.map { " \($0)" } ?? "")
        case .runsOut(let date):
            return "At this pace you\u{2019}ll \(Self.runOutPhrase(date, resets: usage.weekly.resetsAt))."
        case .close:
            return "Close: you may use nearly all of this week's allowance." + (renewal.map { " \($0)" } ?? "")
        case .burningHot:
            let recent = a.recentRate.map { "\(SafeNumber.int($0))% used in the last hour" } ?? "a lot used in the last hour"
            let multiple = a.usualRate
                .flatMap { SafeNumber.multiple(a.recentRate ?? 0, over: $0) }
                .map { ", about \($0)x your usual" } ?? ""
            return "Heavy use right now: \(recent)\(multiple)."
        case .stale(let readAt):
            return "Last reading \(readAt.formatted(.dateTime.weekday(.wide))) at "
                + "\(readAt.formatted(date: .omitted, time: .shortened)). Open \(usage.source) to refresh."
        case .resetSinceReading:
            return "Your week renewed since \(usage.source) last checked. Open \(usage.source) to update it."
        case .unknown:
            return "Not enough information to estimate pace yet."
        }
    }

    var symbol: String {
        switch self {
        case .atLimit: return "moon.stars.fill"
        case .burningHot: return "flame.fill"
        case .runsOut: return "exclamationmark.triangle.fill"
        case .ahead: return "hare.fill"
        case .close: return "gauge.with.dots.needle.67percent"
        case .onPace: return "checkmark.circle.fill"
        case .resetSinceReading: return "arrow.counterclockwise"
        case .stale: return "clock.badge.questionmark"
        case .unknown: return "ellipsis.circle"
        }
    }

    /// nil = not a warning (the bar keeps the provider's brand color).
    var warningTint: Color? {
        switch self {
        case .burningHot, .runsOut: return .red
        case .ahead, .atLimit: return .orange
        default: return nil
        }
    }
}

/// Each provider looks like itself: its real app icon (borrowed from the copy
/// installed on this Mac, so no logo artwork ships in this repo) and its
/// brand color.
@MainActor
enum ProviderBrand {
    private static var cache: [ProviderID: NSImage] = [:]

    static func appPaths(_ provider: ProviderID) -> [String] {
        let names: [String]
        switch provider {
        case .claude: names = ["Claude.app"]
        case .chatgpt: names = ["ChatGPT.app", "Codex.app"]
        case .grok: names = ["Grok Bot.app", "Grok.app"]
        }
        let roots = ["/Applications", NSHomeDirectory() + "/Applications"]
        return roots.flatMap { root in names.map { "\(root)/\($0)" } }
    }

    static func icon(_ provider: ProviderID) -> NSImage? {
        if let hit = cache[provider] { return hit }
        guard let path = appPaths(provider).first(where: { FileManager.default.fileExists(atPath: $0) })
        else { return nil }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[provider] = image
        return image
    }

    static func accent(_ provider: ProviderID) -> Color {
        switch provider {
        case .claude: return Color(red: 0.851, green: 0.467, blue: 0.341)   // Claude's terracotta
        case .chatgpt: return Color(red: 0.063, green: 0.639, blue: 0.498)  // ChatGPT green
        case .grok: return Color(white: 0.62)   // Grok is monochrome; a mid grey so the bar never reads as empty
        }
    }
}

struct ProviderIcon: View {
    let provider: ProviderID
    var size: CGFloat = 24

    var body: some View {
        if let image = ProviderBrand.icon(provider) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: provider.symbol)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(ProviderBrand.accent(provider).gradient, in: .rect(cornerRadius: size * 0.25))
                .accessibilityHidden(true)
        }
    }
}

/// "Your usage": a one-line summary, then one row per subscription. Accounts
/// that are fine collapse to a single line (click to open); anything that
/// needs attention stays open. Common path first, detail one level deeper.
struct BudgetsSection: View {
    @EnvironmentObject var state: AppState
    @State private var opened: Set<ProviderID> = []

    private var rows: [UsageSummary.Row] {
        state.providers.map { ($0, state.assessments[$0.provider] ?? .unknown) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.m) {
            Text("Your usage").font(.headline)
            if state.workRecommendation == nil {
                UsageSummaryBanner(rows: rows)
                    .revealOnAppear(index: 0)
            }
            ForEach(Array(rows.enumerated()), id: \.element.usage.provider) { index, row in
                let status = PaceStatus.of(row.usage, row.assessment)
                // Old readings stay one line (the summary already says "out of
                // date"); only real warnings open up, to keep the popover short.
                let needsAttention = UsageSummary.urgency(status) >= 2
                if needsAttention || opened.contains(row.usage.provider) {
                    ProviderBudgetRow(usage: row.usage, assessment: row.assessment,
                                      extras: row.usage.provider == .claude ? claudeExtras : [],
                                      onCollapse: needsAttention ? nil : { toggle(row.usage.provider) })
                        .revealOnAppear(index: index + 1)
                } else {
                    CompactBudgetRow(usage: row.usage) { toggle(row.usage.provider) }
                        .revealOnAppear(index: index + 1)
                }
            }
            AllowanceScopeNote(providers: state.providers).foregroundStyle(.secondary)
            if !state.otherAITools.isEmpty {
                Text("Also on this Mac: \(state.otherAITools.joined(separator: ", ")). They don't keep a usage reading we can see.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toggle(_ provider: ProviderID) {
        // No animated height change: it can dismiss a MenuBarExtra window.
        if opened.contains(provider) { opened.remove(provider) } else { opened.insert(provider) }
    }

    /// Claude's sub-limits: a model-scoped weekly cap (Fable), and the 5-hour
    /// window if a plan still has one.
    private var claudeExtras: [(String, UsageWindow)] {
        var extras: [(String, UsageWindow)] = []
        if let scoped = state.usage?.scopedWeekly { extras.append((scoped.modelName, scoped.window)) }
        if let fiveHour = state.usage?.fiveHour { extras.append(("5-hour window", fiveHour)) }
        return extras
    }
}

struct AllowanceScopeNote: View {
    let providers: [ProviderUsage]

    var body: some View {
        if providers.contains(where: { $0.provider == .chatgpt }),
           let note = ProviderID.chatgpt.allowanceScopeNote {
            Text(note).font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .help(ProviderID.chatgpt.allowanceScopeDetail ?? note)
                .accessibilityLabel(ProviderID.chatgpt.allowanceScopeDetail ?? note)
        }
    }
}

extension PaceStatus {
    /// Not a warning, but worth reading in full (old or reset readings).
    var isInformational: Bool {
        switch self {
        case .stale, .resetSinceReading, .unknown: return true
        default: return false
        }
    }
}

/// Laid out like Claude's own usage page: who and which plan, one sentence
/// on where the week is heading, then "This week · X% used", the bar and
/// when it resets.
struct ProviderBudgetRow: View {
    let usage: ProviderUsage
    let assessment: BurnAssessment
    var extras: [(String, UsageWindow)] = []
    var onCollapse: (() -> Void)? = nil
    var now = Date()

    private var status: PaceStatus { .of(usage, assessment, now: now) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isStillRender) private var isStillRender
    private var pct: Double { usage.weekly.utilization }
    private var barTint: Color { status.warningTint ?? ProviderBrand.accent(usage.provider) }
    private var isStale: Bool { if case .stale = status { return true } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.m) {
            HStack(alignment: .firstTextBaseline, spacing: Design.m) {
                ProviderIcon(provider: usage.provider)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                Text(usage.provider.displayName).font(.headline)
                if let plan = usage.plan, !plan.localizedCaseInsensitiveContains(usage.provider.displayName) {
                    Text(plan).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: Design.s)

                if let onCollapse {
                    Button("Hide details", systemImage: "chevron.down", action: onCollapse)
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }

            Label {
                Text(status.sentence(usage: usage, assessment: assessment, now: now))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: status.symbol)
                    .foregroundStyle(status.warningTint ?? .secondary)
                    // The one ambient motion in the app, and only while you're
                    // burning fast: a slow pulse that asks for attention.
                    .symbolEffect(.pulse, options: .repeating,
                                  isActive: status == .burningHot && !reduceMotion && !isStillRender)
            }
            .font(.callout)

            Group {
                LimitRow(title: "This week", window: usage.weekly, tint: barTint, height: 6, showsReset: false,
                         isUnknown: usage.isResetSinceReading)
                ForEach(extras, id: \.0) { name, window in
                    LimitRow(title: name, window: window, tint: ProviderBrand.accent(usage.provider), height: 4,
                             showsReset: UsageSummary.showsOwnReset(window.resetsAt, weekly: usage.weekly.resetsAt),
                             isUnknown: window.resetsAt.map { $0 <= now } ?? false)
                }
            }
            .opacity(isStale ? 0.55 : 1)

            // Free resets live in the Resets card, said once and honestly.
        }
        .glassCard(tint: status.warningTint)
        .modifier(BudgetCardAccessibility(summary: accessibilitySummary, onCollapse: onCollapse))
    }

    /// Where the number came from, for readings taken from another app's cache.
    private var sourceNote: String? {
        usage.provider == .claude ? nil : "via \(usage.source)"
    }

    private var accessibilitySummary: String {
        let amount = usage.isResetSinceReading ? "no reading yet" : UsageWording.used(pct)
        var text = "\(usage.provider.displayName): \(amount) this week. "
            + status.sentence(usage: usage, assessment: assessment, now: now)
        if let resets = usage.weekly.resetsAt {
            text += " Renews \(resets.formatted(.dateTime.weekday(.wide).hour().minute()))."
        }
        return text
    }
}

private struct BudgetCardAccessibility: ViewModifier {
    let summary: String
    let onCollapse: (() -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onCollapse {
            content.accessibilityElement(children: .combine)
                .accessibilityLabel(summary)
                .accessibilityAction(named: "Hide details") { onCollapse() }
        } else {
            content.accessibilityElement(children: .combine)
                .accessibilityLabel(summary)
        }
    }
}

/// "This week                15% used" / bar / "Resets Friday 2:00 AM".
private struct LimitRow: View {
    let title: String
    let window: UsageWindow
    let tint: Color
    var height: CGFloat
    var showsReset: Bool = true
    /// The window reset after the last reading, so today's usage isn't
    /// known. Say so, rather than presenting an assumed 0% as a fact.
    var isUnknown: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: Design.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(height > 5 ? .subheadline : .caption)
                Spacer()
                if isUnknown {
                    Text("No reading yet").font(.callout).foregroundStyle(.secondary)
                } else {
                    UsedFigure(percent: window.utilization, font: height > 5 ? .title3 : .callout)
                }
            }
            if isUnknown {
                Capsule().fill(.quaternary).frame(height: height)   // the empty track, nothing to fill
            } else {
                GlowBar(value: window.utilization, tint: tint, height: height)
            }
            if showsReset, !isUnknown, let resets = window.resetsAt {
                Text("Renews \(resets.formatted(.dateTime.weekday(.wide).hour().minute()))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Three-way "how touchy are burn alerts" control. Built from plain buttons
/// because AppKit-backed pickers trigger layout cycles in
/// this popover's hosting context.
struct SensitivityPicker: View {
    @Binding var selection: BurnSensitivity

    var body: some View {
        HStack(spacing: 2) {
            ForEach(BurnSensitivity.allCases) { option in
                let selected = option == selection
                Button(option.label) {
                    withAnimation(.snappy(duration: 0.18)) { selection = option }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .bold(selected)
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, Design.s)
                .background(selected ? AnyShapeStyle(Color.indigo.gradient) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: 6))
                .contentShape(Rectangle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.quaternary, in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Burn alert sensitivity")
    }
}
