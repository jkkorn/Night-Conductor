import SwiftUI

/// Look B, "Ledger": a built-in macOS menu. System colors and type, follows
/// Light and Dark mode, one table, one grouped box for free resets.
struct LedgerLook: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool

    private let usedWidth: CGFloat = 44
    private let resetsWidth: CGFloat = 112

    var body: some View {
        let rows = state.plannerRows
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Night Conductor").font(.headline)
                Spacer()
                if let next = state.nextRenewal {
                    Text("Next reset: \(next.provider.displayName) \(ResetWatch.countdown(to: next.date, now: Date()))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, Design.m)

            HStack {
                Text("Account").frame(maxWidth: .infinity, alignment: .leading)
                Text("Used").frame(width: usedWidth, alignment: .leading)
                Text("Resets").frame(width: resetsWidth, alignment: .leading)
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.bottom, Design.xs)
            Divider()

            if rows.isEmpty {
                Text("Reading your usage…").font(.callout).foregroundStyle(.secondary)
                    .padding(.vertical, Design.m)
            }
            ForEach(rows) { row in
                ledgerRow(row)
                Divider().opacity(0.6)
            }
            if !rows.isEmpty { freeResets(rows) }

            Divider().padding(.vertical, Design.m)
            PopoverFooter(showSettings: $showSettings)
        }
        .padding(Design.l)
        .frame(width: 340)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func freeResets(_ rows: [PlannerRow]) -> some View {
            Text("Free resets").font(.caption).bold().foregroundStyle(.secondary)
                .padding(.top, Design.l).padding(.bottom, Design.s)
            VStack(alignment: .leading, spacing: Design.m) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(row.usage.provider.displayName): \(row.usage.freeResetsAvailable > 0 ? "\(row.usage.freeResetsAvailable) available" : "none visible")")
                            .font(.callout)
                        Text(FreeResetLine.text(row))
                            .font(.caption)
                            .foregroundStyle(row.advice.isActionable ? Color.orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if row.usage.provider == .claude, row.usage.freeResets.isEmpty {
                            Link("Open Claude ↗", destination: UsageSummary.claudeUsagePage).font(.caption)
                        }
                    }
                }
            }
            .padding(Design.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.08)))
    }

    @ViewBuilder
    private func ledgerRow(_ row: PlannerRow) -> some View {
        let warn = row.status.warningTint
        VStack(alignment: .leading, spacing: Design.xs) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: Design.xs) {
                    Text(row.usage.provider.displayName).font(.callout).bold()
                    if let plan = row.usage.plan {
                        Text(plan).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.usage.isResetSinceReading ? "?" : "\(Int(row.usage.weekly.utilization.rounded()))%")
                    .font(.callout.monospacedDigit()).bold()
                    .frame(width: usedWidth, alignment: .leading)
                Group {
                    if let r = row.usage.weekly.resetsAt {
                        Text("\(r.formatted(.dateTime.weekday(.abbreviated).hour().minute())) ")
                            + Text(ResetWatch.short(to: r)).foregroundColor(.secondary)
                    } else {
                        Text("Not reported").foregroundColor(.secondary)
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
                        Capsule().fill(warn ?? .accentColor)
                            .frame(width: geo.size.width * min(row.usage.weekly.utilization, 100) / 100)
                    }
            }
            .frame(height: 3)
            if row.usage.provider == .claude, let scoped = state.usage?.scopedWeekly {
                HStack {
                    Text(scoped.modelName).font(.caption).padding(.leading, Design.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(Int(scoped.window.utilization.rounded()))%")
                        .font(.caption.monospacedDigit()).frame(width: usedWidth, alignment: .leading)
                    Text("same week").font(.caption).foregroundStyle(.secondary)
                        .frame(width: resetsWidth, alignment: .leading)
                }
            }
            if let note = row.status.shortNote {
                Label(note, systemImage: row.status.symbol)
                    .font(.caption).foregroundStyle(warn ?? .secondary)
            }
        }
        .padding(.vertical, Design.s)
        .accessibilityElement(children: .combine)
    }
}
