import AppKit
import SwiftUI

/// One earned fact, with its evidence on the image rather than in a tooltip.
/// Fixed point dimensions are intentional: this is an export canvas, not UI.
struct WeeklyRecapCard: View {
    static let pointSize = CGSize(width: 540, height: 960)
    let recap: WeeklyRecap
    var isDemo = false

    private let ink = Color(red: 0.055, green: 0.065, blue: 0.075)
    private let paper = Color(red: 0.97, green: 0.95, blue: 0.90)
    private let accent = Color(red: 0.82, green: 0.93, blue: 0.56)

    private var copy: WeeklyRecapStoryCopy { WeeklyRecapStoryCopy(recap: recap) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ink.overlay(alignment: .topLeading) {
                // Decorative geometry cannot participate in content sizing.
                Circle()
                    .stroke(paper.opacity(0.055), lineWidth: 1)
                    .frame(width: 600, height: 600)
                    .offset(x: 230, y: -330)
                Circle()
                    .stroke(paper.opacity(0.04), lineWidth: 1)
                    .frame(width: 660, height: 660)
                    .offset(x: 200, y: -360)
            }

            VStack(alignment: .leading, spacing: 0) {
                header
                Text(copy.dateRange)
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .foregroundStyle(paper.opacity(0.62))
                    .padding(.top, 16)

                hero
                    .padding(.top, 26)

                providerList
                    .padding(.top, 26)

                Spacer(minLength: 18)
                footer
            }
            .frame(width: 460, height: 804, alignment: .topLeading)
            .padding(.horizontal, 40)
            .padding(.top, 52)
            .padding(.bottom, 104)
        }
        .frame(width: Self.pointSize.width, height: Self.pointSize.height)
        .clipped()
        .environment(\.colorScheme, .dark)
        .environment(\.isStillRender, true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copy.accessibilitySummary)
    }

    private var header: some View {
        HStack(alignment: .center) {
            Label("Night Conductor", systemImage: "moon.stars.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(paper)
            Spacer()
            Text(isDemo ? "DEMO · MY AI WEEK" : "MY AI WEEK")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(1.5)
                .foregroundStyle(accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .overlay(Capsule().stroke(accent.opacity(0.4), lineWidth: 1))
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(copy.eyebrow.uppercased())
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .tracking(1.8)
                .foregroundStyle(accent)

            Text(copy.metric)
                .font(.system(size: copy.metric.count > 4 ? 100 : 124, weight: .bold, design: .rounded))
                .tracking(-7)
                .foregroundStyle(paper)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.top, 8)

            Text(copy.statement)
                .font(.system(size: 26, weight: .semibold))
                .tracking(-0.5)
                .foregroundStyle(paper)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 1)

            Text(copy.context)
                .font(.system(size: 15))
                .foregroundStyle(paper.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
                .padding(.top, 10)
        }
    }

    private var providerList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("OBSERVED ALLOWANCE USE")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(1.4)
                Spacer()
                Text("THIS WEEK")
                    .font(.system(size: 10, design: .monospaced))
                    .tracking(1)
            }
            .foregroundStyle(paper.opacity(0.5))
            .padding(.bottom, 10)

            if recap.providers.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your next chapter is taking shape.")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(paper)
                    Text("Keep Night Conductor open while you use your AI tools. Your first observations will appear here.")
                        .font(.system(size: 15))
                        .foregroundStyle(paper.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(3)
                }
                .padding(.vertical, 18)
            } else {
                ForEach(recap.providers.prefix(3), id: \.provider) { row in
                    Rectangle().fill(paper.opacity(0.13)).frame(height: 1)
                    providerRow(row)
                        .padding(.vertical, 14)
                }
            }
        }
    }

    private func providerRow(_ row: WeeklyProviderRecap) -> some View {
        HStack(spacing: 13) {
            Group {
                if let icon = ShareProviderIcon.flatIcon(row.provider, points: 30) {
                    Image(decorative: icon, scale: 2).resizable()
                } else {
                    Image(systemName: row.provider.symbol)
                        .resizable().scaledToFit()
                        .foregroundStyle(ProviderBrand.accent(row.provider))
                        .padding(4)
                }
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 4) {
                Text(row.provider.displayName)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(paper)
                Text(WeeklyRecapStoryCopy.dayLabel(row.observedDays))
                    .font(.system(size: 12))
                    .foregroundStyle(paper.opacity(0.55))
            }
            Spacer(minLength: 10)
            Text(WeeklyRecapStoryCopy.points(row.observedPercentagePoints))
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(paper)
            Text("pts")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(paper.opacity(0.55))
                .padding(.top, 7)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 11))
                    .padding(.top, 2)
                Text("Partial observations. Missed periods aren’t estimated.")
                    .font(.system(size: 12.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }
            .foregroundStyle(paper.opacity(0.65))

            Text("1 point = 1% of a plan’s weekly allowance; refills can take the total past 100. Points aren’t token counts or comparable across plans.")
                .font(.system(size: 12.5))
                .foregroundStyle(paper.opacity(0.60))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)

            if recap.providers.contains(where: { $0.provider == .chatgpt }),
               let scope = ProviderID.chatgpt.allowanceScopeNote {
                Text(scope).font(.system(size: 12.5))
                    .foregroundStyle(paper.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("MY TOOLS. MY WEEK.")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(1.5)
                    .foregroundStyle(accent.opacity(0.85))
                Spacer()
                Image(systemName: "moon.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(paper.opacity(0.7))
            }
            .padding(.top, 4)
        }
    }
}

