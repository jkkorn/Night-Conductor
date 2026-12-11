import SwiftUI

/// Look B, "Ledger": a built-in macOS menu. System colors and type, follows
/// Light and Dark mode, one table, one grouped box for free resets.
struct LedgerLook: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool

    /// Caption-size warning text. System orange and red are too light on a
    /// Light-mode window (about 2:1 and 4:1), so Light mode gets deeper
    /// shades (4.5:1 or better); Dark mode keeps orange and a lifted red.
    static let amberText = adaptive(light: NSColor(srgbRed: 0.60, green: 0.33, blue: 0.0, alpha: 1),
                                    dark: .systemOrange)
    static let redText = adaptive(light: NSColor(srgbRed: 0.72, green: 0.11, blue: 0.10, alpha: 1),
                                  dark: NSColor(srgbRed: 1.0, green: 0.45, blue: 0.42, alpha: 1))

    /// The readable text color for a status tint (bars keep the tint itself).
    static func textTint(_ warn: Color?) -> Color? {
        guard let warn else { return nil }
        return warn == .red ? redText : amberText
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    private let usedWidth: CGFloat = 44
    private let resetsWidth: CGFloat = 112

    var body: some View {
        let rows = state.plannerRows
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Night Conductor").font(.headline)
                Spacer()
                if let next = state.nextRenewal {
                    Text("\(next.provider.displayName) renews \(ResetWatch.countdown(to: next.date, now: Date()))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, Design.m)

            WorkPlanningPanel(style: .ledger)
                .padding(.bottom, state.workRecommendation == nil && state.workSchedule == nil ? 0 : Design.m)
            if state.claudeReadingIsStale { signInNotice.padding(.bottom, Design.m) }

            if !rows.isEmpty {
            HStack {
                Text("Account").frame(maxWidth: .infinity, alignment: .leading)
                Text("Used").frame(width: usedWidth, alignment: .leading)
                Text("Renews").frame(width: resetsWidth, alignment: .leading)
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.bottom, Design.xs)
            Divider()
            }

            if rows.isEmpty {
                Group {
                    if state.nothingToRead { NothingToReadView() }
                    else { Text("Reading your usage…").font(.callout).foregroundStyle(.secondary) }
                }
                .padding(.vertical, Design.m)
            }
            ForEach(rows) { row in
                ledgerRow(row)
                Divider().opacity(0.6)
            }
            AllowanceScopeNote(providers: state.providers)
                .foregroundStyle(.secondary).padding(.top, Design.s)
            if !rows.isEmpty { freeResets(rows) }

            Divider().padding(.vertical, Design.m)
            PopoverFooter(showSettings: $showSettings)
        }
        .padding(Design.l)
        .frame(width: 340)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var signInNotice: some View {
        Label(SignInNotice.sentence, systemImage: SignInNotice.symbol)
            .font(.caption)
            .foregroundStyle(Self.amberText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(Design.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Self.amberText.opacity(0.4)) }
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func freeResets(_ rows: [PlannerRow]) -> some View {
            Text("Free resets").font(.caption).bold().foregroundStyle(.secondary)
                .padding(.top, Design.l).padding(.bottom, Design.s)
            VStack(alignment: .leading, spacing: Design.m) {
                ForEach(rows.filter { !$0.usage.freeResets.isEmpty || $0.usage.provider == .claude }) { row in
                    let inventory = ResetInventorySummary(resets: row.usage.freeResets)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(inventory.count > 0
                             ? "\(row.usage.provider.displayName): \(inventory.label)"
                             : "\(row.usage.provider.displayName) free resets")
                            .font(.callout)
                            .accessibilityLabel(inventory.count > 0
                                ? "\(row.usage.provider.displayName): \(inventory.accessibilityLabel)"
                                : "\(row.usage.provider.displayName) free resets")
                        if let note = inventory.scopeNote {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(FreeResetLine.text(row))
                            .font(.caption)
                            .foregroundStyle(row.urgent ? Self.amberText : row.wantsAction ? Color.primary : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if row.usage.provider == .claude, row.usage.freeResets.isEmpty || inventory.scopeNote != nil {
                            Link("Open Claude ↗", destination: UsageSummary.claudeUsagePage).font(.caption)
                        }
                    }
                }
            }
            .padding(Design.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.08)) }
    }

    @ViewBuilder
    private func ledgerRow(_ row: PlannerRow) -> some View {
        let warn = row.status.warningTint
        VStack(alignment: .leading, spacing: Design.xs) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: Design.xs) {
                    Text(row.usage.provider.displayName).font(.callout).bold()
                    if let plan = row.usage.plan, !plan.localizedCaseInsensitiveContains(row.usage.provider.displayName) {
                        Text(plan).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.usage.isResetSinceReading ? "?" : "\(SafeNumber.int(row.usage.weekly.utilization))%")
                    .font(.callout.monospacedDigit()).bold()
                    .frame(width: usedWidth, alignment: .leading)
                Group {
                    if let r = row.usage.weekly.resetsAt {
                        let rel = Text("· " + ResetWatch.short(to: r)).foregroundStyle(.secondary)
                        Text("\(r.formatted(.dateTime.weekday(.abbreviated).hour().minute())) \(rel)")
                    } else {
                        Text("Not reported").foregroundStyle(.secondary)
                    }
                }
                .font(.caption.monospacedDigit())
                .frame(width: resetsWidth, alignment: .leading)
            }
            // A drawn bar, not ProgressView: AppKit's control renders oddly
            // in a menu bar window and in offscreen renders.
            GeometryReader { geo in
                Capsule().fill(Color.primary.opacity(0.1))
                    .overlay(alignment: .leading) {
                        Capsule().fill(warn ?? (row.usage.isOld() ? Color.secondary : .accentColor))
                            .frame(width: row.usage.isResetSinceReading ? 0 : geo.size.width * min(max(row.usage.weekly.utilization, 0), 100) / 100)
                    }
            }
            .frame(height: 3)
            if let note = row.status.shortNote {
                Label(note, systemImage: row.status.symbol)
                    .font(.caption).foregroundStyle(Self.textTint(warn) ?? .secondary)
            }
            if row.usage.provider == .claude, let scoped = state.usage?.scopedWeekly {
                HStack {
                    Text(scoped.modelName).font(.caption).padding(.leading, Design.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(scoped.window.resetsAt.map { $0 <= Date() } == true
                         ? "?" : "\(SafeNumber.int(scoped.window.utilization))%")
                        .font(.caption.monospacedDigit()).frame(width: usedWidth, alignment: .leading)
                    Text(UsageSummary.showsOwnReset(scoped.window.resetsAt, weekly: row.usage.weekly.resetsAt)
                         ? (scoped.window.resetsAt?.formatted(.dateTime.weekday(.abbreviated).hour().minute()) ?? "")
                         : "same renewal")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(width: resetsWidth, alignment: .leading)
                }
            }
        }
        .padding(.vertical, Design.s)
        .accessibilityElement(children: .combine)
    }
}
