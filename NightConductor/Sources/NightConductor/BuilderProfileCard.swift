import SwiftUI

/// Story-sized artwork. Only derived activity and dates may reach this view.
struct BuilderProfileCard: View {
    let profile: BuilderProfile
    var isDemo = false
    private let base = Color(red: 0.045, green: 0.052, blue: 0.101)
    private let ivory = Color(red: 1, green: 0.973, blue: 0.91)
    private let apricot = Color(red: 1, green: 0.68, blue: 0.43)
    private let iris = Color(red: 0.67, green: 0.63, blue: 1)
    private let mint = Color(red: 0.45, green: 0.88, blue: 0.79)

    var body: some View {
        ZStack {
            base
            RadialGradient(colors: [iris.opacity(0.18), .clear], center: .topTrailing,
                           startRadius: 5, endRadius: 440)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label("Night Conductor", systemImage: "moon.stars.fill")
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    tag(isDemo ? "DEMO / BUILDER PROFILE" : "BUILDER PROFILE").foregroundStyle(apricot)
                }
                rule.padding(.top, 19)
                tag(profile.dateRange.uppercased()).foregroundStyle(iris).padding(.top, 28)
                Text(profile.title)
                    .font(.system(size: 68, weight: .medium, design: .serif))
                    .tracking(-2.8).lineLimit(1).minimumScaleFactor(0.72)
                    .padding(.top, 5)
                Text(profile.explanation)
                    .font(.system(size: 21, weight: .medium))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                Spacer(minLength: 20)
                rhythm
                Spacer(minLength: 25)
                HStack(spacing: 0) {
                    metric("Active days", profile.activeDays)
                    metric("2+ tools", profile.mixedDays)
                    metric("Best streak", profile.longestRun)
                }
                .padding(.vertical, 18)
                .overlay(alignment: .top) { rule }
                .overlay(alignment: .bottom) { rule }
                Spacer(minLength: 24)
                timeline
                Spacer(minLength: 24)
                Text("Based on observed changes in AI allowances. Background agents can count too.")
                    .font(.system(size: 15)).foregroundStyle(ivory.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 456, height: 800, alignment: .topLeading)
            .padding(.top, 66).padding(.bottom, 94)
        }
        .foregroundStyle(ivory)
        .frame(width: 540, height: 960)
        .clipped()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(profile.accessibilitySummary)
    }

    private var rule: some View { Rectangle().fill(ivory.opacity(0.21)).frame(height: 1) }

    private func tag(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold, design: .monospaced)).tracking(1.1)
    }

    private func metric(_ label: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            tag(label.uppercased()).foregroundStyle(ivory.opacity(0.72))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(value)").font(.system(size: 40, weight: .semibold, design: .rounded))
                Text(value == 1 ? "day" : "days").font(.system(size: 16)).foregroundStyle(ivory.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rhythm: some View {
        VStack(alignment: .leading, spacing: 10) {
            tag("MOST ACTIVE HOURS").foregroundStyle(apricot)
            Text(profile.peakNote).font(.system(size: 21, weight: .medium, design: .rounded))
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    let days = profile.hourlyDays[hour]
                    let ratio = CGFloat(days) / CGFloat(max(1, profile.hourlyDays.max() ?? 1))
                    let peak = profile.frequentHours.contains(hour)
                    VStack(spacing: 6) {
                        Capsule()
                            .fill(peak ? apricot : ivory.opacity(days > 0 ? 0.82 : 0.22))
                            .frame(width: 13, height: 3)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(LinearGradient(colors: [peak ? apricot : iris, iris.opacity(0.24)],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(width: 13, height: 116 * ratio)
                    }
                    .frame(width: 19)
                }
            }
            .frame(height: 125, alignment: .bottom)
            HStack(spacing: 0) {
                ForEach(["00", "04", "08", "12", "16", "20"], id: \.self) { hour in
                    Text(hour).frame(width: 76, alignment: .leading)
                }
            }
            .font(.system(size: 14, design: .monospaced)).foregroundStyle(ivory.opacity(0.74))
        }
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                tag("ACTIVITY BY DAY")
                Spacer()
                tag("14 DAYS").foregroundStyle(ivory.opacity(0.7))
            }
            if profile.tracks.isEmpty {
                Text("Keep Night Conductor open while you use your tools. Tomorrow’s profile includes today’s readings.")
                    .font(.system(size: 17)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(ivory.opacity(0.8))
            }
            ForEach(profile.tracks) { track in
                let color = track.id == .claude ? apricot : (track.id == .chatgpt ? mint : iris)
                HStack(spacing: 0) {
                    Text(track.id.displayName).font(.system(size: 17, weight: .semibold))
                        .frame(width: 90, alignment: .leading)
                    ForEach(track.daily.indices, id: \.self) { index in
                        let value = track.daily[index]
                        RoundedRectangle(cornerRadius: 4)
                            .fill((value ?? 0) > 0 ? color : (value == nil ? .clear : ivory.opacity(0.14)))
                            .overlay {
                                if value == nil { Circle().fill(ivory.opacity(0.4)).frame(width: 4, height: 4) }
                            }
                            .frame(width: 17, height: 21)
                            .frame(width: 23)
                    }
                    Spacer(minLength: 0)
                    Text("\(track.activeDays)d").font(.system(size: 16, weight: .medium, design: .monospaced))
                }
            }
            if !profile.tracks.isEmpty {
                Text("Color = active     Gray = no rise seen     Dot = no data")
                    .font(.system(size: 14)).foregroundStyle(ivory.opacity(0.72))
            }
        }
    }
}

extension BuilderProfile {
    var accessibilitySummary: String {
        let counts = tracks.map { "\($0.id.displayName), \($0.activeDays) active days" }.joined(separator: ". ")
        return "Builder profile. \(dateRange). \(title). \(explanation) \(activeDays) active days. \(mixedDays) days with multiple tools. Longest streak, \(longestRun) days. Most active hours, \(peakNote). \(counts)."
    }
}