/// Share copy is derived only from the recap's qualified, measured fields.
/// It never turns a ratio of allowance observations into a ratio of tokens.
struct WeeklyRecapStoryCopy {
    let dateRange: String
    let eyebrow: String
    let metric: String
    let statement: String
    let context: String
    let accessibilitySummary: String

    init(recap: WeeklyRecap) {
        let start = recap.currentPeriod.start.formatted(.dateTime.month(.abbreviated).day())
        let end = recap.currentPeriod.end.formatted(.dateTime.month(.abbreviated).day())
        dateRange = start == end ? "\(start) · week so far" : "\(start) – \(end) · week so far"
        if let comparison = recap.comparison {
            eyebrow = "A change worth noticing"
            if comparison.ratio >= 2 {
                metric = Self.ratio(comparison.ratio) + "×"
                statement = "my observed \(comparison.provider.displayName) allowance use"
            } else {
                let sign = comparison.percentChange >= 0 ? "+" : "−"
                metric = sign + Self.points(abs(comparison.percentChange)) + "%"
                statement = "observed \(comparison.provider.displayName) allowance use"
            }
            context = "Compared with the same stretch last week."
        } else if recap.activeDays > 0 {
            eyebrow = "My week, taking shape"
            metric = "\(recap.activeDays)"
            statement = recap.activeDays == 1 ? "day with recorded AI use" : "days with recorded AI use"
            context = recap.isLearning
                ? "A little more history will unlock a fair week-over-week comparison."
                : "Your week, seen through the readings on this Mac."
        } else if !recap.providers.isEmpty {
            eyebrow = "A quieter chapter"
            metric = "Quiet."
            statement = "No recorded increases yet."
            context = "Your accounts have readings; no allowance increases were captured this week."
        } else {
            eyebrow = "The beginning of a story"
            metric = "Hello."
            statement = "My AI week starts here."
            context = "Your first recorded increases will start the story."
        }
        let rows = recap.providers.map {
            "\($0.provider.displayName): \(Self.points($0.observedPercentagePoints)) observed allowance percentage points."
        }.joined(separator: " ")
        let scopes = recap.providers.compactMap { $0.provider.allowanceScopeDetail }.joined(separator: " ")
        accessibilitySummary = "My AI week. \(dateRange). \(metric) \(statement). \(context) \(rows) Partial observations. \(recap.coverageNote) \(scopes)"
    }

    static func points(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "—" }
        return WeeklyRecap.points(value)
    }

    static func ratio(_ value: Double) -> String {
        guard value.isFinite, value >= 1 else { return "—" }
        return WeeklyRecap.points(value)
    }

    static func dayLabel(_ count: Int) -> String {
        count == 1 ? "1 day with an observed increase" : "\(count) days with observed increases"
    }
}
